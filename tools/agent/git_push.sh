#!/bin/bash
# =============================================================================
#EN: git_push.sh — the only sanctioned push path (direct -> proxy fallback -> stop)
#EN:
#EN: GitHub connectivity is intermittent on site; proxy ports also change每 restart. This
#EN: script wraps the whole push chain so neither humans nor agents have to improvise:
#EN: fetch, fast-forward, version monotonicity check, SN/MAC safety scan, direct attempt,
#EN: proxy fallback, and a circuit breaker after repeated failures.
#EN:
#EN: Usage:
#EN:   bash tools/agent/git_push.sh              # interactive (asks before pushing)
#EN:   bash tools/agent/git_push.sh -y           # unattended
#EN:   bash tools/agent/git_push.sh --dry-run    # checks only, push nothing
#EN:   bash tools/agent/git_push.sh -h [zh]      # this help
#EN:
#EN: Options:
#EN:   -y, --yes         skip the confirmation prompt
#EN:   --dry-run         run every pre-check but do not push
#EN:   --no-fetch        skip the initial fetch
#EN:   -q, --quiet       reduce output
#EN:   -h, --help [en|zh] this help (default English)
#EN:
#EN: Behaviour:
#EN:   - Refuses to push when the local version is lower than the remote one.
#EN:   - Runs sn_check before pushing (real SN / MAC / internal IP must never reach GitHub).
#EN:   - Prints [AI-ACTION] lines telling the caller what to do next on every failure branch,
#EN:     including [PAUSE] after the circuit breaker opens (do not retry blindly).
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# git_push.sh — HwScope 一键推送更新（审查 → 直连重试 → 代理兜底 → AI/用户提示）
#
# 背景: GitHub 直连偶发失败（Connection reset / Could not connect），本机代理
#       客户端的 v2ray/xray 子进程监听端口每次启动动态变化。
#       本脚本封装完整推送链，供人类与 AI agent（DeepSeek Harness 等）共用：
#       每个失败分支都会输出 [AI-ACTION] 提示，指明下一步该做什么。
#
# 用法:
#   bash tools/agent/git_push.sh              # 审查+推送（默认 fetch + 逐提交改动摘要，交互确认）
#   bash tools/agent/git_push.sh -y           # 跳过确认直接推（AI agent 场景）
#   bash tools/agent/git_push.sh --no-fetch   # 跳过推送前 fetch（网络极差时）
#   bash tools/agent/git_push.sh --dry-run    # 只审查（环境/待推提交/改动摘要/代理探测），不推送
#   bash tools/agent/git_push.sh --quiet      # 机器可读模式：仅输出状态行与关键信息
#   bash tools/agent/git_push.sh --help       # 帮助
#
# 退出码: 0=推送成功  1=推送失败（网络/代理）  2=用户取消或前置检查不通过
# 状态行: 末尾输出 PUSH_STATUS=OK|FAIL|USER_ABORT（AI agent 解析用）
#
# 环境自适应: git-bash(MSYS)/WSL/原生 Linux 自动识别；Windows 用 tasklist+netstat，
#             Linux 用 pgrep+ss/netstat 探测代理进程与监听端口。
# =============================================================================

# 统一帮助（默认英文；`-h zh` / `--help=zh` / HWSCOPE_LANG=zh 切中文）——实现见 lib/help.sh
HELP_LIB="$(cd "$(dirname "$0")/.." && pwd)/lib/help.sh"
[ -f "$HELP_LIB" ] || HELP_LIB="$(cd "$(dirname "$0")/../.." && pwd)/lib/help.sh"
if [ -f "$HELP_LIB" ]; then
    . "$HELP_LIB"
    parse_help "$@"
fi
set -uo pipefail

# ─── 常量与参数 ───
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"          # tools/agent/
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"       # 项目根（tools/agent/ 上溯两级）
BRANCH="main"
REMOTE="origin"
FETCH_FIRST=1          # 默认推送前 fetch（防推旧：其他 agent 可能已推送）
SKIP_CONFIRM=0
DRY_RUN=0
QUIET=0

