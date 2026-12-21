#!/bin/bash
# =============================================================================
#EN: ami_bmc_api.sh — read HGX firmware list / GPU baseboard info from AMI MegaRAC BMC web API
#EN:
#EN: Many AMI MegaRAC BMCs (e.g. ASUS ESC N8-E11) do NOT expose the HGX baseboard/HMC data
#EN: through standard Redfish (Chassis has only Self; FirmwareInventory only BIOS/BMC/CPLD),
#EN: but their web UI backend API does:
#EN:   GET /api/host_inventory/deltanext_fw_info   -> HGX_FW_BMC_0 (HMC) / HGX_FW_NVSwitch_* /
#EN:                                                    HGX_FW_GPU_SXM_* / ERoT / Retimer / InfoROM
#EN:   GET /api/host_inventory/gpubaseboard_info    -> Product/Board FRU Assembly ModelName
#EN:                                                    (e.g. NVIDIA HGX H100 8-GPU / P5612-B00)
#EN: Auth: POST /api/session (username/password form) -> cookie + CSRFToken; GET with X-CSRFTOKEN.
#EN:
#EN: Usage: bash tools/ami_bmc_api.sh <BMC_IP> <NETRC_FILE> <OUT_DIR>
#EN:   NETRC_FILE: curl netrc file (`machine <IP> login <USER> password <PASS>`) — password must
#EN:   NOT be on the command line (same convention as tools/redfish_*.sh).
#EN: Output (only when the API answered with data):
#EN:   <OUT_DIR>/ami_fw_versions.log    lines `NAME=Version` (HGX_FW_* / HGX_InfoROM_*)
#EN:   <OUT_DIR>/ami_gpubaseboard.log   lines `FRU-Assembly-Name|ModelName`
#EN:   <OUT_DIR>/ami_*.json             raw responses (traceability)
#EN: Read-only: no writes to BMC, only session create/delete + GET.
# =============================================================================
# ami_bmc_api.sh — 从 AMI MegaRAC BMC 的网页后端 API 读 HGX 固件清单 / 模组底板型号
#   背景（实测 ASUS ESC N8-E11，H100×8）：Redfish 不暴露 HGX 资源（Chassis 只有 Self，
#   FirmwareInventory 只有 BIOS/BMCImage1/BMCImage2/CPLD），但 BMC 自己的 Web UI 用的是
#   /api/host_inventory/* 私有接口，里面就有 HMC 提供的 HGX 固件清单和模组底板 FRU Assembly。
#   登录：POST /api/session（form 表单，返回 QSESSIONID cookie + CSRFToken）；后续 GET 需同时
#   带 cookie 和 `X-CSRFTOKEN` 头（缺头会返回 {"error":"Invalid Authentication"}）。
#   用法: bash tools/ami_bmc_api.sh <BMC_IP> <NETRC_FILE> <OUT_DIR>
#     NETRC_FILE 与 tools/redfish_*.sh 同约定（curl --netrc-file 格式，密码不上命令行）。
#   产物（仅在有数据时写）：ami_fw_versions.log（NAME=Version）、ami_gpubaseboard.log
#     （FRU 名|ModelName）、ami_*.json（原始响应）。纯只读：只建/删会话 + GET。
# =============================================================================

if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -uo pipefail

IP="${1:-}"
NETRC="${2:-}"
OUT="${3:-}"
if [ -z "$IP" ] || [ -z "$NETRC" ] || [ -z "$OUT" ]; then
    echo "Usage: $0 <BMC_IP> <NETRC_FILE> <OUT_DIR>"
    exit 1
fi
if ! command -v curl >/dev/null 2>&1; then
    echo "[SKIP] curl not found — AMI API skipped"
    exit 0
fi
if [ ! -r "$NETRC" ]; then
    echo "[SKIP] netrc file not readable: $NETRC"
    exit 0
fi
mkdir -p "$OUT" 2>/dev/null || { echo "[ERROR] cannot create $OUT"; exit 1; }

# 从 netrc 取账号密码（不打印、不进命令行参数以外的可见位置）
_login=$(awk -v ip="$IP" '$1=="machine" && $2==ip { for (i=3;i<=NF;i++) if ($i=="login") { l=$(i+1) } } END { print l }' "$NETRC" 2>/dev/null)
_pass=$(awk -v ip="$IP" '$1=="machine" && $2==ip { for (i=3;i<=NF;i++) if ($i=="password") { p=$(i+1) } } END { print p }' "$NETRC" 2>/dev/null)
if [ -z "${_login:-}" ]; then
    echo "[SKIP] no login for $IP in netrc — AMI API skipped"
    exit 0
fi

CJ=$(mktemp -p /dev/shm 2>/dev/null || mktemp)
chmod 600 "$CJ" 2>/dev/null || true
trap 'rm -f "$CJ" 2>/dev/null' EXIT INT TERM

_login_json=$(curl -sk --connect-timeout 5 --max-time 15 -c "$CJ" \
    -X POST "https://${IP}/api/session" \
    --data-urlencode "username=${_login}" --data-urlencode "password=${_pass}" 2>/dev/null)
