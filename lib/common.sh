#!/bin/bash
# =============================================================================
# HwScope 采集工具 - 公共函数库
# lib/common.sh
# 功能：日志Header生成、命令执行并记录、目录创建、WARN计数、静默模式
# =============================================================================

# ─── 颜色输出 ───
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# ─── IPMI/BMC 命令超时（秒） ───
# v1.48.91：由硬编码 10s 提为 30s，并开放环境变量覆盖。
# 起因：技嘉 B200 五台机上各有 10~13 个 IPMI 命令在 10s 内全部超时（exit=124）——
#   ipmi_sensors / sdr / fan_* / psu_* / sensors_temp 全线拿不到，导致风扇、温度、
#   PSU 冗余三项落成「采集失败」N/A，其中一台因此跨过「≥4 项无数据」阈值被
#   判成「数据不足」而无法验收。现场 BMC 响应慢是常见情形，10s 对这类平台不够。
# 代价可控：timeout 只对**卡住的命令**生效——正常命令 1s 内返回就不会等满 30s，
#   所以调大默认值对健康 BMC 的采集耗时几乎无影响，只让慢 BMC 有机会把数据取回来。
# 覆盖方式：HWSCOPE_IPMI_TIMEOUT=90 ./hwscope.sh（调试个别极慢平台时用）
# v1.49.8：默认 30 → 60 秒。实测 DGX A100 的 BMC 很慢——ipmi_fru 22s、ipmi_fru_summary 36s，
#   ipmi_sdr / ipmi_sensors / ipmi_sensors_fan / ipmi_sensors_volt / ipmi_sel_elist
#   在 30s 全部超时（exit 124、0 行）→ 风扇、电压、SDR 类数据整批丢失；
#   ipmi_sensors_power 刚好 17.61s 赶上才保住。30s 对这类平台不够。
#   代价：极慢平台单命令最坏等待翻倍；可用环境变量按需调回。
# v1.49.9：分级超时落地，本档（中档）默认 60 → 90 秒，FAST=30 / SLOW=240 两档见下。
IPMI_TIMEOUT="${HWSCOPE_IPMI_TIMEOUT:-90}"
export IPMI_TIMEOUT

# ─── 分级 IPMI 超时（v1.49.9）───
# 一刀切超时的根本问题是：不同 IPMI 命令的代价差一个数量级，取一个值必然两头不讨好。
#   实测同一台慢 BMC 上：chassis/guid/power 类 < 1s，fru print 22s，
#   **sdr list / sensor list 200~230s**（逐条读 SDR 仓库，条目越多越慢）。
#   取 30s → 慢命令全被砍（实测 DGX A100 6 条超时整齐卡在 30.01s、0 行）；
#   取 240s → 快命令卡住时白等 4 分钟。
# 故分三级，按命令实际代价给余量：
#   IPMI_TIMEOUT_FAST —— chassis status / chassis power / lan print / bmc guid / user list / mc info
#   IPMI_TIMEOUT      —— sel list / sel elist / fru print
#   IPMI_TIMEOUT_SLOW —— sdr list / sensor list（逐条读 SDR，慢机可达 230s+）
# 另注：并发不解决慢的问题——IPMI 走 KCS 单通道，多个 ipmitool 并发只在 BMC 侧排队，
#   反而互相拖慢；采集端并发已由 4 降到 2，且 sensor list 由 5 次调用减为 1 次（其余派生）。
IPMI_TIMEOUT_FAST="${HWSCOPE_IPMI_TIMEOUT_FAST:-30}"
IPMI_TIMEOUT_SLOW="${HWSCOPE_IPMI_TIMEOUT_SLOW:-240}"
export IPMI_TIMEOUT_FAST IPMI_TIMEOUT_SLOW

# ─── IPMI 快照缓存（v1.49.9）───
# 问题：BMC 上最贵的两条命令 sdr list / sensor list 会**逐条读 SDR 仓库**，慢机单次 200~230s
#   （实测 A100-sample-b 无超时版 sdr list 跑 200.49s）。而全项目对它们的调用点极多：
#   12_bmc(2) + 10_psu(4) + 11_fan(2) + 16_power(2) —— 合计 7 次 sensor list + 3 次 sdr list。
#   慢机上等于把同一个 BMC 反复拷打 1000+ 秒，并把超时概率放到最大。
#   并发也救不了：IPMI 走 KCS 单通道，多个 ipmitool 只在 BMC 侧排队，反而互相拖慢。
# 方案：进程内**惰性缓存**——第一次调用真跑并把结果存到 $OUTPUT_BASE/<mod>/ 下的固定文件，
#   之后的调用直接返回缓存路径（本地 grep，秒级）。不改模块执行顺序，各模块按需调用。
# 用法：ipmi_snapshot sensors   → 回显 ipmi_sensors.log 的路径（不存在或已过期则采集）
#       ipmi_snapshot sdr       → 回显 ipmi_sdr.log 的路径
#       ipmi_snapshot_derive <源文件> <目标文件> <grep 模式>   → 从快照派生一个子集（含 HwScope 头）
#       ipmi_snapshot_cleanup   → 采集结束时清理快照（避免被打进 logs/ 归档）
# 生命周期与隔离：
#   ① 默认落在 $OUTPUT_BASE/.ipmi_snapshot/ —— 而 hwscope.sh 每次采集都会先归档再 rm -rf 该目录，
#      故跨采集天然隔离，不会拿到上次的数据。
#   ② 单独跑某个模块（--modules psu 等）时，惰性缓存让**该模块自己采**，无需别的模块先跑。
#   ③ 过期兜底：手工在固定目录里反复跑模块（不走 hwscope.sh）时，目录不会被清，
#      若不加时效会用上次采的快照。故按 mtime 判过期（默认 3600s，HWSCOPE_IPMI_SNAPSHOT_TTL 可调）。
_ipmi_snapshot_dir() {
    printf '%s' "${IPMI_SNAPSHOT_DIR:-${OUTPUT_BASE:-${OUT:-/tmp}}/.ipmi_snapshot}"
}

