#!/bin/bash
# =============================================================================
#EN: redfish_chassis_list.sh — enumerate Redfish /Chassis inventory, print "Id|Type|Model|PN|SN" lines
#EN:
#EN: Internal helper used by the collection modules (not usually run by hand).
#EN:
#EN: Usage:
#EN:   bash tools/redfish_chassis_list.sh <BMC_IP> <NETRC_FILE>
#EN:
#EN: Why: on HGX platforms (B200/B300) the GPU baseboard ("模组底板") is NOT on the host
#EN:   PCIe tree and its IPMI FRU (GPU_MB_FRU) is often an empty 256-byte EEPROM. The only
#EN:   place holding its serial/part number is the HMC's Redfish Chassis tree, where the
#EN:   baseboard shows up as ChassisType=Zone (e.g. HGX_Chassis_0) and the GPU modules /
#EN:   ConnectX cards / HMC as ChassisType=Component.
#EN:
#EN: Output: one line per chassis member, pipe-separated, empty fields kept as "-":
#EN:   HGX_Chassis_0|Zone|NVIDIA HGX B300 NVL8, CX8, AC|935-26287-0070-000|<serial>
#EN:
#EN: Related: modules/12_bmc.sh collects it, report section 40 renders the table.
# =============================================================================
# redfish_chassis_list.sh — 枚举 Redfish /Chassis，输出「Id|类型|型号|P/N|SN」行
#   用法: bash redfish_chassis_list.sh <BMC_IP> <NETRC_FILE>
#   密码经 netrc 文件传入（调用方 mktemp 600 创建），命令行/ps 不出现密码
#
#   为什么需要：HGX 平台（B200/B300）的**模组底板**不在主机 PCIe 上，其 IPMI FRU
#   （GPU_MB_FRU）在部分机器上是 256 字节全 0 的空 EEPROM（实测 B300：`Unknown FRU
#   header version 0x00`，二进制 256B 无内容），主机侧拿不到序列号；唯一有该值的
#   地方是 HMC 的 Redfish Chassis 树——底板以 ChassisType=Zone 出现（如 HGX_Chassis_0），
#   各 GPU 模组 / ConnectX 卡 / HMC 以 ChassisType=Component 出现。
#
#   输出：每个成员一行，竖线分隔，空字段写 "-"（
#     HGX_Chassis_0|Zone|NVIDIA HGX B300 NVL8, CX8, AC|935-26287-0070-000|<序列号>
#
#   调用方：modules/12_bmc.sh；报告端：report/sections/40_network_bmc.sh
# =============================================================================

if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -u

BMC_IP="${1:-}"
NETRC="${2:-}"
if [ -z "$BMC_IP" ] || [ -z "$NETRC" ]; then
    echo "用法: bash tools/redfish_chassis_list.sh <BMC_IP> <NETRC_FILE>" >&2
    exit 2
fi
command -v curl >/dev/null 2>&1 || exit 0

