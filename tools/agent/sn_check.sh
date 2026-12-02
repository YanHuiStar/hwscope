#!/bin/bash
# =============================================================================
#EN: sn_check.sh — block real serial numbers / MACs / internal IPs from reaching GitHub
#EN:
#EN: Scans staged changes, commit messages or the whole history for patterns that look like
#EN: real machine identifiers (SN/MAC/internal IP). Real vendor serials are as sensitive as
#EN: customer data, so they must be replaced by semantic names (B300-sample-a).
#EN:
#EN: Usage:
#EN:   bash tools/agent/sn_check.sh                    # scan the staged diff (pre-commit)
#EN:   bash tools/agent/sn_check.sh --commit-msg <file>  # scan a commit message
#EN:   bash tools/agent/sn_check.sh --all-history        # audit the whole history
#EN:   bash tools/agent/sn_check.sh --install-hook       # install pre-commit + commit-msg hooks
#EN:   bash tools/agent/sn_check.sh -h [zh]
#EN:
#EN: Options:
#EN:   --staged            scan the staged changes (default when no mode is given)
#EN:   --commit-msg <file> scan the given commit message file
#EN:   --all-history       scan all commits (slow; for audits)
#EN:   --include-remotes   with --all-history, include remote branches
#EN:   --install-hook      install the local git hooks so this runs automatically
#EN:   -h, --help [en|zh]  this help (default English)
#EN:
#EN: Notes:
#EN:   - Hooks live in .git/hooks and are NOT part of the repo, so a fresh clone has none;
#EN:     git_push.sh therefore runs this scan as a second line of defence.
#EN:   - Known-benign values (PSID, part numbers, chip models, placeholders, version and
#EN:     error codes) are whitelisted; the check also applies a length threshold so short
#EN:     product names do not trigger false positives.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 提交前敏感标识自检 — tools/agent/sn_check.sh
#
# 背景: 隐私红线要求"真实采集数据（机器 SN 等）不进 git"。实践反复证明只靠文字规矩
#       不够——本会话就两次发现真实 SN 进了提交正文/代码注释（一次我自己、一次协作
#       agent），且都已推送、需要重写历史才能清除。故把检查做成可执行的钩子。
#
# 用法:
#   bash tools/agent/sn_check.sh                 # 查暂存区 + 待推送提交（相对 origin/main）
#   bash tools/agent/sn_check.sh --staged        # 只查暂存区（pre-commit hook 调用）
#   bash tools/agent/sn_check.sh --commit-msg <文件>   # 查提交信息（commit-msg hook 调用）
#   bash tools/agent/sn_check.sh --all-history   # 扫全历史（发布/推送前体检）
#   bash tools/agent/sn_check.sh --install-hook  # 安装 git hooks（本地 .git/hooks，不进仓库）
#
# 退出码: 0=干净；1=发现疑似真实 SN（提交应被拦下）
#
# 判定模式（厂商前缀序列号 / 长数字序列号），并排除下列**非敏感**命名（它们与真实机器
# 标识长得像，但属于产品/系统标识，代码与文档中必须保留）:
#   NVD0000000072             网卡 PSID 值（同固件所有卡一致，等同部件号）
#   10.0.0.x                  文档示例用 BMC 地址（10.0.0.0/8 里的示例段，同 192.168.50.x 性质）
#   source_fp_hash=xxxxxxxxxxxx  回归基线的「来源样本哈希」（sha256[:12] 不可逆，
#                                记的是"基线出自哪台机器"，与真实 SN 无关→放行）
#   1951526575073             Mellanox 占位序列号（驱动对多卡返回相同值，需识别并置空）
#   C0000142                  Windows fork 失败错误码
#   206141652992              字节数（192GB 换算）
#   113-M3000100-102          VBIOS 版本号片段
# =============================================================================

# 统一帮助（默认英文；`-h zh` / `--help=zh` / HWSCOPE_LANG=zh 切中文）——实现见 lib/help.sh
HELP_LIB="$(cd "$(dirname "$0")/.." && pwd)/lib/help.sh"
[ -f "$HELP_LIB" ] || HELP_LIB="$(cd "$(dirname "$0")/../.." && pwd)/lib/help.sh"
if [ -f "$HELP_LIB" ]; then
    . "$HELP_LIB"
    parse_help "$@"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_DIR" || exit 1