# 判断快照是否已过期（$1=快照文件路径）→ 0=过期/不可用，1=仍有效
_ipmi_snapshot_stale() {
    local f="$1" ttl="${HWSCOPE_IPMI_SNAPSHOT_TTL:-3600}"
    [ -s "$f" ] || return 0
    local now mt age
    now=$(date +%s 2>/dev/null || echo 0)
    mt=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)
    [ "$mt" -gt 0 ] 2>/dev/null || return 1        # 取不到 mtime 就不判过期（宁可复用也别丢数据）
    age=$(( now - mt ))
    [ "$age" -gt "$ttl" ] 2>/dev/null && return 0
    return 1
}

# 采集结束清理快照（hwscope.sh 收尾调用；避免被打进 logs/ 归档、也防跨次误用）
ipmi_snapshot_cleanup() {
    local sdir; sdir="$(_ipmi_snapshot_dir)"
    [ -d "$sdir" ] && rm -rf "$sdir" 2>/dev/null
    return 0
}

ipmi_snapshot() {   # $1=sensors|sdr —— 回显该快照的文件路径
    local kind="$1"
    local sdir; sdir="$(_ipmi_snapshot_dir)"
    local cache=""
    case "$kind" in
        sensors) cache="${sdir}/ipmi_sensors.log" ;;
        sdr)     cache="${sdir}/ipmi_sdr.log" ;;
        # v1.62.19：`fru print` 也纳入共享快照——它原来在 bmc（全量+摘要×2）与 psu 里被跑 4 次，
        #   慢 BMC 上单次约 9s（Dell 实测摘要 27s）。统一成"全局只采一次，各模块派生"。
        fru)     cache="${sdir}/ipmi_fru.log" ;;
        *) return 1 ;;
    esac
    mkdir -p "$sdir" 2>/dev/null
    if ! _ipmi_snapshot_stale "$cache"; then
        printf '%s' "$cache"; return 0
    fi
    # ─── v1.49.20：加锁 + 原子发布（原实现两个缺陷，都在默认并行模式下必现）───
    # ① 无锁：默认并行模式 10_psu / 11_fan / 12_bmc / 16_power **同时启动**，各自发现无缓存 →
    #    各自跑一遍 240s 的 sensor list。IPMI 走 KCS 单通道，并发只在 BMC 侧排队互相拖慢
    #    （common.sh 顶部已记该教训）——"共享快照" 的优化在慢机上直接归零。
    # ② 非原子写：原实现 `{ ...; } > "$cache"` 从第一毫秒起文件就非空，而 `_ipmi_snapshot_stale`
    #    只判 `-s` + mtime → 并发的 12_bmc 可能复制到一个**只有 header 的进行中文件**，
    #    于是 bmc/ipmi_sensors.log 变成"0 数据行"，且不计 WARN、无 exit code 行
    #    （正是 v1.48.88/v1.48.98「0 条 ≠ 没有」要防的形态）。
    # 用 mkdir 做锁（原子、比 flock 可移植）；写完先落 .tmp.$$ 再 mv 发布。
    local lock="${sdir}/.${kind}.lock"
    if ! mkdir "$lock" 2>/dev/null; then
        # 别人在采：轮询等它写好（最多 SLOW+60s）；持锁者被 SIGKILL 时按 ts 抢占
        local waited=0 got=0
        local max_wait=$(( ${IPMI_TIMEOUT_SLOW:-240} + 60 ))
        local now=0 lt=0 age=0
        while [ "$waited" -lt "$max_wait" ]; do
            sleep 2; waited=$((waited + 2))
            if ! _ipmi_snapshot_stale "$cache"; then
                printf '%s' "$cache"; return 0
            fi
            if [ ! -d "$lock" ]; then
                mkdir "$lock" 2>/dev/null && { got=1; break; }
                continue
            fi
            now=$(date +%s 2>/dev/null || echo 0)
            lt=$(cat "${lock}/ts" 2>/dev/null || echo 0)
            age=$(( now - lt ))
            if [ "${now:-0}" -gt 0 ] && [ "${lt:-0}" -gt 0 ] && [ "$age" -gt "$max_wait" ]; then
                rm -rf "$lock" 2>/dev/null
                mkdir "$lock" 2>/dev/null && { got=1; break; }
            fi
        done
        # 等不到就返回失败——不阻塞整轮采集，缺失的数据由调用方按"未取到"如实标注
        [ "$got" -eq 1 ] || return 1
    fi
    date +%s > "${lock}/ts" 2>/dev/null || true
    # 拿到锁后复查：等锁期间可能已被别的进程采好
    if ! _ipmi_snapshot_stale "$cache"; then
        rm -rf "$lock" 2>/dev/null; printf '%s' "$cache"; return 0
    fi
    if ! check_cmd ipmitool; then rm -rf "$lock" 2>/dev/null; return 1; fi
    # v1.52.2（E8）：-k 5 让 timeout 在 SIGTERM 后再补一刀 SIGKILL（慢 BMC 上 ipmitool
    #   有时不响应 TERM，卡住的进程会一直占着连接）。
    local to=""; check_cmd timeout && to="timeout -k 5 ${IPMI_TIMEOUT_SLOW:-240}"
    local cmd="ipmitool sensor list 2>&1"
    [ "$kind" = "sdr" ] && cmd="ipmitool sdr list 2>&1"
    [ "$kind" = "fru" ] && cmd="ipmitool fru print 2>&1"
    local tmp="${cache}.tmp.$$"
    # v1.51.2：把「本次真的跑了 ipmitool」打到 stderr（stdout 是本函数的返回通道，
    #   绝不能污染）。让采集输出里能看出快照何时被建、由哪个模块建。
    echo -e "\\033[0;32m[SNAP]\\033[0m ipmi_${kind} 实采（共享快照，其余模块复用）" >&2
    {
        printf '# ============================================================\n'
        printf '# Command  : %s %s\n' "${to:-}" "$cmd"
        printf '# Hostname : %s\n' "$(hostname 2>/dev/null || echo unknown)"
        printf '# Version  : HwScope %s\n' "${HWSCOPE_VERSION:-unknown}"
        printf '# Timestamp: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf '# Encoding : UTF-8\n'
        printf '# ============================================================\n'
        printf '# --- shared snapshot (ipmi_snapshot, v1.49.9) ---\n'
        printf '# --- output start ---\n'
        # v1.52.2（E8）：timeout 只对直接子进程发信号，而这里要再套一层 bash 才能做 2>&1
        #   重定向——超时后 timeout 杀掉的是 bash，ipmitool 变成孤儿继续占着 BMC 会话，
        #   多模块并发采集时会累积僵死连接。setsid 让 bash 与 ipmitool 同属一个新会话，
        #   超时后可整组回收（setsid 缺失时退回原行为，功能不受影响）。
        if [ -n "$to" ]; then
            if command -v setsid >/dev/null 2>&1; then
                setsid $to bash -c "$cmd" 2>&1
            else
                $to bash -c "$cmd" 2>&1
            fi
        else
            bash -c "$cmd" 2>&1
        fi
        printf '# --- output end ---\n'
    } > "$tmp" 2>/dev/null
    # 只有写完整（含结束标记）才发布；半成品直接丢弃
    if [ -s "$tmp" ] && grep -q '^# --- output end ---' "$tmp" 2>/dev/null; then
        mv -f "$tmp" "$cache" 2>/dev/null
    else
        rm -f "$tmp" 2>/dev/null
    fi
    rm -rf "$lock" 2>/dev/null
    [ -s "$cache" ] && printf '%s' "$cache" || return 1
}

