#!/bin/bash
# =============================================================================
#EN: nvflash_extract — keep local copies of nvflash (per version) outside git
#EN:
#EN: Why a local cache: nvflash is NVIDIA proprietary (~15 MB per version, non
#EN: redistributable), and it is version-locked to the chip generation
#EN: (A100→5.815, H100→5.80x, B200→5.866, B300 NVL8→5.871 as observed). Newer
#EN: builds read older cards (verified: 5.871 enumerates A100 + NVSwitch), but an
#EN: old build may not recognise a new card. So we keep the binaries locally
#EN: (git-ignored) and let modules pick the right one.
#EN:
#EN: Layout:   tools/bin/nvflash/<version>/nvflash      (git-ignored)
#EN:           tools/bin/nvflash/MANIFEST.tsv           (version / source / sku / sha256 / date)
#EN:
#EN: Usage:
#EN:   bash tools/nvflash_extract.sh --list
#EN:   bash tools/nvflash_extract.sh --from-fld <FLD包目录或 .tgz> [--version <ver>]
#EN:   bash tools/nvflash_extract.sh --verify [<ver>]
#EN:   bash tools/nvflash_extract.sh -h [zh]
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
# 工具: tools/nvflash_extract.sh — 从 FLD 包里提取 nvflash 到本地缓存（不入库）
#
# 用法:
#   bash tools/nvflash_extract.sh --list                                  # 列出已缓存版本（含来源包/SKU/sha256）
#   bash tools/nvflash_extract.sh --from-fld <FLD包目录|.tgz>             # 提取（自动识别版本号）
#   bash tools/nvflash_extract.sh --from-fld <包> --version <版本号>       # 指定版本号（默认取包内目录名）
#   bash tools/nvflash_extract.sh --verify [版本]                         # 校验 sha256（不给版本=全部）
#   bash tools/nvflash_extract.sh -h [zh]                                # 本帮助
#
# 缓存: tools/bin/nvflash/<版本>/nvflash（.gitignore 已忽略）+ MANIFEST.tsv
# 模块探测顺序: NVFLASH_BIN > 本地缓存(取最高版本) > PATH > /tools,/opt 下 FLD 解包副本 > find 兜底
#
# 【为什么本地缓存而不入库】
#   ① nvflash 是 NVIDIA 专有二进制（单版本约 15 MB），许可不允许随项目再分发；
#   ② 版本与芯片代际绑定（实测对应关系见 modules/17_gpufw.sh 与 docs/REPORT.md）；
#   ③ 现场机器上通常已有对应 FLD 包解包好的副本，缓存只是给"开发机/运维机"用。
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${PROJECT_ROOT}/lib/common.sh" 2>/dev/null || true
parse_help "$@"

CACHE="${PROJECT_ROOT}/tools/bin/nvflash"
MANIFEST="${CACHE}/MANIFEST.tsv"
FROM=""
WANT_VER=""
ACTION="help"

while [ $# -gt 0 ]; do
    case "$1" in
        --list)     ACTION="list"; shift ;;
        --from-fld) ACTION="extract"; FROM="${2:-}"; shift 2 ;;
        --version)  WANT_VER="${2:-}"; shift 2 ;;
        --verify)   ACTION="verify"; WANT_VER="${2:-}"; [ -n "${2:-}" ] && shift; shift ;;
        -h|--help)  ACTION="help"; shift ;;
        *) echo "未知参数: $1"; ACTION="help"; shift ;;
    esac
done

ensure_manifest() {
    mkdir -p "$CACHE"
    [ -f "$MANIFEST" ] || printf 'version\tsource_package\tsku\tsha256\tsize\tadded\n' > "$MANIFEST"
}

show_help() {
    cat <<EOF
用法: bash $0 <动作> [参数]

  --list                     列出本地已缓存的所有 nvflash 版本（含来源包与校验和）
  --from-fld <目录|.tgz>     从 FLD 包提取 nvflash 到 ${CACHE}/<版本>/
  --verify [版本]            校验缓存副本的 sha256（不给版本则全部校验）
  -h, --help [zh]            帮助

缓存位置: ${CACHE}（已 gitignore，不入库）
探测优先级（模块内）: NVFLASH_BIN > 本地缓存（版本最高）> PATH > /tools,/opt 下 FLD 解包副本
EOF
}

do_list() {
    ensure_manifest
    echo "缓存目录: $CACHE"
    if [ -z "$(find "$CACHE" -mindepth 2 -maxdepth 2 -name nvflash -type f 2>/dev/null)" ]; then
        echo "  （空）用 --from-fld <FLD包> 提取一个"
        return 0
    fi
    printf '%-10s %-8s %-46s %s\n' "版本" "大小" "来源包/SKU" "sha256(前16)"
    while IFS=$'\t' read -r ver src sku sha size added; do
        [ "$ver" = "version" ] && continue
        printf '%-10s %-8s %-46s %s\n' "$ver" "$(numfmt --to=iec "${size:-0}" 2>/dev/null || echo "$size")" "${src##*/}${sku:+ | $sku}" "${sha:0:16}"
    done < "$MANIFEST"
    echo
    echo "已缓存文件:"
    find "$CACHE" -mindepth 2 -maxdepth 2 -name nvflash -type f | sed 's|^|  |'
}

