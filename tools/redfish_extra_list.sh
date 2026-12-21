#!/bin/bash
# =============================================================================
#EN: redfish_extra_list.sh — pull every generic Redfish resource the report can use
#EN:
#EN: Covers the gaps left by redfish_chassis_list.sh / redfish_fw_list.sh:
#EN:   * /Systems members                 — SerialNumber / PartNumber / Model
#EN:   * /Managers members + NetworkProtocol
#EN:   * /UpdateService (+Oem) / SoftwareInventory   (firmware image names/versions)
#EN:   * per-chassis Assembly (per-component rows) / Oem
#EN:   * top-level chassis: PCIeDevices / NetworkAdapters / Drives
#EN:   * Systems drill-down: Storage always; Processors/Memory/EthernetInterfaces unless RFX_HOST_DETAIL=0
#EN:     (slow BMCs: each DIMM is a separate request and can eat the whole budget)
#EN:   * /Fabrics
#EN:
#EN: Read-only. Line oriented output (report side greps by the [tag] prefix):
#EN:   [Systems]  <id> | sn=.. | pn=.. | model=..
#EN:   [Managers] <id> | fw=.. | sn=.. | model=..
#EN:   [Assembly] <chassisId>|<memberId>|<model>|<pn>|<sn>
#EN:   [PCIeDevices] <chassisId>/<id> | Model=.. | PartNumber=.. | SerialNumber=..
#EN:
#EN: Bounded: only top-level chassis are drilled into, members per collection capped
#EN: (RFX_MAX_MEMBERS, default 32) and the whole run has a time budget
#EN: (RFX_BUDGET, default 480s — detail first; slow BMCs just take longer)
#EN:
#EN: Usage: bash tools/redfish_extra_list.sh <BMC_IP> <NETRC_FILE>
# =============================================================================
# redfish_extra_list.sh — 补采 Redfish 里其余工具未覆盖的资源（只读）
#   用法: bash redfish_extra_list.sh <BMC_IP> <NETRC_FILE>
#   密码经 netrc 文件传入（调用方 mktemp 600 创建），命令行/ps 不出现密码。
#
#   覆盖范围（v1.67.14）：Systems/Managers 成员 + NetworkProtocol、UpdateService(+Oem)/SoftwareInventory、
#   每个 Chassis 的 Assembly（逐件配对）/Oem、**顶部 chassis 的 PCIeDevices / NetworkAdapters / Drives**、
#   Systems 的 Processors / Memory / Storage / EthernetInterfaces、Fabrics。
#
#   为什么要这些：带内（lspci/ibstat/smartctl/dmidecode）与带外（BMC）两份清单能互相对账——
#   典型价值：卡在但 OS 看不到（PCIeDevices 有、lspci 无）、网卡/硬盘 BMC 侧换过而 OS 侧缓存旧值、
#   BMC 看到未接线的口。Sensors/Thermal/Power 这类不下钻（带内有更好来源）。
#
#   整轮有时间预算（RFX_BUDGET=480s）—— **详细优先**：慢 BMC 就多跑一会儿，不自动砍项
#
#   输出按行结构化（报告端按 [段] 前缀 grep）：
#     [Systems] Self | sn=.. | pn=.. | model=..
#     [Assembly] HGX_Chassis_0|0|<model>|<pn>|<sn>
#     [PCIeDevices] HGX_Chassis_0/<id> | Model=.. | PartNumber=.. | SerialNumber=..
# =============================================================================

if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -u

BMC_IP="${1:-}"
NETRC="${2:-}"
if [ -z "$BMC_IP" ] || [ -z "$NETRC" ]; then
    echo "用法: bash tools/redfish_extra_list.sh <BMC_IP> <NETRC_FILE>" >&2
    exit 2
fi
command -v curl >/dev/null 2>&1 || exit 0

BUDGET="${RFX_BUDGET:-480}"
MAX_MEMBERS="${RFX_MAX_MEMBERS:-32}"
# 单集合封顶可按类别覆盖：重的（PCIeDevices/NetworkAdapters/Memory）调小，
# 否则会把预算吃光、后面的小项被跳过（实测 27+10+32 个成员 ≈ 90s 预算全部耗尽）。
: "${RFX_CAP_PCIeDevices:=16}"
: "${RFX_CAP_NetworkAdapters:=16}"
: "${RFX_CAP_Memory:=24}"
T0=$(date +%s)
_budget_left() { [ $(( $(date +%s) - T0 )) -lt "$BUDGET" ]; }