# ─── 采集端「未取到数据」的说明性占位（v1.49.20）───
# 背景：快照派生失败时原来写 `: > file`（0 字节）。0 字节与「该平台本来就没有这类传感器」
#   在报告端**无法区分**，正是 AGENTS v1.48.88「采集失败必须与平台固有形态区分」要防的形态。
#   写一行注释说明原因；报告端一律 `grep -v '^#'` 取数据行，故注释不会被当成数据。
snapshot_na() {   # $1=原因文本  $2=目标文件
    printf '# --- N/A: %s ---\n' "$1" > "$2"
}

ipmi_snapshot_derive() {   # $1=源快照 $2=目标文件 $3=grep 模式（-iE）
    local src="$1" dst="$2" pat="$3"
    [ -f "$src" ] || return 1
    mkdir -p "$(dirname "$dst")"
    {
        # v1.49.20：只拷贝头部 8 行（第 9 行是快照自己的 `# --- output start ---`）——
        #   原来连它一起拷，再打印一次自己的 start marker，派生日志里出现**两个** start
        #   （实测所有 ipmi_*_* 派生文件都有），也让人误以为中间有截断。
        sed -n '1,8p' "$src" 2>/dev/null | grep '^#'
        printf '# --- output start ---\n'
        grep -v '^#' "$src" 2>/dev/null | grep -iE --line-buffered "$pat"
        printf '# --- output end ---\n'
    } > "$dst" 2>/dev/null || return 1
    # v1.51.2：每个派生件打一行，便于在采集输出里核对"这次到底落了哪些文件"
    echo -e "\\033[0;32m[SNAP]\\033[0m $(basename "$dst") 派生（共享快照子集）" >&2
    return 0
}


