#!/bin/bash
# =============================================================================
# HwScope - 生成辅助：术语表 glossary_md/txt + 网卡 net_extra_txt/md
# report/gen/gen_common.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
glossary_md() {
    local out=""
    local i=0
    for entry in "${GLOSSARY_ENTRIES[@]}"; do
        IFS='|' read -r term def < <(printf '%s\n' "$entry")
        out="${out}| **${term}** | ${def} |"$'\n'
        ((i++))
    done
    printf '%s' "$out"
}

glossary_txt() {
    local out=""
    for entry in "${GLOSSARY_ENTRIES[@]}"; do
        IFS='|' read -r term def < <(printf '%s\n' "$entry")
        out="${out}  ${term}: ${def}"$'\n'
    done
    printf '%s' "$out"
}

# 网络段附加行（线缆/配对/端口模式；PSID/MST 提示已并入 nic_details_txt 开头）
net_extra_txt() {
    local out=""
    [ -n "$CABLE_SUMMARY" ]   && [ "$CABLE_SUMMARY" != "N/A" ]   && out="${out}  线缆   : ${CABLE_SUMMARY}"$'\n'
    if [ -n "$CABLE_PAIRS" ] && [ "$CABLE_PAIRS" != "N/A" ]; then
        out="${out}  配对   : ${CABLE_PAIRS}"$'\n'
    elif [ -n "${CABLE_AMBIG:-}" ]; then
        out="${out}  配对   : N/A（模块 SN 为批次号：${CABLE_AMBIG}，同一 SN 覆盖多个口）"$'\n'
    fi
    if [ -n "$LINKTYPE_SUMMARY" ] && [ "$LINKTYPE_SUMMARY" != "N/A" ]; then
        _ltc=$(printf '%s' "$LINKTYPE_SUMMARY" | tr ',' '\n' | grep -c .)
        out="${out}  端口模式: ${_ltc} 个 CA（逐端口见后）"$'\n'
    fi
    [ -n "$out" ] && printf '\n%s' "$out"
}

# 网络段附加行（Markdown 表格版；空值不产生空行）
net_extra_md() {
    local out=""
    [ -n "$CABLE_SUMMARY" ]   && [ "$CABLE_SUMMARY" != "N/A" ]   && out="${out}| 线缆类型 | ${CABLE_SUMMARY} |"$'\n'
    if [ -n "$CABLE_PAIRS" ] && [ "$CABLE_PAIRS" != "N/A" ]; then
        out="${out}| 线缆配对 | ${CABLE_PAIRS} |"$'\n'
        out="${out}| ｜ 配对依据 | 两端模块 EEPROM 序列号相同（同一物理卡的多 PF 已按 BDF 折叠去重）；BDF 只到 bus:dev |"$'
'
    elif [ -n "${CABLE_AMBIG:-}" ]; then
        # v1.67.37：模块 SN 是批次号（多口同值）→ 如实说明无法据此配对，并给出可行做法
        out="${out}| 线缆配对 | N/A（模块 SN 为**批次号**：${CABLE_AMBIG}，同一 SN 覆盖多个口，不能据此判定连线；可用拔插联动或线缆标签核对） |"$'\n'
    fi
    # v1.50.0：端口模式改为摘要行（逐端口明细见网络段「端口模式（每端口）」表）
    if [ -n "$LINKTYPE_SUMMARY" ] && [ "$LINKTYPE_SUMMARY" != "N/A" ]; then
        _ltc=$(printf '%s' "$LINKTYPE_SUMMARY" | tr ',' '\n' | grep -c .)
    fi
    # v1.62.20：提示级别按内容判定——采集端写 ℹ️ 的属说明（如「MST 已运行，部分卡 mstflint 直读失败」），
    #   标签也应是 ℹ️；否则会出现「⚠️ 提示 | ℹ️ …」这种自相矛盾的格子。
    if [ -n "$MST_NOTICE" ]; then
        case "$MST_NOTICE" in
            ℹ️*|"ℹ"*) out="${out}| ℹ️ 提示 | ${MST_NOTICE#ℹ️ } |"$'\n' ;;
            *)        out="${out}| ⚠️ 提示 | ${MST_NOTICE} |"$'\n' ;;
        esac
    fi
    [ -n "$PSID_NOTICE" ]     && out="${out}| ⚠️ PSID | ${PSID_NOTICE} |"$'\n'
    printf '%s' "$out"
}
