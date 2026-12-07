#!/bin/bash
# =============================================================================
#EN: redfish_extra_list.sh — pull the Redfish resources we do NOT already cover
#EN:
#EN: Covers the gaps left by redfish_chassis_list.sh / redfish_fw_list.sh:
#EN:   * /redfish/v1/Systems        — members + SerialNumber / PartNumber / Model
#EN:   * /redfish/v1/Managers       — members + FirmwareVersion / SerialNumber / Model
#EN:   * /redfish/v1/UpdateService  — top level + Oem (some HMCs expose the firmware
#EN:                                   bundle id here; FirmwareInventory has no bundle entry)
#EN:   * per-chassis Assembly / Oem — HGX baseboard serial often hides in Assembly
#EN:
#EN: Read-only, no writes. Output is line based so the report side can grep it:
#EN:   [Systems]  <id> | sn=<..> | pn=<..> | model=<..>
#EN:   [Managers] <id> | fw=<..> | sn=<..> | model=<..>
#EN:   [UpdateService] key=value ...
#EN:   [Assembly] <chassisId>|<memberId>|<model>|<pn>|<sn>     (逐件配对，底板 SN 就在这里)
#EN:   [Chassis/<id>/Oem] key:value ...
#EN:
#EN: Usage: bash tools/redfish_extra_list.sh <BMC_IP> <NETRC_FILE>
# =============================================================================
# redfish_extra_list.sh — 补采 Redfish 里尚未覆盖的资源（Systems / Managers / UpdateService / Assembly）
#   用法: bash redfish_extra_list.sh <BMC_IP> <NETRC_FILE>
#   密码经 netrc 文件传入（调用方 mktemp 600 创建），命令行/ps 不出现密码。
#
#   为什么需要：现有两个工具只覆盖 /Chassis（逐件 SN）与 /UpdateService/FirmwareInventory（逐件固件）。
#   实测 HGX 平台上还有三类值可能藏着我们要的信息，却没采：
#     · /Systems 成员 —— 部分 HMC 把 baseboard 作为独立 System 暴露（含 SerialNumber）
#     · /Managers 成员 —— HMC 自身型号/序列号/固件
#     · /UpdateService 的 Oem 字段 —— 固件包（bundle）标识可能在这里
#     · 每个 Chassis 的 Assembly 子资源 —— 底板序列号常见的落点
#   全程只读，输出按行结构化，报告端可按 [段] 前缀 grep。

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

_g() { curl -sk --connect-timeout 5 --max-time 40 --netrc-file "$NETRC" "$1" 2>/dev/null | tr -d '\\'; }
# 取 JSON 里第一个 key 的字符串值；空则 "-"
_jget() {
    printf '%s' "$1" \
        | grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//' \
        | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
_ids_of() {   # <集合名>  → 成员 id 列表
    printf '%s' "$1" | grep -oE "/redfish/v1/[A-Za-z]+/[A-Za-z0-9_.-]+" | sed 's|.*/||' | sort -u
}

# ─── /Systems ────────────────────────────────────────────────────────────
_sys_all=$(_g "https://${BMC_IP}/redfish/v1/Systems")
for id in $(_ids_of "$_sys_all"); do
    j=$(_g "https://${BMC_IP}/redfish/v1/Systems/${id}")
    [ -n "$j" ] || continue
    printf '[Systems] %s | sn=%s | pn=%s | model=%s\n' \
        "$id" "$(_jget "$j" SerialNumber)" "$(_jget "$j" PartNumber)" "$(_jget "$j" Model)"
done

# ─── /Managers ───────────────────────────────────────────────────────────
_mgr_all=$(_g "https://${BMC_IP}/redfish/v1/Managers")
for id in $(_ids_of "$_mgr_all"); do
    j=$(_g "https://${BMC_IP}/redfish/v1/Managers/${id}")
    [ -n "$j" ] || continue
    printf '[Managers] %s | fw=%s | sn=%s | model=%s\n' \
        "$id" "$(_jget "$j" FirmwareVersion)" "$(_jget "$j" SerialNumber)" "$(_jget "$j" Model)"
done

# ─── /UpdateService（含 Oem：固件包/bundle 标识可能的落点）───────────────
_us=$(_g "https://${BMC_IP}/redfish/v1/UpdateService")
if [ -n "$_us" ]; then
    for k in ServiceEnabled MaxImageSizeBytes MultipartHttpPushUri; do
        v=$(_jget "$_us" "$k"); [ "$v" != "-" ] && printf '[UpdateService] %s=%s\n' "$k" "$v"
    done
    # Oem 段：把里面所有 键:"值" 平铺出来（值可能是版本号/包名）
    printf '%s' "$_us" | grep -oE '"[A-Za-z0-9_]*(Bundle|Firmware|Version|Image)[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*"[^"]*"' \
        | sed 's/[[:space:]]//g' | sort -u | while IFS= read -r kv; do
            printf '[UpdateService/Oem] %s\n' "$kv"
        done
fi

# ─── 每个 Chassis 的 Assembly（逐件配对） / Oem ─────────────────────────
#   **关键**：Assembly 里是「多条装配件记录」，每条各有 Model/PartNumber/SerialNumber。
#   实测 Gigabyte B200 的 HGX_Chassis_0/Assembly 有 3 条：
#     0: P6612-A04              / 699-26612-0000-P00 / SN <示例·模组底板SN>   ← GPU 模组底板（用户核对的正是这个）
#     1: NVIDIA HGX B200 8 GPU  / 935-26287-00A0-000 / SN <示例·系统装配件SN>   ← HGX 系统级装配件
#     2: 全 0 占位
#   所以必须**按记录配对输出**（不能像原来那样把所有 SN/PN 打散 sort -u，配不上对就没法判断哪条是底板）。
#   输出格式：`[Assembly] <chassisId>|<memberId>|<model>|<pn>|<sn>`
_ch=$(_g "https://${BMC_IP}/redfish/v1/Chassis")
for id in $(_ids_of "$_ch"); do
    s=$(_g "https://${BMC_IP}/redfish/v1/Chassis/${id}/Assembly")
    case "$s" in ""|*'"error"'*) ;; *)
        printf '%s' "$s" | tr -s ' ' | sed 's/},{/}\n{/g' | while IFS= read -r rec; do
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
exit 0