_g() { curl -sk --connect-timeout 5 --max-time 25 --netrc-file "$NETRC" "$1" 2>/dev/null | tr -d '\\'; }
# 取 JSON 里第一个 key 的值（字符串/数字/布尔都吃）；取不到返回空
_jget() {
    printf '%s' "$1" \
        | grep -oE "\"$2\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|[0-9]+|true|false)" \
        | head -1 | sed 's/.*:[[:space:]]*//; s/"//g' \
        | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
_ids_of() {   # v1.68.38：只取 Members 数组——原全文正则会捡到 CollectionCapabilities 的
              #   Capabilities/ResourceZones 等链接（实测 ASRockRack /Systems），当作成员产生假行
    printf '%s' "$1" | tr -d '\r\n' \
        | sed 's/.*"Members"[[:space:]]*:[[:space:]]*\[//; s/\].*//' \
        | grep -oE '"@odata\.id"[[:space:]]*:[[:space:]]*"/redfish/v1/[A-Za-z0-9_]+/[A-Za-z0-9_.-]+"' \
        | sed 's|.*/||; s|"||g' | sort -u
}
# v1.67.14：**嵌套集合**（/Chassis/Self/PCIeDevices、/Systems/Self/Memory…）必须按"集合 URL + /成员"
#   来取 id —— 旧实现用上面那条正则，只认一级集合，对嵌套集合会取到父级 id（Self），
#   于是 PCIeDevices/NetworkAdapters/Drives/Processors/Memory/Storage/EthernetInterfaces 全部采空（实测）。
_ids_under() {  # $1 = 集合 URL，如 /redfish/v1/Systems/Self/Memory
    printf '%s' "$2" | sed 's|\\/|/|g' | grep -oE "${1}/[A-Za-z0-9_.-]+" | sed "s|.*/||" | sort -u
}

# 遍历一个集合，逐成员输出指定字段：walk <tag> <集合URL> <父标识前缀> field...
walk() {
    local tag="$1" url="$2" parent="$3"; shift 3
    _budget_left || return 0
    local ids id j out n=0 f v capvar cap
    capvar="RFX_CAP_${tag}"; cap=${!capvar:-$MAX_MEMBERS}
    ids=$(_ids_under "$url" "$(_g "https://${BMC_IP}${url}")")
    [ -z "$ids" ] && return 0
    for id in $ids; do
        _budget_left || return 0
        [ "$n" -ge "$cap" ] && break
        j=$(_g "https://${BMC_IP}${url}/${id}")
        [ -n "$j" ] || continue
        out=""
        for f in "$@"; do
            v=$(_jget "$j" "$f")
            [ -n "$v" ] && out="${out} | ${f}=${v}"
        done
        # v1.67.18：**成员不能因为"字段名对不上"就静默消失** —— 实测 DGX A100 的 NetworkAdapter
        #   成员里没有 Model/PartNumber/SerialNumber（固件版本叫 FirmwarePackageVersion、嵌在
        #   Controllers[] 里），原实现会一条都不输出，看起来像"BMC 没给网卡"。
        #   兜底：换一组常见键再试；仍取不到就输出 Id 并标注，保证"有成员就有一行"。
        if [ -z "$out" ]; then
            for f in Id Name FirmwarePackageVersion PartNumber SerialNumber Model Manufacturer; do
                v=$(_jget "$j" "$f")
                [ -n "$v" ] && out="${out} | ${f}=${v}"
            done
            [ -n "$out" ] || out=" | （无标准字段，原始见 Redfish 接口）"
        fi
        printf '[%s] %s%s%s\n' "$tag" "${parent:-}" "$id" "$out"
        n=$((n + 1))
    done
}

# ─── /Systems 成员 ───────────────────────────────────────────────────────
_sys_all=$(_g "https://${BMC_IP}/redfish/v1/Systems")
SYS_IDS=""
for id in $(_ids_of "$_sys_all"); do
    _budget_left || break
    j=$(_g "https://${BMC_IP}/redfish/v1/Systems/${id}")
    #   PCIeDevices/NetworkAdapters 截断；可用 RFX_HOST_DETAIL=1 强制打开。
    [ -n "$j" ] || continue
    SYS_IDS="${SYS_IDS} ${id}"
    printf '[Systems] %s | sn=%s | pn=%s | model=%s\n' \
        "$id" "$(_jget "$j" SerialNumber)" "$(_jget "$j" PartNumber)" "$(_jget "$j" Model)"
done

# ─── /Managers 成员 + NetworkProtocol ────────────────────────────────────
_mgr_all=$(_g "https://${BMC_IP}/redfish/v1/Managers")
MGR_IDS=""
for id in $(_ids_of "$_mgr_all"); do
    _budget_left || break
    j=$(_g "https://${BMC_IP}/redfish/v1/Managers/${id}")
    [ -n "$j" ] || continue
    MGR_IDS="${MGR_IDS} ${id}"
    printf '[Managers] %s | fw=%s | sn=%s | model=%s\n' \
        "$id" "$(_jget "$j" FirmwareVersion)" "$(_jget "$j" SerialNumber)" "$(_jget "$j" Model)"
done
for id in $MGR_IDS; do
    _budget_left || break
    j=$(_g "https://${BMC_IP}/redfish/v1/Managers/${id}/NetworkProtocol")
    [ -n "$j" ] || continue
    # v1.67.14：这些字段是**嵌套对象**（"HTTPS":{"ProtocolEnabled":true,…}），_jget 取不到；
    #   改为在 JSON 里按服务名抓紧随其后的 ProtocolEnabled。
    _np() { printf '%s' "$j" | tr -d '\n' | grep -oE "\"$1\":[[:space:]]*\{[^}]*\"ProtocolEnabled\":[[:space:]]*(true|false)" | head -1 | grep -oE '(true|false)$'; }
    printf '[NetworkProtocol] %s | https=%s | ssh=%s | ipmi=%s | ntp=%s | dhcp=%s\n' "$id" \
        "$(_np HTTPS)" "$(_np SSH)" "$(_np IPMI)" "$(_np NTP)" "$(_np DHCP)"
done

# ─── /UpdateService（含 Oem）+ SoftwareInventory ─────────────────────────
_us=$(_g "https://${BMC_IP}/redfish/v1/UpdateService")
if [ -n "$_us" ]; then
    for k in ServiceEnabled MaxImageSizeBytes MultipartHttpPushUri; do
        v=$(_jget "$_us" "$k"); [ -n "$v" ] && printf '[UpdateService] %s=%s\n' "$k" "$v"
    done
    # Oem 段：把固件镜像/包相关的键值平铺出来（bundle 标识可能在这里）
    printf '%s' "$_us" | grep -oE '"[A-Za-z0-9_]*(Bundle|Firmware|Version|Image)[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*"[^"]*"' \
        | sed 's/[[:space:]]//g' | sort -u | while IFS= read -r kv; do
            printf '[UpdateService/Oem] %s\n' "$kv"
        done
fi
walk SoftwareInventory "/redfish/v1/UpdateService/SoftwareInventory" "" Version Name

# ─── Chassis：Assembly（逐件配对）/ Oem / PCIeDevices / NetworkAdapters / Drives ──
#   **关键**：Assembly 是「多条装配件记录」，每条各有 Model/PartNumber/SerialNumber。
#   实测一台 HGX B200 的 HGX_Chassis_0/Assembly 有 3 条：
#     0: P6612-A04              / 699-26612-0000-P00 / SN <示例·模组底板SN>  ← GPU 模组底板
#     1: NVIDIA HGX B200 8 GPU  / 935-26287-00A0-000 / SN <示例·系统装配件SN> ← HGX 系统级装配件
#     2: 全 0 占位
#   必须按记录配对输出（打散 sort -u 就配不上对，无法判断哪条是底板）。
_ch=$(_g "https://${BMC_IP}/redfish/v1/Chassis")
CH_IDS=$(_ids_of "$_ch")
for id in $CH_IDS; do
    _budget_left || break
    s=$(_g "https://${BMC_IP}/redfish/v1/Chassis/${id}/Assembly")
    case "$s" in ""|*'"error"'*) ;; *)
        printf '%s\n' "$s" | tr -s ' ' | sed 's/},{/}\n{/g' | while IFS= read -r rec; do   # v1.68.38：补尾换行，否则单条记录/最后一条被 read 丢掉
            mid=$(printf '%s' "$rec" | grep -oE '"MemberId"[[:space:]]*:[[:space:]]*"?[A-Za-z0-9_.-]+"?' | head -1 | sed 's/.*:[[:space:]]*//; s/"//g')
            md=$(printf '%s'  "$rec" | grep -oE '"Model"[[:space:]]*:[[:space:]]*"[^"]*"'      | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//')
            pn=$(printf '%s'  "$rec" | grep -oE '"PartNumber"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//')
            sn=$(printf '%s'  "$rec" | grep -oE '"SerialNumber"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//')
            [ -z "${mid}${md}${pn}${sn}" ] && continue
            printf '[Assembly] %s|%s|%s|%s|%s\n' "$id" "${mid:-?}" "${md:--}" "${pn:--}" "${sn:--}"
        done ;;
    esac
    o=$(_g "https://${BMC_IP}/redfish/v1/Chassis/${id}/Oem")
    case "$o" in ""|*'"error"'*) ;; *)
        printf '%s' "$o" | grep -oE '"[A-Za-z0-9_]*(Serial|Part|Model|Version|Bundle)[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*"[^"]*"' \
            | sed 's/[[:space:]]//g' | sort -u | head -20 | while IFS= read -r kv; do
                printf '[Chassis/%s/Oem] %s\n' "$id" "$kv"
            done ;;
    esac
