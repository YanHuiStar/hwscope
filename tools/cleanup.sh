#!/bin/bash
# =============================================================================
#EN: cleanup.sh — remove HwScope collection artifacts (output/ and logs/)
#EN:
#EN: Deletes only collection output; source code, config and git-tracked files are
#EN: never touched (both directories are listed in .gitignore).
#EN:
#EN: Usage:
#EN:   bash tools/cleanup.sh            # show targets and sizes, ask for "yes"
#EN:   bash tools/cleanup.sh --force    # skip the confirmation (use with care)
#EN:   bash tools/cleanup.sh -h [zh]    # this help (default English)
#EN:
#EN: Options:
#EN:   --force            delete without the interactive confirmation
#EN:   -h, --help [en|zh] show this help (default English; `-h zh` for Chinese)
#EN:
#EN: Safety:
#EN:   - Lists every target directory with its size and file count before deleting.
#EN:   - Without --force, anything other than "yes"/"YES" aborts and deletes nothing.
#EN:   - Unknown options are reported and exit 1 instead of falling through to deletion.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
# -----------------------------------------------------------------------------
# cleanup.sh — 清理 HwScope 采集产物（output/ 与 logs/）
#
# 只删采集产物；源码、配置与 git 跟踪的文件都不会被触碰（两个目录都在 .gitignore 里）。
#
# 用法:
#   bash tools/cleanup.sh            # 先列目录与大小，输入 yes 才删除
#   bash tools/cleanup.sh --force    # 跳过确认直接删除（谨慎）
#   bash tools/cleanup.sh -h zh      # 中文帮助
#
# 选项:
#   --force            跳过交互确认
#   -h, --help [en|zh] 显示本帮助（默认英文）
#
# 安全设计:
#   - 删除前逐个列出目标目录的大小与文件数；
#   - 不加 --force 时，非 yes/YES 一律取消，什么都不删；
#   - 未知参数直接报错退出（1），不会"当成没给参数"继续删。
#
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
# =============================================================================
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# 统一帮助：默认英文，`-h zh` / HWSCOPE_LANG=zh 切中文（实现见 lib/help.sh）
[ -f "${SCRIPT_DIR}/lib/help.sh" ] && . "${SCRIPT_DIR}/lib/help.sh"


# v1.50.5：补 help 分支 + 未知参数明确报错（此前仅识别 --force，其他参数被静默忽略后
#   直接进入清理流程；破坏性工具遇 `-h`/打错 flag 不报错即干活的隐患）
FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --force)    FORCE=1; shift ;;
        -h|--help)  parse_help "$@" ;;
        *)          echo -e "\033[0;31m[ERROR] 未知参数: $1\033[0m"
                    echo "用 -h 查看帮助（英文）/ -h zh（中文）"
                    exit 1 ;;
    esac
done

TARGETS=("${SCRIPT_DIR}/output" "${SCRIPT_DIR}/logs")
EXIST=()
for t in "${TARGETS[@]}"; do
    [ -d "$t" ] && EXIST+=("$t")
done

if [ "${#EXIST[@]}" -eq 0 ]; then
    echo -e "\033[0;33m[INFO] output/ 与 logs/ 均不存在，无需清理\033[0m"
    exit 0
fi

echo -e "\033[0;36m════ 将清理以下目录 ════\033[0m"
for t in "${EXIST[@]}"; do
    SIZE=$(du -sh "$t" 2>/dev/null | cut -f1)
    FILES=$(find "$t" -type f 2>/dev/null | wc -l)
    echo "  ${t}  (${SIZE}, ${FILES} 个文件)"
done

if [ "$FORCE" -ne 1 ]; then
    echo ""
    read -rp "输入 yes 确认删除（其他输入取消）: " ANS
    if [ "$ANS" != "yes" ] && [ "$ANS" != "YES" ]; then
        echo -e "\033[0;33m已取消\033[0m"
        exit 1
    fi
fi

rm -rf "${EXIST[@]}"
echo -e "\033[0;32m[OK] 已清理 ${#EXIST[@]} 个目录\033[0m"
