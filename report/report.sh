#!/bin/bash
# =============================================================================
#EN: HwScope — report generator (thin entry: parse args → source parts → dispatch)
#EN:
#EN: Turns one collection directory into reports. Reads existing logs only and never
#EN: re-collects hardware, so it is safe to re-run any number of times.
#EN:
#EN: Usage:
#EN:   bash report/report.sh <collection-dir> [options]
#EN:   bash report/report.sh <collection-dir> --acceptance     # acceptance sheet
#EN:
#EN: Output (default = all four, written into <collection-dir>):
#EN:   hwscope_report.json    machine-readable; stable field names for downstream tools
#EN:   hwscope_report.md      master report (human-readable)
#EN:   hwscope_report.txt     plain-text version
#EN:   hwscope_report.html    styled HTML with a side navigation bar
#EN:   hwscope_hwinfo.{md,html,csv}  hardware info sheet (copy-friendly: model + qty, no caveats,
#EN:                          plus per-part serials; CSV = whole-machine SN table, Excel-ready)
#EN:
#EN: Options:
#EN:   --acceptance           acceptance sheet hwscope_acceptance.{md,html}
#EN:                          ** separate branch ** — after a parser/render change run the
#EN:                          script twice (plain, then with this flag) or the sheet stays stale
#EN:   --hwinfo               only the hardware info sheet hwscope_hwinfo.{md,html,csv}
#EN:   --json | --md | --txt  write a single format only (--md also regenerates the .html)
#EN:   --both                 legacy alias: json + md (+ html)
#EN:   --baseline <dir>       diff against a previous collection (scalars / SN sets / firmware)
#EN:   --test-dir <dir>       attach a stress-test result directory (logs/test/<TS>)
#EN:   --fld-dir <dir>        attach NVIDIA FLD diagnostics
#EN:   --bmc-verify           run the OS-vs-BMC cross-check (off by default)
#EN:   -h, --help [en|zh]     show this help (default English; `-h zh` for Chinese)
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
# HwScope — 报告生成器（薄入口：解析参数 → source 各部件 → 按格式分发）
#
# 把一个采集目录转成报告。**只读日志、不重新采集**，可反复执行。
#
# 用法:
#   bash report/report.sh <采集目录> [选项]
#   bash report/report.sh <采集目录> --acceptance        # 生成验收清单
#
# 输出（默认四件套，写入采集目录）:
#   hwscope_report.json    机器可读，字段名稳定，供下游工具消费
#   hwscope_report.md      主报告（给人看）
#   hwscope_report.txt     纯文本版
#   hwscope_report.html    带侧边目录的样式化 HTML
#   hwscope_hwinfo.{md,html,csv}  硬件信息清单（面向复制：型号+数量不带括号解释，另附逐件 SN；
#                          CSV = 全机 SN 总表，Excel 直接打开）
#
# 选项:
#   --acceptance           验收清单 hwscope_acceptance.{md,html}
#                          **独立分支**——改动解析/渲染后必须调用两次（先不带、再带该参数），
#                          否则验收清单仍是上一次的内容
#   --hwinfo               只生成硬件信息清单 hwscope_hwinfo.{md,html,csv}
#   --json | --md | --txt  只生成单一格式（--md 会一并刷新 .html）
#   --both                 兼容旧写法：json + md（含 html）
#   --baseline <目录>      与上一次采集对比（标量 / SN 集合 / 固件版本变化）
#   --test-dir <目录>      关联压测结果目录（logs/test/<时间戳>）
#   --fld-dir <目录>       关联 NVIDIA FLD 诊断日志
#   --bmc-verify           执行 OS 与 BMC 的交叉校验（默认关闭）
#   -h, --help [en|zh]     显示本帮助（默认英文；`-h zh` 中文）
#
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
#
# 实现: 本文件只做装配——report/lib（辅助 + 规格库）+ report/sections（数据解析 ×10，顺序即依赖）
#       + report/gen（生成器 ×7）依次 source 后分发。v1.35.0 自 tools/report.sh 拆分（行为不变）。
# 依赖: lib/common.sh（颜色 / 帮助）、lib/platform.sh（形态分类）、lib/nvlink.sh（NVLink 解析）
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # 项目根（report/ 的上级）
REPORT_DIR="${SCRIPT_DIR}/report"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true
parse_help "$@"
source "${SCRIPT_DIR}/lib/platform.sh" 2>/dev/null || true   # v1.46.2：detect_gpu_vendors / classify_machine
source "${SCRIPT_DIR}/lib/nvlink.sh" 2>/dev/null || true
source "${SCRIPT_DIR}/lib/amd_schema.sh" 2>/dev/null || true   # v1.68.15：新版 amd-smi 平铺转换（报告端兜底用）

