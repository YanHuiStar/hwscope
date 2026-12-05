#!/bin/bash
# =============================================================================
#EN: gpu_baseboard_probe.sh — find out WHICH interface exposes the GPU baseboard serial
#EN:
#EN: Read-only discovery tool (no service stop, no driver unload, no writes to hardware).
#EN: Runs every candidate path in one go and prints a conclusion table:
#EN:   A. HMC Redfish : /Chassis (Zone + Assembly + Oem + Links), /Systems, /Managers
#EN:   B. IPMI FRU    : enumerated devices + RAW read of un-enumerated FRU ids (0..254)
#EN:   C. NVIDIA side : nvsm inventory, nvidia-smi -q board fields, fabricmanager logs
#EN:   D. Post-process: every 13..17-digit candidate is collected and compared with --expect
#EN:
#EN: Usage:
#EN:   sudo bash tools/gpu_baseboard_probe.sh --bmc-ip 10.0.0.5 --bmc-pass '***' [--expect <SN>]
#EN:   sudo bash tools/gpu_baseboard_probe.sh --expect <known-baseboard-SN>   # BMC creds from conf/env
#EN:
#EN: Output: logs/gpu_baseboard_probe/<TS>/ (full raw responses) + a conclusion table on screen.
# =============================================================================
# gpu_baseboard_probe.sh — 找出「哪条接口能读到 GPU 模组底板序列号」
#   只读探测：不停服务、不卸驱动、不写硬件。把候选路径一次跑完并给结论表：
#     A. HMC Redfish：/Chassis（Zone + Assembly + Oem + Links）、/Systems、/Managers
#     B. IPMI FRU：已枚举设备 + **未枚举 FRU id 的 RAW 直读**（0..254）
#     C. NVIDIA 侧：nvsm inventory、nvidia-smi -q 的 board 字段、fabricmanager 日志
#     D. 后处理：把所有 13..17 位数字候选汇总，并与 --expect 比对
#
#   为什么需要它：某些 BMC 的 Redfish Zone 返回全 0、IPMI FRU 也不列底板段，
#   但底板 SN 一定存在于某处（HMC 私有路径 / 未枚举 FRU / nvsm）。逐台机手工试太慢，
#   故做成一条命令，跑完即知「这个平台走哪条路」。
#
#   用法: sudo bash tools/gpu_baseboard_probe.sh --bmc-ip <IP> --bmc-pass '<pw>' [--expect <SN>]
#         （不给 --bmc-ip 时读 conf/hwscope.conf / 环境变量 BMC_IP/BMC_PASS；实际底板 SN 用 --expect 传入，勿写进脚本）
#   输出: logs/gpu_baseboard_probe/<时间戳>/ 下的原始响应 + 终端结论表
# =============================================================================

if [ -f "$(dirname "$0")/../lib/help.sh" ]; then
    . "$(dirname "$0")/../lib/help.sh"
    parse_help "$@"
fi
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ_DIR="$(dirname "$SCRIPT_DIR")"
CONF="${PROJ_DIR}/conf/hwscope.conf"
[ -f "$CONF" ] && . "$CONF" >/dev/null 2>&1 || true

BMC_IP="${BMC_IP:-}"
BMC_USER="${BMC_USER:-admin}"
BMC_PASS="${BMC_PASS:-}"
EXPECT=""
TS=$(date '+%Y%m%d%H%M%S')
OUT=""

while [ $# -gt 0 ]; do
    case "$1" in
        --bmc-ip)   BMC_IP="${2:-}"; shift 2 ;;
        --bmc-user) BMC_USER="${2:-}"; shift 2 ;;
        --bmc-pass) BMC_PASS="${2:-}"; shift 2 ;;
        --expect)   EXPECT="${2:-}"; shift 2 ;;
        --out)      OUT="${2:-}"; shift 2 ;;
        *) shift ;;
    esac
done

OUT="${OUT:-${PROJ_DIR}/logs/gpu_baseboard_probe/${TS}}"
mkdir -p "$OUT" 2>/dev/null || { echo "[ERROR] 无法创建输出目录 $OUT"; exit 1; }
LOG="${OUT}/probe.log"
: > "$LOG"

say() { echo "$@" | tee -a "$LOG"; }
raw() { echo "$@" >> "$LOG"; }          # 只进日志

CAND="${OUT}/candidates.txt"
: > "$CAND"
note_candidate() {   # $1=值 $2=来源
    local v="$1" src="$2"
    printf '%s' "$v" | grep -qE '^[0-9]{13,17}$' || return 0
    printf '%s|%s\n' "$v" "$src" >> "$CAND"
}

say "============================================================"
say "  GPU 模组底板 SN 探测（只读）   $(date '+%F %T')"
say "  项目: ${PROJ_DIR}"
say "  BMC : ${BMC_IP:-（未配置）}   用户: ${BMC_USER}"
say "============================================================"

