#!/bin/bash
# =============================================================================
#EN: disk_hdparm.sh — cached/on-disk read speed (hdparm)
#EN:
#EN: Quick read-speed check with hdparm (cached and direct).
#EN:
#EN: Usage:
#EN:   bash test/disk/disk_hdparm.sh         # interactive device selection
#EN:   bash test/disk/disk_hdparm.sh /dev/nvme1n1
#EN:
#EN: Output: logs/test/<timestamp>/ (plus the report chapter via test/report.sh)
#EN: -h, --help [en|zh]  this help (default English; `-h zh` for Chinese)
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# disk_hdparm.sh — 缓存/盘面读取速度（hdparm）
# test/disk/disk_hdparm.sh
# 用法: bash test/disk/disk_hdparm.sh            # 交互选盘
#       bash test/disk/disk_hdparm.sh /dev/sdb   # 直接指定盘
# 日志: logs/test/<时间戳>/
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true
parse_help "$@"
source "${SCRIPT_DIR}/test/lib/test_common.sh" 2>/dev/null || true

# ─── 选盘（参数优先 → 交互 lsblk） ───
DISK="${1:-}"
if [ -z "$DISK" ]; then
    echo "可用磁盘:"
    lsblk -d -o NAME,SIZE,MODEL 2>/dev/null | grep -v "loop\|NAME" | head -10
    read -p "输入设备名 (如 sdb): " -r disk_sel
    [ -z "$disk_sel" ] && echo "已取消" && exit 1
    DISK="/dev/${disk_sel}"
fi
[ -b "$DISK" ] || { echo -e "${RED}[ERROR] $DISK 不是块设备${NC}"; exit 1; }
# v1.49.21：参数直接给盘时（bash disk_hdparm.sh /dev/sdb）原来不会设置 disk_sel，
#   日志名退化成 disk_hdparm_.log —— 多盘测试互相覆盖，事后无法区分是哪块盘。
[ -z "$disk_sel" ] && disk_sel=$(basename "$DISK")

# v1.49.21：删除本脚本**用不到**的 fio 目录准备块（FIO_DIR 在 hdparm 里从未被引用）——
#   它原本 findmnt 取挂载点、取不到就落到 /tmp 并 mkdir，既是无用副作用，也容易让人误读为"测的就是该盘"。

test_init "disk_hdparm"
bash "${SCRIPT_DIR}/test/test_server_info.sh" --append "$REPORT_LOG" --out "$REPORT_DIR" 2>/dev/null || true
start_ts=$(date +%s)
LOGFILE="${REPORT_DIR}/disk_hdparm_${disk_sel}.log"
echo "" | tee -a "$REPORT_LOG"
echo -e "${CYAN}━━━ 缓存/盘面读取速度（hdparm） ($DISK) ━━━${NC}" | tee -a "$REPORT_LOG"
run_and_log "hdparm -Tt ${DISK} 2>&1" "$LOGFILE"
rc=$?
test_record "disk_hdparm" "$LOGFILE" "$start_ts" "$rc"
test_finish "disk_hdparm"