_g() { curl -sk --connect-timeout 5 --max-time 40 --netrc-file "$NETRC" "$1" 2>/dev/null; }
# v1.67.34：带 HTTP 码的 GET（输出体写文件，码打印）——注意不能把 /dev/null 当参数传 curl
_gcode() { curl -sk -o "$2" -w '%{http_code}' --connect-timeout 5 --max-time 40 --netrc-file "$NETRC" "$1" 2>/dev/null; }
# 取得 JSON 中某个 key 的字符串值（首个），空则输出 "-"
_jget() {
    printf '%s' "$1" \
        | tr -d '\\' \
        | grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' \
        | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

_root=$(_g "https://${BMC_IP}/redfish/v1/Chassis" | tr -d '\\')
[ -n "$_root" ] || exit 0

_ids=$(printf '%s' "$_root" | grep -oE '"@odata.id"[[:space:]]*:[[:space:]]*"/redfish/v1/Chassis/[A-Za-z0-9_.-]+"' \
        | sed 's|.*/Chassis/||; s|"$||' | sort -u)
[ -n "$_ids" ] || exit 0

for _id in $_ids; do
    _j=$(_g "https://${BMC_IP}/redfish/v1/Chassis/${_id}")
    [ -n "$_j" ] || continue
    _ty=$(_jget "$_j" ChassisType)
    _mn=$(_jget "$_j" Model)
    _pn=$(_jget "$_j" PartNumber)
    _sn=$(_jget "$_j" SerialNumber)
    printf '%s|%s|%s|%s|%s\n' "$_id" "${_ty:--}" "${_mn:--}" "${_pn:--}" "${_sn:--}"
done

# ── v1.67.34：HMC（HGX_BMC_*）不一定出现在 /Chassis 集合里 ────────────────────
#   实测 Supermicro HGX H100：集合只有 机箱 / NVMe 背板 / UBB_1，**没有** HGX_BMC_0，
#   但同一次采集的 FirmwareInventory 里有 HGX_FW_BMC_0（HMC 在位）。只枚举集合就会漏。
#   这里做三件事：① 按常见 id 直查 ② 查固件清单确认在位 ③ 把每次尝试写进注释行供复盘。
if ! printf '%s\n' "$_ids" | grep -qiE '(^|[^A-Za-z])H?BMC|HMC'; then
    _tmpf="/tmp/.hwscope_hmc_probe.$$"
    for _hid in HGX_BMC_0 HGX_BMC_1 HMC_0 MGX_BMC_0; do
        _code=$(_gcode "https://${BMC_IP}/redfish/v1/Chassis/${_hid}" "$_tmpf")
        echo "# hmc-probe: GET /redfish/v1/Chassis/${_hid} → http=${_code:-000}"
        if [ "${_code:-000}" = "200" ] && [ -s "$_tmpf" ]; then
            _j=$(cat "$_tmpf")
            _ty=$(_jget "$_j" ChassisType); _mn=$(_jget "$_j" Model)
            _pn=$(_jget "$_j" PartNumber); _sn=$(_jget "$_j" SerialNumber)
            printf '%s|%s|%s|%s|%s\n' "$_hid" "${_ty:-Component}" "${_mn:--}" "${_pn:--}" "${_sn:--}"
            echo "# hmc-probe: 直查命中，HMC 型号=${_mn:--} SN=${_sn:--}"
            break
        fi
    done
    _fw=$(_g "https://${BMC_IP}/redfish/v1/UpdateService/FirmwareInventory")
    if printf '%s' "$_fw" | grep -q 'HGX_FW_BMC_0'; then
        echo "# hmc-probe: FirmwareInventory 含 HGX_FW_BMC_0 → HMC 在位（SN 可能未暴露）"
        # v1.67.35：HMC 固件版本可从该条目直接读到（实测 Supermicro HGX H100：HGX-22.10-1-rc67）
        _hd=$(_g "https://${BMC_IP}/redfish/v1/UpdateService/FirmwareInventory/HGX_FW_BMC_0")
        _hv=$(_jget "$_hd" Version)
        [ -n "${_hv:-}" ] && echo "# hmc-probe: HMC 固件版本 ${_hv}"
    else
        echo "# hmc-probe: FirmwareInventory 未见 HGX_FW_BMC_0"
    fi
    rm -f "$_tmpf" 2>/dev/null
else
    echo "# hmc-probe: Chassis 集合已含 BMC/HMC 成员，无需直查"
    # v1.67.41：集合里有成员也要取 HMC 固件版本（原来这一支不查固件清单，导致在位机型缺版本）
    _fw=$(_g "https://${BMC_IP}/redfish/v1/UpdateService/FirmwareInventory")
    if printf '%s' "$_fw" | grep -q 'HGX_FW_BMC_0'; then
        echo "# hmc-probe: FirmwareInventory 含 HGX_FW_BMC_0 → HMC 在位（SN 可能未暴露）"
        _hd=$(_g "https://${BMC_IP}/redfish/v1/UpdateService/FirmwareInventory/HGX_FW_BMC_0")
        _hv=$(_jget "$_hd" Version)
        [ -n "${_hv:-}" ] && echo "# hmc-probe: HMC 固件版本 ${_hv}"
    fi
fi
exit 0