MODE="default"; MSGFILE=""; WITH_REMOTES=0
for a in "$@"; do
    case "$a" in
        --staged)      MODE="staged" ;;
        --commit-msg)  MODE="commitmsg"; MSGFILE="$2"; shift ;;
        --all-history) MODE="history" ;;
        --include-remotes) WITH_REMOTES=1 ;;
        --install-hook) MODE="install" ;;
        -h|--help|--help=*|-help) parse_help "$@" ;;
    esac
    shift 2>/dev/null || true
done

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

# 疑似 SN 形态（宽匹配，随后用长度门限收敛）
PATTERN='\b[A-Z]{1,4}[0-9]{3,}[A-Z0-9]{0,8}\b|\b[0-9]{9,13}\b|\b([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\b|\b[0-9a-fA-F]{12}\b|\b(192\.168\.[0-9]{1,3}\.[0-9]{1,3}|10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]{1,3}\.[0-9]{1,3})\b'
# 非敏感排除：这些与真实 SN 长得像但属产品/系统标识，代码与文档必须保留
#   NVDxxxxxxx 网卡 PSID 值 | MCX… 网卡部件号 | MT/MLX… 芯片与型号 | SAS3xxx RAID 芯片
#   FAKE… 项目脱敏示例 | 1951526575073 Mellanox 占位序列号 | C0000142 Windows 错误码
#   206141652992 字节数 | 1000000000/1048576 换算常数 | 113-M300xxxx-xxx VBIOS 片段
#   版本号(x.y.z) | shields 徽章 | 日期戳
#   1874715648 字节数测试样例（注释里举例说明长度门限用） | 192.168.50.x dhcp_server 文档默认网段
#   192.168.1.x detect_bmc 文档示例网段
#   V000xxxxxx 网卡部件号（ConnectX 系列 PN 形态，非序列号）
NOISE='NVD[0-9]{6,}|MCX[0-9A-Z-]+|MT[0-9]{4}|MLX[0-9]{6}|SAS[0-9]{4}|BR[0-9]{3}|GA[0-9]{3}|SC[0-9]{4}|MTFD[A-Z0-9]+|FAKE[A-Z]*[0-9]*|0{9,}|1234567890?|0123456789|1951526575073|1950626573467|CR68-[A-Z0-9]+|CRPS[0-9A-Z]+|00\.[0-9]+\.[0-9]+\.[0-9]+|219240499839|219760644869|192\.168\.50\.0/24|192\.168\.50\.1|255\.255\.255\.255|192\.168\.1\.255|C0000142|206141652992|1000000000|1048576|113-M300[0-9]{4}-[0-9]+|shields\.io|img\.shields|2026081[0-9]|2026091[0-9]|aa-bb-cc-dd-ee-ff|10\.0\.0\.1|192\.168\.1\.1|127\.0\.0\.1|0\.0\.0\.0|255\.255\.255\.0|192\.168\.1\.100|AABBCCDDEEFF|FFFFFFFFFFFF|000000000000|\b20[0-9]{12}\b|\bSN[0-9]{6,}\b|source_fp_hash=[0-9a-f]{12}|10\.0\.0\.[0-9]{1,2}\>|1874715648|192\.168\.50\.[0-9]{1,3}|V000[0-9A-Z]{6,}|192\.168\.1\.[0-9]{1,3}'
# NOISE 里含 '/'（如 192.168.50.0/24、img.shields），故 sed 必须用 @ 作定界符；
#   启动时先自检一次：自检失败则**不做剥离**（退化为更严格，宁可误报也不漏报）
NOISE_SED_OK=0
printf 'x\n' | sed -E "s@(${NOISE})@ @g" >/dev/null 2>&1 && NOISE_SED_OK=1