# ─── 脚本帮助（统一 -h/--help：打印脚本头部注释块） ───
# 提取 $0 的注释头（跳过 shebang 与 ==== 装饰线），作为帮助文本；调用后 exit 0
# ─── 帮助/提示语言（v1.57.0）──────────────────────────────────────────────
#   默认 **英文**（en）：非 UTF-8 终端（Windows cmd/PowerShell 默认代码页、Linux C locale、
#   跳板机审计终端）显示中文会乱码，帮助文本是给人的第一手信息，故默认用纯 ASCII 英文。
#   需要中文：`HWSCOPE_LANG=zh bash hwscope.sh --help` 或 `bash hwscope.sh --lang zh --help`。
hw_lang() {
    local l="${HWSCOPE_LANG:-en}"
    case "$l" in
        zh*|ZH*|cn*|CN*|chinese*|Chinese*) printf 'zh' ;;
        *)                                 printf 'en' ;;
    esac
}
show_script_help() {
    # 默认英文：优先打印脚本头注释里的英文块（以 `#EN: ` 标注，见各脚本头部）；
    # 未标注英文块的脚本回退为原中文头注释（保证 --help 永不空白）。
    if [ "$(hw_lang)" = "en" ]; then
        local _en
        _en=$(awk '/^#EN: /{sub(/^#EN: /,""); print}' "$0")
        if [ -n "$_en" ]; then
            printf '%s\n' "$_en"
            echo ""
            exit 0
        fi
    fi
    # v1.60.1：修 `-h` 把「文件第 2 行的注释」当用法打印（nic_tool / cable_map / bmc_pass_smoke 实测
    #   只输出 `# shellcheck disable=SC2010 ...` 一行就结束）。根因：旧 awk 见到任意 `#` 行就把 seen 置 1，
    #   于是紧随其后的 `# ====` 开分隔线被当成**结束**分隔线 → 立刻 exit。
    #   现改为「只有见到 `# ====` 开分隔线才开始收集」，并跳过 `# shellcheck` 指令；
    #   对**没有** `# ====` 块的脚本回退为「打印开头连续注释」，保证 --help 永不空白。
    awk '
        /^#!/ { next }
        /^#EN: / { next }
        /^# *shellcheck/ { next }
        /^# ====+$/ { if (started) { printed = 1; exit } started = 1; next }
        started && /^#/ { sub(/^# ?/, ""); print; n++; next }
        started { exit }
        /^#/ { blk[++m] = $0; next }
        { exit }
        END {
            if (!printed && n == 0 && m > 0) {
                for (i = 1; i <= m; i++) { l = blk[i]; sub(/^# ?/, "", l); print l }
            }
        }
    ' "$0"
    echo ""
    exit 0
}
# 语言归一：把 zh/cn/chinese/en/english 写进 HWSCOPE_LANG（空值不改动）
hw_set_lang() {
    case "${1:-}" in
        zh|ZH|Zh|cn|CN|Cn|chinese|Chinese) HWSCOPE_LANG=zh; export HWSCOPE_LANG ;;
        en|EN|En|english|English)          HWSCOPE_LANG=en; export HWSCOPE_LANG ;;
    esac
}
# 统一帮助入口：脚本 source common.sh 后调用 `parse_help "$@"` 即可获得 -h/--help 支持
#   v1.57.1：支持 `-h zh` / `--help zh` / `--help=zh` —— 直接在选择帮助时指定语言，
#   比先 `--lang zh` 再 `--help` 少一个参数（用户口径：帮助语言应挂在帮助参数上）。
parse_help() {
    case "${1:-}" in
        -h|--help|-help)
            hw_set_lang "${2:-}"
            show_script_help ;;
        --help=*)
            hw_set_lang "${1#*=}"
            show_script_help ;;
    esac
}

# WSL 下 sudo 会重置 PATH（secure_path 不含 /usr/lib/wsl/lib），导致 nvidia-smi 检测失败
# 兜底：nvidia-smi 不在 PATH 但存在于 WSL 路径时显式加入（真机 Linux 无此路径，条件不满足，无副作用）
if ! command -v nvidia-smi >/dev/null 2>&1 && [ -x /usr/lib/wsl/lib/nvidia-smi ]; then
    PATH="/usr/lib/wsl/lib:${PATH}"
    export PATH
fi

HOSTNAME=$(hostname 2>/dev/null || echo "unknown")

# ─── 版本号（hwscope.sh 会覆盖此值） ───
HWSCOPE_VERSION="${HWSCOPE_VERSION:-unknown}"

# ─── 全局状态 ───
_MODULE_WARN_COUNT=0
QUIET="${QUIET:-0}"

# ─── 日志 Header 写入 ───
write_header() {
    local logfile="$1"
    local cmd="$2"
    {
        echo "# ============================================================"
        echo "# Command  : $cmd"
        echo "# Hostname : $HOSTNAME"
        echo "# Version  : HwScope ${HWSCOPE_VERSION}"
        echo "# Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "# Encoding : $(locale charmap 2>/dev/null || echo 'UTF-8')"
        echo "# ============================================================"
    } > "$logfile"
}

# ─── 执行命令并写入日志 ───
# ─── 纳秒时间戳（v1.52.3 C5）───
# GNU date 的 %s%N 给出纳秒；BusyBox 的 date **不报错**、直接把 %N 原样输出成
#   "秒数字 + 字面 N"（如 1695432000N），原来那句 `|| date +%s` 兜底因此永不触发，
#   后续按"长度 > 10"判纳秒分支 → awk 拿带字母的值做差 → 得到与真实耗时无关的数字
#   （本机实测该表达式给出 1.70，既不是 0 也不是真实秒数）。
#   这里显式校验纯数字，非纯数字一律退回整秒。
_ns_now() {
    local _v
    _v=$(date +%s%N 2>/dev/null)
    case "$_v" in
        ''|*[!0-9]*) _v=$(date +%s) ;;
    esac
    printf '%s' "$_v"
}

# ─── 退出码是否"良性"（v1.52.3 C2）───
# 原先一律把 exit=1 当 grep 无匹配豁免，于是**命令自身失败**（smartctl/ipmitool 等
#   返回 1）也被静默成 [~]（no match），既不进 WARN 计数、也不进 summary.txt。
#   判据收紧：只有命令文本里真的调用了 grep 时，exit=1 才可能是"无匹配"。
#   $1=退出码  $2=命令文本
_rc_is_benign() {
    local _rc="$1" _cmd="${2:-}"
    case "$_rc" in
        0|127) return 0 ;;
        1) printf '%s' "$_cmd" | grep -qE '(^|[|;&[:space:]])grep([[:space:]]|$)' ;;
        *) return 1 ;;
    esac
}

