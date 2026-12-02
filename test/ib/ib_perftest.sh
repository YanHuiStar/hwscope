#!/bin/bash
# =============================================================================
#EN: ib_perftest.sh — IB data-path throughput test (perftest)
#EN:
#EN: Discovers IB devices automatically and runs ib_write_bw / ib_read_bw pair by pair to
#EN: validate the data path (loopback or switch-connected).
#EN:
#EN: Usage:
#EN:   sudo bash test/ib/ib_perftest.sh
#EN:
#EN: Output: logs/test/<timestamp>/ (plus the report chapter via test/report.sh)
#EN: -h, --help [en|zh]  this help (default English; `-h zh` for Chinese)
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# HwScope — IB 数据面打流测试（perftest）
# test/ib/ib_perftest.sh（v1.41.3 起按组件分目录；早期注释写 test/ib_test.sh）
# 用法: sudo bash test/ib/ib_perftest.sh
# 功能: 自动发现 IB 设备，逐对用 ib_write_bw / ib_read_bw 打流验证数据面
#   支持: 自动配对（serial 相同）/ 手动指定 / 单口回环
# 日志: logs/test/<时间戳>/
# 注意: 需要 perftest 包（ib_write_bw/ib_read_bw）；IB 模式需 SM（NVSwitch 自带）
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true
parse_help "$@"
source "${SCRIPT_DIR}/test/lib/test_common.sh" 2>/dev/null || true

if ! check_cmd ib_write_bw; then
    echo -e "${RED}[ERROR] perftest 未安装 (ib_write_bw)${NC}"
    echo "        安装: apt install perftest"
    exit 1
fi
if ! check_cmd nvidia-smi && ! ls /sys/class/infiniband/ 2>/dev/null | grep -q mlx5; then
    echo -e "${RED}[ERROR] 未发现 IB 设备 (mlx5)${NC}"
    exit 1
fi

# ─── 发现 IB 设备（排除 Down 口） ───
IB_DEVS=$(ls /sys/class/infiniband/ 2>/dev/null | grep mlx5)
if [ -z "$IB_DEVS" ]; then
    echo -e "${YELLOW}[WARN] 未发现 mlx5 IB 设备${NC}"
    exit 1
fi
echo -e "${CYAN}[INFO] 发现 IB 设备: ${IB_DEVS//$'\n'/ }${NC}"

# ─── 自动配对：serial 相同 = 物理相连（借鉴 cable_map / NVIDIA 引擎逻辑） ───
echo -e "${CYAN}自动配对 (serial 相同 = 同一根线)...${NC}"
declare -A PAIRS
PAIRED_DEVS=""
if check_cmd mlxlink; then
    for dev in $IB_DEVS; do
        serial=$(sudo mlxlink -d "$dev" -p 1 2>/dev/null | grep -iE "Serial Number" | head -1 | awk -F': ' '{print $2}' | tr -d ' ')
        [ -z "$serial" ] || [ "$serial" = "N/A" ] && continue
        if [ -n "${PAIRS[$serial]}" ]; then
            echo -e "  ${GREEN}${PAIRS[$serial]} ↔ ${dev}${NC} (serial ${serial})"
            PAIRED_DEVS="${PAIRED_DEVS} ${PAIRS[$serial]} ${dev}"
        else
            PAIRS[$serial]="$dev"
        fi
    done
fi

# ─── 手动配对输入（serial 无法自动配对时） ───
SINGLE_DEVS=""
for dev in $IB_DEVS; do
    echo "$PAIRED_DEVS" | grep -qw "$dev" || SINGLE_DEVS="${SINGLE_DEVS} $dev"
done
if [ -n "$SINGLE_DEVS" ]; then
    echo ""
    echo -e "${YELLOW}未自动配对设备:${SINGLE_DEVS}${NC}"
    echo "  可手动配对: 输入形如 'mlx5_0:mlx5_1' (空格分隔多对)，Enter 跳过"
    read -p "  手动配对: " -r manual
    if [ -n "$manual" ]; then
        for pair in $manual; do
            a="${pair%%:*}"; b="${pair##*:}"
            [ -n "$a" ] && [ -n "$b" ] && PAIRED_DEVS="${PAIRED_DEVS} $a $b"
        done
    fi