# 长度门限收敛（关键设计）：产品型号普遍短（B300/A2000/MI300X/SC2163/GA100/C500 ≤6 字符），
# 真实机箱/部件 SN 普遍长（实测形态：4 字母+3 数字+4 字符 = 11；单字母+6 数字+混合 = 14；
# 2 字母+7 数字+5 字符 = 14；3 字母+数字+字母 = 14；13 位纯数字）。故：
#   字母数字混合 token 需 ≥10 字符；纯数字 token 需 9-13 位 —— 否则不算疑似 SN
sn_filter() {   # stdin=带行号文本，输出=含高置信 SN 的行
    # v1.54.38（审查 M4）：NOISE 排除**下沉到 token 级**。
    #   原实现在上游用 `grep -vE "$NOISE"` 做行级过滤：一行里只要出现任一 NOISE 形态
    #   （如 PSID NVD1234567）整行就被丢弃——同一行若还有真实 SN 就被漏检。
    #   sn_check 是推送公开仓库的唯一必经隐私关口，false negative 的代价远高于 false positive。
    awk '
        {
            line = $0; keep = ""
            # ⚠️ 此正则必须与上方 PATTERN 同步维护（awk 用 \< \> 词边界、grep 用 \b，无法复用同一份；
            #    曾因只改 PATTERN 未改此处，导致新增的 IP 检测完全不生效）
            while (match(line, /\<[A-Z]{1,4}[0-9]{3,}[A-Z0-9]{0,8}\>|\<[0-9]{9,13}\>|\<([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}\>|\<[0-9a-fA-F]{12}\>|\<([0-9]{1,3}\.){3}[0-9]{1,3}\>/)) {
                tok = substr(line, RSTART, RLENGTH)
                rest = substr(line, RSTART + RLENGTH)
                # v1.52.19：容量/字节数上下文豁免 —— 纯数字 token **后紧跟容量单位**时视为读数而非 SN。
                #   实证：注释里写「容量 1874715648 bytes」被 9-13 位纯数字规则判成疑似 SN 拦提交
                #   （v1.52.12 只能靠改写成 `<N>` 占位绕过）。
                #   ⚠️ 只在**紧跟单位**时豁免，裸长数字仍按原规则判 —— 避免放过真 SN
                #   （真实 SN 有 13 位纯数字形态，不能按长度收窄）。
                if (tok ~ /^[0-9]+$/ && rest ~ /^[ \t]*(bytes|Bytes|BYTES|B|KiB|MiB|GiB|TiB|PiB|KiB|kB|KB|MB|GB|TB|PB)\>/ ) {
                    line = rest; continue
                }
                # 内网 IP（v1.49.12）——测试机地址同样属敏感信息，直接算高置信
                if (tok ~ /^([0-9]{1,3}\.){3}[0-9]{1,3}$/) { keep="yes"; break }
                # MAC 形态直接算高置信（带分隔符或 12 位 hex）
                if (tok ~ /^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$/ || tok ~ /^[0-9a-fA-F]{12}$/) { keep = "yes"; break }
                if ((tok ~ /^[0-9]+$/ && length(tok) >= 9) || (tok ~ /[A-Z]/ && length(tok) >= 10)) { keep = "yes"; break }
                line = substr(line, RSTART + RLENGTH)
            }
            if (keep == "yes") print
        }'
}

scan_text() {   # $1=描述  stdin=待扫文本
    local desc="$1" hits
    # v1.54.38（审查 M4）：NOISE 不再做**行级**整行丢弃（那样"PSID NVD… + 真 SN"同行的真 SN 会被漏检）。
    #   改为先把每行的 NOISE 形态替换为空格，再对**剩余内容**跑 PATTERN + sn_filter——
    #   效果等价于 token 级排除，同时保留行号（sed 不改行数）。
    if [ "${NOISE_SED_OK:-0}" -eq 1 ]; then
        hits=$(sed -E "s@(${NOISE})@ @g" 2>/dev/null | grep -nE "$PATTERN" 2>/dev/null | sn_filter)
    else
        hits=$(grep -nE "$PATTERN" 2>/dev/null | sn_filter)
    fi
    if [ -n "$hits" ]; then
        echo -e "${RED}[SN-CHECK] ${desc} 命中疑似真实标识（SN/MAC/内网 IP）:${NC}"
        echo "$hits" | head -12 | sed 's/^/    /'
        return 1
    fi
    return 0
}

RC=0
case "$MODE" in
    staged)
        # pre-commit：暂存区新增行 + 暂存的文件名
        if ! git diff --cached --unified=0 2>/dev/null | grep '^+' | sed 's/^+//' | scan_text "暂存改动"; then RC=1; fi
        if ! git diff --cached --name-only 2>/dev/null | scan_text "暂存文件名"; then RC=1; fi
        ;;
    commitmsg)
        [ -z "$MSGFILE" ] || [ ! -f "$MSGFILE" ] && exit 0
        # 提交信息：允许大写语义名（B300-sample-a 等），拦截真实 SN
        if ! scan_text "提交信息" < "$MSGFILE"; then RC=1; fi
        ;;
    history)
        # 默认只扫**本地分支**（--branches）：远程引用可能尚未推送清理结果，
        # 用 --all 会把"待 force push 的旧历史"也算进来，产生误导性命中（本地已干净却报不干净）。
        # 需要连同远程一起看时加 --include-remotes。
        REV="--branches"
        [ "$WITH_REMOTES" -eq 1 ] && REV="--all"
        echo "[INFO] 扫描历史（内容 + 提交信息 + 文件名；范围: ${REV}）..."
        if ! git log $REV --format="%s%n%b" 2>/dev/null | scan_text "历史提交信息"; then RC=1; fi
        if ! git rev-list $REV 2>/dev/null | while read -r c; do git grep -hE "$PATTERN" "$c" -- 2>/dev/null; done | scan_text "历史文件内容"; then RC=1; fi   # NOISE 剥离已在 scan_text 内完成
        if ! git log $REV --name-only --pretty=format: 2>/dev/null | scan_text "历史文件名"; then RC=1; fi
        [ "$WITH_REMOTES" -eq 1 ] && echo "[INFO] 已含远程引用（若刚清理过历史，远程仍为旧提交属正常，force push 后复查）"
        ;;
    default)
        echo "[INFO] 检查暂存区 + 待推送提交..."
        if ! git diff --cached --unified=0 2>/dev/null | grep '^+' | sed 's/^+//' | scan_text "暂存改动"; then RC=1; fi
        if git rev-parse --verify origin/main >/dev/null 2>&1; then
            if ! git log origin/main..HEAD --format="%s%n%b" 2>/dev/null | scan_text "待推送提交信息"; then RC=1; fi
        fi
        ;;
    install)
        mkdir -p .git/hooks
        cat > .git/hooks/pre-commit <<'HOOK'