do_extract() {
    [ -n "$FROM" ] || { echo "❌ 需要 --from-fld <FLD包目录或.tgz>"; exit 1; }
    ensure_manifest
    local tmp tgz bin ver sku sha size
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN

    if [ -d "$FROM" ]; then
        # 目录：先找已解包的二进制
        bin="$(find "$FROM" -maxdepth 6 -type f -name nvflash -perm -u+x 2>/dev/null | head -1)"
        tgz="$(find "$FROM" -maxdepth 2 -name '*.tgz' 2>/dev/null | head -1)"
        if [ -z "$bin" ] && [ -n "$tgz" ]; then
            echo "从包内 tgz 提取: ${tgz##*/}"
            tar xzf "$tgz" -C "$tmp" --wildcards '*/nvflash.*/nvflash' './dgx/tests/tools/nvflash.*/nvflash' 2>/dev/null
            bin="$(find "$tmp" -type f -name nvflash | head -1)"
        fi
    elif [ -f "$FROM" ]; then
        echo "从 tgz 提取: ${FROM##*/}"
        tar xzf "$FROM" -C "$tmp" --wildcards '*/nvflash.*/nvflash' './dgx/tests/tools/nvflash.*/nvflash' 2>/dev/null
        bin="$(find "$tmp" -type f -name nvflash | head -1)"
    else
        echo "❌ 路径不存在: $FROM"; exit 1
    fi

    [ -n "$bin" ] && [ -f "$bin" ] || { echo "❌ 该 FLD 包里没找到 nvflash（可能解包不完整或该包不带 nvflash）"; exit 1; }

    # 版本号：优先用包内目录名 nvflash.<ver>，否则跑一次 --version
    ver="$WANT_VER"
    if [ -z "$ver" ]; then
        ver="$(basename "$(dirname "$bin")" | sed -n 's/^nvflash\.//p')"
    fi
    if [ -z "$ver" ]; then
        ver="$("$bin" --version 2>&1 | grep -oE 'Version [0-9.]+' | head -1 | awk '{print $2}')"
    fi
    [ -n "$ver" ] || ver="unknown-$(date +%s)"

    mkdir -p "${CACHE}/${ver}"
    cp -f "$bin" "${CACHE}/${ver}/nvflash"
    chmod +x "${CACHE}/${ver}/nvflash"

    sku="$(find "$FROM" -maxdepth 1 -name 'sku_*.json' 2>/dev/null | head -1 | xargs -r basename | sed 's/^sku_//; s/_field\.json$//')"
    sha="$(sha256sum "${CACHE}/${ver}/nvflash" | awk '{print $1}')"
    size="$(stat -c %s "${CACHE}/${ver}/nvflash")"

    # 同版本去重更新
    grep -v "^${ver}"$'\t' "$MANIFEST" > "${MANIFEST}.tmp" 2>/dev/null || true
    mv "${MANIFEST}.tmp" "$MANIFEST" 2>/dev/null || true
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$ver" "${FROM##*/}" "${sku:-—}" "$sha" "$size" "$(date '+%F %T')" >> "$MANIFEST"

    echo "✅ 已缓存: ${CACHE}/${ver}/nvflash"
    echo "   版本 $ver｜来源 ${FROM##*/}｜SKU ${sku:-—}｜sha256 ${sha:0:16}…"
    echo "   自检: $("${CACHE}/${ver}/nvflash" --version 2>&1 | grep -oE 'Version [0-9.]+' | head -1)"
}

do_verify() {
    ensure_manifest
    local rc=0
    while IFS=$'\t' read -r ver src sku sha size added; do
        [ "$ver" = "version" ] && continue
        [ -n "$WANT_VER" ] && [ "$ver" != "$WANT_VER" ] && continue
        local f="${CACHE}/${ver}/nvflash"
        if [ ! -f "$f" ]; then echo "  ❌ $ver 缺文件"; rc=1; continue; fi
        local got; got="$(sha256sum "$f" | awk '{print $1}')"
        if [ "$got" = "$sha" ]; then echo "  ✅ $ver 校验通过"
        else echo "  ❌ $ver 校验不符（期望 ${sha:0:16}…，实际 ${got:0:16}…）"; rc=1; fi
    done < "$MANIFEST"
    return $rc
}

case "$ACTION" in
    list)    do_list ;;
    extract) do_extract ;;
    verify)  do_verify ;;
    *)       show_help ;;
esac