fi

if [ -z "$PAIRED_DEVS" ]; then
    echo -e "${YELLOW}[WARN] 无配对设备，无法打流（需两根线互联或回环头）${NC}"
    exit 1
fi

# ─── 测试选择 ───
echo ""
echo "  测试项:"
echo "    [1] ib_write_bw (写带宽)"
echo "    [2] ib_read_bw  (读带宽)"
echo "    [3] 全部"
read -p "选择 (1-3, 默认 3): " -r tsel
[ -z "$tsel" ] && tsel=3

test_init "ib"
bash "${SCRIPT_DIR}/test/test_server_info.sh" --append "$REPORT_LOG" --out "$REPORT_DIR" 2>/dev/null || true
start_ts=$(date +%s)

# 逐对打流（PAIRED_DEVS 是成对的：srv cli srv cli...）
# 注意：perftest 无地址参数即 server 模式——client 端必须传对端 IP，否则两端互等挂起（v1.33.3）
TEST_INDEX=0
read -ra PD <<< "$PAIRED_DEVS"
for ((i=0; i<${#PD[@]}; i+=2)); do
    srv="${PD[$i]}"; cli="${PD[$((i+1))]}"
    [ -z "$srv" ] || [ -z "$cli" ] && continue
    TEST_INDEX=$((TEST_INDEX + 1))
    echo "" | tee -a "$REPORT_LOG"
    echo -e "${CYAN}━━━ 对 ${TEST_INDEX}: ${srv} (S) <-> ${cli} (C) ━━━${NC}" | tee -a "$REPORT_LOG"

    # client 端目标 IP：ibdev2netdev 映射 IB 口 → netdev → IPv4（无 IP 无法打流，SKIP 提示）
    srv_net=$(ibdev2netdev 2>/dev/null | grep -w "$srv" | awk '{print $NF}' | head -1)
    srv_ip=""
    [ -n "$srv_net" ] && srv_ip=$(ip -4 addr show "$srv_net" 2>/dev/null | awk '/inet /{print $2; exit}' | cut -d/ -f1)
    if [ -z "$srv_ip" ]; then
        echo -e "${YELLOW}[SKIP] ${srv} 对端 netdev(${srv_net:-?}) 无 IPv4（未配 IP），无法打流${NC}" | tee -a "$REPORT_LOG"
        continue
    fi

    case "$tsel" in
        1|3)
            LOGFILE="${REPORT_DIR}/ib_write_bw_${srv}_${cli}.log"
            # server 无地址即 server 模式（perftest 无 -S 标志，-S 是 --sl 服务等级——勿加）；client 传对端 IP 并整体 timeout 防挂起
            timeout 20 ib_write_bw -d "$srv" -F -s 4194304 > /dev/null 2>&1 &
            SRV_PID=$!
            sleep 2
            run_and_log "timeout 20 ib_write_bw -d '$cli' '$srv_ip' -F -s 4194304 --report_gbits 2>&1" "$LOGFILE"
            rc=$?
            kill $SRV_PID 2>/dev/null
            test_record "ib_write_bw_${srv}_${cli}" "$LOGFILE" "$start_ts" "$rc"
            ;;
        2|3)
            LOGFILE="${REPORT_DIR}/ib_read_bw_${srv}_${cli}.log"
            timeout 20 ib_read_bw -d "$srv" -F -s 4194304 > /dev/null 2>&1 &
            SRV_PID=$!
            sleep 2
            run_and_log "timeout 20 ib_read_bw -d '$cli' '$srv_ip' -F -s 4194304 --report_gbits 2>&1" "$LOGFILE"
            rc=$?
            kill $SRV_PID 2>/dev/null
            test_record "ib_read_bw_${srv}_${cli}" "$LOGFILE" "$start_ts" "$rc"
            ;;
    esac
done

test_finish "ib"