# ─── 参数解析（兼容: report.sh [dir] [--acceptance|--json|--md|--txt|--both] [--test-dir <path>] [--baseline <dir>] [--bmc-verify] [--fld-dir <dir>]） ───
OUT=""; FORMAT=""; TEST_DIR=""; BASELINE_DIR=""; FLD_DIR=""
BMC_VERIFY=0   # OS-BMC 一致性校验默认关闭（对比项/单侧数据判定仍在完善；需用时 --bmc-verify 开启）
while [ $# -gt 0 ]; do
    case "$1" in
        --json|--md|--txt|--both|--acceptance|--hwinfo) FORMAT="$1"; shift ;;
        --bmc-verify) BMC_VERIFY=1; shift ;;
        --test-dir)
            TEST_DIR="$2"
            if [ -z "$TEST_DIR" ] || [ ! -d "$TEST_DIR" ]; then
                echo -e "${RED}[ERROR] --test-dir 需要有效压测目录路径（如 logs/test/20260818120000）${NC}"; exit 1
            fi
            shift 2 ;;
        --baseline)
            BASELINE_DIR="$2"
            if [ -z "$BASELINE_DIR" ] || [ ! -d "$BASELINE_DIR" ]; then
                echo -e "${RED}[ERROR] --baseline 需要有效历史采集目录路径${NC}"; exit 1
            fi
            shift 2 ;;
        --fld-dir)
            # DGX FLD 诊断日志目录（NVIDIA Field Diagnostic logs-<TS>/，run.log + summary.csv；v1.37.0）
            FLD_DIR="$2"
            if [ -z "$FLD_DIR" ] || [ ! -d "$FLD_DIR" ]; then
                echo -e "${RED}[ERROR] --fld-dir 需要有效 FLD 诊断日志目录（如 logs-20251026-145655）${NC}"; exit 1
            fi
            shift 2 ;;
        --*) echo -e "${YELLOW}[WARN] 未知参数: $1${NC}"; shift ;;
        *)  [ -z "$OUT" ] && OUT="$1"; shift ;;
    esac
done
if [ -z "$OUT" ]; then
    OUT=$(ls -dt "${SCRIPT_DIR}/output"/*/ 2>/dev/null | head -1 | sed 's|/$||')
fi
[ -z "$OUT" ] || [ ! -d "$OUT" ] && echo -e "${RED}[ERROR] 未找到采集目录: $OUT${NC}" && exit 1
[ -z "$FORMAT" ] && FORMAT="both"
echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}[REPORT] 开始生成报告...${NC}"
echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}[REPORT] 解析目录: ${OUT}${NC}"

# ─── 装配：解析辅助 + 规格库 + 数据解析段 + 生成器 ───
# source 顺序 = 原 report.sh 行序（依赖链：变量解析依赖辅助函数；sections 间有先后依赖，
# 如 GPU_DIR 定义在 30_gpu 之前、GPU_DETAILS 依赖 gpu_spec 函数——勿调整顺序）
source "${REPORT_DIR}/lib/report_common.sh"
source "${REPORT_DIR}/lib/gpu_spec.sh"
for _s in 10_env_mb_cpu 20_gpu 30_storage_gpu_extra 40_network_bmc 50_nvlink_dcgm 60_nic_fan_temp 65_nic_accounting 70_psu_raid_hba 80_fw_power_bmc_verify 90_test_baseline; do
    source "${REPORT_DIR}/sections/${_s}.sh"
done
unset _s
# 设备形态分类（v1.46.2）：读日志信号（chassis/ECC/BMC/GPU），零新采集
if command -v classify_machine >/dev/null 2>&1; then
    classify_machine "$OUT"
fi
for _g in gen_common gen_json gen_md gen_txt gen_html gen_acceptance gen_bmc_verify gen_hwinfo; do
    source "${REPORT_DIR}/gen/${_g}.sh"
done
unset _g

# ─── 按格式分发生成 ───
case "$FORMAT" in
    --json) gen_json ;;
    --md)   gen_md; gen_html ;;
    --txt)  gen_txt ;;
    --acceptance) gen_acceptance ;;
    --hwinfo) gen_hwinfo; gen_hwinfo_csv ;;
    *)      gen_json; gen_md; gen_txt; gen_html; gen_hwinfo; gen_hwinfo_csv ;;
esac
[ "$BMC_VERIFY" -eq 1 ] && gen_bmc_verify

echo -e "${GREEN}[REPORT] 生成完成${NC}"
# v1.50.6：验收清单是独立分支（v1.48.91）——只跑报告会让验收件停留在旧版本生成结果，
#   表现成"改动没生效"（实测踩过）。此处显式提示，避免静默踩坑。
case "${FORMAT:-}" in
    --acceptance) ;;
    *) echo -e "${CYAN}[REPORT] 提示：验收清单（hwscope_acceptance.*）需单独调用 report.sh <采集目录> --acceptance 生成${NC}" ;;
esac
echo ""