for arg in "$@"; do
    case "$arg" in
        --no-fetch) FETCH_FIRST=0 ;;
        -y|--yes) SKIP_CONFIRM=1 ;;
        --dry-run) DRY_RUN=1 ;;
        -q|--quiet) QUIET=1 ;;
        -h|--help|--help=*|-help) parse_help "$@" ;;
        *) echo -e "\033[0;33m[WARN] 忽略未知参数: $arg\033[0m" ;;
    esac
done

C_GREEN='\033[0;32m'; C_YELLOW='\033[0;33m'; C_RED='\033[0;31m'; C_CYAN='\033[0;36m'; C_NC='\033[0m'
info()  { [ "$QUIET" -eq 1 ] || echo -e "${C_CYAN}[INFO]${C_NC} $*"; }
ok()    { [ "$QUIET" -eq 1 ] || echo -e "${C_GREEN}[OK]${C_NC} $*"; }
warn()  { [ "$QUIET" -eq 1 ] || echo -e "${C_YELLOW}[WARN]${C_NC} $*"; }
fail()  { echo -e "${C_RED}[FAIL]${C_NC} $*"; }
ai()    { [ "$QUIET" -eq 1 ] || echo -e "${C_YELLOW}[AI-ACTION]${C_NC} $*"; }   # 给 AI agent 的明确指令
status() { echo "PUSH_STATUS=$1"; }   # 机器可读状态行（--quiet 也输出）

# ─── 1. 环境检测 / 代理探测（公共库）───
# v1.53.9：detect_env / PROXY_PROC_NAMES / detect_proxy 改由 tools/agent/lib_proxy.sh 提供
#   （本脚本原先内联这三者，agent_sync 与 repo_realign 又各写一份 —— 三处判据分叉，
#   正是 AGENTS 第 8 条要避免的）。库同样被那两支复用；ENV_NAME 由库设置。
. "${SCRIPT_DIR}/lib_proxy.sh"
# v1.48.66：空设备必须按环境选。MSYS(git-bash) 下把 /dev/null 传给 native curl 时路径会被转换，
# 写入失败 → curl 退出码 23（CURLE_WRITE_ERROR）；叠加脚本的 `set -o pipefail`，`curl | grep`
# 整条判定为失败——症状是 HTTP 明明 200 却永远"预检失败"（真机实测：同命令手工跑退出码 23 被忽略）
NULL_DEV="/dev/null"
[ "$ENV_NAME" = "git-bash" ] && NULL_DEV="NUL"
info "环境: ${ENV_NAME} | 项目: ${PROJECT_DIR}"