# ─── 内容级豁免（v1.52.21）───────────────────────────────────────────────
# `_rc_is_benign` 只看「退出码 + 命令文本」，无法识别「命令确实失败、但失败原因是已定性的
# 已知误报」这类情况。本函数按**日志内容精确匹配**补这一档。
#
# 首个用例：`mlxconfig` 在 MST 设备争用时报
#   `-E- Error when trying to check if NV access registers are supported`（exit=3）。
#   v1.48.69 的注释已把它定性为「争用误报」——当时措施是把每设备工具调用从 8 路并行降到
#   2 路（降低争用），但**没有落地豁免**，于是仍然报 WARN（实测一台 8×B300 机的
#   mlx5_10/11 两个口触发）。
#
# ⚠️ 铁律：**必须按文案精确匹配**，禁止退化成「cmd 含 mlxconfig && ret==3」这类笼统豁免 ——
#   那会把「真不支持 NV access 的设备」与「真故障」一起放过。
#   AGENTS 有明确教训：分类过头即漏报，是更严重的错。
_rc_content_known_benign() {
    local _lf="${1:-}"
    [ -n "$_lf" ] && [ -s "$_lf" ] || return 1
    # v1.52.25：收紧判定。原实现只要日志**包含**该句就整条豁免 —— 若同一次失败同时输出
    #   多条 `-E-`（MST 争用误报 **+ 真故障并存**），真故障会被一并静默。这正是项目铁律
    #   「分类过头即漏报，是更严重的错」要防的情形（v1.52.21 引用了该铁律，实现却没落地）。
    #   现要求：该句存在 **且** `-E-` 错误行**只有这一条**才豁免。
    # ── 用例②（v1.53.37）：`ipmitool fru print` 整体 exit=1，但**数据已正常取到** ──
    #   实测 8×MI300X（G7768 M6）：13 段 FRU 全部输出，仅最后一个 `UBB_FRU (ID 13)` 读不到 → 整体退出 1。
    #   判据收紧：日志里至少有 1 段 `FRU Device Description`（确实拿到 FRU）才豁免；
    #   命令整体失败（BMC 不通）时输出为空 → 不豁免，仍记 WARN。
    if grep -qF 'FRU Device Description' "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例④（v1.53.38）：`ipmitool lan print <N>` 打印了完整 LAN 配置却 exit=1 ──
    #   实测 G7768 M6（重采后）：channel 1 输出了 MAC/IP/网关等全部字段后仍退出 1
    #   （某个可选字段读失败），旧判定记 WARN。判据：日志含 `MAC Address :` 行即数据已取到；
    #   空输出/纯错误仍记 WARN（不放过真失败）。
    if grep -qE "^[[:space:]]*MAC Address[[:space:]]*:" "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例⑤（v1.54.45）：`ethtool -m` 对不支持模块 EEPROM 的网卡必然失败 ──
    #   实测 Intel X710（i40e）与 Broadcom（bnxt_en，ens31f0np0）上 `ethtool -m` 退出 1，
    #   同一份日志里既无模块字段也无其他错误 —— 属"该网卡本就不支持读取光模块 EEPROM"。
    #   判据：日志同时出现 "EEPROM" 与 "not supported"（Broadcom/i40e 的报错文案）；
    #   只有空输出或纯超时**不**豁免（避免放过真故障）。配套：07_network 的 ethtool -m
    #   改为 2>&1 采集 stderr，否则失败原因是空日志、无从判定（v1.54.45 同步修改）。
    if grep -qiE "EEPROM" "$_lf" 2>/dev/null && grep -qiE "not supported|Operation not supported" "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例⑥（v1.54.46）：`ethtool -m` 在**铜缆/背板/驱动不支持**时报其他文案 ──
    #   实测 8×A100（Suite，ixgbe 网卡 enp45s0f0/f1）：
    #     `netlink error: Input/output error`（exit=1）——该口为板载/铜缆形态，无模块 EEPROM 可读。
    #   注意这是**按固定文案精确匹配**，不退化成"任何 ethtool 报错都放过"：
    #   光纤口模块故障通常另伴随链路/误码异常，由 mlxlink/链路状态项体现。
    if grep -qE "netlink error: Input/output error|Cannot get module EEPROM|netlink error: Operation not supported" "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例⑦（v1.62.5）：`smartctl` 对 USB 桥 / 虚拟介质必然失败 ──
    #   实测 B300 整机：sda 是 USB 桥（RE100），sdb~sde 是 BMC 0B Virtual HDisk，
    #   `smartctl -a /dev/sdX` 一律报 `Unknown USB bridge [0x…]` + `Please specify device type with the -d option`
    #   → 存储模块 5 条 WARN、寿命全 N/A。这类设备**没有 SMART**，不是采集失败。
    if grep -qE "Unknown USB bridge|Please specify device type with the -d option" "$_lf" 2>/dev/null; then
        return 0
    fi
    # 用例⑦-2（v1.62.14 审查）：USB 桥接盘在 `-d sat` 下仍可能失败，smartctl 的原文案是
    #   `A mandatory SMART command failed: exiting.` + **同一段里的**
    #   `If this is a USB connected device, look at the various --device=TYPE variants`。
    #   两个条件必须同时满足才豁免——单看 "mandatory SMART command failed" 会放过
    #   真正不应答的盘（那是故障，必须报 WARN）。
    if grep -qi "mandatory SMART command failed" "$_lf" 2>/dev/null        && grep -qi "USB connected device" "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例⑧（v1.62.5）：`mlxfwmanager --query` 部分设备查询失败但整体数据可取 ──
    #   实测 B300：输出里 9 个设备全有 Device Type/PSID/Versions，末尾仍有一行
    #   `-E- Failed to query /dev/mst/mt4129_pciconf0 device … ICMD bad parameter given`（个别 CX-7 设备路径失效）
    #   → exit=1。判据收紧到 mlxfwmanager 专有结构（`Device Type:` + `Versions:`），
    #   避免把 mlxconfig 等其他命令的输出误判成成功。
    if grep -qE "^[[:space:]]*Device Type:" "$_lf" 2>/dev/null && grep -qE "^[[:space:]]*Versions:" "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例⑩（v1.62.17 审查）：`mlxlink` 对部分 Mellanox 设备读不到访问寄存器 ──
    #   实测 B300 的 CX-7 mezz（mlx5_10/11，BDF a2:00.x）上 `mlxlink -d <ca>`（含 -m / --show_counters）
    #   一律报 `-E- Checking valid firmware raised the following exception: Failed to send access
    #   register: ICMD error 0x4: ICMD bad parameter given`；同机其余 18 个 CA 全正常。
    #   这是工具↔固件的访问方式限制（与 mlxconfig 的 NV access 同类），不是链路/模块故障。
    #   判据收窄：必须同时出现 `access register` 与 `ICMD bad parameter given`。
    if grep -qi "access register" "$_lf" 2>/dev/null && grep -qi "ICMD bad parameter given" "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例③（v1.53.37）：`ipmitool lan print <N>` 的通道不存在 ──
    #   实测该平台只有 1 个 LAN 通道，`lan print 2` 报 `Get Channel Info command failed: Destination unavailable`
    #   + `Invalid channel: 2` —— 平台形态，不是故障。
    if grep -qE 'Invalid channel: [0-9]+|Get Channel Info command failed: Destination unavailable' "$_lf" 2>/dev/null; then
        return 0
    fi
    # ── 用例⑨（v1.62.5）：mlxconfig 的 NV access 报错可能被**重复打印多行** ──
    #   原判据要求 `-E-` 行恰好 1 条；实测 CX-7 mezz（mlx5_10/11）同一句 `rc=(516)` 被打印两次
    #   → exit=3，豁免失效、网络模块记 6 条 WARN。改为：**所有** `-E-` 行都是该 NV access 报文才豁免
    #   （任何一条其他 -E- 仍照记 WARN，不放真故障）。
    if grep -qF 'Error when trying to check if NV access registers are supported' "$_lf" 2>/dev/null; then
        _nv_e=$(grep -c '^-E-' "$_lf" 2>/dev/null || echo 0)
        _nv_n=$(grep -c '^-E-.*NV access registers are supported' "$_lf" 2>/dev/null || echo 0)
        [ "${_nv_e:-0}" -gt 0 ] && [ "$_nv_e" = "$_nv_n" ] && return 0
    fi
    return 1
}

