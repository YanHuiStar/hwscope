#!/bin/bash
# =============================================================================
#EN: Collect hardware inventory from a remote host over SSH.
#EN: Packs the project, pushes it, runs hwscope.sh remotely, pulls results back, then cleans up.
#EN: 
#EN: Usage:
#EN:   bash tools/remote_collect.sh -H user@host [hwscope options]
#EN:   bash tools/remote_collect.sh -H root@host --modules gpu,cpu
#EN:   bash tools/remote_collect.sh -H user@host --install 1,2      # install deps first
#EN: 
#EN: Behaviour:
#EN:   - interactive SSH password (never written to disk), reused via ControlMaster
#EN:   - results land in output/remote_output/<machine-id>/ and logs/remote_logs/
#EN:   - BMC address is auto-detected in-band; a machine without BMC skips out-of-band silently
#EN: 
#EN: Language: help follows HWSCOPE_LANG (default en; zh for Chinese).
# HwScope — SSH 远程采集
# tools/remote_collect.sh
# 用法: bash tools/remote_collect.sh -H root@10.0.0.1 [hwscope 参数...]
#       bash tools/remote_collect.sh -H user@host --no-sudo --modules gpu,cpu -o ./out
# 功能: 从运维机 SSH 到目标机执行 hwscope 采集（无需登录服务器手动跑），结果回拉本地。
#       --install <1,2,...> 可先远端非交互安装依赖（install_tool -c/-y）再采集——远程冷启动一条龙（v1.42.0）。
#
# 实现说明（v1.29.0 设计修正）：
#   原方案"ssh 'bash -s' < hwscope.sh 流式执行（远程零落盘）"不可行——hwscope.sh 按
#   $0 相对路径 source lib/ 与 modules/（多文件结构），bash -s 时 $0="bash" 无法定位。
#   改为：tar 临时推送项目（排除 output/logs/.git）→ 远端执行 → 结果 tar 回拉 → 清理远端。
#   同样"零持久占用"（执行后即删），密码不落盘（交互式密码或 SSH key，禁 sshpass 明文密码）。
#
# 凭据（安全立场）: 默认交互式密码（每次登录输入，不落盘）——生产环境标准做法；
#   SSH key 免密仅建议受信内部网络使用（私钥泄露=所有配置了公钥的主机失守，风险扩散）。
# 依赖: ssh/scp/tar（系统自带，零新依赖）
# =============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# v1.57.1：本脚本不 source lib/common.sh，这里给一个最小语言设置兜底
command -v hw_set_lang >/dev/null 2>&1 || hw_set_lang() {
    case "${1:-}" in
        zh|ZH|Zh|cn|CN|Cn|chinese|Chinese) HWSCOPE_LANG=zh ;;
        en|EN|En|english|English)          HWSCOPE_LANG=en ;;
    esac
    export HWSCOPE_LANG
}

