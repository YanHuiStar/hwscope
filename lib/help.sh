#!/bin/bash
# =============================================================================
# lib/help.sh — 统一的 `-h/--help` 帮助分发与语言选择（轻量，可单独 source）
# =============================================================================
#
# 为什么独立成文件
#   `lib/common.sh` 是**采集执行层**（颜色、并行、IPMI 快照、WARN 计数…），而 `tools/` 下的
#   运维脚本通常只需要「帮助 + 语言」。若为了一行 `-h` 去 source 整个 common.sh，会把采集层
#   的行为与副作用一并引入（PATH 兜底、颜色变量、跨进程计数等）。故把帮助相关的四个函数抽到
#   本文件，`common.sh` 反过来 source 本文件 —— **全项目只有一份实现**，避免各脚本各写一套。
#
# 全项目统一约定（新增脚本请照此办理，勿自创格式）
#   1) 脚本头部写两段帮助文本：
#        · 英文块：每行以 `#EN: ` 开头  →  `--help` 的**默认**输出（防非 UTF-8 终端乱码）
#        · 中文块：位于两条 `# ====…` 分隔线之间
#   2) 参数解析的最前面加一行：`parse_help "$@"`
#   3) 语言选择优先级：命令行 > 环境变量 `HWSCOPE_LANG` > 英文
#        ./脚本 -h            → 英文
#        ./脚本 -h zh         → 中文
#        ./脚本 --help=zh     → 中文
#        HWSCOPE_LANG=zh ./脚本 -h → 中文
#
# 提供：hw_lang / hw_set_lang / show_script_help / parse_help
# 依赖：bash + awk（`show_script_help` 用 awk 从 `$0` 里抽头部注释块）
# =============================================================================

# 语言归一：把 zh/cn/chinese/en/english 写进 HWSCOPE_LANG（空值不改动已有设置）
hw_set_lang() {
    case "${1:-}" in
        zh|ZH|Zh|cn|CN|Cn|chinese|Chinese) HWSCOPE_LANG=zh; export HWSCOPE_LANG ;;
        en|EN|En|english|English)          HWSCOPE_LANG=en; export HWSCOPE_LANG ;;
    esac
}

# 当前语言：en（默认）/ zh
hw_lang() {
    local l="${HWSCOPE_LANG:-en}"
    case "$l" in
        zh*|ZH*|cn*|CN*|chinese*|Chinese*) printf 'zh' ;;
        *)                                 printf 'en' ;;
    esac
}

# 打印帮助并退出（0）：
#   en → 优先打印头部 `#EN: ` 英文块；没有英文块则回退中文块（保证 `--help` 永不空白）
#   zh → 打印 `# ====` 之间的中文块
# 注：awk 只认「两条 ==== 分隔线之间」为正文块；没有该标记的老脚本回退为「开头连续注释」。
show_script_help() {
    if [ "$(hw_lang)" = "en" ]; then
        local _en
        _en=$(awk '/^#EN:( |$)/{sub(/^#EN: ?/,""); print}' "$0")
        if [ -n "$_en" ]; then
            printf '%s\n' "$_en"
            echo ""
            exit 0
        fi
    fi
    # v1.60.1：旧实现见到任意 `#` 行就把 seen 置 1，于是紧随 `#!` 的 `# ====` 开分隔线被当成
    #   **结束**分隔线 → 立刻退出，实测 nic_tool / cable_map / bmc_pass_smoke 的 `-h` 只输出
    #   `# shellcheck disable=…` 一行。现要求「必须见到 `# ====` 才开始收集」，并跳过 shellcheck 指令。
    awk '
        /^#!/ { next }
        /^#EN:( |$)/ { next }
        /^# -{5,}$/ { next }
        /^# *shellcheck/ { next }
        /^# ====+$/ { if (started) { printed = 1; exit } started = 1; next }
        started && /^#/ { sub(/^# ?/, ""); print; n++; next }
        started { exit }
        /^#/ { blk[++m] = $0; next }          # 尚无 ==== 分隔线时先收集「开头连续注释」作兜底
        { if (!started) next; exit }          # 头部之前可能已有可执行代码（help shim）→ 跳过而非退出
        END {
            if (!printed && n == 0 && m > 0) {
                for (i = 1; i <= m; i++) { l = blk[i]; sub(/^# ?/, "", l); print l }
            }
        }
    ' "$0" | sed '/./,$!d'      # 去掉开头的空行（头部注释里残留的裸 `#` 行）
    echo ""
    exit 0
}

# 统一帮助入口：脚本参数解析最前面调用 `parse_help "$@"` 即可获得
#   -h / --help / -help（默认英文）、-h zh / --help zh / --help=zh（中文）
parse_help() {
    case "${1:-}" in
        -h|--help|-help)
            hw_set_lang "${2:-}"
            show_script_help ;;
        --help=*)
            hw_set_lang "${1#*=}"
            show_script_help ;;
    esac
}
