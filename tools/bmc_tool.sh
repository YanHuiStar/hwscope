#!/bin/bash
# =============================================================================
#EN: bmc_tool.sh — BMC out-of-band maintenance (IPMI)
#EN:
#EN: Interactive menu; each item runs a single ipmitool command against the local BMC
#EN: (KCS interface, i.e. the host must be able to reach /dev/ipmi0). Read-only items
#EN: are marked; write items ask for confirmation and change the running BMC.
#EN:
#EN: Usage:
#EN:   sudo bash tools/bmc_tool.sh          # menu (1-8, comma separated for several)
#EN:   bash tools/bmc_tool.sh -h [zh]       # this help
#EN:
#EN: Items:
#EN:   1  FRU               ipmitool fru print            (read-only)
#EN:   2  sensors           ipmitool sensor list          (read-only)
#EN:   3  SEL               ipmitool sel elist            (read-only)
#EN:   4  clear SEL         ipmitool sel clear            (WRITE)
#EN:   5  BMC info          ipmitool mc info              (read-only)
#EN:   6  reset BMC         ipmitool mc reset cold        (WRITE, BMC reboots)
#EN:   7  change password   ipmitool user set password 2  (WRITE, user ID 2)
#EN:   8  network           ipmitool lan print 1          (read-only)
#EN:
#EN: Notes:
#EN:   - Requires root; no BMC password is needed for in-band KCS access.
#EN:   - Write items (4/6/7) prompt for confirmation before touching the BMC.
#EN:   - For out-of-band access over the network use ipmitool -H with mc/ipmi_power.sh.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#
# bmc_tool.sh — BMC 带外运维工具（IPMI）
#
# 交互式菜单：每项对应一条 ipmitool 命令，走**带内 KCS**（需要 /dev/ipmi0 可用）。
# 只读项已标注；写入项执行前会二次确认，会改动正在运行的 BMC。
#
# 用法:
#   sudo bash tools/bmc_tool.sh            # 菜单（1-8，可逗号多选）
#   bash tools/bmc_tool.sh -h zh           # 中文帮助
#
# 功能项:
#   1  查看 FRU          ipmitool fru print            （只读）
#   2  查看传感器        ipmitool sensor list          （只读）
#   3  查看 SEL          ipmitool sel elist            （只读）
#   4  清空 SEL          ipmitool sel clear            （写入）
#   5  查看 BMC 信息     ipmitool mc info              （只读）
#   6  重启 BMC          ipmitool mc reset cold        （写入，BMC 会重启）
#   7  修改密码          ipmitool user set password 2  （写入，用户 ID 2）
#   8  查看网络配置      ipmitool lan print 1          （只读）
#
# 说明:
#   - 需要 root；带内 KCS 不需要 BMC 密码。
#   - 4/6/7 属写入操作，执行前都会提示确认。
#   - 走网络做带外请用 `ipmitool -H` 或 tools/ipmi_power.sh。
#
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true
parse_help "$@"

HOSTNAME=$(hostname 2>/dev/null || echo "unknown")

# ─── 工具检查 ───
if ! check_cmd ipmitool; then
    echo -e "${RED}[ERROR] ipmitool 未安装${NC}"
    echo "        apt/yum install ipmitool"
    exit 1
fi

# ─── 参数文件（可选） ───
CONF="${SCRIPT_DIR}/conf/hwscope.conf"
[ -f "$CONF" ] && source "$CONF"

BMC_IP="${BMC_IP:-}"
BMC_USER="${BMC_USER:-admin}"
# v1.54.38（审查 M1）：**不再静默回退 admin**——本工具含写操作（清 SEL / 重启 BMC / 改密码），
#   用默认口令在已改密现场会触发 BMC 账户锁定，在未改密现场等于无确认使用默认凭据。
#   空密码时：有 tty 就交互输入（不回显），无 tty 则明确告警并提示先 export。
BMC_PASS="${BMC_PASS:-}"
if [ -z "$BMC_PASS" ]; then
    # 只在**交互终端**下提示：`[ -r /dev/tty ]` 在非交互场景（cron/管道/WSL 后台）也为真，
    #   会静默阻塞等输入（实测 timeout 前一直挂着），此处统一以 stdin 是否 tty 为准。
    if [ -t 0 ]; then
        printf 'BMC 密码（%s，不回显）: ' "${BMC_USER}@${BMC_IP:-local}" >&2
        IFS= read -rs BMC_PASS || true
        printf '\n' >&2
    fi
    if [ -z "$BMC_PASS" ]; then
        echo -e "${YELLOW}[WARN] 未提供 BMC 密码：带外操作会认证失败（不再默认使用 admin）。${NC}" >&2
        echo "       可在 conf/hwscope.conf 设置 BMC_PASS，或先执行: export BMC_PASS='...'" >&2
    fi