usage() {
    # v1.57.0：默认英文帮助（防非 UTF-8 终端乱码），HWSCOPE_LANG=zh 切中文
    if [ "$(hw_lang 2>/dev/null || echo en)" = "en" ] && [ "${HWSCOPE_LANG:-en}" != "zh" ]; then
        cat <<'ENEOF'
Remote collection for HwScope: pack the project, push over SSH, collect, pull results back.

Usage:
  bash tools/remote_collect.sh -H user@host [hwscope options]

Options:
  -H user@host       target host (SSH user@host)
  --no-sudo          run as the current user instead of "sudo bash hwscope.sh"
  --bmc-ip <IP>      host BMC address (passed through to hwscope.sh)
  --bmc-user <user>  BMC user name (default admin)
  --bmc-pass <pass>  BMC password as a plain argument (skips the prompt)
  --hgx-bmc-pass <pass>  HGX baseboard BMC password (plain argument)
  --hgx-bmc-ip <IP>  HGX baseboard BMC address
  --install <1,2>    install dependencies on the target first (install_tool.sh -c <list> -y)
  --modules / --skip / --quiet / --serial ...   forwarded to hwscope.sh
  -h, --help [en|zh] show this help (default English; `-h zh` for Chinese)

Notes:
  - SSH password is prompted interactively and reused via ControlMaster; never stored.
  - Results: output/remote_output/<machine-id>/ and archives under logs/remote_logs/.
  - A host without BMC hardware skips out-of-band silently (in-band collection still runs).

Language: help follows HWSCOPE_LANG (default en; set zh for Chinese).
ENEOF
        return 0
    fi
    echo "用法: $0 -H user@host [hwscope 参数...]"
    echo "选项:"
    echo "  -H user@host       目标机（SSH 用户@主机）"
    echo "  --no-sudo          目标机以当前用户直接执行（默认 sudo bash hwscope.sh）"
    echo "  --bmc-ip <IP>      目标机 BMC 地址（透传 hwscope.sh；不给则不采带外）"
    echo "  --bmc-user <user>  BMC 用户名（默认 admin）"
    echo "  --bmc-pass <pass>  BMC 密码（明文参数，跳过交互提示）"
    echo "  --hgx-bmc-pass <pass>  HGX 基板 BMC 密码（明文参数）"
    echo "  --hgx-bmc-ip <IP>  HGX 基板 BMC 地址"
    echo "  --hgx-bmc-user <user>  HGX 基板 BMC 用户名"
    echo "  --install <1,2,...> 推送后先远端安装依赖（install_tool -c/-y 非交互）再采集——冷启动装基础环境"
    echo "  -o <目录>          本地回拉目录（默认 ./output）"
    echo "  --interactive      保留兼容（默认已支持交互式密码，无需该参数）"
    echo "  -h, --help         帮助"
    echo ""
    echo "透传: 其余参数原样传给远端 hwscope.sh（--modules/--serial/--quiet/--skip/--no-module 等）"
    echo ""
    echo "示例:"
    echo "  bash $0 -H root@10.0.0.1                      # 全量采集并回拉"
    echo "  bash $0 -H root@10.0.0.1 --modules gpu,cpu -o ./out  # 只采部分"
    echo "  bash $0 -H root@10.0.0.1 --install 1,2         # 先装基础+压测依赖再采集"
}

HOST=""; SUDO="sudo"; LOCAL_OUT=""; INSTALL_ITEMS=""; SSH_OPTS="-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -o ControlMaster=auto -o ControlPath=/tmp/ssh_hwscope_mux_%r@%h -o ControlPersist=300"
# 清理残留 ControlMaster socket：上次运行 ssh -O exit 后 socket 文件可能残留，
# 新 ssh 尝试复用已死 master → "Shared connection closed" / 回拉非 gzip（v1.43.4 实测）
# v1.52.2（E6）：只删本目标的 socket。原 `rm -f /tmp/ssh_hwscope_mux_*` 会把**其它实例**
#   正在使用的 master socket 一并删掉，两个并发实例目标主机不同也会互拆连接。
#   注：%r@%h 与 "$HOST" 在常规 user@ip 形态下一致；若 %h 被解析成 FQDN 则不匹配，
#   此时只是残留一个 socket 未清，不影响本次采集（ssh 用 -O exit 之后本就不复用）。
# v1.54.38（审查 L1）：此行原先在参数解析**之前**执行，${HOST} 恒为空，
#   实际清理的是字面量 /tmp/ssh_hwscope_mux_，注释所称"只删本目标"从未生效。
#   移到 -H 解析之后（见下方 PARSE_DONE 处），解析前不做任何删除。
# v1.62.7：单引号安全转义（BMC 密码明文透传到远端 argv 时用）——
#   密码里可能带空格/特殊字符，拼进 `bash hwscope.sh <args>` 时必须保护；
#   做法是标准写法：' → '\'' ，整体再套单引号。
_shq() { local _s="$1"; printf "'%s'" "${_s//\'/\'\\\'\'}"; }