run_and_log() {
    local cmd="$1"
    local logfile="$2"

    mkdir -p "$(dirname "$logfile")"
    write_header "$logfile" "$cmd"
    echo "# --- output start ---" >> "$logfile"

    local start_ns
    start_ns=$(_ns_now)

    # 模拟模式：每条命令随机延迟 0.2-0.5s（计入耗时，SIM_DELAY>0 时生效）
    # 用 bash 内置 $RANDOM 生成（0.20-0.50s），零外部依赖——原 awk 方案在精简容器缺 awk 时
    # sleep 拿到空值直接报错，v1.35.1 改为纯 bash
    if [ "${SIM_DELAY:-0}" -gt 0 ] 2>/dev/null; then
        sleep "0.$((20 + RANDOM % 31))"
    fi

    bash -c "$cmd" >> "$logfile" 2>&1
    local ret=$?
    local end_ns
    end_ns=$(_ns_now)

    # 耗时（GNU date 纳秒 → 秒保留 2 位；fallback 整数秒）
    local elapsed
    if [ "${#start_ns}" -gt 10 ]; then
        elapsed=$(awk "BEGIN{printf \"%.2f\", ($end_ns-$start_ns)/1000000000}")
    else
        elapsed=$((end_ns - start_ns))
    fi

    echo "# --- output end ---" >> "$logfile"
    echo "# --- exit code: $ret, [ ${elapsed}s ] ---" >> "$logfile"

    # WARN 计数（v1.52.3 C2：exit=1 仅在该命令确实调用了 grep 时才豁免）
    #   v1.52.21 再加一层内容级豁免（_rc_content_known_benign）：命令确实失败、但失败原因是
    #   已定性的已知误报（如 mlxconfig 的 MST 争用）时不计 WARN。
    if ! _rc_is_benign "$ret" "$cmd" && ! _rc_content_known_benign "$logfile"; then
        _MODULE_WARN_COUNT=$((_MODULE_WARN_COUNT + 1))
    fi

    # 终端状态显示（带每条命令耗时：亚秒显示小数 0.20s，≥1s 用 M:SSs）
    local esec=${elapsed%.*}; [ -z "$esec" ] && esec=0
    local fmt_elapsed
    if [ "$esec" -lt 1 ] 2>/dev/null; then
        fmt_elapsed="${elapsed}s"
    else
        fmt_elapsed=$(printf "%d:%02ds" $((esec/60)) $((esec%60)))
    fi
    local fname
    fname=$(basename "${logfile%.*}")
    if [ "$QUIET" -eq 1 ]; then
        # 静默模式：只显示 WARN
        if ! _rc_is_benign "$ret" "$cmd" && ! _rc_content_known_benign "$logfile"; then
            printf "${YELLOW}%-6s${NC} %s (exit=%s)  [ %s ]\n" "[WARN]" "$fname" "$ret" "$fmt_elapsed"
        fi
    else
        if [ "$ret" -eq 0 ]; then
            printf "${GREEN}%-6s${NC} %s  %s  [ %s ]\n" "[OK]" "$fname" "(exit=0)" "$fmt_elapsed"
        elif [ "$ret" -eq 1 ] && _rc_is_benign "$ret" "$cmd"; then
            printf "%-6s %s  %s  [ %s ]\n" "[~]" "$fname" "(无匹配)" "$fmt_elapsed"
        elif _rc_content_known_benign "$logfile"; then
            # v1.52.21：命令确实非零退出，但日志内容命中已定性的误报文案（如 mlxconfig 的 MST 争用）
            printf "%-6s %s  %s  [ %s ]\n" "[~]" "$fname" "(已知良性)" "$fmt_elapsed"
        elif [ "$ret" -eq 127 ]; then
            printf "${YELLOW}%-6s${NC} %s  %s  [ %s ]\n" "[N/A]" "$fname" "(cmd not found)" "$fmt_elapsed"
        else
            printf "${YELLOW}%-6s${NC} %s  %s  [ %s ]\n" "[WARN]" "$fname" "(exit=$ret)" "$fmt_elapsed"
        fi
    fi
    return $ret
}

