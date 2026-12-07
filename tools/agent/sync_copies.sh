#!/bin/bash
# =============================================================================
#EN: sync_copies.sh — copy the current working tree to other local copies (no network)
#EN:
#EN: Why: the repo is often ahead of the copies people actually run (e.g. the
#EN:   Desktop copy, or an unpacked release dir). Running from a stale copy means
#EN:   collecting with old code — exactly what happened when a run used v1.67.14
#EN:   while the repo was already at v1.67.21. This tool syncs files directly
#EN:   (robocopy / rsync / cp) and verifies the version afterwards.
#EN:
#EN: It does NOT replace git: no history, no branches — just files.
#EN:
#EN: Usage:
#EN:   bash tools/agent/sync_copies.sh --auto                  # probe Desktop / Downloads copies
#EN:   bash tools/agent/sync_copies.sh --to <dir> [--to <dir2> ...]
#EN:   bash tools/agent/sync_copies.sh --to <dir> --dry-run   # show plan only
#EN:   bash tools/agent/sync_copies.sh --verify-only --to <dir>
#EN:
#EN: Env: HWSCOPE_SYNC_TARGETS="dir1;dir2"  (same as repeated --to)
# =============================================================================
# sync_copies.sh — 把当前工作树同步到本地其它副本（免网络：robocopy/rsync/cp）
#   场景：仓库常比"实际在跑的副本"新（桌面副本、解包出来的发行目录）。用旧副本采集
#   就会跑旧代码 —— 实测过一次：仓库 v1.67.21，桌面副本还停在 v1.67.14。
#   本工具直接同步文件并校验版本，**不替代 git**（不带历史/分支）。
#
#   用法:
#     bash tools/agent/sync_copies.sh --auto                 # 自动探测桌面/下载目录里的副本
#     bash tools/agent/sync_copies.sh --to <dir> [...]       # 指定目标（可多次）
#     bash tools/agent/sync_copies.sh --to <dir> --dry-run   # 只看计划，不动文件
#     bash tools/agent/sync_copies.sh --verify-only --to <dir>
#   环境变量: HWSCOPE_SYNC_TARGETS="dir1;dir2"（等价于多次 --to）
#
#   排除：.git / output / logs / *.tgz / AGENT_STATE.md（副本不需要采集产物、历史与单机状态文件）
#   说明：.ps1 的 BOM 与 .bat 的 CRLF 在仓库里本就正确，按字节拷贝不会破坏。
# =============================================================================

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "${SCRIPT_DIR}/../.." && pwd)"

TARGETS=()
AUTO=0; DRY=0; VERIFY_ONLY=0

while [ $# -gt 0 ]; do
    case "$1" in
        --to)       [ -n "${2:-}" ] || { echo "--to 需要目录"; exit 2; }; TARGETS+=("$2"); shift 2 ;;
        --auto)     AUTO=1; shift ;;
        --dry-run)  DRY=1; shift ;;
        --verify-only) VERIFY_ONLY=1; shift ;;
        -h|--help)
            sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^#\{1,2\}EN: \{0,1\}//; s/^# //'
            exit 0 ;;
        *) echo "未知参数: $1"; exit 2 ;;
    esac
done

# ── 自动探测：桌面副本 + 下载目录里解包出来的发行副本 ──────────────────
if [ "$AUTO" -eq 1 ]; then
    _up="${USERPROFILE:-$HOME}"
    _up_msys=$(printf '%s' "$_up" | sed 's|\\|/|g')
    for cand in "${_up_msys}/Desktop/hwscope" "${_up_msys}/Desktop/hwscope-"*; do
        [ -f "${cand}/hwscope.sh" ] && [ "$(cd "$cand" 2>/dev/null && pwd)" != "$SRC" ] && TARGETS+=("$cand")
    done
    for cand in "${_up_msys}/Downloads/"*"/hwscope-"* "${_up_msys}/Downloads/hwscope-"*; do
        [ -f "${cand}/hwscope.sh" ] && TARGETS+=("$cand")
    done
fi