#!/bin/sh
# 由 tools/agent/sn_check.sh --install-hook 生成（仅本地，不进仓库）
exec "$(git rev-parse --show-toplevel)/tools/agent/sn_check.sh" --staged
HOOK
        cat > .git/hooks/commit-msg <<'HOOK'
#!/bin/sh
# 由 tools/agent/sn_check.sh --install-hook 生成（仅本地，不进仓库）
exec "$(git rev-parse --show-toplevel)/tools/agent/sn_check.sh" --commit-msg "$1"
HOOK
        chmod +x .git/hooks/pre-commit .git/hooks/commit-msg
        echo -e "${GREEN}[OK]${NC} 已安装 .git/hooks/{pre-commit,commit-msg}（本地生效，不影响他人；"
        echo "     需要临时跳过: git commit --no-verify）"
        exit 0
        ;;
esac

if [ "$RC" -eq 0 ]; then
    echo -e "${GREEN}[OK]${NC} 未发现疑似真实标识（SN/MAC/内网 IP）"
else
    echo ""
    echo -e "${YELLOW}处理建议:${NC}"
    echo "  1. 真实机器标识改用**语义名**（如 B300-sample-a / H200-sample），不要写进代码注释、"
    echo "     文档示例或提交信息；"
    echo "  2. 若命中项确属产品/系统标识（PSID、占位序列号、错误码、版本号），把它加入本脚本的"
    echo "     NOISE 排除表并说明原因；"
    echo "  3. 已提交内容需清除时: git filter-repo --replace-text / --message-callback，"
    echo "     再 force push（流程见 tools/agent/README.md 与 AGENTS.md 隐私红线段）。"
fi
exit $RC
