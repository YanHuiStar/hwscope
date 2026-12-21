#!/bin/bash
# =============================================================================
#EN: redfish_fw_list.sh — collect firmware versions over Redfish, print "name=version" lines
#EN:
#EN: Internal helper used by the collection modules (not usually run by hand).
#EN:
#EN: Usage:
#EN:   bash tools/redfish_fw_list.sh <BMC_IP> <NETRC_FILE>
#EN:
#EN:   The password is passed through a netrc file created by the caller with mode 600, so
#EN:   it never appears on the command line or in `ps` output.
#EN:
#EN: Why a separate script:
#EN:   Vendors expose firmware at different Redfish paths, so collection is layered and
#EN:   "whatever can be read wins":
#EN:     - Dell / AMI: /UpdateService/FirmwareInventory enumerates BIOS/BMC/CPLD/PSU
#EN:     - NVIDIA DGX (Redfish UpdateService v1_5_0): that collection returns 404; the
#EN:       versions live in /Managers/Self FirmwareVersion and /Systems/Self BiosVersion
#EN:   Only when every path fails does it print nothing, which makes the report hide the row.
#EN:
#EN: Related: report section 80_fw_power_bmc_verify renders the collected values.
#EN:
# redfish_fw_list.sh — 从 Redfish 收集固件版本，输出「名字=版本」行
#   用法: bash redfish_fw_list.sh <BMC_IP> <NETRC_FILE>
#   密码经 netrc 文件传入（调用方用 mktemp 600 创建，命令行/ps 不出现密码）
#
#   为什么要这份脚本：各厂 Redfish 暴露固件的路径不一样——
#     · Dell/AMI：/UpdateService/FirmwareInventory 有集合，可枚举 BIOS/BMC/CPLD/PSU
#     · **NVIDIA DGX（实测 22.90，Redfish UpdateService v1_5_0）：该集合 404**，
#       版本在 /Managers/Self 的 FirmwareVersion（完整号 0.18.3，比 ipmitool 的 0.18 全）
#       与 /Systems/Self 的 BiosVersion（1.13）
#   故按「能取到哪个就取哪个」分层收集，全部失败才输出空（报告端据此隐藏该行）。
# =============================================================================

# 统一帮助（默认英文；`-h zh` / `--help=zh` / HWSCOPE_LANG=zh 切中文）——实现见 lib/help.sh
if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -u
# v1.60.1：补 -h/--help —— 原来 `-h` 会被当成 BMC_IP 传下去，只在 stderr 打一行用法就退出 1，
#   与其它 tools 脚本（source common.sh + parse_help）不一致。
case "${1:-}" in
    -h|--help|--help=*|-help) parse_help "$@" ;;
esac
IP="${1:-}"; NETRC="${2:-}"
[ -n "$IP" ] && [ -n "$NETRC" ] || { echo "用法: $0 <BMC_IP> <NETRC_FILE>" >&2; exit 1; }

_g() { curl -sk --connect-timeout 5 --max-time 30 --netrc-file "$NETRC" "https://$IP$1" 2>/dev/null; }
_jget() { _g "$1" | grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed "s|.*:[[:space:]]*\"||; s|\"$||"; }

# ① UpdateService/FirmwareInventory（Dell/AMI 有，DGX 无）
# v1.66.11：先把 JSON 里转义的斜杠 \/ 还原成 / ——
#   实测 HGX 平台（ASUS）的 BMC 返回的是 "\/redfish\/v1\/..."，
#   原正则要求 FirmwareInventory/ 直接跟名字，于是 0 条（该 BMC 实际有 50 条，含 HGX_FW_NVSwitch_*）。
_inv=$(_g "/redfish/v1/UpdateService/FirmwareInventory" | tr -d '\\')
_ids=$(printf '%s' "$_inv" | grep -oE '"@odata.id":"[^"]*FirmwareInventory/[^"]*"' | sed 's|.*FirmwareInventory/||; s|"||')
if [ -n "$_ids" ]; then
    for _m in $_ids; do
        _j=$(_g "/redfish/v1/UpdateService/FirmwareInventory/$_m")
        _n=$(printf '%s' "$_j" | grep -oE '"Name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's|.*:[[:space:]]*"||; s|"$||')
        _v=$(printf '%s' "$_j" | grep -oE '"Version"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's|.*:[[:space:]]*"||; s|"$||')
        # v1.66.11：键用 Id 而非 Name —— HGX 平台（ASUS B300）上所有 HGX 组件的 Name 都是 "Software Inventory"，
        [ -n "${_v:-}" ] && printf '%s=%s
' "$_m" "$_v"
    done
fi

# ② Managers → FirmwareVersion（BMC 固件；DGX 给完整号 0.18.3）
for _mid in $( _g "/redfish/v1/Managers" | tr -d '\\' | grep -oE '"@odata.id":"/redfish/v1/Managers/[^"]*"' | sed 's|.*Managers/||; s|"||' ); do
    _v=$(_jget "/redfish/v1/Managers/$_mid" "FirmwareVersion")
    [ -n "$_v" ] && { printf 'BMC Firmware=%s\n' "$_v"; break; }
done

# ③ Systems → BiosVersion（DGX 系统成员是 Self；部分厂是 System.Embedded.1 / 1）
for _sid in $( _g "/redfish/v1/Systems" | grep -oE '"@odata.id":"/redfish/v1/Systems/[^"]*"' | sed 's|.*Systems/||; s|"||' ); do
    case "$_sid" in Capabilities) continue ;; esac
    _v=$(_jget "/redfish/v1/Systems/$_sid" "BiosVersion")
    [ -n "$_v" ] && { printf 'System BIOS=%s\n' "$_v"; break; }
done

# ④ Chassis/*/Power → PowerSupplies[].FirmwareVersion（有则给，无则跳过）
for _cid in $( _g "/redfish/v1/Chassis" | grep -oE '"@odata.id":"/redfish/v1/Chassis/[^"]*"' | sed 's|.*Chassis/||; s|"||' ); do
    _pw=$(_g "/redfish/v1/Chassis/$_cid/Power")
    _pv=$(printf '%s' "$_pw" | grep -oE '"FirmwareVersion"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's|.*:[[:space:]]*"||; s|"$||')
    [ -n "${_pv:-}" ] && { printf 'PSU Firmware=%s\n' "$_pv"; break; }
done
exit 0