done

# ─── Fabrics（便宜、信息量大：NVLink/PCIe 拓扑名）───────────────────────
#   v1.67.14：放在设备类集合之前跑 —— 预算耗尽时宁可丢 PCIeDevices，也别丢 fabric 拓扑名。
walk Fabrics "/redfish/v1/Fabrics" "" FabricType Model

# ─── Systems 下钻：Processors / Memory / Storage / EthernetInterfaces ────
#   v1.67.15：**Processors / Memory / EthernetInterfaces 默认采**，但可用 RFX_HOST_DETAIL=0 关闭。
#   实测（DGX A100，BMC 很慢）：Memory 是逐条 DIMM（DevType2_DIMM0..N，每条 3~8s），
#   单它就把 150s 预算吃满、后面的 PCIeDevices/NetworkAdapters 全被截断；
#   而这些数据带内 dmidecode 已有，对账价值低 → 慢 BMC 上建议 RFX_HOST_DETAIL=0。
# v1.67.16：**默认全部采**（用户口径：详细优先）。只想快点时用 RFX_HOST_DETAIL=0 砍掉
#   主机侧 Processors/Memory/EthernetInterfaces（Storage 始终采）。
_host_detail="${RFX_HOST_DETAIL:-1}"

for id in $SYS_IDS; do
    _budget_left || break
    [ "$_host_detail" = "0" ] && { walk Storage "/redfish/v1/Systems/${id}/Storage" "${id}/"          Model SerialNumber FirmwareVersion Drives; continue; }
    walk Processors         "/redfish/v1/Systems/${id}/Processors"         "${id}/" \
         Model Manufacturer SerialNumber TotalCores TotalThreads MaxSpeedMHz
    walk Memory             "/redfish/v1/Systems/${id}/Memory"             "${id}/" \
         PartNumber SerialNumber CapacityMiB OperatingSpeedMhz Manufacturer
    walk Storage            "/redfish/v1/Systems/${id}/Storage"            "${id}/" \
         Model SerialNumber FirmwareVersion Drives
    walk EthernetInterfaces "/redfish/v1/Systems/${id}/EthernetInterfaces" "${id}/" \
         MACAddress PermanentMACAddress SpeedMbps LinkStatus