while [ $# -gt 0 ]; do
    case "$1" in
        -H) [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] -H 需要目标机（如 -H root@10.0.0.1）\033[0m"; echo "用法见: bash $0 -h"; exit 1; }
            HOST="$2"; shift 2 ;;
        --no-sudo) SUDO=""; shift ;;
        -o) [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] -o 需要目录\033[0m"; echo "用法见: bash $0 -h"; exit 1; }
            LOCAL_OUT="$2"; shift 2 ;;
        --install) [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --install 需要安装项列表（如 --install 1,2）\033[0m"; exit 1; }
                   INSTALL_ITEMS="$2"; shift 2 ;;   # 注意：必须在 *) 透传之前匹配，否则会被当 hwscope 参数
        # v1.53.45：BMC 参数显式识别（记住值以便提示输密码，同时仍拼进 HWARGS 透传）
        --bmc-ip)      [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --bmc-ip 需要 IP\033[0m"; exit 1; }
                       BMC_IP_ARG="$2"; HWARGS="${HWARGS:-} --bmc-ip $2"; shift 2 ;;
        # v1.62.7：BMC 密码**明文透传**（与 hwscope.sh --bmc-pass 对应；官方 ipmitool -P 也不隐藏）
        #   给了密码就不再交互提示；密码只进远端 argv，不进日志/报告（hwscope.sh 内部仍用 IPMI_PASSWORD）。
        --bmc-pass|--bmc-password)
                       [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --bmc-pass 需要密码\033[0m"; exit 1; }
                       BMC_PASS_ARG="$2"; HWARGS="${HWARGS:-} --bmc-pass $(_shq "$2")"; shift 2 ;;
        --hgx-bmc-pass|--hgx-bmc-password)
                       [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --hgx-bmc-pass 需要密码\033[0m"; exit 1; }
                       HGX_BMC_PASS_ARG="$2"; HWARGS="${HWARGS:-} --hgx-bmc-pass $(_shq "$2")"; shift 2 ;;
        --bmc-user)    [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --bmc-user 需要用户名\033[0m"; exit 1; }
                       HWARGS="${HWARGS:-} --bmc-user $2"; shift 2 ;;
        --hgx-bmc-ip)  [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --hgx-bmc-ip 需要 IP\033[0m"; exit 1; }
                       HGX_BMC_IP_ARG="$2"; HWARGS="${HWARGS:-} --hgx-bmc-ip $2"; shift 2 ;;
        --hgx-bmc-user) [ -n "${2:-}" ] || { echo -e "\033[0;31m[ERROR] --hgx-bmc-user 需要用户名\033[0m"; exit 1; }
                       HWARGS="${HWARGS:-} --hgx-bmc-user $2"; shift 2 ;;
        --interactive) : ;;   # 默认已支持交互密码（v1.31.4 起），保留参数兼容
        # v1.57.1：`-h zh` / `--help zh` 直接看中文帮助
        -h|--help) hw_set_lang "${2:-}"; usage; exit 0 ;;
        --help=*)  hw_set_lang "${1#*=}"; usage; exit 0 ;;
        *) HWARGS="${HWARGS:-} $1"; shift ;;
    esac
done

# v1.54.38（审查 L1）：宿主确定后再清理**本目标**的残留 socket
[ -n "${HOST:-}" ] && rm -f "/tmp/ssh_hwscope_mux_${HOST}" 2>/dev/null || true

[ -z "$HOST" ] && { echo -e "\033[0;31m[ERROR] 缺少 -H user@host\033[0m"; usage; exit 1; }
command -v ssh >/dev/null 2>&1 || { echo -e "\033[0;31m[ERROR] 未安装 ssh\033[0m"; exit 1; }
command -v tar >/dev/null 2>&1 || { echo -e "\033[0;31m[ERROR] 未安装 tar\033[0m"; exit 1; }

# root 用户自动免 sudo（root 登录无需提权）；普通用户 + sudo 步骤用 -t 分配 tty 供 sudo 交互输密码
case "$HOST" in
    root@*) SUDO="" ;;
esac
SSH_TTY_OPTS="$SSH_OPTS -t"

TS=$(date '+%Y%m%d%H%M%S')
REMOTE_DIR="/tmp/hwscope_remote_${TS}"
REMOTE_OUT="${REMOTE_DIR}/remote_output"

# v1.67.23：远端输出原样直通，不再插入「[进度] 已接收 N 条…」这类心跳行（影响观感）。
_run_remote() {
    ssh "$@"
    return $?
}
[ -z "$LOCAL_OUT" ] && LOCAL_OUT="${SCRIPT_DIR}/output"

echo -e "\033[0;36m========================================\033[0m"
echo -e "\033[0;36m  HwScope 远程采集 → ${HOST}\033[0m"
echo -e "\033[0;36m========================================\033[0m"

cleanup() {
    # 远端清理（回拉命令内已 rm -rf，此处为中断/失败时的兜底幂等清理；打印在横幅前由主流程完成，避免顺序错乱）
    ssh $SSH_OPTS "$HOST" "rm -rf ${REMOTE_DIR}" >/dev/null 2>&1
    # 关闭 ControlMaster 复用连接（避免残留）并删除 socket 文件（防下次复用已死 master）
    ssh -O exit -o ControlPath=/tmp/ssh_hwscope_mux_%r@%h "$HOST" >/dev/null 2>&1
    # v1.52.2（E6）：只删本目标的 socket。原 `rm -f /tmp/ssh_hwscope_mux_*` 会把**其它实例**
#   正在使用的 master socket 一并删掉，两个并发实例目标主机不同也会互拆连接。
#   注：%r@%h 与 "$HOST" 在常规 user@ip 形态下一致；若 %h 被解析成 FQDN 则不匹配，
#   此时只是残留一个 socket 未清，不影响本次采集（ssh 用 -O exit 之后本就不复用）。
rm -f "/tmp/ssh_hwscope_mux_${HOST}" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# ─── 1. 连通性 + 权限检查（默认交互式：有 key 自动 key 认证，无 key 提示输密码；ControlMaster 复用后续 ssh） ───
echo -e "\033[0;33m[INFO] 检查 SSH 连通性（无 key 时将提示输入密码）...\033[0m"
if ! ssh $SSH_OPTS "$HOST" "echo ok" >/dev/null 2>&1; then
    echo -e "\033[0;31m[ERROR] SSH 连接失败：请检查目标机用户名/密码/key 配置或网络可达性\033[0m"
    exit 1
fi

# ─── 2. 推送项目（排除 output/logs/.git；conf 含 BMC 凭据会随包到远端，执行后即清理） ───
echo -e "\033[0;33m[INFO] 推送项目到远端 ${REMOTE_DIR} ...\033[0m"
# --warning=no-timestamp：运维机时钟偏差时文件 mtime 未来会刷屏（无害警告，与回拉一致静默；v1.48.10）
# v1.66.5：**tools/bin 一起推过去**（含项目自带的 nvflash）。这里用的是 tar，与 .gitignore 无关 ——
#   git 忽略只影响提交，不影响推送内容；目标机项目里因此就有 tools/bin/nvflash/<版本>/，
#   深度固件模块「项目里有就用」。
tar czf - --warning=no-timestamp --exclude=output --exclude=logs --exclude=.git --exclude='*.tmp' \
    -C "${SCRIPT_DIR}" . \
    | ssh $SSH_OPTS "$HOST" "mkdir -p ${REMOTE_DIR} && tar xzf - -C ${REMOTE_DIR} 2>/dev/null && cd ${REMOTE_DIR} && find . -type f \\( -name '*.sh' -o -name '*.conf' -o -name '*.awk' \\) -exec sed -i 's/\r$//' {} + 2>/dev/null; find . -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null; chmod +x tools/bin/nvflash/*/nvflash 2>/dev/null; true" \
    || { echo -e "\033[0;31m[ERROR] 项目推送失败\033[0m"; exit 1; }


# ─── 3. 远端安装依赖（--install 时）+ 执行采集 ───
# --install：推送后先跑 install_tool -c/-y 非交互装依赖，再采集。
# 普通用户 + sudo 时把安装+采集合并为一条 -t 命令（同一 tty 内 sudo 密码缓存，只输一次）；
# root 免 sudo 直接执行。安装失败（&& 短路）→ 采集不跑，退出码非零报错。
if [ -n "$INSTALL_ITEMS" ]; then
    echo -e "\033[0;33m[INFO] 远端安装依赖: install_tool -c ${INSTALL_ITEMS} -y（非交互）→ 采集 hwscope.sh${HWARGS:-}\033[0m"
    # ${SUDO:+${SUDO} }：root 免 sudo 时为空（命令干净），普通用户时补 "sudo "（同一 -t 会话 sudo 密码只输一次）
    REMOTE_CMD="cd ${REMOTE_DIR} && ${SUDO:+${SUDO} }bash tools/install_tool.sh -c ${INSTALL_ITEMS} -y && ${SUDO:+${SUDO} }bash hwscope.sh${HWARGS:-}"
else
    echo -e "\033[0;33m[INFO] 远端执行: ${SUDO:+${SUDO} }bash hwscope.sh${HWARGS:-}\033[0m"
    REMOTE_CMD="cd ${REMOTE_DIR} && ${SUDO:+${SUDO} }bash hwscope.sh${HWARGS:-}"
fi
# v1.53.45：BMC 密码通道
#   root 目标机（免 sudo，无 -t）→ 本地提示输入，经 stdin 递到远端 read；
#   普通用户目标机（有 -t，tty 已分配）→ 不传，让远端的 hwscope.sh 自己提示
if [ -z "$SUDO" ] && { [ -n "${BMC_IP_ARG:-}" ] || [ -n "${HGX_BMC_IP_ARG:-}" ]; }; then
    _bmc_pw=""; _hgx_pw=""
    # v1.62.7：密码已由 --bmc-pass 明文给出 → 不再交互；只对**未给密码**的 BMC 提示
    if [ -n "${BMC_IP_ARG:-}" ] && [ -z "${BMC_PASS_ARG:-}" ]; then
        printf '主机 BMC 密码（%s）: ' "$BMC_IP_ARG"
        IFS= read -rs _bmc_pw || true
        printf '\n'
    fi
    if [ -n "${HGX_BMC_IP_ARG:-}" ] && [ -z "${HGX_BMC_PASS_ARG:-}" ]; then
        printf 'HGX 基板 BMC 密码（%s）: ' "$HGX_BMC_IP_ARG"
        IFS= read -rs _hgx_pw || true
        printf '\n'
    fi
    _reads=""; _vars=""
    [ -n "${BMC_IP_ARG:-}" ]     && [ -z "${BMC_PASS_ARG:-}" ]     && { _reads="${_reads}read -r BMC_PASS || true; ";     _vars="${_vars}BMC_PASS "; }
    [ -n "${HGX_BMC_IP_ARG:-}" ] && [ -z "${HGX_BMC_PASS_ARG:-}" ] && { _reads="${_reads}read -r HGX_BMC_PASS || true; ";     _vars="${_vars}HGX_BMC_PASS "; }
    if [ -n "$_reads" ]; then
        # 密码只经管道进入远端进程环境，不落盘、不进 ps/日志。
        # 用 printf '%s\n' 逐个喂（不用 printf "$var" —— 密码里的 % 与 \ 会被当格式符解析）
        _remote_with_pw="${_reads}export ${_vars% }; ${REMOTE_CMD}"
        {
            [ -n "${BMC_IP_ARG:-}" ]     && printf '%s\n' "$_bmc_pw"
            [ -n "${HGX_BMC_IP_ARG:-}" ] && printf '%s\n' "$_hgx_pw"
        } | ssh $SSH_OPTS "$HOST" "$_remote_with_pw"
    else
        _run_remote $SSH_OPTS "$HOST" "$REMOTE_CMD"
    fi
    unset _bmc_pw _hgx_pw _reads _vars _remote_with_pw
else
    _run_remote $([ -n "$SUDO" ] && echo "$SSH_TTY_OPTS" || echo "$SSH_OPTS") "$HOST" "$REMOTE_CMD"
fi
RC=$?
if [ "$RC" -ne 0 ]; then
    if [ -n "$INSTALL_ITEMS" ]; then
        echo -e "\033[0;31m[ERROR] 远端安装/采集失败（exit=$RC；安装失败请检查目标机包源网络可达性）\033[0m"
    else
        echo -e "\033[0;31m[ERROR] 远端采集失败（exit=$RC）\033[0m"
    fi
    exit $RC
fi

# ─── 4. 回拉结果（-C 切换打包 output/<MACHINE_ID>/ 内容 + logs/；解包到 output/remote_output/ 固定层，对标本地结构；归档包落 logs/remote_logs/） ───
echo -e "\033[0;33m[INFO] 回拉采集结果 + 归档包 → ${LOCAL_OUT}/remote_output/\033[0m"
mkdir -p "${LOCAL_OUT}/remote_output"
# 回拉：2>/dev/null 丢弃 stderr（旧版 tar 无 --warning=no-timestamp 支持时 future 时间戳警告刷屏；
# 警告无害——tar 失败有 exit code 检查 + 本地解包校验双重兜底）
# v1.49.21：远端清理用 `&&` 而不是 `;`——`; rm -rf` 会把 ssh 的退出码替换成 rm 的（rm 几乎总成功），
#   于是下面 `if ! ssh …` 的"结果回拉失败"判定在 tar 真失败时**永不触发**（静默拿到半包，
#   再叠加 2>/dev/null 连报错都看不到）。tar 失败即不回拉、保留远端目录便于人工复查。
if ! ssh $([ -n "$SUDO" ] && echo "$SSH_TTY_OPTS" || echo "$SSH_OPTS") "$HOST" "${SUDO} tar czf - --warning=no-timestamp -C ${REMOTE_DIR}/output . -C ${REMOTE_DIR} logs && rm -rf ${REMOTE_DIR}" > "/tmp/hwscope_pull_${TS}.tgz" 2>/dev/null; then
    echo -e "\033[0;31m[ERROR] 结果回拉失败\033[0m"; exit 1
fi
# 本地解包同样丢弃 stderr：旧版 tar 对未来时间戳（目标机时钟偏差）解包也警告刷屏——v1.43.5 实测根因
# v1.48.99：改为**先解到暂存目录**再逐机器精准替换——原实现直接 `tar x -C remote_output` 是纯覆盖式解包，
#   只覆盖同名文件，**旧版本产生过、新版本不再产生的文件会永久残留**。实证：
#     remote_output/20260914173449/nvswitch/nvswitch_smi_info.log     ← 报告端已不读的旧产物
#     remote_output/AMD-sample-a/firmware/nvswitch_smi_version.log   ← 同上
#   后果：报告端近年加的兜底路径（如「fan/ 空就读 bmc/ipmi_sensors.log」）**假设目录内文件同属一次采集**，
#   在残留场景下会把**旧批次文件当本次数据渲染**（本地采集有 rm -rf 清目录故无此问题，
#   缺口只在远程这一条路径——对标 hwscope.sh v1.45.6/v1.45.10 的「清空 + 归档校验」做法补齐）。
_STAGE=$(mktemp -d "${TMPDIR:-/tmp}/hwscope_stage_${TS}.XXXXXX") || { echo -e "\033[0;31m[ERROR] 无法创建暂存目录\033[0m"; exit 1; }
if ! tar xzf "/tmp/hwscope_pull_${TS}.tgz" -C "$_STAGE" 2>/dev/null; then
    rm -rf "$_STAGE"
    echo -e "\033[0;31m[ERROR] 回拉数据损坏或为空（远端打包失败？）\033[0m"; exit 1
fi
rm -f "/tmp/hwscope_pull_${TS}.tgz"
mkdir -p "${LOCAL_OUT}/remote_output" "${SCRIPT_DIR}/logs/remote_logs"
_REPLACED=""
for _d in "$_STAGE"/*/; do
    [ -d "$_d" ] || continue
    _sn=$(basename "$_d")
    # logs/ 不是机器目录，交回下方原流程（先搬到固定位置，保持原有行为）
    if [ "$_sn" = "logs" ]; then
        mkdir -p "${LOCAL_OUT}/remote_output/logs"
        cp -a "$_d". "${LOCAL_OUT}/remote_output/logs/" 2>/dev/null
        continue
    fi
    # 护栏①：机器目录名只允许 [A-Za-z0-9_-]（防路径穿越/误删）
    case "$_sn" in
        *[!A-Za-z0-9_-]*) echo -e "\033[0;33m[WARN] 跳过非法的机器目录名: ${_sn}\033[0m"; continue ;;
    esac
    # 护栏②：过短目录名跳过
    if [ "${#_sn}" -lt 4 ]; then
        echo -e "\033[0;33m[WARN] 跳过过短的机器目录名: ${_sn}\033[0m"; continue
    fi
    _dst="${LOCAL_OUT}/remote_output/${_sn}"
    # v1.51.0：回拉一律**清空重建**，与本地采集 hwscope.sh 的 `rm -rf "$OUTPUT_BASE"` 覆盖语义对齐。
    #   原先那套「有归档才敢删、无归档就增量覆盖 + 残留检测」已整体删除，原因：
    #     ① 归档被人工移走是常态 → 绝大多数回拉到不了"可安全清空"，全部落到"不删"分支；
    #     ② 报告端「按文件名找数据」的前提是「目录内文件同属一次采集」→ 残留的旧文件被当本次数据读，
    #        **新采集数据被污染**（本次未采的模块、已拔掉的外设日志等），报告给出错误结论且从外观看不出来；
    #     ③ 「保护旧数据」实无必要——历史留存本就由 logs/remote_logs/ 的归档承担（每次回拉都归档一份），
    #        output/remote_output/<SN>/ 只是回拉的落脚点，不是唯一副本；
    #     ④ 那套逻辑还带来过一次误报（两侧相对路径基准不一致 → 全部文件被判为残留）。
    #   结论：多余的复杂度换来了数据错乱风险，删掉。
    if [ -d "$_dst" ]; then
        rm -rf "$_dst"
    fi
    mkdir -p "$_dst"
    cp -a "$_d". "$_dst/" 2>/dev/null
    _REPLACED="${_REPLACED}${_sn} "
done
rm -rf "$_STAGE"

# 归档包移到 logs/remote_logs/（与本地采集日志区分；远端 logs/ 解包到了 LOCAL_OUT/remote_output/logs）
# 合并逻辑：report 子目录目标已存在时逐个文件移入（mv 目录到非空目录会 Directory not empty 失败——重复跑场景）
MOVED_ARCS=()
_unique_arc() {   # $1=目标目录 $2=文件名 → 输出不冲突的完整路径
    local dir="$1" fn="$2" base suf n=1 t
    t="${dir}/${fn}"
    if [ ! -e "$t" ]; then printf '%s' "$t"; return 0; fi
    # 同名已存在（远端机器时钟漂移 → 归档时间戳与某次历史相同）→ 用本机时间戳 TS 改名，不覆盖历史
    if [[ "$fn" =~ ^(.*)-[0-9]{14}(-report)?\.tar\.gz$ ]]; then
        base="${BASH_REMATCH[1]}"; suf="${BASH_REMATCH[2]:-}"
        t="${dir}/${base}-${TS}${suf}.tar.gz"
        while [ -e "$t" ]; do n=$((n+1)); t="${dir}/${base}-${TS}-${n}${suf}.tar.gz"; done
    fi
    printf '%s' "$t"
}
if [ -d "${LOCAL_OUT}/remote_output/logs" ] && [ -n "$(ls -A "${LOCAL_OUT}/remote_output/logs" 2>/dev/null)" ]; then
    mkdir -p "${SCRIPT_DIR}/logs/remote_logs"
    for _item in "${LOCAL_OUT}/remote_output/logs"/*; do
        [ -e "$_item" ] || continue
        _b=$(basename "$_item")
        if [ -d "$_item" ]; then
            mkdir -p "${SCRIPT_DIR}/logs/remote_logs/${_b}"
            for _f in "$_item"/*; do
                [ -e "$_f" ] || continue
                _fb=$(basename "$_f")
                if [[ "$_fb" == *.tar.gz ]]; then
                    _ft=$(_unique_arc "${SCRIPT_DIR}/logs/remote_logs/${_b}" "$_fb")
                    mv "$_f" "$_ft" 2>/dev/null && MOVED_ARCS+=("$_ft")
                else
                    mv "$_f" "${SCRIPT_DIR}/logs/remote_logs/${_b}/" 2>/dev/null
                fi
            done
            rmdir "$_item" 2>/dev/null   # 删源空目录（缺此行会残留空壳，外层 rmdir logs 因 report 存在而失败——v1.43.6 实测）
        else
            if [[ "$_b" == *.tar.gz ]]; then
                _ft=$(_unique_arc "${SCRIPT_DIR}/logs/remote_logs" "$_b")
                mv "$_item" "$_ft" 2>/dev/null && MOVED_ARCS+=("$_ft")
            else
                mv "$_item" "${SCRIPT_DIR}/logs/remote_logs/" 2>/dev/null
            fi
        fi
    done
    rmdir "${LOCAL_OUT}/remote_output/logs" 2>/dev/null
fi

# ─── 5. 完成信息（用**本轮实际写入的机器目录** _REPLACED 定位；find/时间排序在他机历史或并发采集时都会串）
#   v1.53.19 修复：原实现 `find … -name hwscope_report.json | head -1` 取的是 find 顺序的第一个目录——
#   多台机器**并发**远程采集（或 remote_output 下已有多台历史）时，某台的完成信息会印成**另一台**的
#   采集目录与归档包（实测多台同采：B 机横幅印成 A 机的目录与归档包，而中间 [ARCHIVE] 行是对的）。
PULLED_DIR=""
for _r in ${_REPLACED:-}; do
    _cand="${LOCAL_OUT}/remote_output/${_r}"
    [ -d "$_cand" ] || continue
    if [ -f "${_cand}/hwscope_report.json" ]; then PULLED_DIR="$_cand"; break; fi
    [ -z "$PULLED_DIR" ] && PULLED_DIR="$_cand"      # 报告生成失败时也先记住本轮的目录
done
# 兜底①：本轮没记到（如远端无机器目录）→ 取最近修改的那个含报告的目录
if [ -z "$PULLED_DIR" ]; then
    PULLED_DIR=$(find "${LOCAL_OUT}/remote_output" -maxdepth 2 -name hwscope_report.json 2>/dev/null \
                 | xargs -r ls -t 2>/dev/null | head -1 | xargs -r dirname)
fi
echo -e "\033[0;33m[INFO] 已清理远端临时目录: ${REMOTE_DIR}\033[0m"
echo ""
echo -e "\033[0;32m========================================\033[0m"
echo -e "\033[0;32m  远程采集完成\033[0m"
[ -n "$PULLED_DIR" ] && echo "  采集目录: ${PULLED_DIR}"
[ -z "$PULLED_DIR" ] && echo "  采集目录: (未定位到本次采集目录，请检查 ${LOCAL_OUT}/remote_output/)"
# v1.68.41：报告行改为输出「报告归档包」完整路径（对应下面的日志归档包；归档包已包含
#   hwscope_report.{json,md,txt,html}，比逐个列 4 个文件名更有用）。归档包缺失时才回退旧文件名列表。
_sn=""; [ -n "$PULLED_DIR" ] && _sn=$(basename "$PULLED_DIR")
_rep_arc=""
if [ -n "$_sn" ] && [ "${#MOVED_ARCS[@]}" -gt 0 ]; then
    for _a in "${MOVED_ARCS[@]}"; do
        case "$_a" in
            *-report.tar.gz)
                case "$(basename "$_a")" in "${_sn}-"*) _rep_arc="$_a"; break ;; esac ;;
        esac
    done
fi
if [ -z "$_rep_arc" ] && [ -n "$_sn" ]; then
    _rep_arc=$(ls -t "${SCRIPT_DIR}/logs/remote_logs/report/${_sn}"-*-report.tar.gz \
                     "${SCRIPT_DIR}/logs/remote_logs/${_sn}"-*-report.tar.gz 2>/dev/null | head -1)
fi
if [ -n "$_rep_arc" ]; then
    echo "  报告归档包: ${_rep_arc}"
elif [ -n "$PULLED_DIR" ]; then
    echo "  报告: $(ls "${PULLED_DIR}"/hwscope_report.* 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
fi
# v1.53.6：补归档包路径 —— 回拉时同时把远端 logs/ 归档到 logs/remote_logs/<SN>-<时间戳>.tar.gz，
#   但完成信息此前只报"采集目录 + 报告"，用户拿不到归档包位置（历史留存/复算报告要用它）。
#   用本次机器目录名（SN）前缀匹配 + 取最新，避免多台机器历史归档混选。
# v1.68.19：优先用本轮实际移动的归档（按 mtime 取最新会选错——旧归档 mtime 可能比新归档新，实测印成旧包）
_arc=""
if [ "${#MOVED_ARCS[@]}" -gt 0 ]; then
    for _a in "${MOVED_ARCS[@]}"; do
        case "$_a" in *-report.tar.gz) ;; *) _arc="$_a"; break ;; esac
    done
fi
if [ -n "$_arc" ]; then
    echo "  归档包: ${_arc}"
else
    _sn=$(basename "${PULLED_DIR:-unknown}")
    _arc=$(ls -t "${SCRIPT_DIR}/logs/remote_logs/${_sn}"-*.tar.gz 2>/dev/null | head -1)
    [ -n "$_arc" ] && echo "  归档包: ${_arc}"
    [ -z "$_arc" ] && [ -n "$PULLED_DIR" ] && echo "  归档包: (未找到 ${_sn}-*.tar.gz，可能归档被人工移走)"
fi
echo -e "\033[0;32m========================================\033[0m"