# ─── 命令是否存在检查 ───
check_cmd() {
    command -v "$1" >/dev/null 2>&1
}

# ─── 是否有 NVIDIA GPU（v1.53.34）───
# 用途：NVSwitch / NVLink / DCGM / nvidia-fabricmanager / gpu_vbios 都是 **NVIDIA 专有能力**。
#   只判「nvidia-smi 存在」不够——实测 AMD 整机（8×MI300X）也装了 NVIDIA 软件栈：
#   nvidia-smi 在但 0 张卡，命令全部 exit≠0 → summary 记一堆 WARN、报告渲染
#   「NVSwitch 域未建立：Fabric Manager 未运行」，客户误以为硬件有问题。
#   判据用「nvidia-smi 能数出至少 1 张卡」，与平台判定（v1.53.34 platform.sh）同一口径。
has_nvidia_gpu() {
    check_cmd nvidia-smi || return 1
    local _c
    _c=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null \
         | grep -cE '^[[:space:]]*[0-9]+[[:space:]]*$')
    _c=$(printf '%s' "${_c:-0}" | head -1 | tr -dc '0-9')
    [ "${_c:-0}" -gt 0 ]
}

# ─── 灵活命令检测（v1.48.16）：PATH → 候选目录全路径试跑 → ~/.bashrc 环境重试 ───
# 背景：CUDA（/usr/local/cuda）、ROCm（/opt/rocm）等工具装非标准目录 + 环境变量写 ~/.bashrc
# （登录 shell 才生效）——脚本/非交互执行找不到。三阶降级：
#   ① $PATH 直接命中 → CMD_FLEX_PATH=全路径
#   ② 候选目录探测 + 试跑（--version 类，RPATH 好的工具免 bashrc）→ CMD_FLEX_PATH=候选全路径
#   ③ ①②失败 → source ~/.bashrc（静默，最后手段——OFED 冲突等 bashrc 环境变量场景）→ 再找
# 输出全局 CMD_FLEX_PATH（空 = 未找到）；调用方用 ${CMD_FLEX_PATH:-<cmd>} 执行
check_cmd_flex() {
    local _cmd="$1"; shift
    CMD_FLEX_PATH=""
    # ① PATH
    if command -v "$_cmd" >/dev/null 2>&1; then
        CMD_FLEX_PATH=$(command -v "$_cmd")
        return 0
    fi
    # ② 候选目录全路径 + 试跑（--version 无害；不支持则走③）
    local _cand
    for _cand in "$@"; do
        if [ -x "${_cand}/${_cmd}" ]; then
            CMD_FLEX_PATH="${_cand}/${_cmd}"
            if "${_cand}/${_cmd}" --version >/dev/null 2>&1; then
                return 0
            fi
        fi
    done
    # ③ bashrc 环境重试（仅当候选目录找到过——确认工具真实存在才 source，避免白 source）
    if [ -n "$CMD_FLEX_PATH" ] && [ -n "$HOME" ] && [ -f "$HOME/.bashrc" ]; then
        . "$HOME/.bashrc" >/dev/null 2>&1 || true
        if command -v "$_cmd" >/dev/null 2>&1; then
            CMD_FLEX_PATH=$(command -v "$_cmd")
            return 0
        fi
    fi
    return 1
}

# ─── WARN 计数器 ───
reset_warn_count() { _MODULE_WARN_COUNT=0; }
get_warn_count()   { echo "$_MODULE_WARN_COUNT"; }