# WSL 且项目在 Windows 盘（/mnt/...）→ 转交 Windows 侧 git_push.bat：
# WSL 网络栈（NAT 出口 + 够不着 Windows 代理）远不如 Windows 侧；bat → git-bash
# 环境 → tasklist/netstat/直连/代理全走 Windows（v1.39.2）
# 递归防护（v1.40.4）：bat 里 `where bash` 可能命中 WSL 的 bash.exe（本机 System32\bash.exe），
# 导致 bat 又调回 WSL bash → 无限转交；GIT_PUSH_HANDOFF=1 时跳过转交，走 WSL 内直连/代理逻辑
# v1.47.2：仅当 Windows 侧确实存在 Git Bash 才转交——无 Git Bash 时 bat 的 `where bash` 兜底
#   会命中 System32\bash.exe（WSL）→ bat 调回 WSL 递归 + cmd 解析炸串（本机实测）；无则 WSL 内直接推
if [ "$ENV_NAME" = "wsl" ] && [ "${PROJECT_DIR#/mnt/}" != "$PROJECT_DIR" ] && [ "${GIT_PUSH_HANDOFF:-0}" != "1" ]; then
    if [ -x "/mnt/c/Program Files/Git/bin/bash.exe" ] || [ -x "/mnt/c/Program Files (x86)/Git/bin/bash.exe" ] \
        || ls /mnt/c/Users/*/AppData/Local/Programs/Git/bin/bash.exe >/dev/null 2>&1; then
        win_path="$(wslpath -w "$PROJECT_DIR" 2>/dev/null || echo "$PROJECT_DIR")"
        # v1.40.4: git_push.bat 已随 agent 工具迁至 tools/agent/（v1.40.1），此处路径同步，否则 WSL 转交找不到 bat
        bat_path="${win_path}\\tools\\agent\\git_push.bat"
        # info() 用 echo -e 会把 bat_path 的 \t（tools）解释成 TAB → 路径行用 printf 显示（v1.47.2）
        info "WSL 访问 Windows 盘项目，转交 Windows 侧推送（Git Bash 存在）:"
        printf '    %s\n' "${bat_path}"
        # WSLENV 声明后环境变量才传给 Windows 进程（WSL interop 默认只传 WSLENV 白名单）
        WSLENV=GIT_PUSH_NO_PAUSE:GIT_PUSH_HANDOFF GIT_PUSH_NO_PAUSE=1 GIT_PUSH_HANDOFF=1 /mnt/c/Windows/System32/cmd.exe /c "${bat_path}" "$@" 2>&1
        exit $?
    else
        warn "WSL 项目在 Windows 盘，但未检测到 Git Bash（bat 转交会触发 where bash→WSL 递归）——跳过转交，WSL 内直接推送"
    fi
fi


# 选择 git 命令：WSL 环境用 Windows 的 git.exe（走 Windows 网络栈——127.0.0.1 指向 Windows 自身，
# 可访问 Windows 侧 v2ray 代理；直连也走 Windows 网络栈，成功率高）（v1.38.5 实测）
pick_git() {
    if [ "$ENV_NAME" = "wsl" ] && command -v git.exe >/dev/null 2>&1; then
        echo "git.exe"
    else
        echo "git"
    fi
}

# ─── 2. 前置检查 ───
cd "$PROJECT_DIR" || { fail "无法进入项目目录 ${PROJECT_DIR}"; exit 1; }

if ! git rev-parse --git-dir >/dev/null 2>&1; then
    fail "不是 git 仓库: ${PROJECT_DIR}"
    ai "在正确的项目目录下运行（应为 hwscope 仓库根）"
    status FAIL
    exit 1
fi

DIRTY="$(git status --short 2>/dev/null)"
if [ -n "$DIRTY" ]; then
    warn "工作区有未提交改动（${PROJECT_DIR}）:"
    echo "$DIRTY" | head -15 | sed 's/^/    /'
    echo ""
    ai "先提交工作区改动（显式 git add <文件>，禁 git add -A），或本机 stash 后再推送；或确认无需提交（如 output/logs 产物）"
    if [ "$DRY_RUN" -eq 0 ] && [ "$SKIP_CONFIRM" -eq 0 ]; then
        echo -n "  仍要继续推送吗？[y/N] "
        read -r ans
        case "$ans" in y|Y) ;; *) echo "已取消"; status USER_ABORT; exit 2 ;; esac
    fi
    if [ "$SKIP_CONFIRM" -eq 1 ] && [ -n "$DIRTY" ]; then
        ai "工作区存在未提交改动（可能为其他 agent 在途工作）——推送仅包含已提交内容，改动仍留在本地"
    fi
fi

# ─── 3. fetch 与落后检测 ───
if [ "$FETCH_FIRST" -eq 1 ]; then
    info "fetch 远程（${REMOTE}）..."
    fproxy="$(detect_proxy)"
    if ! "$(pick_git)" fetch "$REMOTE" 2>&1 | tail -2; then
        if [ -n "$fproxy" ]; then
            warn "直连 fetch 失败，走代理 ${fproxy} 重试..."
            HTTPS_PROXY="$fproxy" HTTP_PROXY="$fproxy" "$(pick_git)" fetch "$REMOTE" 2>&1 | tail -2
        fi
    fi
fi

AHEAD="$(git rev-list --count "$REMOTE/$BRANCH"..HEAD 2>/dev/null || echo 0)"
BEHIND="$(git rev-list --count HEAD.."$REMOTE/$BRANCH" 2>/dev/null || echo 0)"
if [ "${AHEAD:-0}" -eq 0 ] && [ "${BEHIND:-0}" -eq 0 ]; then
    ok "本地与远程一致（$REMOTE/$BRANCH），无待推送提交"
    status NOOP
    exit 0
fi
info "待推送: ${AHEAD} 个提交领先远程${BEHIND:+，${BEHIND} 个落后}"
if [ "${BEHIND:-0}" -gt 0 ]; then
    warn "本地落后远程 ${BEHIND} 个提交，直接推送会被拒"
    ai "先 git pull --rebase $REMOTE $BRANCH 合并远程改动（有冲突则解决后重跑本脚本），或 git push --force-with-lease（确认覆盖才用）"
    # v1.53.46：这里原来只判 DRY_RUN，漏了 SKIP_CONFIRM —— 带 -y 无人值守跑时会卡在 read
    #   （无终端环境下报 `/dev/tty: No such device or address`，把网络失败误报成脚本问题）。
    #   -y 语义是"全程同意"，与脚本既定的「fetch + 落后 rebase」设计一致，故直接自动 rebase。
    if [ "$DRY_RUN" -eq 1 ]; then
        status USER_ABORT
        exit 2
    elif [ "$SKIP_CONFIRM" -eq 1 ]; then
        info "-y 已指定：自动执行 git pull --rebase $REMOTE $BRANCH"
    else
        echo -n "  自动执行 git pull --rebase ？[y/N] "
        read -r ans
        case "$ans" in
            y|Y) ;;
            *) echo "已取消"; status USER_ABORT; exit 2 ;;
        esac
    fi
    "$(pick_git)" pull --rebase "$REMOTE" "$BRANCH" 2>&1 | tail -3 \
        || { fail "rebase 失败（可能冲突）"; status FAIL; exit 1; }
fi

if [ "$DRY_RUN" -eq 0 ]; then
    echo ""
    echo "────── 待推送提交与改动摘要（审查） ──────"
    for c in $(git rev-list "$REMOTE/$BRANCH"..HEAD); do
        echo ""
        git log -1 --format="%h %s" "$c" | cat
        git show --stat --format="" "$c" | head -20 | sed 's/^/    /'
    done
    echo ""
    echo "────────────────────────────────────────"
    if [ "$SKIP_CONFIRM" -eq 0 ]; then
        echo -n "审查以上提交后确认推送？[y/N] "
        read -r ans
        case "$ans" in y|Y) ;; *) echo "已取消"; status USER_ABORT; exit 2 ;; esac
    fi
fi

# ─── 4. 推送尝试链 ───
# 4.1 直连（重试 N 次，偶发 Connection reset）
try_push() {   # $1=proxy(可空)；WSL 用 Windows git.exe（127.0.0.1 可达 Windows 代理）；timeout+connectTimeout 防挂起
    local proxy="${1:-}" gcmd
    gcmd="$(pick_git)"
    # v1.48.52：timeout 30 → 180——推送首个连接 + 传输多提交常超 30s，超时被 kill 会误判为网络失败
    #（挂起保护靠 git 自身 -c http.connectTimeout=6——连接阶段 6s 无响应即失败）
    if [ -n "$proxy" ]; then
        timeout 180 env HTTPS_PROXY="$proxy" HTTP_PROXY="$proxy" "$gcmd" -c http.connectTimeout=6 push "$REMOTE" "$BRANCH" 2>&1 | tail -3
    else
        timeout 180 "$gcmd" -c http.connectTimeout=6 push "$REMOTE" "$BRANCH" 2>&1 | tail -3
    fi
    return "${PIPESTATUS[0]:-1}"
}

# （detect_proxy/pick_git 已上移至文件前部——fetch 前定义，v1.38.5）

push_main() {
    local proxy attempt out
    # ─── 熔断冷却（v1.45.8）：连续失败 ≥3 次 → 冷却期 5 分钟，期内调用直接快速 FAIL——
    #     防 agent（WorkBuddy 等）在断网时死循环调用 git_push 空转烧积分/时间（用户反馈） ───
    local cooldown_file="${PROJECT_DIR}/.git/git_push_cooldown"
    local fail_count_file="${PROJECT_DIR}/.git/git_push_fail_count"
    if [ -f "$cooldown_file" ] && [ -n "${GIT_PUSH_BYPASS_COOLDOWN:-}" ] && [ "$GIT_PUSH_BYPASS_COOLDOWN" = "1" ]; then
        rm -f "$cooldown_file" "$fail_count_file"
    fi
    if [ -f "$cooldown_file" ]; then
        local cd_until=$(cat "$cooldown_file" 2>/dev/null | tr -d ' ')
        if [ "$(date +%s)" -lt "$cd_until" ] 2>/dev/null; then
            fail "熔断冷却中（连续推送失败，$(date -d "@$cd_until" '+%H:%M:%S' 2>/dev/null || echo 稍后) 后可重试）——网络不通时请勿反复重试，检查代理/直连后再推"
            ai "[PAUSE] 熔断冷却中——暂停推送尝试；上报用户：连续推送失败已触发冷却，网络恢复后告知我再推"
            return 1
        else
            rm -f "$cooldown_file" "$fail_count_file"   # 冷却期结束，复位
        fi
    fi
    # ─── 网络快速预检（v1.45.8）：github.com 直连 3s + 代理 3s 都不通 → 快速 FAIL——
    #     断网时避免 3×21s 直连空转（WorkBuddy 死循环场景每轮开销从 ~90s 降到 ~4s），
    #     预检失败也计入失败计数（连续 3 次仍触发熔断冷却） ───
    local pre_ok=0 pre_use_proxy=0 pre_degraded=0
    if command -v curl >/dev/null 2>&1; then
        # v1.48.52：预检超时 3s → 5s——网络慢时 3s 会误判断网（实测多次"预检失败但实际可推"），
        # 5s 仍远低于直连失败的 21s 默认超时，兼顾快速判定与准确性
        # v1.48.66：预检改用 GET + 状态码校验——原用 `-sI`(HEAD)，实测本机 v2ray 代理下
        # HEAD 一律返回 000（GET 才 200），导致代理明明可用却判定"直连+代理均不可达"，
        # 推送被自己的预检挡死（真机复现：Handshake 正常但 HEAD 000）。GET + `2xx/3xx` 判定最稳。
        # v1.48.92：预检超时 5s → 15s（可用 GIT_PUSH_PRECHECK_TIMEOUT 覆盖）——
        #   5s 依然会误判：实测同一时刻预检判"直连+代理均不可达"，而紧接着手工 `git push`
        #   约 20s 就推成功了。慢 ≠ 断，预检把"慢"误判成"断"的代价是**把有效推送挡死在门口**，
        #   且按纪律 PAUSE 后禁止重试，这一轮工作就卡住了；相反，真断网时多等 10s 只是浪费 10s。
        #   两害相权，预检宁可偏保守（慢）也不要偏激进（误杀）。
        local pre_to="${GIT_PUSH_PRECHECK_TIMEOUT:-15}"
        curl -s --max-time "$pre_to" https://github.com -o "$NULL_DEV" -w '%{http_code}' 2>/dev/null | grep -qE '^[23]' && pre_ok=1
        if [ "$pre_ok" -eq 0 ]; then
            local pre_proxy
            pre_proxy="$(detect_proxy)"
            [ -n "$pre_proxy" ] && curl -s -x "$pre_proxy" --max-time "$pre_to" https://github.com -o "$NULL_DEV" -w '%{http_code}' 2>/dev/null | grep -qE '^[23]' && { pre_ok=1; pre_use_proxy=1; }
        fi
        if [ "$pre_ok" -eq 0 ]; then
            local fc0=0
            [ -f "$fail_count_file" ] && fc0=$(cat "$fail_count_file" 2>/dev/null | tr -d ' ')
            fc0=$((fc0 + 1))
            echo "$fc0" > "$fail_count_file"
            [ "$fc0" -ge 3 ] && { echo "$(( $(date +%s) + 300 ))" > "$cooldown_file"; warn "连续 ${fc0} 次失败——已触发 5 分钟熔断冷却"; }
            # v1.48.92：降级为警告，不再直接 return 1 放弃推送。
            #   根因：预检探的是 `https://github.com`（**首页**），而 git push 走的是
            #   `https://github.com/<owner>/<repo>.git` 的 git 端点——两者**不是同一条路径**，
            #   首页 curl 还被 schannel 的 `server closed abruptly` 拖累。实测同一时刻预检
            #   判「直连+代理均不可达」，紧接着手工 `git push` 约 20s 即成功（连续两次复现）。
            #   预检失败只作提示，继续走真实推送流程；熔断(3 次/5 分钟)保留，防真断网空转。
            warn "网络预检未通过（直连+代理各 ${pre_to}s 未响应）——预检探的是 github.com 首页，与 git 推送端点不同路径，慢/脆不代表不能推；继续尝试真实推送..."
            pre_degraded=1
        fi
    fi
    # 版本单调性检查（v1.37.2）：本地 HWSCOPE_VERSION < 远程 → 拒绝（防凭记忆回退版本；fetch 已在上一步执行）
    local lver rver
    lver=$(grep '^HWSCOPE_VERSION=' "${PROJECT_DIR}/hwscope.sh" 2>/dev/null | head -1 | sed 's/.*"v\(.*\)".*/\1/')
    rver=$(git show "${REMOTE}/${BRANCH}:hwscope.sh" 2>/dev/null | grep '^HWSCOPE_VERSION=' | head -1 | sed 's/.*"v\(.*\)".*/\1/')
    if [ -n "$lver" ] && [ -n "$rver" ] && [ "$lver" != "$rver" ] \
        && [ "$(printf '%s\n%s\n' "$lver" "$rver" | sort -V 2>/dev/null | head -1)" = "$lver" ]; then
        fail "版本回退: 本地 v${lver} < 远程 v${rver}，拒绝推送"
        ai "先 git pull --rebase $REMOTE $BRANCH，在远程 v${rver} 基础上升级版本（tools/sync_version.sh），再重推"
        return 1
    fi

    # 版本三处一致检查（v1.51.5）：HWSCOPE_VERSION 是唯一权威源，另两处（hwscope.sh 头部注释
    #   + README 徽章）应由 tools/sync_version.sh 同步。其他 agent 会话常只改变量、忘记跑 sync
    #   → GitHub 页面徽章与文件注释停在旧版（实测 v1.51.3/.4 连漏两次，用户发现后才补）。
    #   推送是进公开仓库的唯一必经关口，放这里不依赖任何人记得跑 sync。
    # v1.51.12 修复：原 sed 's/.*"v\?\([0-9.]*\).*/\1/' 贪婪匹配吞掉版本号 → _v_var 恒为空
    #   → [ -n "$_v_var" ] 恒假 → 整个三处一致性检查自 v1.51.5 引入起从未生效（静默跳过）。
    #   改用与徽章提取相同的 grep -oE 方式（与 :303 单调性检查的 sed 亦可，但统一风格更稳）。
    _v_var=$(grep '^HWSCOPE_VERSION=' "${PROJECT_DIR}/hwscope.sh" 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    _v_cmt=$(grep '^# Version : ' "${PROJECT_DIR}/hwscope.sh" 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    _v_bdg=$(grep -oE 'Version-[0-9]+\.[0-9]+\.[0-9]+' "${PROJECT_DIR}/README.md" 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    if [ -n "${_v_var}" ] && { [ "${_v_var}" != "${_v_cmt}" ] || [ "${_v_var}" != "${_v_bdg}" ]; }; then
        warn "版本三处不一致: 变量 ${_v_var} / hwscope.sh 注释 ${_v_cmt:-缺} / README 徽章 ${_v_bdg:-缺}"
        ai "跑 bash tools/sync_version.sh 对齐（它把注释与徽章同步到变量的值），再重推"
        fail "版本三处不一致，拒绝推送（避免 GitHub 徽章/文件注释与代码版本脱节）"
        # v1.51.12 修复：fail() 只 echo 不退出——此处原缺 return 1，宣称"拒绝推送"后
        #   实际继续落入 SN 检查与推送流程，关口形同虚设（与上方 :309 版本回退检查对齐）
        return 1
    else
        [ -n "${_v_var}" ] && info "版本三处一致: ${_v_var}"
    fi
    # v1.54.42：三处一致 ≠ 徽章已提交。实测 v1.54.40/.41 两次：本地跑过 sync_version.sh，
    #   变量/注释/徽章三处都是新版本，但 README 的徽章改动**没进提交**，
    #   于是推送后 GitHub 页面仍显示 v1.54.39（远程 raw README 可见），用户发现才算。
    #   这里补一道：版本载体文件（hwscope.sh / README.md）若存在**未提交改动**，拒绝推送。
    _v_uncommitted=$(git status --porcelain -- hwscope.sh README.md 2>/dev/null | grep -E '^( M|MM|\?\?)' || true)
    if [ -n "${_v_uncommitted}" ]; then
        warn "版本载体文件有未提交改动（推送后 GitHub 徽章/注释会停在旧版）："
        printf '%s\n' "${_v_uncommitted}" | sed 's/^/      /'
        ai "git add hwscope.sh README.md && git commit（可与本次功能改动合并）后重推"
        fail "版本信息未提交，拒绝推送"
        return 1
    fi
    # SN 兜底检查（v1.49.4）：钩子靠自觉不可靠——`.git/hooks/` 不进仓库，换机器/新 clone 就没有，
    #   历史上三次泄漏都发生在"以为装了钩子"或"钩子没装"的时刻。而推送是进公开仓库的**唯一必经关口**，
    #   放这里不依赖任何人的自觉。扫「暂存区 + 待推提交」（--all-history 太慢，且推送只需保证本次内容干净）。
    # v1.49.24：判定由 `-x` 改为 `-f`——**仓库里 98 个 .sh 全是 100644（无可执行位）**，
    #   本机之所以"看着能用"是 Windows 检出把工作区文件都带了 exec 位；一旦在新 clone/Linux 上跑，
    #   `[ -x ]` 为假 → 这道**隐私红线唯一必经关口**静默跳过（正是注释里说的"以为装了钩子"）。
    #   调用本来就是 `bash sn_check.sh`，不依赖可执行位。
    if [ -f "${SCRIPT_DIR}/sn_check.sh" ] && [ "${SKIP_SN_CHECK:-0}" != "1" ]; then
        info "推送前 SN/MAC 兜底检查（sn_check）..."
        _snlog=$(mktemp 2>/dev/null || echo /tmp/_snchk.$$)
        if ! bash "${SCRIPT_DIR}/sn_check.sh" >"$_snlog" 2>&1; then
            fail "SN 兜底检查未通过——待推内容里检出疑似真实机器标识"
            grep -E '^\[SN-CHECK\]|^ +[0-9]+:|命中' "$_snlog" | head -12 | sed 's/^/    /'
            ai "改用语义名（B300-sample-a / A100-sample-a / <test-host> 等）后重新提交；确属误报可加入 sn_check.sh 的 NOISE 表并说明原因"
            rm -f "$_snlog"
            return 1
        fi
        grep -E '^\[OK\]' "$_snlog" | head -1 | sed 's/^/    /'
        rm -f "$_snlog"
    fi
    # 策略（v1.48.73 修正）：优先按预检结论走——
    #   预检显示"直连不可达 + 代理可用"时直接走代理，跳过直连重试。原实现无条件先试 3 次直连，
    #   而直连失败每次要等 21s（`http.connectTimeout=6` 对本机网络无效，实测仍是 21s），
    #   合计 ~63s 全花在已知不通的路径上才轮到代理（用户反馈"这么久吗"）。
    #   直连可达时保持原直连优先策略（直连不受代理节点波动影响）。
    #   注意：若直连能通但推送仍失败（如认证/权限），下方代理兜底逻辑不变。
    if [ "$pre_use_proxy" -eq 1 ]; then
        info "预检显示直连不可达、代理可用——直接走代理（跳过 3 次直连重试，省 ~60s）"
    elif [ "${pre_degraded:-0}" -eq 1 ]; then
        # v1.48.92：预检未通过时只试 **1 次**直连（不盲试 3 次）——既不让预检的误判
        #   挡住真实可行的推送，也不像原来那样在可能真断网时耗掉 ~63s（用户曾反馈"这么久吗"）。
        #   这次直连失败就交给下面的代理兜底，仍失败才按真实失败上报。
        info "预检未通过——先试直连 1 次（不盲试 3 次）..."
        out="$(try_push)"
        if [ $? -eq 0 ]; then rm -f "$fail_count_file" "$cooldown_file"; return 0; fi
        echo "$out" | sed 's/^/    /'
    else
        for attempt in 1 2 3; do
            info "推送尝试 ${attempt}/3（直连）..."
            out="$(try_push)"
            if [ $? -eq 0 ]; then rm -f "$fail_count_file" "$cooldown_file"; return 0; fi
            echo "$out" | sed 's/^/    /'
            [ "$attempt" -lt 3 ] && sleep 2
        done
    fi

    proxy="$(detect_proxy)"
    if [ -n "$proxy" ]; then
        info "发现代理 ${proxy}，验证连通性..."
        if command -v curl >/dev/null 2>&1; then
            # v1.48.66：同预检——`-sI`(HEAD) 经本机代理一律 000，会误判"节点未连通"而放弃代理推送；
            # 改 GET + 状态码校验（与预检一致）
            if curl -s -x "$proxy" --max-time 10 https://github.com -o "$NULL_DEV" -w '%{http_code}' 2>/dev/null | grep -qE '^[23]'; then
                info "代理连通 ✓，走代理推送..."
                # v1.48.52：代理推送尝试 2 次（推首个连接易受网络抖动影响）
                local ptry
                for ptry in 1 2; do
                    out="$(try_push "$proxy")"
                    if [ $? -eq 0 ]; then rm -f "$fail_count_file" "$cooldown_file"; return 0; fi
                    echo "$out" | sed 's/^/    /'
                    [ "$ptry" -lt 2 ] && sleep 3
                done
            else
                warn "代理端口在监听但节点未连通（代理未连上节点/协议不匹配）"
            fi
        else
            info "无 curl，跳过连通性预检直接尝试..."
            out="$(try_push "$proxy")"
            if [ $? -eq 0 ]; then rm -f "$fail_count_file" "$cooldown_file"; return 0; fi
            echo "$out" | sed 's/^/    /'
        fi
    else
        warn "未探测到本机代理"
    fi

    # 失败计数 + 熔断（v1.45.8）：连续 3 次失败 → 冷却 5 分钟（冷却期内调用直接快速 FAIL）
    local fc=0
    [ -f "$fail_count_file" ] && fc=$(cat "$fail_count_file" 2>/dev/null | tr -d ' ')
    fc=$((fc + 1))
    echo "$fc" > "$fail_count_file"
    if [ "$fc" -ge 3 ]; then
        echo "$(( $(date +%s) + 300 ))" > "$cooldown_file"
        warn "连续 ${fc} 次推送失败——已触发 5 分钟熔断冷却（防 agent 死循环烧积分）；网络恢复后重试（或 GIT_PUSH_BYPASS_COOLDOWN=1 手动绕过）"
    else
        warn "推送失败（${fc}/3 次，连续 3 次后触发熔断冷却）"
    fi

    fail "推送失败"
    echo ""
    # v1.45.9：失败后明确指示 AI 暂停推送并上报用户——网络不通是用户侧问题（代理节点/网络状态），
    # 盲目重试只会空转烧 token/积分（WorkBuddy 死循环教训）。不要自动重试，等用户指令。
    ai "[PAUSE] 推送已全部失败——暂停推送尝试，不要再自动重试（每轮重试浪费 token/积分）"
    ai "[REPORT] 将结果上报用户：\"推送失败（原因见上），请检查代理节点是否已连接 / 网络是否恢复，确认后我再推\""
    ai "仅在用户明确说『推送/重试』或确认网络恢复后才重新运行本脚本"
    status FAIL
    return 1
}

if [ "$DRY_RUN" -eq 1 ]; then
    echo ""
    info "DRY-RUN: 不执行推送。将执行: git push $REMOTE $BRANCH"
    proxy="$(detect_proxy)"
    [ -n "$proxy" ] && info "当前可用的代理探测结果: ${proxy}" || warn "当前未探测到代理进程（直连可用时不必要）"
    status DRY_RUN
    exit 0
fi

if push_main; then
    echo ""
    ok "推送成功: $REMOTE/$BRANCH 已更新（$(git rev-parse --short HEAD)）"
    git log --oneline -1 | cat
    # 同步协作状态文件（防 AGENT_STATE.md 版本过期——推送成功自动刷新，v1.39.5）
    if [ -f "$SCRIPT_DIR/agent_sync.sh" ]; then
        bash "$SCRIPT_DIR/agent_sync.sh" --clear >/dev/null 2>&1 || true
    fi
    status OK
    exit 0
else
    exit 1
fi
