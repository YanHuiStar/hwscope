#!/bin/bash
# =============================================================================
#EN: power module — power readings (DCMI/Redfish/RAPL) and energy ledger
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/power/).
#EN:
#EN: Usage:
#EN:   bash modules/16_power.sh <output-dir>      # collect into <output-dir>/power/
#EN:   bash modules/16_power.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only: no hardware state is changed.
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 16_power.sh — 能耗台账模块
# 输出目录: <OUTPUT_DIR>/power/
# 功能: 采集 BMC 功耗计累计读数（IPMI SDR Energy / DCMI / Redfish Power），
#       核算整机累计能耗（kWh），输出能耗台账。
# 场景: 交付后供电核算、机房容量规划。
# 说明: 单点功耗无法核算累计能耗——累计读数依赖 BMC 暴露 Energy/电量计传感器；
#       无累计传感器时明确注明"需持续采样"，不伪造台账（防误读）。
# =============================================================================

MODULE_NAME="Power"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_power() {
    local output_dir="$1"
    # 加载配置（BMC_IP/BMC_USER/BMC_PASS）
    local conf_file="${SCRIPT_DIR}/../conf/hwscope.conf"
    [ -f "$conf_file" ] && source "$conf_file"

    local dir="${output_dir}/power"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    # ─── 1. IPMI 本地：累计能耗传感器（Pwr_Energy / *Energy* / kWh / Joules） ───
    if check_cmd ipmitool; then
        # v1.48.57：IPMI 命令统一加超时——BMC 慢/无响应时单命令无限挂起会拖垮整模块
        # v1.49.9：sdr list 改从**全项目共享快照**派生（原为再跑一次，慢机 200s+）；
        #   sensor list 同理走快照；并发 3 → 2（KCS 单通道，并发只会互相排队）。
        local ipmi_fast="timeout ${IPMI_TIMEOUT_FAST:-30}"; check_cmd timeout || ipmi_fast=""
        _pos=$(ipmi_snapshot sensors)
        ipmi_snapshot_derive "$_pos" "${dir}/sensors_power.log" 'power|watt|total' || snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 sensor/sdr 命令超时）' "${dir}/sensors_power.log"
        _pod=$(ipmi_snapshot sdr)
        ipmi_snapshot_derive "$_pod" "${dir}/energy_sdr.log" 'energy|kwh|joule' || snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 sensor/sdr 命令超时）' "${dir}/energy_sdr.log"
        # v1.53.37：DCMI 功耗读数**复用 10_psu 已采的那份**（psu/ipmi_dcmi_power.log）——
        #   两模块各自跑 `ipmitool dcmi power reading` 会采到**不同时刻**的瞬时值，
        #   报告里「功耗读数 810W」与「能耗台账 825W」同标 DCMI 却对不上（实测 G7768 M6）。
        #   10_psu 序号更小、必先执行，文件有效就直接复用，顺带省一条 IPMI 调用。
        local _psu_dcmi="${output_dir}/psu/ipmi_dcmi_power.log"
        if [ -f "$_psu_dcmi" ] && grep -qi "Instantaneous power reading" "$_psu_dcmi" 2>/dev/null; then
            cp "$_psu_dcmi" "${dir}/dcmi_power.log"
            # v1.54.49：① 原句"复用 …（复用同一采样值…）"重复用词；② 未受 QUIET 约束，
            #   --quiet 下仍会打印（静默语义被破坏）。改为短句 + 静默模式抑制。
            [ "${QUIET:-0}" -eq 1 ] 2>/dev/null || \
                echo -e "${CYAN}[INFO] DCMI 读数取自 psu/ipmi_dcmi_power.log（与 PSU 模块共用同一次采样）${NC}"
        else
            run_and_log_parallel 2 \
                "${ipmi_fast} bash -c \"ipmitool dcmi power reading 2>&1\"" "${dir}/dcmi_power.log"
        fi
    else
        echo -e "${YELLOW}[SKIP] ipmitool not found（能耗台账依赖 BMC 传感器）${NC}"
    fi

    # ─── 2. Redfish Power（配置了 BMC_IP 且装了 curl；密码走 netrc 临时文件不落盘） ───
    if [ -n "$BMC_IP" ] && check_cmd curl; then
        NETRC_TMP=$(mktemp)
        chmod 600 "$NETRC_TMP"
        trap 'rm -f "$NETRC_TMP"' EXIT INT TERM
        printf 'machine %s login %s password %s\n' "$BMC_IP" "$BMC_USER" "$BMC_PASS" > "$NETRC_TMP"
        # 先取 Chassis 集合，解析首个成员，再取该成员 /Power（含 PowerConsumedWatts/EnergykWh）
        # 排除集合自身的 @odata.id（顶层响应自带 /redfish/v1/Chassis，拼接 /Power 会 404）
        run_and_log "curl -sk --connect-timeout 5 --netrc-file '${NETRC_TMP}' https://${BMC_IP}/redfish/v1/Chassis 2>&1" "${dir}/redfish_chassis.log"
        local _member
        _member=$(grep -oE '"@odata\.id"[[:space:]]*:[[:space:]]*"[^"]*"' "${dir}/redfish_chassis.log" 2>/dev/null | sed 's/.*"\(.*\)"/\1/' | grep -v "^/redfish/v1/Chassis$" | head -1)
        if [ -n "$_member" ]; then
            run_and_log "curl -sk --connect-timeout 5 --netrc-file '${NETRC_TMP}' https://${BMC_IP}${_member}/Power 2>&1" "${dir}/redfish_power.log"
        fi
        rm -f "$NETRC_TMP"
        trap - EXIT INT TERM
    else
        if [ -n "${BMC_IP_DETECTED:-}" ] && ! command -v curl >/dev/null 2>&1; then
            echo -e "${YELLOW}[SKIP] Redfish Power 未采集（缺少 curl）${NC}"
        elif [ -n "${BMC_IP_DETECTED:-}" ]; then
            echo -e "${YELLOW}[SKIP] 已探测到 BMC 地址 ${BMC_IP_DETECTED}，本次未提供密码——Redfish 功耗未采${NC}"
        else
            if [ "${BMC_UNREACHABLE:-0}" = "1" ]; then
                echo -e "${YELLOW}[SKIP] BMC 地址不可达（启动时已做连通性测试）——跳过 Redfish 功耗采集${NC}"
            else
                echo -e "${YELLOW}[SKIP] Redfish Power 未采集（BMC_IP 未配置或缺少 curl）${NC}"
            fi
        fi
    fi

    # ─── 3. 能耗核算 ───
    local cur_w="" min_w="" max_w="" avg_w="" en_val="" en_unit="" en_kwh="" en_src="" ledger_note=""

    # DCMI 整机功耗（当前/最小/最大/平均）
    if [ -f "${dir}/dcmi_power.log" ]; then
        cur_w=$(grep -im1 "Instantaneous power reading" "${dir}/dcmi_power.log" | grep -oE "[0-9.]+" | head -1)
        min_w=$(grep -im1 "Minimum during sampling" "${dir}/dcmi_power.log" | grep -oE "[0-9.]+" | head -1)
        max_w=$(grep -im1 "Maximum during sampling" "${dir}/dcmi_power.log" | grep -oE "[0-9.]+" | head -1)
        avg_w=$(grep -im1 "Average power reading" "${dir}/dcmi_power.log" | grep -oE "[0-9.]+" | head -1)
    fi

    # Redfish PowerConsumedWatts（DCMI 无数据时回退）
    [ -z "$cur_w" ] && [ -f "${dir}/redfish_power.log" ] && \
        cur_w=$(grep -oE '"PowerConsumedWatts"[^0-9]*[0-9.]+' "${dir}/redfish_power.log" | grep -oE "[0-9.]+" | head -1)

    # 累计能耗：IPMI SDR Energy 传感器优先（Joules/Wh/kWh），Redfish EnergykWh 兜底
    if [ -f "${dir}/energy_sdr.log" ]; then
        local _eline
        _eline=$(grep -v "^#" "${dir}/energy_sdr.log" | grep --line-buffered -iE 'energy|kwh|joule' | head -1)
        if [ -n "$_eline" ]; then
            # SDR 行布局容错：读数可能为 $2 纯数字或 "$2 读数+单位"（如 "12345678 Joules"）、$3 可能是状态列
            en_val=$(echo "$_eline" | grep -oE "[0-9][0-9.]*" | head -1)
            en_unit=$(echo "$_eline" | awk -F'|' '{print $2" "$3" "$4}' | grep -oiE "kwh|joule|wh|watt.?hour" | head -1)
            en_src="IPMI SDR"
            # 空值/hex 读数守卫（防 awk 空值当 0 伪造 0.0000 kWh 台账）
            if [ -z "$en_val" ] || ! [[ "$en_val" =~ ^[0-9.]+$ ]]; then
                en_val=""; en_kwh=""
            else
                case "$en_unit" in
                    *kWh*|*KWH*) en_kwh=$(awk -v k="$en_val" 'BEGIN{printf "%.4f", k}' < /dev/null) ;;
                    *Joule*|*joule*) en_kwh=$(awk -v j="$en_val" 'BEGIN{printf "%.4f", j/3600000}' < /dev/null) ;;
                    *Wh*|*wh*|*Watt*Hour*) en_kwh=$(awk -v w="$en_val" 'BEGIN{printf "%.4f", w/1000}' < /dev/null) ;;
                    *) en_kwh="" ;;   # 未知单位不猜测（Joules 变体差 360 万倍）
                esac
            fi
            # 未知单位/空值 → en_kwh 保持空，走 Redfish 兜底或"需持续采样"文案，不生成错误台账
        fi
    fi
    if [ -z "$en_kwh" ] && [ -f "${dir}/redfish_power.log" ]; then
        en_val=$(grep -oE '"EnergykWh"[^0-9]*[0-9.]+' "${dir}/redfish_power.log" | grep -oE "[0-9.]+" | head -1)
        if [ -n "$en_val" ] && [[ "$en_val" =~ ^[0-9.]+$ ]]; then
            en_kwh=$(awk -v k="$en_val" 'BEGIN{printf "%.4f", k}' < /dev/null)
            en_unit="kWh"; en_src="Redfish Power"
        fi
    fi

    if [ -n "$en_kwh" ]; then
        ledger_note="累计能耗 ${en_kwh} kWh（${en_src}${en_unit:+ ${en_unit}}）"
    elif [ -n "$cur_w" ]; then
        ledger_note="BMC 未暴露累计能耗传感器（Energy/电量计），当前功耗 ${cur_w}W 为单点快照，无法核算累计能耗——如需台账请持续采样"
    else
        ledger_note="无能耗/功耗数据（ipmitool 不可用或 BMC 传感器不可读）"
    fi

    # ─── 台账输出 ───
    {
        echo "# HwScope 能耗台账 $(date '+%Y-%m-%d %H:%M:%S')"
        echo ""
        echo "## 整机功耗（DCMI/Redfish 单点快照）"
        [ -n "$cur_w" ] && echo "  当前功耗: ${cur_w} W"
        [ -n "$min_w" ] && echo "  采样最小 : ${min_w} W"
        [ -n "$max_w" ] && echo "  采样最大 : ${max_w} W"
        [ -n "$avg_w" ] && echo "  采样平均 : ${avg_w} W"
        [ -z "$cur_w" ] && echo "  无功耗数据"
        echo ""
        echo "## 累计能耗（供电核算/机房容量规划）"
        echo "  ${ledger_note}"
        echo ""
        echo "## 能耗传感器原始行（如有）"
        grep -v "^#" "${dir}/energy_sdr.log" 2>/dev/null | sed 's/^/  /'
    } > "${dir}/power_energy.log"

    # 机器可读台账 CSV（metric|value|unit|source）
    {
        echo "# HwScope 能耗台账 $(date '+%Y-%m-%d %H:%M:%S')"
        echo "metric|value|unit|source"
        [ -n "$cur_w" ] && echo "current_power|${cur_w}|W|dcmi"
        [ -n "$min_w" ] && echo "power_min|${min_w}|W|dcmi"
        [ -n "$max_w" ] && echo "power_max|${max_w}|W|dcmi"
        [ -n "$avg_w" ] && echo "power_avg|${avg_w}|W|dcmi"
        [ -n "$en_kwh" ] && echo "cumulative_energy|${en_kwh}|kWh|${en_src}"
    } > "${dir}/energy_inventory.csv"

    write_manifest "${dir}/manifest.txt" \
        "power_energy" "power_energy.log" \
        "energy_inventory" "energy_inventory.csv" \
        "energy_sdr" "energy_sdr.log" \
        "dcmi_power" "dcmi_power.log" \

    # v1.56.11：条件产出的文件改为**产出时才登记**（AGENTS v1.52.4）——
    #   原实现把它们写在主 write_manifest 里，未产出时 manifest 指向不存在的文件，
    #   「真没采到」与「本来就不产出」无法区分。判据与 07_network 的 mlxlink_failures 一致。
    [ -f "${dir}/redfish_power.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_power" "redfish_power.log"
    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_power "$1"
fi
