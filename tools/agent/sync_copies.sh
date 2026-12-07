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
#EN:   bash tools/agent/sync_copies.sh --to <dir> --force-copy   # 版本相同也强制重拷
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
#     bash tools/agent/sync_copies.sh --to <dir> --force-copy     # 版本相同也强制重拷
#   环境变量: HWSCOPE_SYNC_TARGETS="dir1;dir2"（等价于多次 --to）
#
#   排除：.git / output / logs / *.tgz / AGENT_STATE.md（副本不需要采集产物、历史与单机状态文件）
#   收尾：目标若是 git 仓库，按 git 规则归一化行尾/对齐提交，避免出现「已修改」红标（v1.67.25）
#   说明：.ps1 的 BOM 与 .bat 的 CRLF 在仓库里本就正确，按字节拷贝不会破坏。
# =============================================================================

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "${SCRIPT_DIR}/../.." && pwd)"

TARGETS=()
AUTO=0; DRY=0; VERIFY_ONLY=0; FORCE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --to)       [ -n "${2:-}" ] || { echo "--to 需要目录"; exit 2; }; TARGETS+=("$2"); shift 2 ;;
        --auto)     AUTO=1; shift ;;
        --dry-run)  DRY=1; shift ;;
        --verify-only) VERIFY_ONLY=1; shift ;;
        --force-copy)  FORCE=1; shift ;;
        -h|--help)
            sed -n '2,31p' "${BASH_SOURCE[0]}" | sed 's/^#\{1,2\}EN: \{0,1\}//; s/^# //'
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
    if [ "${tver:-}" = "${SRC_VER:-}" ] && [ "$FORCE" -eq 0 ]; then
        echo "  已是最新，跳过复制"
        # v1.67.25：版本相同也可能因"行尾字节差异"被 git 标成已修改（红标）——
        #   仅在**差异纯属 CR/LF 行尾**时归一化；有实际内容修改则保留并提示，不静默回退。
        if [ -d "$t/.git" ] && command -v git >/dev/null 2>&1            && [ -n "$(git -C "$(_win "$t")" status --porcelain 2>/dev/null)" ]; then
            if git -C "$(_win "$t")" diff --ignore-cr-at-eol --quiet 2>/dev/null; then
                git -C "$(_win "$t")" checkout -- . >/dev/null 2>&1                     && echo "  [GIT ] 仅行尾/空白差异，已归一化（清掉'已修改'标记）"
            else
                echo "  [INFO] 目标存在实际内容修改（非行尾），未自动回退；如需覆盖用 --force-copy"
            fi
        fi
        continue
    fi

    if [ "$DRY" -eq 1 ]; then
        echo "  (dry-run) 将执行文件同步（排除 .git/output/logs/*.tgz）"
        continue
    fi
    _copy "$t"

    # v1.67.25：目标若是 git 仓库，按 git 规则收尾，避免"文件已同步但 git 显示已修改"的红标
    #   - HEAD 与源相同 → `git checkout -- .` 把行尾归一化回该仓库的 checkout 规则（内容不变）
    #   - HEAD 不同且本地已有该提交对象 → `reset --hard <源HEAD>` 一步到位
    #   - HEAD 不同且本地没对象（目标未 fetch 到该提交）→ 文件已复制，但 git 仍会报已修改，需联网 fetch
    if [ -d "$t/.git" ] && command -v git >/dev/null 2>&1; then
        _src_head=$(git -C "$(_win "$SRC")" rev-parse HEAD 2>/dev/null)
        _dst_head=$(git -C "$(_win "$t")" rev-parse HEAD 2>/dev/null)
        if [ -n "$_src_head" ] && [ "$_src_head" = "$_dst_head" ]; then
            git -C "$(_win "$t")" checkout -- . >/dev/null 2>&1 && echo "  [GIT ] 目标 HEAD 与源一致，已归一化行尾（清掉'已修改'标记）"
        elif [ -n "$_src_head" ] && git -C "$(_win "$t")" cat-file -e "$_src_head" 2>/dev/null; then
            git -C "$(_win "$t")" reset --hard "$_src_head" >/dev/null 2>&1 && echo "  [GIT ] 目标已硬对齐到源提交 ${_src_head:0:8}"
        elif [ -n "$_dst_head" ]; then
            echo "  [WARN] 目标 git HEAD=${_dst_head:0:8} 与源 ${_src_head:0:8} 不同，且本地无该提交对象"
            echo "         文件已复制，但 git 仍可能显示已修改；联网后请在目标处 git fetch origin && git reset --hard origin/main"
        fi
    fi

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
