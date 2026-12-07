#!/bin/bash
# =============================================================================
#EN: redfish_discover.sh — ask a BMC "which Redfish resources do you actually support"
#EN:
#EN: Three authoritative sources are pulled (all read-only):
#EN:   1. Service Root  /redfish/v1/          → the list of top-level services/collections
#EN:   2. $metadata     /redfish/v1/$metadata → full CSDL schema (resource types + properties)
#EN:   3. JsonSchemas   /redfish/v1/JsonSchemas (+ each schema Location)
#EN:
#EN: Then every top-level member is probed and its member count is recorded, and the result
#EN: is compared with what HwScope's collectors actually cover, so gaps are explicit instead
#EN: of "we got 0 rows and nobody knows why".
#EN:
#EN: Usage: bash tools/redfish_discover.sh <BMC_IP> <NETRC_FILE> [--out DIR]
#EN: Output: [Root] <name>|<url>|HTTP <code>|members=<n>|<covered|未覆盖>
# =============================================================================
# redfish_discover.sh — 查 BMC"到底支持哪些 Redfish 资源"（只读）
#   用法: bash redfish_discover.sh <BMC_IP> <NETRC_FILE> [--out DIR]
#
#   三个权威来源：
#     ① Service Root  `/redfish/v1/`          —— 顶层服务/集合清单（这台 BMC 支持什么，一眼看全）
#     ② `/$metadata`                          —— 完整 CSDL 架构（资源类型 + 属性 + 导航属性）
#     ③ `/JsonSchemas`（+ 每个 schema 的 Location）—— JSON 架构清单（含厂商私有 AMIxxx）
#
#   然后逐个探测顶层成员：HTTP 码 + 成员数，并与 HwScope 现有采集项对比，输出"已覆盖/未覆盖"。
#   这样"某段采到 0 行"就能立刻分清是**平台不支持（404/空集合）**还是**我们没采**。
#
#   为什么需要：实测两台 AMI BMC 的顶层资源差异很大 —— 一台有 Fabrics/UpdateService.SoftwareInventory，
#   另一台没有；不查 root 就会把"平台没有"误判成"采集失败"。
#
#   限流：仅顶层 + 一层成员计数，不递归（递归爬全树是另一个量级；需要时用 --deep）。
#
#   输出：`[Root] <资源名>|<URL>|HTTP <code>|members=<n>|<覆盖状态>`
# =============================================================================

if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -u

BMC_IP="${1:-}"; NETRC="${2:-}"; OUT="${3:-}"
if [ -z "$BMC_IP" ] || [ -z "$NETRC" ]; then
    echo "用法: bash tools/redfish_discover.sh <BMC_IP> <NETRC_FILE> [--out DIR]" >&2
    exit 2
fi
[ "$OUT" = "--out" ] && OUT="${4:-}"
command -v curl >/dev/null 2>&1 || exit 0

if [ -z "$OUT" ]; then
    OUT="$(cd "$(dirname "$0")/.." && pwd)/logs/redfish_discover/$(date '+%Y%m%d%H%M%S')"
fi
mkdir -p "$OUT" 2>/dev/null || exit 1

_g() { curl -sk --connect-timeout 5 --max-time 30 --netrc-file "$NETRC" "$1" 2>/dev/null | sed 's|\\/|/|g'; }
_code() { curl -sk --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' --netrc-file "$NETRC" "$1" 2>/dev/null; }

printf '# Redfish 能力清单（只读探测）\n# BMC: %s\n# 时间: %s\n\n' "$BMC_IP" "$(date '+%Y-%m-%d %H:%M:%S')"

# ─── ① Service Root：顶层成员 ───────────────────────────────────────────
_root=$(_g "https://${BMC_IP}/redfish/v1/")
printf '%s' "$_root" > "${OUT}/service_root.json"
printf '## Service Root 顶层资源\n'
# 形如 "Chassis":{"@odata.id":"/redfish/v1/Chassis"}
printf '%s' "$_root" | grep -oE '"[A-Za-z][A-Za-z0-9_]+":\{"@odata.id":"/redfish/v1/[^"]*"' \
    | sed 's/^"//; s/":{.*id":"/|/' | sed 's/"$//' | sort -u | while IFS='|' read -r name url; do
    [ -z "${name:-}" ] && continue
    body=$(_g "https://${BMC_IP}${url}")
    cnt=$(printf '%s' "$body" | grep -oE '/redfish/v1/[A-Za-z0-9_]+/[A-Za-z0-9_.-]+' | sed 's|.*/||' | sort -u | wc -l)
    http=$(_code "https://${BMC_IP}${url}")
    # 覆盖状态：HwScope 12_bmc 实际采集的资源
    case "$name" in
        Chassis|Systems|Managers|UpdateService|Fabrics) cov="已采集" ;;
        JsonSchemas|Registries)                         cov="内置（供解析/诊断，非数据项）" ;;
        *)                                              cov="未采集" ;;
    esac
    printf '[Root] %s|%s|HTTP %s|members=%s|%s\n' "$name" "$url" "$http" "$cnt" "$cov"
done

# ─── ② $metadata（CSDL）──────────────────────────────────────────────────
printf '\n## 元数据 / 架构\n'
_meta_code=$(_code "https://${BMC_IP}/redfish/v1/\$metadata")
_g "https://${BMC_IP}/redfish/v1/\$metadata" > "${OUT}/metadata.xml"
printf '[Meta] $metadata|HTTP %s|%s 字节|%s 个 EntityType\n' "$_meta_code" \
    "$(stat -c%s "${OUT}/metadata.xml" 2>/dev/null || echo 0)" \
    "$(grep -o 'EntityType Name=' "${OUT}/metadata.xml" 2>/dev/null | wc -l)"

# ─── ③ JsonSchemas ──────────────────────────────────────────────────────
_js=$(_g "https://${BMC_IP}/redfish/v1/JsonSchemas")
printf '%s' "$_js" > "${OUT}/jsonschemas.json"
_jsn=$(printf '%s' "$_js" | grep -oE '/JsonSchemas/[A-Za-z0-9._-]+' | sed 's|.*/||' | sort -u)
printf '[JsonSchemas] 共 %s 个\n' "$(printf '%s\n' "$_jsn" | grep -c .)"
printf '%s\n' "$_jsn" | sed 's/^/  /'

# ─── ④ 成员级探测（可选：--out 目录里留全量响应）─────────────────────────
for res in Chassis Systems Managers UpdateService Fabrics; do
    _c=$(_code "https://${BMC_IP}/redfish/v1/${res}")
    [ "$_c" = "200" ] || { printf '\n## %s 不可用（HTTP %s）\n' "$res" "$_c"; continue; }
    _b=$(_g "https://${BMC_IP}/redfish/v1/${res}")
    printf '%s' "$_b" > "${OUT}/${res}.json"
    _ids=$(printf '%s' "$_b" | grep -oE "/redfish/v1/${res}/[A-Za-z0-9_.-]+" | sed "s|.*/${res}/||" | sort -u)
    printf '\n## %s 成员（%s 个）\n' "$res" "$(printf '%s\n' "$_ids" | grep -c .)"
    for id in $_ids; do
        printf '%s\n' "  - ${id}"
    done
done

printf '\n原始响应已保存：%s\n' "$OUT"
exit 0