[ -n "${HWSCOPE_SYNC_TARGETS:-}" ] && {
    IFS=';' read -r -a _env_t <<< "$HWSCOPE_SYNC_TARGETS"
    for t in "${_env_t[@]}"; do [ -n "$t" ] && TARGETS+=("$t"); done
}

if [ "${#TARGETS[@]}" -eq 0 ]; then
    echo "[ERROR] 没有目标目录。用 --to <dir> 指定，或 --auto 自动探测。"
    exit 2
fi

SRC_VER=$(grep -m1 'HWSCOPE_VERSION=' "${SRC}/hwscope.sh" 2>/dev/null | sed 's/.*"\(v[0-9.]*\)".*/\1/')
echo "源: ${SRC}  版本 ${SRC_VER:-?}"

_copy() {   # $1=目标
    local dst="$1"
    if command -v robocopy >/dev/null 2>&1 && [ "$ENV_NAME_IS_MSYS" = "1" ]; then
        robocopy "$(_win "$SRC")" "$(_win "$dst")" /E /NFL /NDL /NJH /NJS \
            /XD ".git" "output" "logs" /XF "*.tgz" "AGENT_STATE.md" >/dev/null 2>&1
    elif command -v rsync >/dev/null 2>&1; then
        rsync -a --delete-after \
              --exclude '.git' --exclude 'output' --exclude 'logs' --exclude '*.tgz' --exclude 'AGENT_STATE.md' \
              "${SRC}/" "${dst}/"
    else
        ( cd "${SRC}" && tar cf - --exclude=.git --exclude=output --exclude=logs --exclude='*.tgz' --exclude=AGENT_STATE.md . ) \
            | ( mkdir -p "${dst}" && cd "${dst}" && tar xf - )
    fi
}
_win() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) ENV_NAME_IS_MSYS=1 ;; *) ENV_NAME_IS_MSYS=0 ;; esac

RC_ALL=0
for t in "${TARGETS[@]}"; do
    echo "──────────────────────────────────────────────"
    echo "目标: $t"
    if [ ! -d "$t" ]; then
        echo "  [WARN] 目录不存在，将创建"
        [ "$DRY" -eq 1 ] && { echo "  (dry-run) 跳过"; continue; }
        mkdir -p "$t"
    fi
    # 版本对比（同步前）
    tver=$(grep -m1 'HWSCOPE_VERSION=' "$t/hwscope.sh" 2>/dev/null | sed 's/.*"\(v[0-9.]*\)".*/\1/')
    echo "  同步前版本: ${tver:-（无）}  → 目标版本: ${SRC_VER:-?}"
    [ "${tver:-}" = "${SRC_VER:-}" ] && echo "  已是最新，跳过复制" && continue

    if [ "$DRY" -eq 1 ]; then
        echo "  (dry-run) 将执行文件同步（排除 .git/output/logs/*.tgz）"
        continue
    fi
    _copy "$t"
    nver=$(grep -m1 'HWSCOPE_VERSION=' "$t/hwscope.sh" 2>/dev/null | sed 's/.*"\(v[0-9.]*\)".*/\1/')
    miss=""
    for f in hwscope.sh lib/common.sh report/report.sh tools/redfish_extra_list.sh; do
        [ -f "$t/$f" ] || miss="$miss $f"
    done
    if [ "${nver:-}" = "${SRC_VER:-}" ] && [ -z "$miss" ]; then
        echo "  [OK] 已同步：${tver:-?} → ${nver}"
    else
        echo "  [FAIL] 同步后版本=${nver:-?} 缺失:${miss:- 无}"
        RC_ALL=1
    fi
done

[ "$VERIFY_ONLY" -eq 1 ] && { echo "(verify-only 模式下不做复制)"; }
echo "──────────────────────────────────────────────"
echo "完成。源版本 ${SRC_VER:-?}；目标数 ${#TARGETS[@]}；结果 $([ "$RC_ALL" -eq 0 ] && echo 全部一致 || echo 有失败)"
exit "$RC_ALL"