done

# ─── TelemetryService（带外遥测定义/报告；v1.67.20）─────────────────────
#   实测两台 BMC 都有 TelemetryService（B200 7 成员 / A100 7 成员），里面是
#   MetricDefinitions / MetricReportDefinitions / MetricReports / Triggers：
#   带外可读的传感器与历史遥测口径，带内 IPMI 拿不到的部分在这里。
if _budget_left; then
    _ts=$(_g "https://${BMC_IP}/redfish/v1/TelemetryService")
    case "$_ts" in
      ""|*'"error"'*) ;;
      *)
        _md=$(_ids_under "/redfish/v1/TelemetryService/MetricDefinitions"      "$(_g "https://${BMC_IP}/redfish/v1/TelemetryService/MetricDefinitions")" | wc -l)
        _mrd=$(_ids_under "/redfish/v1/TelemetryService/MetricReportDefinitions" "$(_g "https://${BMC_IP}/redfish/v1/TelemetryService/MetricReportDefinitions")" | wc -l)
        _mr=$(_ids_under "/redfish/v1/TelemetryService/MetricReports"          "$(_g "https://${BMC_IP}/redfish/v1/TelemetryService/MetricReports")" | wc -l)
        _tg=$(_ids_under "/redfish/v1/TelemetryService/Triggers"               "$(_g "https://${BMC_IP}/redfish/v1/TelemetryService/Triggers")" | wc -l)
        printf '[TelemetryService] metric_definitions=%s | metric_report_definitions=%s | metric_reports=%s | triggers=%s\n' \
            "$_md" "$_mrd" "$_mr" "$_tg"
        # 明细只取前 12 条，避免把预算吃光（完整清单可后续按需 --deep 扩展）
        walk TelemetryService_MetricDefinitions "/redfish/v1/TelemetryService/MetricDefinitions" "" \
             MetricType MetricDataType Units Name
        ;;
    esac
fi

# ─── ComponentIntegrity（SPDM / 安全度量；v1.67.20）─────────────────────
#   B200 的 root 里有 ComponentIntegrity（13 成员）—— 每颗 GPU / NVSwitch / HMC 的 SPDM 度量，
#   用于判断固件与组件是否被篡改；A100 的 root 里没有该资源（平台不支持，不是没采）。
if _budget_left; then
    _ci=$(_ids_under "/redfish/v1/ComponentIntegrity" "$(_g "https://${BMC_IP}/redfish/v1/ComponentIntegrity")")
    _ci_n=$(printf '%s\n' "$_ci" | grep -c .)
    [ "${_ci_n:-0}" -gt 0 ] && printf '[ComponentIntegrity] members=%s\n' "$_ci_n"
    _n=0
    for _id in $_ci; do
        _budget_left || break
        [ "$_n" -ge 16 ] && break
        _j=$(_g "https://${BMC_IP}/redfish/v1/ComponentIntegrity/${_id}")
        [ -n "$_j" ] || continue
        printf '[ComponentIntegrity] %s | type=%s | target=%s | health=%s\n' "$_id" \
            "$(_jget "$_j" ComponentIntegrityType)" \
            "$(_jget "$_j" TargetComponentURI)" \
            "$(printf '%s' "$_j" | grep -oE '"Health"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')"
        _n=$((_n + 1))
    done
fi

# ─── 设备类集合（最重的放最后：PCIeDevices/NetworkAdapters/Drives）──────
#   只对"顶部 chassis"下钻（36 个成员 × 3 集合会把采集拖长）；预算耗尽就自然跳过。
for id in $CH_IDS; do
    _budget_left || break
    case "$id" in
        *Zone*|Self|Chassis_[0-9]*|HGX_Baseboard*|HGX_Chassis_[0-9]*) : ;;
        *) continue ;;
    esac
    walk PCIeDevices     "/redfish/v1/Chassis/${id}/PCIeDevices"     "${id}/" \
         Model PartNumber SerialNumber DeviceType FirmwareVersion
    walk NetworkAdapters "/redfish/v1/Chassis/${id}/NetworkAdapters" "${id}/" \
         Model PartNumber SerialNumber Manufacturer FirmwareVersion
    walk Drives          "/redfish/v1/Chassis/${id}/Drives"          "${id}/" \
         Model PartNumber SerialNumber CapacityBytes MediaType Protocol FirmwareVersion
done

exit 0
