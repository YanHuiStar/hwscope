#!/bin/bash
# =============================================================================
#EN: fw_baseline_import.sh — generate the firmware baseline from a reference machine
#EN:
#EN: Turns a "golden" collection directory (or a hand-written table) into
#EN: conf/fw_required.txt, replacing manual entry of recommended versions. All other
#EN: machines are then judged 合规 / 落后 by the 15_firmware module against that baseline.
#EN:
#EN: Usage:
#EN:   bash tools/fw_baseline_import.sh <reference-collection-dir> [--diff|--apply]
#EN:   bash tools/fw_baseline_import.sh --file baseline.tsv [--diff|--apply]
#EN:   bash tools/fw_baseline_import.sh -h [zh]
#EN:
#EN: Options:
#EN:   --file <path>      read versions from a TSV/CSV table instead of a collection dir
#EN:   --diff             show what would be added/changed (default)
#EN:   --apply            write conf/fw_required.txt (a .bak backup is created)
#EN:   -h, --help [en|zh] this help (default English)
#EN:
#EN: Workflow:
#EN:   1. Collect one vendor-accepted machine with HwScope
#EN:   2. --diff to review, then --apply to freeze its versions as the baseline
#EN:   3. Other machines: 15_firmware compares against that file
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# HwScope — 固件基线自动导入
# tools/fw_baseline_import.sh
# 用法: bash tools/fw_baseline_import.sh <基准机采集目录> [--diff|--apply]
#       bash tools/fw_baseline_import.sh --file baseline.tsv [--diff|--apply]
# 功能: 从基准机采集目录（firmware/fw_compliance.csv）或手工表格文件生成
#       conf/fw_required.txt 推荐版本基线，替代人工逐条录入。
# 场景: 批量交付——先采一台"标准机"（厂商验收通过），把它的固件版本固化为基线，
#       其余机器由 15_firmware 对照该基线判 合规/落后。
# 模式: --diff  仅显示将生成/变化的条目（默认）
#       --apply 写入 conf/fw_required.txt（自动备份 .bak）
# =============================================================================

# 统一帮助（默认英文；`-h zh` / `--help=zh` / HWSCOPE_LANG=zh 切中文）——实现见 lib/help.sh
if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FW_REQUIRED="${SCRIPT_DIR}/conf/fw_required.txt"

usage() {
    echo "用法: $0 <基准机采集目录> [--diff|--apply]"
    echo "      $0 --file baseline.tsv [--diff|--apply]"
    echo "来源: 基准机采集目录的 firmware/fw_compliance.csv，或表格文件（组件|型号模式|版本|备注）"
    echo "模式: --diff 显示差异（默认） | --apply 写入 conf/fw_required.txt（备份 .bak）"
    exit 0
}

# ─── 参数解析 ───
SRC_DIR=""; SRC_FILE=""; MODE="diff"
while [ $# -gt 0 ]; do
    case "$1" in
        --file) [ -n "${2:-}" ] || { echo "[ERROR] --file 需要表文件路径（如 --file baseline.tsv）"; exit 1; }
                SRC_FILE="$2"; shift 2 ;;
        --diff) MODE="diff"; shift ;;
        --apply) MODE="apply"; shift ;;
        -h|--help|--help=*|-help) parse_help "$@" ;;
        *) [ -z "$SRC_DIR" ] && SRC_DIR="$1"; shift ;;
    esac
done
[ -z "$SRC_DIR" ] && [ -z "$SRC_FILE" ] && { echo -e "\033[0;31m[ERROR] 需要基准机采集目录或 --file 表格文件\033[0m"; usage; }

TMP_GEN=$(mktemp)
trap 'rm -f "$TMP_GEN"' EXIT

# ─── 生成基线条目（组件|型号模式|版本|来源） ───
if [ -n "$SRC_FILE" ]; then
    # 表格文件：组件|型号模式|版本|备注（跳过 # 注释与空行；校验字段 ≥3 且版本非空，非法行跳过统计——v1.33.3）
    [ ! -f "$SRC_FILE" ] && { echo -e "\033[0;31m[ERROR] 表格文件不存在: ${SRC_FILE}\033[0m"; exit 1; }
    _skip=0
    while IFS='|' read -r _c _p _v _n; do
        [ -z "$_c" ] && continue
        if [ -z "$_p" ] || [ -z "$_v" ] || [ "$_v" = "N/A" ]; then
            echo -e "\033[1;33m  [SKIP] 非法行（型号模式或版本为空）: ${_c}|${_p}|${_v}\033[0m" >&2
            _skip=$((_skip+1))
            continue
        fi
        echo "$_c|$_p|$_v|${_n:-}"
    done < <(grep -vE '^\s*#|^\s*$' "$SRC_FILE") > "$TMP_GEN"
    [ "$_skip" -gt 0 ] && echo -e "\033[1;33m[INFO] $_skip 行非法被忽略\033[0m"
