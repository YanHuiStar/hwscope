#!/bin/bash
# =============================================================================
#EN: sel_monitor.sh — SEL event baseline and new-event reporting
#EN:
#EN: Records the current SEL as a baseline; later runs print only events added since then,
#EN: which is how a flapping or intermittent fault gets caught during a burn-in window.
#EN:
#EN: Usage:
#EN:   sudo bash tools/sel_monitor.sh           # record baseline (first run) / show new events
#EN:   sudo bash tools/sel_monitor.sh --reset   # discard the baseline and start over
#EN:   bash tools/sel_monitor.sh -h [zh]        # this help
#EN:
#EN: Options:
#EN:   --reset            rebuild the baseline, ignoring all history
#EN:   -h, --help [en|zh] show this help (default English)
#EN:
#EN: Notes:
#EN:   - Read-only against the BMC (ipmitool sel elist); it never clears the SEL.
#EN:     To clear, use tools/bmc_tool.sh item 4.
#EN:   - Deasserted events are not new faults: the SEL keeps both the assert and the
#EN:     deassert record, so a recovered fan/PSU event shows up as a pair.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#
# sel_monitor.sh — SEL 事件对比巡检
#
# 首次运行记录 SEL 基线；之后每次只报告新增事件——用于压测/烤机窗口内抓间歇性故障。
#
# 用法:
#   sudo bash tools/sel_monitor.sh           # 首次建基线 / 之后只显示新增事件
#   sudo bash tools/sel_monitor.sh --reset   # 丢弃基线重新开始
#   bash tools/sel_monitor.sh -h zh          # 中文帮助
#
# 选项:
#   --reset            重建基线，忽略全部历史
#   -h, --help [en|zh] 显示本帮助（默认英文）
#
# 说明:
#   - 对 BMC 只读（ipmitool sel elist），**从不**清空 SEL；
#     需要清空请用 tools/bmc_tool.sh 的第 4 项。
#   - Deasserted 事件不是新故障：同一次告警在 SEL 里会有 Asserted/Deasserted 两条，
#     风扇/电源瞬时告警自愈后会成对出现。
#
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true
parse_help "$@"

if ! check_cmd ipmitool; then
    echo -e "${RED}[ERROR] ipmitool 未安装${NC}"
    echo "        apt/yum install ipmitool"
    exit 1
fi

BASE_DIR="${SCRIPT_DIR}/logs/sel_monitor"
mkdir -p "$BASE_DIR"
BASELINE="${BASE_DIR}/sel_baseline.txt"
LAST_SEEN="${BASE_DIR}/sel_last.txt"
NOW="${BASE_DIR}/sel_now.txt"
REPORT="${BASE_DIR}/sel_report_$(date '+%Y%m%d%H%M%S').txt"

# ─── 抓取当前 SEL（过滤词只匹配 ipmitool 自身报错，不能过滤事件内容里的 "Error"） ───
ipmitool sel elist 2>&1 | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" > "$NOW" || true
SEL_COUNT=$(wc -l < "$NOW")

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}  SEL 事件巡检${NC}"
echo -e "${CYAN}========================================${NC}"
echo "当前 SEL 事件数: ${SEL_COUNT}"

# ─── 首次运行 / 重置：建立基线 ───
if [ "$1" = "--reset" ] || [ ! -f "$BASELINE" ]; then
    cp "$NOW" "$BASELINE"
    cp "$NOW" "$LAST_SEEN"
    echo -e "${GREEN}[OK] 已建立 SEL 基线 (${SEL_COUNT} 条)${NC}"
    echo "     下次运行将只报告新增事件"
    exit 0
fi

# ─── 增量对比：基线 vs 当前 ───
# SEL 只追加不删除：ID 单调递增，新增 = ID 大于上次最大 ID 的所有行
# （比整行匹配可靠：事件内容/时间戳不变，只有 ID 会滚动）
# 注意：SEL 是环形缓冲——被 sel clear 清空或写满翻转后 ID 从 1 重新计数，
# 全部 ≤ LAST_MAX_ID 会被误判"无新增"（故障巡检最危险的假阴性）——v1.33.3 加翻转检测
LAST_MAX_ID=$(grep -oE "^[[:space:]]*[0-9]+" "$LAST_SEEN" 2>/dev/null | sort -n | tail -1)
LAST_MAX_ID=${LAST_MAX_ID:-0}
CUR_MAX_ID=$(grep -oE "^[[:space:]]*[0-9]+" "$NOW" 2>/dev/null | sort -n | tail -1)
CUR_MAX_ID=${CUR_MAX_ID:-0}
WRAPPED=0
if [ "${CUR_MAX_ID:-0}" -gt 0 ] && [ "${CUR_MAX_ID:-0}" -lt "$LAST_MAX_ID" ]; then
    WRAPPED=1
    echo -e "${YELLOW}⚠ SEL 可能已被清空/环形翻转（当前最大 ID ${CUR_MAX_ID} < 上次 ${LAST_MAX_ID}）——以下为当前全部事件，建议 --reset 重建基线${NC}"
fi
NEW_EVENTS=$(awk -v min="$LAST_MAX_ID" -v wrap="$WRAPPED" '
    match($0, /^[[:space:]]*[0-9]+/) {
        id = substr($0, RSTART, RLENGTH) + 0
        if (wrap || id > min) print
    }' "$NOW")
NEW_COUNT=$(echo -n "$NEW_EVENTS" | grep -c . || true)

if [ "$NEW_COUNT" -gt 0 ]; then
    echo -e "${YELLOW}⚠ 检测到 ${NEW_COUNT} 条新增 SEL 事件:${NC}"
    echo "--------------------------------------------"
    echo "$NEW_EVENTS" | tee "$REPORT"
    echo "--------------------------------------------"
    # 分类统计（严重事件高亮）
    # v1.49.21：原 `critical|fatal|assert|uncorrectable` 里 **`assert` 是 `Deasserted` 的子串**——
    #   已自愈（Deasserted）的事件被计成"严重"，正是 v1.48.86 在报告端判定并修掉的错误口径（当时漏了这里）。
    #   现要求含 Asserted 但**排除** Deasserted，保留 critical/fatal/uncorrectable 关键词。
    CRIT=$(echo "$NEW_EVENTS" | grep -iE "critical|fatal|uncorrectable|(^|[^a-z])assert" 2>/dev/null | grep -vic "deassert" || true)
    PCIE=$(echo "$NEW_EVENTS" | grep -ciE "pcie|aer")
    [ "$CRIT" -gt 0 ] && echo -e "${RED}  其中严重事件: ${CRIT} 条${NC}"
    [ "$PCIE" -gt 0 ] && echo -e "${YELLOW}  其中 PCIe 相关: ${PCIE} 条${NC}"
else
    echo -e "${GREEN}[OK] 无新增事件 (上次巡检后 SEL 无变化)${NC}"
fi

# ─── 更新 LAST_SEEN ───
cp "$NOW" "$LAST_SEEN"
echo ""
echo "基线: $BASELINE   巡检报告: $REPORT"