TOK=$(printf '%s' "$_login_json" | grep -oE '"CSRFToken"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"CSRFToken"[[:space:]]*:[[:space:]]*"//; s/"$//')
if [ -z "${TOK:-}" ]; then
    echo "[INFO] AMI Web API unavailable (login failed / not an AMI BMC) — skipped"
    exit 0
fi

ami_get() {   # $1=path $2=outfile  → 0=有内容且非 error
    : > "$2"
    curl -sk --connect-timeout 5 --max-time 20 -b "$CJ" -H "X-CSRFTOKEN: ${TOK}" \
        "https://${IP}$1" -o "$2" 2>/dev/null
    [ -s "$2" ] || return 1
    # AMI 出错时会返回 {"error": ...} / {"code": ...} —— 不能当数据
    if head -c 200 "$2" | grep -qE '^[[:space:]]*\{[[:space:]]*"error"'; then return 1; fi
    return 0
}

_logout() {
    curl -sk --connect-timeout 3 --max-time 5 -b "$CJ" -H "X-CSRFTOKEN: ${TOK}" \
        -X DELETE "https://${IP}/api/session" >/dev/null 2>&1 || true
}

# ── 1) HGX 固件清单（HMC / NVSwitch / ERoT / Retimer / InfoROM） ──
FW_JSON="${OUT}/ami_deltanext_fw_info.json"
if ami_get "/api/host_inventory/deltanext_fw_info" "$FW_JSON"; then
    _fw_txt=$(awk '{
        n = split($0, objs, /}[ ]*,[ ]*{/)
        for (i = 1; i <= n; i++) {
            name = ""; ver = ""
            if (match(objs[i], /"Name"[ ]*:[ ]*"[^"]*"/)) {
                t = substr(objs[i], RSTART, RLENGTH); sub(/.*"[ ]*:[ ]*"/, "", t); sub(/"$/, "", t); name = t
            }
            if (match(objs[i], /"Version"[ ]*:[ ]*"[^"]*"/)) {
                t = substr(objs[i], RSTART, RLENGTH); sub(/.*"[ ]*:[ ]*"/, "", t); sub(/"$/, "", t); ver = t
            }
            if (name != "" && ver != "") printf "%s=%s\n", name, ver
        }
    }' "$FW_JSON" | sort -t= -k1,1)
    _fw_n=$(printf '%s\n' "$_fw_txt" | grep -c . 2>/dev/null || true)
    if [ "${_fw_n:-0}" -gt 0 ] 2>/dev/null; then
        {
            echo "# HwScope — AMI BMC Web API: /api/host_inventory/deltanext_fw_info (HGX firmware inventory)"
            echo "# Entries: ${_fw_n}   Format: NAME=Version"
            printf '%s\n' "$_fw_txt"
        } > "${OUT}/ami_fw_versions.log"
        echo "[AMI] HGX 固件清单 ${_fw_n} 条 → ami_fw_versions.log"
    else
        rm -f "$FW_JSON" "${OUT}/ami_fw_versions.log" 2>/dev/null
    fi
else
    rm -f "$FW_JSON" 2>/dev/null
fi

# ── 2) 模组底板 FRU Assembly（型号 / 部件号） ──
GB_JSON="${OUT}/ami_gpubaseboard_info.json"
if ami_get "/api/host_inventory/gpubaseboard_info" "$GB_JSON"; then
    _gb_txt=$(awk '{
        n = split($0, objs, /}[ ]*,[ ]*{/)
        for (i = 1; i <= n; i++) {
            name = ""; model = ""
            if (match(objs[i], /"Name"[ ]*:[ ]*"[^"]*"/)) {
                t = substr(objs[i], RSTART, RLENGTH); sub(/.*"[ ]*:[ ]*"/, "", t); sub(/"$/, "", t); name = t
            }
            if (match(objs[i], /"ModelName"[ ]*:[ ]*"[^"]*"/)) {
                t = substr(objs[i], RSTART, RLENGTH); sub(/.*"[ ]*:[ ]*"/, "", t); sub(/"$/, "", t); model = t
            }
            if (name != "") printf "%s|%s\n", name, model
        }
    }' "$GB_JSON")
    _gb_n=$(printf '%s\n' "$_gb_txt" | grep -c . 2>/dev/null || true)
    if [ "${_gb_n:-0}" -gt 0 ] 2>/dev/null; then
        {
            echo "# HwScope — AMI BMC Web API: /api/host_inventory/gpubaseboard_info (GPU baseboard FRU Assembly)"
            echo "# Entries: ${_gb_n}   Format: Assembly-Name|ModelName"
            printf '%s\n' "$_gb_txt"
        } > "${OUT}/ami_gpubaseboard.log"
        echo "[AMI] 模组底板信息 ${_gb_n} 条 → ami_gpubaseboard.log"
    else
        rm -f "$GB_JSON" "${OUT}/ami_gpubaseboard.log" 2>/dev/null
    fi
else
    rm -f "$GB_JSON" 2>/dev/null
fi

_logout
exit 0