fi
# 密码通过环境变量传给 ipmitool，避免出现在命令行/日志/ps 中
[ -n "${BMC_PASS:-}" ] && export IPMI_PASSWORD="${BMC_PASS}"
if [ -z "$BMC_IP" ]; then
    echo -e "${CYAN}[INFO] BMC_IP 为空，使用本地 IPMI${NC}"
else
    echo -e "${CYAN}[INFO] 远程 BMC: ${BMC_USER}@${BMC_IP}${NC}"
fi

IPMI_CMD="ipmitool"
[ -n "$BMC_IP" ] && IPMI_CMD="ipmitool -E -H ${BMC_IP} -U ${BMC_USER} -I lanplus"

# ─── 功能表 ───
OPS=(
    "1:查看 FRU:${IPMI_CMD} fru print 2>&1 | head -40:只读"
    "2:查看传感器:${IPMI_CMD} sensor list 2>&1 | head -30:只读"
    "3:查看 SEL:${IPMI_CMD} sel elist 2>&1 | head -20:只读"
    "4:清空 SEL:${IPMI_CMD} sel clear 2>&1:写入操作"
    "5:查看 BMC 信息:${IPMI_CMD} mc info 2>&1 | head -15:只读"
    "6:重启 BMC:${IPMI_CMD} mc reset cold 2>&1:写入操作"
    "7:修改密码:${IPMI_CMD} user set password 2:写入操作"
    "8:查看网络:${IPMI_CMD} lan print 1 2>&1 | head -20:只读"
)

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}  BMC 运维工具${NC}"
echo -e "${CYAN}========================================${NC}"
echo ""

for op in "${OPS[@]}"; do
    IFS=':' read -r num name cmd warn <<< "$op"
    echo -e "  ${GREEN}[${num}]${NC} ${name}  ${YELLOW}(${warn})${NC}"
done

echo ""
read -p "选择操作 (1-8, 多个用逗号): " -r choices
[ -z "$choices" ] && echo "跳过" && exit 0

REPORT_DIR="${SCRIPT_DIR}/output/bmc_tool_$(date '+%Y%m%d%H%M%S')"
mkdir -p "$REPORT_DIR"

IFS=',' read -ra SELECTED <<< "$choices"
for sel in "${SELECTED[@]}"; do
    sel=$(echo "$sel" | tr -d ' ')
    _found=0
    for op in "${OPS[@]}"; do
        IFS=':' read -r num name cmd warn <<< "$op"
        if [ "$sel" = "$num" ]; then
            _found=1
            echo -e "${CYAN}━━━ ${name} ━━━${NC}"
            if [ "$warn" = "写入操作" ]; then
                read -p " ${YELLOW}⚠ 此操作会修改 BMC，确认? (y/N)${NC} " -r confirm
                [[ ! "$confirm" =~ ^[Yy] ]] && echo "  跳过" && continue
            fi
            # 修改密码：不带密码参数，由 ipmitool 交互式输入（避免密码出现在命令行/ps 中）
            if [ "$num" = "7" ]; then
                echo -e "${YELLOW}  将提示输入新密码 (User ID 2)${NC}"
            fi
            LOGFILE="${REPORT_DIR}/${name// /_}.log"
            bash -c "$cmd" | tee "$LOGFILE"
            echo ""
        fi
    done
    # 未知选项提示（输入 9/abc 静默匹配不到无感知——v1.33.3）
    [ "$_found" -eq 0 ] && echo -e "${YELLOW}[SKIP] 未知选项 ${sel}${NC}"
done

echo -e "${GREEN}操作完成${NC}"
echo "日志: $REPORT_DIR/"