run_and_log_parallel() {
    local max_jobs=$1; shift
    local _rlp_has_error=0

    # 串行模式：降级为逐条执行（模块或全局禁用并行时）
    if [ "${MODULE_PARALLEL:-1}" -ne 1 ]; then
        while [ $# -ge 2 ]; do
            run_and_log "$1" "$2"
            local ret=$?
            # v1.52.22：内容级豁免必须同样作用于「串行降级」这条路径，否则
            #   已定性的已知误报仍会被计入 WARN（与下方并行分支同理）。
            _rc_is_benign "$ret" "$1" || _rc_content_known_benign "$2" || _rlp_has_error=1
            shift 2
        done
        return $_rlp_has_error
    fi

    local _rlp_pids=()
    local _rlp_tmpdir
    _rlp_tmpdir=$(mktemp -d "${OUTPUT_BASE:-/tmp}/.rlp_XXXXXX" 2>/dev/null || mktemp -d /tmp/.rlp_XXXXXX)
    local _rlp_idx=0

    while [ $# -ge 2 ]; do
        local cmd="$1" logfile="$2"; shift 2
        mkdir -p "$(dirname "$logfile")"
        local this_idx=$_rlp_idx

        (
            run_and_log "$cmd" "$logfile"
            _rlp_rc=$?
            echo "$_rlp_rc" > "${_rlp_tmpdir}/w_${this_idx}"
            # 子 shell 里的 WARN 计数不会回流，这里把"该退出码是否可豁免"一并落盘，
            #   由父进程按同一判据计数（v1.52.3 C2）
            # v1.52.22：补内容级豁免。原判定只看 _rc_is_benign，而 run_and_log 内部的计数
            #   在子 shell 中不回流，父进程在此重算 —— 两处判据必须一致，否则
            #   「已定性的已知误报」仍被计入 WARN（豁免形同虚设；实测 mlxconfig 的 MST
            #   争用误报正是走 run_and_log_parallel 这条路）。
            { _rc_is_benign "$_rlp_rc" "$cmd" || _rc_content_known_benign "$logfile"; } \
                && echo 1 > "${_rlp_tmpdir}/b_${this_idx}" \
                || echo 0 > "${_rlp_tmpdir}/b_${this_idx}"
        ) &
        _rlp_pids+=($!)
        _rlp_idx=$((_rlp_idx + 1))

        # 限流：等待槽位释放
        local _rlp_running=0
        for p in "${_rlp_pids[@]}"; do kill -0 "$p" 2>/dev/null && _rlp_running=$((_rlp_running + 1)); done
        while [ "$_rlp_running" -ge "$max_jobs" ]; do
            wait -n 2>/dev/null || sleep 0.1
            _rlp_running=0
            for p in "${_rlp_pids[@]}"; do kill -0 "$p" 2>/dev/null && _rlp_running=$((_rlp_running + 1)); done
        done
    done

    for p in "${_rlp_pids[@]}"; do wait "$p" 2>/dev/null; done

    # 汇总 WARN 计数（从临时文件收集，避免并发写 _MODULE_WARN_COUNT）
    local _rlp_i=0
    while [ "$_rlp_i" -lt "$_rlp_idx" ]; do
        local _rlp_ret
        _rlp_ret=$(cat "${_rlp_tmpdir}/w_${_rlp_i}" 2>/dev/null || echo 0)
        if [ "$(cat "${_rlp_tmpdir}/b_${_rlp_i}" 2>/dev/null || echo 0)" != "1" ]; then
            _MODULE_WARN_COUNT=$((_MODULE_WARN_COUNT + 1))
            _rlp_has_error=1
        fi
        _rlp_i=$((_rlp_i + 1))
    done

    rm -rf "$_rlp_tmpdir"
    return $_rlp_has_error
}

# ─── 模块开始/结束提示 ───
module_start() {
    local name="$1"
    SIM_MOD_START=$(date +%s)   # 模拟模式：记录模块开始
    if [ "$QUIET" -eq 1 ]; then
        echo -e "${CYAN}[${name}]${NC}"
    else
        echo ""
        echo -e "${CYAN}========================================${NC}"
        echo -e "${CYAN}[$name] 开始采集...${NC}"
        echo -e "${CYAN}========================================${NC}"
    fi
}

# ─── 模块整模块跳过（v1.54.45）─────────────────────────────────────────────
# 背景：04/05/13/14 等模块在平台不适用时直接 SKIP，但父进程的汇总表只按 WARN 数判定，
#   于是「模块被跳过」在汇总表里显示成 OK（实测两台机头：04/gpu OK、05/nvswitch OK、
#   14/dcgm OK，文件数 0/1），与日志自相矛盾。
# 用法：module_skip "<面向使用者的原因>" —— 打印 [SKIP] 并落状态标记，随后照常 module_end。
module_skip() {
    local reason="$1"
    echo -e "${YELLOW}[SKIP] ${reason}${NC}"
    if [ -n "${MODULE_ID:-}" ] && [ -n "${OUTPUT_BASE:-}" ]; then
        printf '%s\n' "$reason" > "${OUTPUT_BASE}/.${MODULE_ID}_skip" 2>/dev/null || true
    fi
    return 0
}

module_end() {
    local name="$1"
    # 模拟模式：模块总时长不足 SIM_DELAY 秒则补足
    if [ "${SIM_DELAY:-0}" -gt 0 ] 2>/dev/null && [ -n "$SIM_MOD_START" ]; then
        _sim_elapsed=$(( $(date +%s) - SIM_MOD_START ))
        if [ "$_sim_elapsed" -lt "$SIM_DELAY" ]; then
            sleep $((SIM_DELAY - _sim_elapsed))
        fi
    fi
    # WARN 计数落盘（供主脚本跨进程读取；模块独立跑/并行子进程均可靠）
    if [ -n "${OUTPUT_DIR:-}" ]; then
        echo "$_MODULE_WARN_COUNT" > "${OUTPUT_DIR}/.warn_count" 2>/dev/null
    fi
    if [ "$QUIET" -eq 1 ]; then
        :  # 静默不输出完成提示
    else
        echo -e "${GREEN}[$name] 采集完成${NC}"
    fi
}

# ─── 写入汇总信息 ───
summary_append() {
    local summary_file="$1"
    local module_name="$2"
    local info="$3"
    {
        echo "[$(date '+%H:%M:%S')] $module_name - $info"
    } >> "$summary_file"
}

# ─── 模块输出清单（manifest）───
# 格式：bash key=value（可直接 source）
# 用法：write_manifest "${dir}/manifest.txt" "gpu_full" "gpu_full.log" "gpu_inventory" "gpu_inventory.csv" ...
#       write_manifest --append "${dir}/manifest.txt" "extra_key" "extra.log"   # 追加条目（不清空已有内容）
write_manifest() {
    local append=0
    if [ "$1" = "--append" ]; then append=1; shift; fi
    local manifest_file="$1"; shift
    if [ "$append" -eq 1 ]; then
        while [ $# -ge 2 ]; do
            echo "${1}=${2}"
            shift 2
        done >> "$manifest_file"
    else
        {
            echo "# HwScope module output manifest"
            echo "# Generated: $(date '+%Y-%m-%d %H:%M:%S')"
            while [ $# -ge 2 ]; do
                echo "${1}=${2}"
                shift 2
            done
        } > "$manifest_file"
    fi
}