else
    CSV="${SRC_DIR}/firmware/fw_compliance.csv"
    [ ! -f "$CSV" ] && { echo -e "\033[0;31m[ERROR] 缺少固件合规数据: ${CSV}（请先对基准机跑 15_firmware）\033[0m"; exit 1; }
    # fw_compliance.csv 行: component|device|current|baseline|status|note
    # 设备 → 型号模式：提取设备名中的型号特征（GPU0 (NVIDIA B300) → NVIDIA B300；BDF ConnectX-8 → ConnectX-8；本地BMC → 空=全部）
    while IFS='|' read -r comp dev cur base st note; do
        [ -z "$comp" ] && continue
        case "$comp" in \#*) continue ;; esac
        [ -z "$cur" ] || [ "$cur" = "N/A" ] && continue
        pat=""
        case "$comp" in
            GPU_VBIOS) pat=$(echo "$dev" | grep -oE "RTX [A-Za-z0-9]+|Quadro [A-Za-z0-9]+|Tesla [A-Za-z0-9]+|NVIDIA [A-Za-z0-9]+" | head -1) ;;
            NIC)       pat=$(echo "$dev" | grep -oE "ConnectX-[0-9]+( Lx| Dx)?|BlueField[^ ]*" | head -1) ;;
            BMC|NVSWITCH) pat="" ;;
            *)         pat="" ;;
        esac
        # v1.49.21：备注里原来直接写 ${SRC_DIR}（约定是 output/<SN>/）——而 conf/fw_required.txt 是
        #   **受版本管理**的文件，--apply 会把真实序列号写进仓库（隐私红线）。改用不含机器标识的措辞。
        echo "${comp}|${pat}|${cur}|自动导入自基准机采集" >> "$TMP_GEN"
    done < <(grep -v "^#" "$CSV" 2>/dev/null | grep -v "^$" | grep -v "^summary:")
    # 去重（同组件+型号模式只留一条）
    awk -F'|' '!seen[$1"|"$2]++' "$TMP_GEN" > "${TMP_GEN}.u" && mv "${TMP_GEN}.u" "$TMP_GEN"
fi

[ ! -s "$TMP_GEN" ] && { echo -e "\033[0;31m[ERROR] 未生成任何基线条目（数据为空）\033[0m"; exit 1; }

echo -e "\033[0;36m========================================\033[0m"
echo -e "\033[0;36m  固件基线导入（$( [ "$MODE" = "apply" ] && echo APPLY || echo DIFF )）\033[0m"
echo -e "\033[0;36m========================================\033[0m"
echo "将生成的基线条目:"
echo ""
printf '%-12s %-24s %-16s %s\n' "组件" "型号模式" "推荐版本" "来源"
printf '%-12s %-24s %-16s %s\n' "----" "--------" "--------" "----"
cat "$TMP_GEN" | while IFS='|' read -r c p v src; do
    printf '%-12s %-24s %-16s %s\n' "$c" "${p:--}" "$v" "$src"
done
echo ""

# ─── 差异对比（与现有基线） ───
CHANGED=0; NEW=0
declare -A EXIST
if [ -f "$FW_REQUIRED" ]; then
    while IFS= read -r line; do
        case "$line" in \#*|"") continue ;; esac
        IFS='|' read -r bc bp br bn <<< "$line"
        EXIST["${bc}|${bp}"]="$br"
    done < "$FW_REQUIRED"
fi
DIFF_LINES=""
while IFS='|' read -r c p v src; do
    key="${c}|${p}"
    if [ -n "${EXIST[$key]:-}" ]; then
        if [ "${EXIST[$key]}" != "$v" ]; then
            CHANGED=$((CHANGED+1))
            DIFF_LINES="${DIFF_LINES}  ~ ${c} ${p:--}: ${EXIST[$key]} → ${v}"$'\n'
        fi
    else
        NEW=$((NEW+1))
        DIFF_LINES="${DIFF_LINES}  + ${c} ${p:--}: ${v}"$'\n'
    fi
done < "$TMP_GEN"
echo "差异: 新增 ${NEW} 条, 变化 ${CHANGED} 条"
[ -n "$DIFF_LINES" ] && echo -e "${DIFF_LINES}"

if [ "$MODE" = "diff" ]; then
    echo -e "\033[1;33m[INFO] 预览模式（默认）：加 --apply 写入 ${FW_REQUIRED}\033[0m"
    exit 0
fi

# ─── 写入（备份带时间戳防覆盖旧备份；tmp+mv 原子写防写盘中断损坏基线——v1.33.3） ───
_BAK="${FW_REQUIRED}.bak-$(date +%Y%m%d%H%M%S)"
[ -f "$FW_REQUIRED" ] && cp "$FW_REQUIRED" "$_BAK"
{
    echo "# ============================================================================="
    echo "# HwScope 固件推荐版本基线（conf/fw_required.txt）— 自动导入生成 $(date '+%Y-%m-%d %H:%M:%S')"
    echo "# 来源: $( [ -n "$SRC_FILE" ] && echo "表格 ${SRC_FILE}" || echo "基准机采集 ${SRC_DIR}" )"
    echo "# 格式: 组件|型号模式|推荐版本|备注（# 注释跳过；型号模式空 = 该组件全部设备）"
    echo "# 旧基线已备份: ${_BAK}"
    echo "# ============================================================================="
    echo ""
    cat "$TMP_GEN"
    echo ""
    echo "# 如需手动补充厂商手册条目，按同样格式追加即可"
} > "${FW_REQUIRED}.tmp" && mv "${FW_REQUIRED}.tmp" "$FW_REQUIRED"
echo -e "\033[0;32m[OK] 已写入 ${FW_REQUIRED}（${NEW} 新增 / ${CHANGED} 变化；旧文件 → ${_BAK}）\033[0m"
