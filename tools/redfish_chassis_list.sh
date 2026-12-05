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
exit 0
