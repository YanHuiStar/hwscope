#!/bin/bash
# =============================================================================
#EN: redfish_system_get.sh — read the host System JSON from Redfish (read-only)
#EN:
#EN: Usage: bash tools/redfish_system_get.sh <BMC_IP> <NETRC_FILE>
#EN:
#EN: Why: different BMC vendors expose different member ids under /redfish/v1/Systems
#EN:   (Dell/AMI: System.Embedded.1; ASRockRack AMD OAM: System_0 + UBB; NVIDIA DGX: Self).
#EN:   A hard-coded /Systems/System.Embedded.1 returns 404 on ASRockRack and DGX BMCs, so
#EN:   redfish_system.log was an error body and the report could not use Redfish BiosVersion /
#EN:   ProcessorSummary / TotalSystemMemoryGiB for the OS-BMC consistency check.
#EN:   This helper enumerates /Systems Members, prefers the member that actually has a
#EN:   non-empty BiosVersion (skip UBB / capability pseudo-members), and falls back to the
#EN:   legacy /Systems/System.Embedded.1 URL if enumeration returns nothing.
#EN:
#EN: Output: the selected ComputerSystem JSON to stdout (read-only GET, no writes).
# =============================================================================
# redfish_system_get.sh — 从 Redfish 取主机 System JSON（只读）
#   用法: bash tools/redfish_system_get.sh <BMC_IP> <NETRC_FILE>
#
#   背景：各厂 /Systems 成员名不同——
#     · Dell/AMI：System.Embedded.1
#     · ASRockRack AMD OAM：System_0（主机）+ UBB（GPU 基板）
#     · NVIDIA DGX：Self
#   原 12_bmc.sh 写死 System.Embedded.1，在 ASRockRack 与 DGX BMC 上 404 → redfish_system.log
#   是错误体，报告端 BMC 一致性校验（BIOS/内存/CPU）拿不到 Redfish 侧数据。
#   本脚本枚举 /Systems 的 Members（只解析 Members 数组，不把 CollectionCapabilities
#   的 Capabilities/ResourceZones 当成员），选有非空 BiosVersion 的成员（避开 UBB），
#   枚举不到时退回旧路径 /Systems/System.Embedded.1（保持原行为）。
# =============================================================================

if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -u

BMC_IP="${1:-}"
NETRC="${2:-}"
if [ -z "$BMC_IP" ] || [ -z "$NETRC" ]; then
    echo "用法: bash tools/redfish_system_get.sh <BMC_IP> <NETRC_FILE>" >&2
    exit 2
fi
command -v curl >/dev/null 2>&1 || exit 0

_graw() { curl -sk --connect-timeout 5 --max-time 30 --netrc-file "$NETRC" "$1" 2>/dev/null; }
_g() { _graw "$1" | tr -d ''; }   # 仅用于解析 Members（去反斜杠转义）；输出给报告用 raw JSON

# 只取 Members 数组里的成员 id（避免 ASRockRack /Systems 响应中 CollectionCapabilities 的
# Capabilities / ResourceZones 等链接被误当成成员）
_members() {
    printf '%s' "$1" | tr -d '\r\n' \
        | sed 's/.*"Members"[[:space:]]*:[[:space:]]*\[//; s/\].*//' \
        | grep -oE '"@odata\.id"[[:space:]]*:[[:space:]]*"/redfish/v1/Systems/[A-Za-z0-9_.-]+"' \
        | sed 's|.*/Systems/||; s|"||g' | sort -u
}

_coll=$(_g "https://${BMC_IP}/redfish/v1/Systems")
_ids=$(_members "$_coll")

_fallback() {
    _graw "https://${BMC_IP}/redfish/v1/Systems/System.Embedded.1"
}

_first_any=""
_first_nonubb=""
_best_bios=""
for _id in $_ids; do
    _j=$(_graw "https://${BMC_IP}/redfish/v1/Systems/${_id}")
    [ -n "$_j" ] || continue
    # 跳过错误体
    case "$_j" in
        *'"error"'*) continue ;;
    esac
    [ -z "$_first_any" ] && _first_any="$_j"
    case "$_id" in
        UBB*|*_UBB) : ;;
        *) [ -z "$_first_nonubb" ] && _first_nonubb="$_j" ;;
    esac
    # 有非空 BiosVersion（不是空串/空格占位）优先
    if printf '%s' "$_j" | grep -qE '"BiosVersion"[[:space:]]*:[[:space:]]*"[^"[:space:]]'; then
        _best_bios="$_j"
        break
    fi
done

if [ -n "$_best_bios" ]; then
    printf '%s\n' "$_best_bios"
elif [ -n "$_first_nonubb" ]; then
    printf '%s\n' "$_first_nonubb"
elif [ -n "$_first_any" ]; then
    printf '%s\n' "$_first_any"
else
    _fallback
fi
exit 0