# ─── A. HMC Redfish ─────────────────────────────────────────────────────
NETRC=""
if [ -n "$BMC_IP" ] && [ -n "$BMC_PASS" ] && command -v curl >/dev/null 2>&1; then
    NETRC=$(mktemp -p /dev/shm 2>/dev/null || mktemp)
    chmod 600 "$NETRC"
    printf 'machine %s login %s password %s\n' "$BMC_IP" "$BMC_USER" "$BMC_PASS" > "$NETRC"
    trap 'rm -f "$NETRC" 2>/dev/null' EXIT INT TERM

    rf() {   # rf <path> <outfile>
        curl -sk --connect-timeout 5 --max-time 30 --netrc-file "$NETRC" \
            "https://${BMC_IP}$1" -o "$2" 2>/dev/null
    }

    say ""
    say "── A. HMC Redfish ─────────────────────────────────────"
    rf "/redfish/v1/Chassis" "${OUT}/rf_chassis_index.json"
    ids=$(tr -d '\\' < "${OUT}/rf_chassis_index.json" 2>/dev/null \
          | grep -oE '/redfish/v1/Chassis/[A-Za-z0-9_.-]+' | sed 's|.*/||' | sort -u)
    if [ -z "$ids" ]; then
        say "  [--] /redfish/v1/Chassis 未枚举到成员（该 BMC 可能只提供 Self 或需要不同凭据）"
    fi
    for id in $ids; do
        f="${OUT}/rf_chassis_${id}.json"
        rf "/redfish/v1/Chassis/${id}" "$f"
        t=$(tr -d '\\' < "$f" 2>/dev/null | grep -oE '"ChassisType":[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4)
        m=$(tr -d '\\' < "$f" 2>/dev/null | grep -oE '"Model":[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4)
        p=$(tr -d '\\' < "$f" 2>/dev/null | grep -oE '"PartNumber":[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4)
        s=$(tr -d '\\' < "$f" 2>/dev/null | grep -oE '"SerialNumber":[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4)
        [ -n "${s:-}" ] && note_candidate "$s" "Redfish Chassis/${id}"
        say "  [${t:-?}] ${id}  SN=${s:-—}  PN=${p:-—}  Model=${m:-—}"
        # 子资源：Assembly（HGX 常把底板 SN 放这里）、Links、Oem
        for sub in Assembly Links Oem; do
            sf="${OUT}/rf_chassis_${id}_${sub}.json"
            rf "/redfish/v1/Chassis/${id}/${sub}" "$sf"
            if [ -s "$sf" ] && ! grep -qE '"error"|Not Found|404' "$sf" 2>/dev/null; then
                say "    ↳ /Chassis/${id}/${sub} 有响应（$(wc -c < "$sf") 字节）"
                while IFS= read -r v; do note_candidate "$v" "Redfish Chassis/${id}/${sub}"; done \
                    < <(tr -d '\\' < "$sf" | grep -oE '"[A-Za-z]*(Serial|Part)[A-Za-z]*":[[:space:]]*"[^"]*"' | cut -d'"' -f4 | sort -u)
            fi
        done
    done

    for coll in Systems Managers Fabrics; do
        rf "/redfish/v1/${coll}" "${OUT}/rf_${coll}_index.json"
        mids=$(tr -d '\\' < "${OUT}/rf_${coll}_index.json" 2>/dev/null \
               | grep -oE "/redfish/v1/${coll}/[A-Za-z0-9_.-]+" | sed 's|.*/||' | sort -u)
        for id in $mids; do
            f="${OUT}/rf_${coll}_${id}.json"
            rf "/redfish/v1/${coll}/${id}" "$f"
            s=$(tr -d '\\' < "$f" 2>/dev/null | grep -oE '"SerialNumber":[[:space:]]*"[^"]*"' | head -1 | cut -d'"' -f4)
            [ -n "${s:-}" ] && note_candidate "$s" "Redfish ${coll}/${id}"
            say "  [${coll}] ${id}  SN=${s:-—}"
        done
    done
fi

# ─── B. IPMI FRU（含未枚举 id 的 RAW 直读）──────────────────────────────
say ""
say "── B. IPMI FRU ────────────────────────────────────────"
if command -v ipmitool >/dev/null 2>&1; then
    ipmitool fru > "${OUT}/ipmi_fru_all.log" 2>&1
    say "  已枚举 FRU 设备：$(grep -c 'FRU Device Description' "${OUT}/ipmi_fru_all.log" 2>/dev/null)"
    grep -E 'FRU Device Description|Board Serial|Board Product|Product Serial' "${OUT}/ipmi_fru_all.log" 2>/dev/null \
        | while IFS= read -r l; do
            say "    $l"
            echo "$l" | grep -qiE 'Serial' && note_candidate "$(echo "$l" | sed 's/^[^:]*:[[:space:]]*//')" "IPMI FRU(枚举)"
        done

    say "  RAW 直读未枚举 FRU id（0..254，仅报能读到的；单条 6s、整体最多 ${FRU_SCAN_BUDGET:-420}s）…"
    hit=0; misses=0; t0=$(date +%s)
    for fid in $(seq 0 254); do
        # 预算法：到点或连续 40 个 id 都读不到就停（多数 BMC 对无效 id 快速报错，不会等满超时）
        [ $(( $(date +%s) - t0 )) -gt "${FRU_SCAN_BUDGET:-420}" ] && { say "  [--] 扫描到时间上限，提前结束"; break; }
        [ "$misses" -ge 40 ] && { say "  [--] 连续 40 个 id 读不到，判定该 BMC 不支持游离 FRU，提前结束"; break; }
        bf="${OUT}/fru_raw_${fid}.bin"
        if timeout 6 ipmitool fru read "$fid" "$bf" >/dev/null 2>&1 && [ -s "$bf" ]; then
            misses=0
            txt=$(strings -n 4 "$bf" 2>/dev/null | tr -d '\r' | head -20)
            # 只在文件里有像标识的串时报告
            if echo "$txt" | grep -qE '[0-9]{6,}|[A-Z]{2,}[0-9]{4,}'; then
                say "    [id ${fid}] $(echo "$txt" | tr '\n' ' ' | cut -c1-100)"
                hit=$((hit + 1))
                while IFS= read -r v; do note_candidate "$v" "IPMI FRU RAW id=${fid}"; done \
                    < <(echo "$txt" | grep -oE '[0-9]{13,17}')
            fi
            :
        else
            misses=$((misses + 1))
        fi
        rm -f "$bf"
    done
    say "  直读命中设备数：${hit}"
else
    say "  [SKIP] 未安装 ipmitool"
fi

# ─── C. NVIDIA 侧 ───────────────────────────────────────────────────────
say ""
say "── C. NVIDIA 侧 ───────────────────────────────────────"
if command -v nvsm >/dev/null 2>&1; then
    nvsm show inventory > "${OUT}/nvsm_inventory.txt" 2>&1
    say "  nvsm show inventory → ${OUT}/nvsm_inventory.txt（$(grep -ciE 'serial' "${OUT}/nvsm_inventory.txt" 2>/dev/null) 行含 Serial）"
    grep -iE 'serial' "${OUT}/nvsm_inventory.txt" 2>/dev/null | head -10 | while IFS= read -r l; do
        say "    $l"
        while IFS= read -r v; do note_candidate "$v" "nvsm inventory"; done < <(echo "$l" | grep -oE '[0-9]{13,17}')
    done
else
    say "  [SKIP] 未安装 nvsm（仅部分认证平台提供）"
fi

if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi -q > "${OUT}/nvidia_smi_q.txt" 2>&1
    say "  nvidia-smi -q → ${OUT}/nvidia_smi_q.txt"
    grep -iE '^( |\t)*(Board Serial|Serial Number|Module ID)' "${OUT}/nvidia_smi_q.txt" 2>/dev/null | sort -u | head -6 | while IFS= read -r l; do
        say "    $l"
        while IFS= read -r v; do note_candidate "$v" "nvidia-smi -q"; done < <(echo "$l" | grep -oE '[0-9]{13,17}')
    done
fi

for lf in /var/log/fabricmanager*.log /var/log/nvidia-fabricmanager*.log; do
    [ -f "$lf" ] || continue
    grep -iE 'baseboard|base board|serial' "$lf" 2>/dev/null | tail -5 | while IFS= read -r l; do
        say "  [$(basename "$lf")] $(echo "$l" | cut -c1-110)"
        while IFS= read -r v; do note_candidate "$v" "fabricmanager 日志"; done < <(echo "$l" | grep -oE '[0-9]{13,17}')
    done
done

# ─── D. 结论 ────────────────────────────────────────────────────────────
say ""
say "── D. 结论 ────────────────────────────────────────────"
if [ ! -s "$CAND" ]; then
    say "  未发现任何 13–17 位数字候选。可能该平台所有标准路径都不暴露底板 SN。"
else
    say "  候选序列号（值 | 来源）："
    sort -u "$CAND" | while IFS='|' read -r v src; do say "    ${v}  ←  ${src}"; done
    if [ -n "$EXPECT" ]; then
        say ""
        if grep -q "^${EXPECT}|" "$CAND"; then
            say "  ✅ 命中期望值 ${EXPECT}，来源："
            grep "^${EXPECT}|" "$CAND" | cut -d'|' -f2- | sort -u | sed 's/^/     /'
        else
            say "  ❌ 未命中期望值 ${EXPECT}（该值不在任何候选里）"
        fi
    fi
fi
say ""
say "完整原始响应：${OUT}/"
say "把上面的结论发我，即可据此确定采集端该走哪条路。"
[ -n "$NETRC" ] && rm -f "$NETRC" 2>/dev/null
