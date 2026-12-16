#!/bin/bash
# =============================================================================
# HwScope — Hardware Scope: Server Hardware Inspection & Data Collection System
#
# Author  : YanHui / Hermes Agent
# Version : 1.68.15 (2026-10)
# License : Apache 2.0
#
# 要求：LANG=en_US.UTF-8 或 C.UTF-8（避免中文乱码）
# 用法：
#   sudo bash hwscope.sh                              # 全部采集
#   sudo bash hwscope.sh --modules gpu,storage         # 只采部分模块
#   sudo bash hwscope.sh --skip bmc,nvsm               # 跳过某些模块
#   sudo bash hwscope.sh --parallel                    # 并行采集
#   sudo bash hwscope.sh --quiet                       # 静默模式
#   sudo bash hwscope.sh --output /data/collect        # 指定输出目录
#   sudo bash hwscope.sh --force                       # 覆盖已有目录
#   sudo bash hwscope.sh --help                        # 帮助
#   sudo bash hwscope.sh --version                     # 版本
#
# =============================================================================
#
# ⚠️  CRLF error?  Run:  bash fixcrlf.sh && sudo bash hwscope.sh

set -uo pipefail

# ─── 检查 locale（非 UTF-8 时尝试切换，不影响系统环境） ───
if [ "$(locale charmap 2>/dev/null)" != "UTF-8" ]; then
    for _try in LC_ALL=C.UTF-8 LC_ALL=C.utf8 LC_ALL=en_US.UTF-8 LANG=C.UTF-8 LANG=C.utf8 LANG=en_US.UTF-8; do
        # shellcheck disable=SC2163  # 有意测试 export 变量名（探测可用 locale），非导出变量值
        if export "$_try" 2>/dev/null && [ "$(locale charmap 2>/dev/null)" = "UTF-8" ]; then
            break
        fi
    done
    # 最终兜底：仍非 UTF-8 则强制 LC_ALL=C.UTF-8（即使 locale -a 没列出，部分系统仍可用）
    if [ "$(locale charmap 2>/dev/null)" != "UTF-8" ]; then
        export LC_ALL=C.UTF-8 2>/dev/null
        if [ "$(locale charmap 2>/dev/null)" != "UTF-8" ]; then
            echo "[WARN] 无可用 UTF-8 locale，中文日志可能乱码。安装: sudo locale-gen C.UTF-8" >&2
        fi
    fi
    unset _try
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ─── 加载公共库 ───
source "${SCRIPT_DIR}/lib/common.sh"
source "${SCRIPT_DIR}/lib/platform.sh"

# ─── 加载配置 ───
CONF_FILE="${SCRIPT_DIR}/conf/hwscope.conf"
[ -f "$CONF_FILE" ] && source "$CONF_FILE"

# ─── 模块注册表 ───
MODULES=(
    "01:motherboard:run_motherboard:主板/BIOS/机箱"
    "02:cpu:run_cpu:CPU 信息"
    "03:memory:run_memory:内存插槽/容量/速率"
    "04:gpu:run_gpu:GPU 信息"
    "05:nvswitch:run_nvswitch:NVSwitch 信息"
    "06:pcie:run_pcie:PCIe 拓扑/速率"
    "07:network:run_network:网络/IB/光模块"
    "08:storage:run_storage:存储设备(SATA/SAS/NVMe/SMART)"
    "09:raid:run_raid:RAID/HBA 卡信息"
    "10:psu:run_psu:电源 (PSU) 信息"
    "11:fan:run_fan:风扇 (FAN) 信息"
    "12:bmc:run_bmc:BMC/IPMI 带外信息"
    "13:nvsm:run_nvsm:NVSM 综合(条件)"
    "14:dcgm:run_dcgm:DCGM 诊断(条件)"
    "15:firmware:run_firmware:固件合规 (VBIOS/BMC/NIC/NVSwitch)"
    "16:power:run_power:能耗台账 (累计能耗)"
    "17:gpufw:run_gpufw:深度固件 GPU/NVSwitch/PEX (nvflash，默认关)"
    "99:os:run_os:OS 基础信息"
)

# ─── 模块开关映射 ───
declare -A MODULE_SWITCH
MODULE_SWITCH[motherboard]="${MODULE_MB:-1}"; MODULE_SWITCH[cpu]="${MODULE_CPU:-1}"
MODULE_SWITCH[memory]="${MODULE_MEMORY:-1}"; MODULE_SWITCH[gpu]="${MODULE_GPU:-1}"
MODULE_SWITCH[nvswitch]="${MODULE_NVSWITCH:-1}"; MODULE_SWITCH[pcie]="${MODULE_PCIE:-1}"
MODULE_SWITCH[network]="${MODULE_NETWORK:-1}"; MODULE_SWITCH[storage]="${MODULE_STORAGE:-1}"
MODULE_SWITCH[raid]="${MODULE_RAID:-1}"; MODULE_SWITCH[psu]="${MODULE_PSU:-1}"
MODULE_SWITCH[fan]="${MODULE_FAN:-1}"; MODULE_SWITCH[bmc]="${MODULE_BMC:-1}"
MODULE_SWITCH[nvsm]="${MODULE_NVSM:-1}"; MODULE_SWITCH[dcgm]="${MODULE_DCGM:-1}"
MODULE_SWITCH[firmware]="${MODULE_FIRMWARE:-1}"; MODULE_SWITCH[power]="${MODULE_POWER:-1}"
MODULE_SWITCH[gpufw]="${MODULE_GPUFW:-0}"    # ★默认 0：需要停 GPU 服务卸驱动，验收时才开
MODULE_SWITCH[os]="${MODULE_OS:-1}"
# ─── 版本声明 ───
HWSCOPE_VERSION="v1.68.15"

# ─── 命令行参数 ───
SELECTED_MODULES=""; SKIP_MODULES=""; OUTPUT_BASE="${OUTPUT_BASE_DIR:-}"
BMC_AUTO="${BMC_AUTO:-1}"        # v1.54.5：不给 --bmc-ip 时自动从带内探测 BMC 地址（--no-bmc-auto 关闭）
FORCE_MODE="${FORCE:-0}"; STAMP_MODE=0; QUIET=0; PARALLEL=1; NO_MODULE=0; MODULE_PARALLEL=1
TEST_DIR=""

usage() {
    # v1.57.0：**默认英文**，`--lang zh` 或 `HWSCOPE_LANG=zh` 切中文。
    #   原因：Windows cmd/PowerShell 默认代码页与部分运维终端非 UTF-8，中文帮助会乱码；
    #   帮助是使用者的第一手信息，默认用纯 ASCII 更稳妥。
    if [ "$(hw_lang)" = "zh" ]; then
        echo "用法: $0 [OPTIONS]"
        echo "版本: ${HWSCOPE_VERSION} (2026-10)"
        echo ""
        echo "选项:"
        echo "  --modules gpu,storage           只采指定模块（逗号分隔）"
        echo "  --skip dcgm,nvsm                跳过指定模块"
        echo "  --parallel                      并行执行所有模块（默认开启）"
        echo "  --serial                        串行执行（实时输出每模块结果）"
        echo "  --no-parallel                   禁用模块内命令并行（降级为逐条执行）"
        echo "  --module-timeout N              单模块超时秒数（默认 600）"
        echo "  --sim [N]                       模拟模式：每模块等待 N 秒（默认 5）"
        echo "  --no-module                     跳过光模块查询（仅影响 07_network 光模块部分）"
        echo "  --test-dir /path/to/test         关联压测目录（logs/test/<SN>/），报告生成压测章节"
        echo "  --output /path/to/dir           指定输出目录"
        echo "  --force                         覆盖已有输出目录（默认即覆盖，保留兼容）"
        echo "  --stamp                         输出目录加时间戳后缀（保留多版本）"
        echo "  --bmc-ip <IP>                   BMC 地址（不给则从带内自动探测；密码交互输入，不落盘）"
        echo "  --bmc-auto / --no-bmc-auto      自动探测开关（默认开：带内读通道 1–11，通道 1 优先）"
        echo "  --bmc-user <user>               BMC 用户名（不给则从带内 user list 自动探测可用管理账户）"
        echo "  --bmc-pass <pass>               BMC 密码（明文参数；不给则交互输入）"
        echo "  --hgx-bmc-ip <IP>               HGX 基板 BMC 地址"
        echo "  --hgx-bmc-user <user>           HGX 基板 BMC 用户名（默认 admin）"
        echo "  --hgx-bmc-pass <pass>           HGX 基板 BMC 密码（明文参数）"
        echo "  --gpu-fw                        采集 GPU/NVSwitch/PEX 深度固件（nvflash；可选，按需开启；会停 GPU 服务、期间 GPU 不可用）"
        echo "  --gpu-baseboard-sn <SN>         GPU 模组底板序列号（BMC 不暴露该值时人工录入）"
        echo "  --gpu-baseboard-pn <PN>         GPU 模组底板部件号（人工录入）"
        echo "  --hmc-sn <SN>                   HMC（HGX 管理控制器）序列号（人工录入）"
        echo "  --hmc-pn <PN>                   HMC 部件号（人工录入）"
        echo "  --lang en|zh                    本次运行的语言（默认 en；等同 '-h zh' 的持久形式）"
        echo "  -q, --quiet                     静默模式（仅输出异常）"
        echo "  -h, --help [en|zh]              显示此帮助（默认英文；'-h zh' 看中文）"
        echo "  -v, --version                   显示版本"
        echo ""
        echo "可用模块:"
        for mod_info in "${MODULES[@]}"; do
            IFS=':' read -r num id fn desc <<< "$mod_info"
            echo "  ${num}. ${id} - ${desc}"
        done
        echo ""
        echo "示例:"
        echo "  sudo bash $0                              # 全部采集（默认并行）"
        echo "  sudo bash $0 --serial                     # 串行采集（实时输出）"
        echo "  sudo bash $0 --quiet                      # 并行静默采集"
        echo "  sudo bash $0 --modules gpu,storage        # 只采 GPU+存储"
        echo "  sudo bash $0 --no-bmc-auto                # 只采带内（KCS），不探测、不采带外"
        echo "  sudo bash $0 --bmc-ip 10.0.0.1            # 显式指定 BMC（会提示输入密码）"
        echo "  sudo bash $0 --bmc-ip 10.0.0.1 --bmc-user admin --bmc-pass 'xxx'   # 密码走参数（明文）"
        echo "  sudo bash $0 --bmc-ip 10.0.0.1 --hgx-bmc-ip 10.0.0.2   # HGX 双 BMC"
        return 0
    fi

    echo "Usage: $0 [OPTIONS]"
    echo "Version: ${HWSCOPE_VERSION} (2026-10)"
    echo ""
    echo "Options:"
    echo "  --modules gpu,storage           collect only the listed modules (comma separated)"
    echo "  --skip dcgm,nvsm                skip the listed modules"
    echo "  --parallel                      run all modules in parallel (default)"
    echo "  --serial                        run modules serially (streams per-module output)"
    echo "  --no-parallel                   disable per-module command parallelism"
    echo "  --module-timeout N              per-module timeout in seconds (default 600)"
    echo "  --sim [N]                       simulation mode: wait N seconds per module (default 5)"
    echo "  --no-module                     skip optical-module queries (07_network only)"
    echo "  --test-dir /path/to/test        attach a stress-test directory for the report chapter"
    echo "  --output /path/to/dir           output directory"
    echo "  --force                         overwrite existing output (already the default)"
    echo "  --stamp                         append a timestamp to the output directory"
    echo "  --bmc-ip <IP>                   BMC address (auto-detected in-band when omitted)"
    echo "  --bmc-auto / --no-bmc-auto      toggle in-band BMC address detection (default on)"
    echo "  --bmc-user <user>               BMC user name (auto-detected from in-band user list when omitted)"
    echo "  --bmc-pass <pass>               BMC password (plain argument; prompted when omitted)"
    echo "  --hgx-bmc-ip <IP>               HGX baseboard BMC address"
    echo "  --hgx-bmc-user <user>           HGX baseboard BMC user name (default admin)"
    echo "  --hgx-bmc-pass <pass>           HGX baseboard BMC password (plain argument)"
    echo "  --gpu-fw                        collect deep GPU/NVSwitch/PEX firmware (nvflash; optional, pauses GPU services)"
    echo "  --gpu-baseboard-sn <SN>         GPU baseboard serial (manual entry when the BMC does not expose it)"
    echo "  --hmc-sn <SN>                   HMC (HGX management controller) serial (manual entry when the BMC does not expose it)"
    echo "  --hmc-pn <PN>                   HMC part number (manual entry)"
    echo "  --gpu-baseboard-pn <PN>         GPU baseboard part number (manual entry)"
    echo "  --lang en|zh                    session-wide language (default en; same as '-h zh' but persistent)"
    echo "  -q, --quiet                     quiet mode (warnings and errors only)"
    echo "  -h, --help [en|zh]              show this help (default English; '-h zh' for Chinese)"
    echo "  -v, --version                   show version"
    echo ""
    echo "Modules:"
    for mod_info in "${MODULES[@]}"; do
        IFS=':' read -r num id fn desc <<< "$mod_info"
        case "$id" in
            motherboard) en="board / BIOS / chassis (dmidecode)" ;;
            cpu)         en="CPU model, cores, frequency policy" ;;
            memory)      en="DIMM slots, capacity, speed, ECC" ;;
            gpu)         en="GPUs via vendor tools (nvidia-smi / amd-smi / npu-smi / xpu-smi)" ;;
            nvswitch)    en="NVSwitch audit and fabric state" ;;
            pcie)        en="PCIe topology, links, LnkCap vs LnkSta" ;;
            network)     en="network and InfiniBand ports, cables, firmware" ;;
            storage)     en="storage devices, SMART, mount points" ;;
            raid)        en="RAID controllers and HBAs" ;;
            psu)         en="power supplies, per-PSU power, DCMI" ;;
            fan)         en="fans and temperatures" ;;
            bmc)         en="BMC/IPMI in-band and out-of-band" ;;
            nvsm)        en="NVIDIA NVSM (MGX certified systems only)" ;;
            dcgm)        en="DCGM diagnostics (level 1)" ;;
            firmware)    en="firmware compliance (VBIOS/BMC/NIC/NVSwitch)" ;;
            power)       en="power and energy accounting" ;;
            os)          en="OS, kernel, persistent kernel logs (XID/MCE)" ;;
            *)           en="$desc" ;;
        esac
        echo "  ${num}. ${id} - ${en}"
    done
    echo ""
    echo "Examples:"
    echo "  sudo bash $0                              # full collection (parallel)"
    echo "  sudo bash $0 --serial                     # serial, streams per-module output"
    echo "  sudo bash $0 --quiet                      # parallel, warnings only"
    echo "  sudo bash $0 --modules gpu,storage        # only GPU and storage"
    echo "  sudo bash $0 --no-bmc-auto                # in-band only, no out-of-band"
    echo "  sudo bash $0 --bmc-ip 10.0.0.1            # explicit BMC (password prompted)"
    echo "  sudo bash $0 --bmc-ip 10.0.0.1 --bmc-user admin --bmc-pass 'xxx'   # password as argument"
    echo "  sudo bash $0 --bmc-ip 10.0.0.1 --hgx-bmc-ip 10.0.0.2   # two BMCs (host + HGX)"
    echo ""
    echo "Language: help and banner default to English (HWSCOPE_LANG=en); set --lang zh or"
    echo "          HWSCOPE_LANG=zh for Chinese. Collection output itself is unchanged."
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --modules)  [ -n "${2:-}" ] || { echo -e "${RED}错误: --modules 需要模块列表（如 gpu,storage）${NC}"; usage; exit 1; }; SELECTED_MODULES="$2"; shift 2 ;;
        --skip)     [ -n "${2:-}" ] || { echo -e "${RED}错误: --skip 需要模块列表（如 dcgm,nvsm）${NC}"; usage; exit 1; }; SKIP_MODULES="$2"; shift 2 ;;
        --output)   [ -n "${2:-}" ] || { echo -e "${RED}错误: --output 需要目录路径${NC}"; usage; exit 1; }; OUTPUT_BASE="$2"; shift 2 ;;
        --force)    FORCE_MODE=1; shift ;;
        --stamp)    STAMP_MODE=1; shift ;;
        --parallel) PARALLEL=1; shift ;;
        --serial)   PARALLEL=0; shift ;;
        --no-parallel) MODULE_PARALLEL=0; shift ;;
        --module-timeout)
            if [[ "${2:-}" =~ ^[0-9]+$ ]]; then MODULE_TIMEOUT="$2"; shift 2; else echo -e "${RED}错误: --module-timeout 需要正整数秒数${NC}"; exit 1; fi ;;
        --sim)
            # 模拟模式：每模块等待 N 秒（--sim 或 --sim N，N 默认 5）
            if [[ "${2:-}" =~ ^[0-9]+$ ]]; then SIM_DELAY="$2"; shift 2; else SIM_DELAY=5; shift; fi ;;
        --no-module) NO_MODULE=1; shift ;;
        # v1.64.0：深度固件（GPU/NVSwitch/PEX，需停 GPU 服务卸驱动）——默认关，本参数一次性开启
        --gpu-fw|--deep-fw) MODULE_GPUFW=1; shift ;;
        --test-dir)
            if [ -z "${2:-}" ] || [ ! -d "$2" ]; then
                echo -e "${RED}错误: --test-dir 需要有效压测目录路径（如 logs/test/20260818120000）${NC}"; exit 1
            fi
            TEST_DIR="$2"; shift 2 ;;
        # v1.53.45：BMC 直连参数（不给则沿用 conf；密码一律运行时交互输入，不接受命令行/环境变量）
        --bmc-auto)        BMC_AUTO=1; shift ;;
        --no-bmc-auto)     BMC_AUTO=0; shift ;;
        --bmc-ip)          [ -n "${2:-}" ] || { echo -e "${RED}错误: --bmc-ip 需要 BMC 地址${NC}"; exit 1; }; BMC_IP="$2"; shift 2 ;;
        --bmc-user)        [ -n "${2:-}" ] || { echo -e "${RED}错误: --bmc-user 需要用户名${NC}"; exit 1; }; BMC_USER="$2"; BMC_USER_EXPLICIT=1; export BMC_USER; shift 2 ;;
        --hgx-bmc-ip)      [ -n "${2:-}" ] || { echo -e "${RED}错误: --hgx-bmc-ip 需要 HGX 基板 BMC 地址${NC}"; exit 1; }; HGX_BMC_IP="$2"; shift 2 ;;
        --hgx-bmc-user)    [ -n "${2:-}" ] || { echo -e "${RED}错误: --hgx-bmc-user 需要用户名${NC}"; exit 1; }; HGX_BMC_USER="$2"; shift 2 ;;
        # v1.62.7：BMC 密码支持**命令行明文传入**（跟随参数，与 ipmitool -P 的官方用法一致）——
        #   现场批量采集/远程调用时不必再交互输入。规矩（见 AGENTS.md 安全约定·BMC 特例）：
        #   密码可以出现在命令行参数里，但**禁止进入任何日志/报告/归档**；
        #   采集命令内部仍通过 IPMI_PASSWORD 环境变量传递，不出现在 ps / 日志 header。
        --bmc-pass|--bmc-password)
                           [ -n "${2:-}" ] || { echo -e "${RED}错误: --bmc-pass 需要密码${NC}"; exit 1; }
                           BMC_PASS="$2"; BMC_PASS_EXPLICIT=1; export BMC_PASS; shift 2 ;;
        --hgx-bmc-pass|--hgx-bmc-password)
                           [ -n "${2:-}" ] || { echo -e "${RED}错误: --hgx-bmc-pass 需要密码${NC}"; exit 1; }
                           HGX_BMC_PASS="$2"; HGX_BMC_PASS_EXPLICIT=1; export HGX_BMC_PASS; shift 2 ;;
        # v1.67.7：GPU 模组底板 SN 人工录入（BMC 不暴露时按铭牌填）
        --gpu-baseboard-sn)
                           [ -n "${2:-}" ] || { echo -e "${RED}错误: --gpu-baseboard-sn 需要序列号${NC}"; exit 1; }
                           GPU_BASEBOARD_SN="$2"; shift 2 ;;
        # v1.67.34：HMC 型号/SN 人工录入（BMC 不暴露时按标签填）
        --hmc-sn)
                           [ -n "${2:-}" ] || { echo -e "${RED}错误: --hmc-sn 需要序列号${NC}"; exit 1; }
                           HMC_SN="$2"; shift 2 ;;
        --hmc-pn)
                           [ -n "${2:-}" ] || { echo -e "${RED}错误: --hmc-pn 需要部件号${NC}"; exit 1; }
                           HMC_PN="$2"; shift 2 ;;
        --gpu-baseboard-pn)
                           [ -n "${2:-}" ] || { echo -e "${RED}错误: --gpu-baseboard-pn 需要部件号${NC}"; exit 1; }
                           GPU_BASEBOARD_PN="$2"; shift 2 ;;
        -q|--quiet) QUIET=1; shift ;;
        # v1.57.1：`-h zh` / `--help zh` / `--help=zh` 直接指定帮助语言（默认英文）
        -h|--help)  hw_set_lang "${2:-}"; usage; exit 0 ;;
        --help=*)   hw_set_lang "${1#*=}"; usage; exit 0 ;;
        # v1.57.0：帮助与横幅语言（默认英文，防非 UTF-8 终端乱码）
        --lang)   [ -n "${2:-}" ] || { echo "--lang requires en|zh" >&2; exit 1; }
                  case "$2" in zh*|ZH*|cn*|CN*) HWSCOPE_LANG=zh ;; *) HWSCOPE_LANG=en ;; esac
                  export HWSCOPE_LANG; shift 2 ;;
        --lang=*) case "${1#*=}" in zh*|ZH*|cn*|CN*) HWSCOPE_LANG=zh ;; *) HWSCOPE_LANG=en ;; esac
                  export HWSCOPE_LANG; shift ;;
        -v|--version) echo "HwScope ${HWSCOPE_VERSION} (2026-10) — Hardware Scope"
                      echo "Author: YanHui / Hermes Agent · License: Apache 2.0"
                      echo "https://github.com/YanHuiStar/hwscope"
                      exit 0 ;;
        *) echo -e "${RED}错误: 未知参数 $1${NC}"; usage; exit 1 ;;
    esac
done

# v1.64.0：模块开关在脚本加载时已按 conf 定稿，而 --gpu-fw 是**参数解析阶段**才置 MODULE_GPUFW=1，
#   必须在解析后重新同步一次，否则 --gpu-fw 不生效（实测：带参数仍打印「配置已禁用」）。
MODULE_SWITCH[gpufw]="${MODULE_GPUFW:-0}"

# ─── v1.62.8：BMC 密码的第二来源——环境变量（无人值守首选）────────────────────────
# 优先级：`--bmc-pass <pw>`（命令行，已在上方解析时赋值） > 环境变量 HWSCOPE_BMC_PASSWORD
#         > conf/hwscope.conf 的 BMC_PASS > 运行时交互输入。
# 为什么加：BMC IP 本身默认自动探测（BMC_AUTO=1），现场最常见的诉求是"**一个参数都不给，也能
#   把带外采完**"。把密码放环境变量比放命令行更安全（不进 argv / ps），配合自动探测即可完全无人值守：
#     HWSCOPE_BMC_PASSWORD='***' sudo -E bash hwscope.sh
#     （注意 sudo 需 -E 才传递环境变量）
# 环境变量是"本次运行覆盖"语义：只要没显式给 --bmc-pass，就用它（优先于 conf 里的 BMC_PASS）
if [ "${BMC_PASS_EXPLICIT:-0}" -eq 0 ] 2>/dev/null && [ -n "${HWSCOPE_BMC_PASSWORD:-}" ]; then
    BMC_PASS="$HWSCOPE_BMC_PASSWORD"; export BMC_PASS
fi
if [ "${HGX_BMC_PASS_EXPLICIT:-0}" -eq 0 ] 2>/dev/null && [ -n "${HWSCOPE_HGX_BMC_PASSWORD:-}" ]; then
    HGX_BMC_PASS="$HWSCOPE_HGX_BMC_PASSWORD"; export HGX_BMC_PASS
fi

# ─── 校验 --modules/--skip 模块名是否有效 ───
validate_module_names() {
    local list="$1" flag="$2"
    local -a valid_ids
    for mod_info in "${MODULES[@]}"; do
        IFS=':' read -r _n _id _f _d <<< "$mod_info"
        valid_ids+=("$_id")
    done
    local unknown=""
    IFS=',' read -ra names <<< "$list"
    for n in "${names[@]}"; do
        n=$(echo "$n" | tr -d ' ')
        [ -z "$n" ] && continue
        local found=0
        for vid in "${valid_ids[@]}"; do
            [ "$n" = "$vid" ] && found=1 && break
        done
        [ "$found" -eq 0 ] && unknown="${unknown} ${n}"
    done
    if [ -n "$unknown" ]; then
        echo -e "${RED}[ERROR] ${flag} 存在未知模块:${unknown}${NC}"
        echo "  可用: ${valid_ids[*]}"
        exit 1
    fi
}
[ -n "$SELECTED_MODULES" ] && validate_module_names "$SELECTED_MODULES" "--modules"
[ -n "$SKIP_MODULES" ] && validate_module_names "$SKIP_MODULES" "--skip"
# 归一化去空格：校验与执行过滤口径一致（--modules "gpu, storage" 与 "gpu,storage" 等价，防过滤漏采）
SELECTED_MODULES="$(echo "$SELECTED_MODULES" | tr -d ' ')"
SKIP_MODULES="$(echo "$SKIP_MODULES" | tr -d ' ')"

# ─── 机器标识 ───
MACHINE_ID=$(detect_machine_id)

# ─── 输出目录（v1.45.6 语义反转，用户方案）───
# 默认：output/<SN>/（或 UUID/时间戳兜底）——采集=当前状态快照，重复采集直接覆盖（机器可能换配件，
#       旧快照不代表现状）；历史数据每次采集结束自动归档 logs/<SN>-<TS>.tar.gz，覆盖不丢数据
# --stamp：output/<SN>-<时间戳>/——保留多版本（换配件前后对比/追溯）
local_timestamp=$(date '+%Y%m%d%H%M%S')
if [ -z "$OUTPUT_BASE" ]; then
    OUTPUT_BASE="${SCRIPT_DIR}/output/${MACHINE_ID}"
    if [ -d "$OUTPUT_BASE" ] && [ "$STAMP_MODE" -ne 1 ]; then
        echo "[INFO] output/${MACHINE_ID}/ 已存在——本次采集将覆盖（历史数据已由上次归档保留在 logs/；如需多版本对比用 --stamp）"
    fi
fi
# --stamp：目录已存在（默认 SN 目录或 --output 指定路径）→ 追加时间戳后缀保留多版本
# （v1.45.10：此前仅默认路径生效，--output 指定已存在目录 + --stamp 会直接报错，与 --stamp 语义矛盾）
if [ "$STAMP_MODE" -eq 1 ] && [ -d "$OUTPUT_BASE" ]; then
    OUTPUT_BASE="${OUTPUT_BASE}-${local_timestamp}"
fi

if [ -d "$OUTPUT_BASE" ]; then
    if [ "$STAMP_MODE" -eq 1 ]; then
        # --stamp 时间戳后缀同秒冲突（1 秒内重跑）：拒绝，避免混写
        echo -e "${RED}[ERROR] 输出目录已存在: ${OUTPUT_BASE}${NC}"; echo "（--stamp 目录含时间戳，1 秒内重跑请等待或指定 --output）"; exit 1
    else
        # 默认覆盖模式：rm -rf 清理防旧文件残留（v1.45.6：覆盖 = 采集最新状态，历史已归档 logs/）
        # rm -rf 护栏：归一化绝对路径后拒绝 系统根/一级目录/家目录/过短路径（防 --output 误敲灾难性删除）
        _out_parent=$(cd "$(dirname "$OUTPUT_BASE")" 2>/dev/null && pwd 2>/dev/null)
        [ -n "$_out_parent" ] && OUTPUT_BASE="${_out_parent}/$(basename "$OUTPUT_BASE")"
        case "$OUTPUT_BASE" in
            /|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var)
                echo -e "${RED}[ERROR] 拒绝删除系统目录: ${OUTPUT_BASE}${NC}"; exit 1 ;;
            /[a-zA-Z0-9_-]*)
                # v1.48.7 修正：glob * 含 / 会把多级路径误判为一级（如 /opt/Tools/hwscope/output/<SN> 被拦）。
                # 一级目录判定 = 首段后无斜杠（[^/]* 不含 /）
                case "$OUTPUT_BASE" in
                    /*/*) ;;  # 二级及以上：放行
                    *) echo -e "${RED}[ERROR] 拒绝删除一级目录: ${OUTPUT_BASE}（只允许删除二级及以上目录，请检查 --output 参数）${NC}"; exit 1 ;;
                esac ;;
        esac
        # v1.68.9（审查 P-02）：原判定写反——输出目录在 $HOME 之下就拦（误杀 ~/hwscope/output/SN）。
        #   应拦的是「输出目录 == $HOME」或「输出目录是 $HOME 的上级」（${HOME} 以输出目录为前缀）。
        if [ -n "${HOME:-}" ] && { [ "$OUTPUT_BASE" = "$HOME" ]            || [ "${HOME#${OUTPUT_BASE%/}/}" != "$HOME" ]; }; then
            echo -e "${RED}[ERROR] 拒绝删除家目录: ${OUTPUT_BASE}${NC}"; exit 1
        fi
        if [ "${#OUTPUT_BASE}" -lt 6 ]; then
            echo -e "${RED}[ERROR] 输出路径过短，拒绝删除: ${OUTPUT_BASE}（请检查 --output 参数）${NC}"; exit 1
        fi
        # 覆盖前归档校验（v1.45.10）：默认覆盖的安全性依赖"上次归档成功"，但归档可能因磁盘满/中断失败——
        # 校验 logs/ 该机器最新归档 ≥ 目录内容最新 mtime；无归档或有过期内容 → 先补归档，补档失败拒绝覆盖
        # v1.52.2（E9）：只在后缀确实是 --stamp 的时间戳时剥离——裸 sed 's/-[0-9]\{14\}$//' 会把机器标识
        #   本身以 14 位纯数字结尾的情形一并吃掉，导致归档路径错位（找不到历史归档 → 误判需补归档）。
        #   判据收紧为：尾部 14 位数字 且 首位为 2（20xx 年代的时间戳）。
        _sn_base=$(basename "$OUTPUT_BASE")
        _sn_ts=$(printf '%s' "$_sn_base" | grep -oE -- '-[0-9]{14}$' | tr -d '-' || true)
        case "${_sn_ts:0:1}" in
            2) _sn_id="${_sn_base%-"$_sn_ts"}" ;;
            *) _sn_id="$_sn_base" ;;
        esac
        mkdir -p "${SCRIPT_DIR}/logs"
        _latest_arch=$(ls -t "${SCRIPT_DIR}/logs/"${_sn_id}-*.tar.gz 2>/dev/null | head -1)
        if [ -z "$_latest_arch" ] || [ -n "$(find "$OUTPUT_BASE" -type f -newer "$_latest_arch" -print -quit 2>/dev/null)" ]; then
            _rescue_arch="${SCRIPT_DIR}/logs/${_sn_id}-$(date '+%Y%m%d%H%M%S').tar.gz"
            if tar czf "$_rescue_arch" -C "$(dirname "$OUTPUT_BASE")" "$(basename "$OUTPUT_BASE")" 2>/dev/null; then
                echo "[INFO] 检测到未归档数据，已补归档: $(basename "$_rescue_arch")"
            else
                rm -f "$_rescue_arch"
                echo -e "${RED}[ERROR] 目录含上次未归档的数据且补归档失败（磁盘满？），拒绝覆盖——请手动备份 ${OUTPUT_BASE} 后重试${NC}"
                exit 1
            fi
        fi
        rm -rf "$OUTPUT_BASE"
        echo -e "${YELLOW}[WARN] 覆盖已有输出目录: ${OUTPUT_BASE}（历史数据在 logs/ 归档）${NC}"
    fi
fi
mkdir -p "$OUTPUT_BASE"

# ─── 执行日志 ───
# ⚠️ TTY 判断必须在此处**执行之前**完成并存下来。
#   原因：`exec > >(tee ...)` 会把本进程的 stdout 换成**进程替换的管道**，
#   此后 `[ -t 1 ]` 恒假——而转圈动画与清行动画都靠它判断（曾因此**从未显示过**）。
#   tee 会照常把内容写到终端，视觉上一切正常，所以这个失效长期无人察觉。
if [ -t 1 ]; then IS_TTY=1; else IS_TTY=0; fi
LOG_FILE="${OUTPUT_BASE}/hwscope.log"
exec > >(tee -a "$LOG_FILE") 2>&1

# ─── 平台检测 ───
detect_platform

# ─── IPMI 预热 ───
ipmi_preheat

# ─── v1.67.11：检测 NVIDIA 诊断态（FLD / one-diag / mods.ko 接管 GPU）───────────
#   实测事故：FLD 跑诊断时（02:06:13 插入诊断驱动 mods.ko、nvidia 驱动被卸）另一台机器上
#   我们并发跑采集，网络模块的 `mst status`/`mlxconfig` 占着 /dev/mst，导致 FLD 的
#   `mst restart --with_lpcdev` 报 `mst_pciconf module is in use` → `Unable to start MST`。
#   规则：检测到诊断态就**让路**——跳过 MST 相关采集（不碰 /dev/mst），并在报告/验收里
#   说明「GPU 由诊断驱动接管」，不把「GPU 未接管」误判成硬件 FAIL。
FLD_ACTIVE=0; FLD_REASON=""
if grep -qE '^mods[[:space:]]' /proc/modules 2>/dev/null; then
    FLD_ACTIVE=1; FLD_REASON="诊断驱动 mods.ko 已加载"
# v1.67.17：**pgrep 自匹配陷阱** —— `pgrep -f 'fieldiag|…'` 会匹配到"包含该模式的命令行"本身
#   （实测：采集跑在 `bash -c pgrep -af 'fieldiag|…'` 这种包装里时，包装命令自匹配 → 误判诊断态，
#   采集被永久让路）。用字符类技巧 [f]ieldiag 让模式不匹配自身。
elif pgrep -af '[f]ieldiag|[o]ne_?diag|[n]vdebug' >/dev/null 2>&1; then
    FLD_ACTIVE=1; FLD_REASON="FLD/one-diag/nvdebug 进程在运行"
fi
if [ "$FLD_ACTIVE" -eq 1 ]; then
    export FLD_ACTIVE FLD_REASON
    echo -e "${YELLOW}[WARN] 检测到 NVIDIA 诊断态（${FLD_REASON}）：本次将跳过 MST 相关采集（mlxconfig/mlxlink/mst），"
    echo -e "       避免与诊断工具争用 /dev/mst；GPU 相关判定按「诊断接管」处理，不当成硬件故障。${NC}"
    # 落一个标记文件，让报告端（只读生成器）也能知道"这次是诊断态下采的"
    mkdir -p "${OUTPUT_BASE}/os" 2>/dev/null
    { echo "# NVIDIA 诊断态标记（v1.67.11）"
      echo "reason=${FLD_REASON}"
      echo "effect=跳过 MST 相关采集（mlxconfig/mlxlink/mst status）；GPU 未接管属诊断接管，非硬件故障"
      echo "note=等诊断（FLD/one-diag/nvdebug）跑完、nvidia 驱动重新加载后再采集，才能得到完整 GPU/网络固件数据"
    } > "${OUTPUT_BASE}/os/fld_active.log" 2>/dev/null
fi

# ─── 汇总文件 ───
SUMMARY_FILE="${OUTPUT_BASE}/summary.txt"

# ─── v1.67.7：GPU 模组底板 SN 人工录入 → 落盘（报告端读它，标注「人工录入」）───
#   为什么要落盘：报告是只读生成器，不能依赖运行时变量；采集一次、报告可反复生成。
MANUAL_BB_FILE="${OUTPUT_BASE}/bmc/gpu_baseboard_manual.log"
if [ -n "${GPU_BASEBOARD_SN:-}" ] || [ -n "${GPU_BASEBOARD_PN:-}" ]; then
    mkdir -p "${OUTPUT_BASE}/bmc" 2>/dev/null
    {
        echo "# 人工录入（--gpu-baseboard-sn / conf: GPU_BASEBOARD_SN）——非 BMC 读取值"
        echo "SN=${GPU_BASEBOARD_SN:-}"
        echo "PN=${GPU_BASEBOARD_PN:-}"
    } > "$MANUAL_BB_FILE" 2>/dev/null
    echo -e "${BLUE}[INFO] GPU 模组底板 SN 采用人工录入值（报告将标注来源）${NC}"
elif [ -f "$MANUAL_BB_FILE" ]; then
    rm -f "$MANUAL_BB_FILE" 2>/dev/null   # 本次没给值 → 清掉上一轮残留，避免旧值混入新采集
fi
# ─── v1.67.34：HMC SN/PN 人工录入 → 落盘（报告端读它并标注「人工录入」）───
MANUAL_HMC_FILE="${OUTPUT_BASE}/bmc/hmc_manual.log"
if [ -n "${HMC_SN:-}" ] || [ -n "${HMC_PN:-}" ]; then
    mkdir -p "${OUTPUT_BASE}/bmc" 2>/dev/null
    {
        echo "# 人工录入（--hmc-sn / --hmc-pn）——非 BMC 读取值"
        echo "SN=${HMC_SN:-}"
        echo "PN=${HMC_PN:-}"
    } > "$MANUAL_HMC_FILE" 2>/dev/null
    echo -e "${BLUE}[INFO] HMC 型号/SN 采用人工录入值（报告将标注来源）${NC}"
elif [ -f "$MANUAL_HMC_FILE" ]; then
    rm -f "$MANUAL_HMC_FILE" 2>/dev/null
fi
{
    echo "============================================================"
    echo "HwScope - Hardware Scope Collection"
    echo "Version  : ${HWSCOPE_VERSION}"
    echo "Hostname : $(hostname)"; echo "Platform : ${PLATFORM} (GPU: ${GPU_COUNT:-0})"
    echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"; echo "Output   : ${OUTPUT_BASE}"
    echo "============================================================"; echo ""
} > "$SUMMARY_FILE"

# 备份配置但脱敏密码（config_backup.conf 会随归档包外发，禁止明文凭据落盘）
# 模式兼容 export 前缀/等号空格；sed 失败时写占位符而非原文（防明文凭据外泄）
sed -E 's/^(export[[:space:]]+)?(BMC_PASS|HGX_BMC_PASS)[[:space:]]*=.*/\2="***REDACTED***"/' "$CONF_FILE" > "${OUTPUT_BASE}/config_backup.conf" 2>/dev/null \
    || echo "# config backup (BMC password redacted)" > "${OUTPUT_BASE}/config_backup.conf" 2>/dev/null || true

# ─── v1.53.45：BMC 密码获取（交互优先，不落盘、不进 ps/history）───
#   仅当给了 BMC IP 且密码为空时触发；三种来源：
#     ① /dev/tty 可读（本地 sudo 运行、或 ssh -t 到远端）→ 终端提示输入
#     ② stdin 非终端（remote_collect 通过管道递过来）→ 读一行
#     ③ 都不满足（如 cron）→ 跳过并提示
#   已有值（远程管道 export、或 conf 里填过）直接沿用，不再提示。
_bmc_prompt_pass() {
    local _var="$1" _label="$2" _from_auto="${3:-0}"
    [ -n "${!_var:-}" ] && return 0
    local _p=""
    # v1.54.5：自动探测/手工补录得到 IP 时，密码等 ${BMC_PASS_TIMEOUT_AUTO:-20}s 即可跳过，
    #   且不刷 WARN（无人值守批量采集不该因没人看着就报错）。显式 --bmc-ip 仍用 300s + WARN。
    local _tmo="${BMC_PASS_TIMEOUT:-300}" _quiet=0 _hint=""
    # v1.54.9（审查 P3）：档位按**该 BMC 自己的地址来源**决定，不再用全局单标志——
    #   否则"主 BMC 来自自动探测"会把显式传入的 --hgx-bmc-ip 也压到 20s 静默档。
    if [ "$_from_auto" -eq 1 ] 2>/dev/null; then
        _tmo="${BMC_PASS_TIMEOUT_AUTO:-20}"; _quiet=1; _hint="（回车跳过带外）"
    fi
    # 顺序很重要：**stdin 是管道时优先读 stdin**（remote_collect 通过管道递密码的场景），
    # 再回退到 /dev/tty 交互提示。反过来会死锁 —— 无交互终端时 /dev/tty 存在且"可读"，
    # 但 read 永远等不到输入（WSL / CI / nohup 实测：脚本挂到 timeout 124、零输出）。
    if [ ! -t 0 ]; then
        # P3-1：管道分支也加超时 —— 若 stdin 是一条不关闭的管道（挂着的 ssh 会话等），
        #   无超时的 read 会无限阻塞，把采集变成"卡住"
        IFS= read -r -t "$_tmo" _p || true
    elif [ -r /dev/tty ]; then
        printf '%s%s: ' "$_label" "$_hint" > /dev/tty
        # 超时兜底：无人值守时最多等 BMC_PASS_TIMEOUT 秒（默认 300），超时按"未输入"继续
        IFS= read -rs -t "$_tmo" _p < /dev/tty || true
        printf '\n' > /dev/tty
    fi
    if [ -n "$_p" ]; then
        export "$_var=$_p"
    elif [ "$_quiet" -eq 1 ]; then
        # 自动探测场景：没输密码 = 明确跳过带外，**并清掉与之配对的 IP**
        #   （v1.54.9 审查 P2：原来只清主 BMC，HGX 的 IP 留着 → 仍发 3 条必失败 lanplus + 刷 WARN）
        unset "$_var" 2>/dev/null || true
        case "$_var" in
            BMC_PASS)
                # v1.56.9：清空 BMC_IP 前先记下"本次曾确定到地址"——否则模块侧只能笼统报
                #   「未配置带外 BMC 地址（BMC_IP 为空）」，而控制台刚说过"已探测到地址"，
                #   两处文案互相矛盾，现场容易误判为故障。
                [ -n "${BMC_IP:-}" ] && { BMC_IP_DETECTED="$BMC_IP"; export BMC_IP_DETECTED; }
                BMC_IP="";     export BMC_IP ;;
            HGX_BMC_PASS)
                [ -n "${HGX_BMC_IP:-}" ] && { HGX_BMC_IP_DETECTED="$HGX_BMC_IP"; export HGX_BMC_IP_DETECTED; }
                HGX_BMC_IP=""; export HGX_BMC_IP ;;
        esac
        echo -e "${YELLOW}[INFO] 未提供 BMC 密码，跳过带外采集（仅带内 KCS）${NC}" >&2
    else
        # v1.54.9：提示语用可读部件名——原写法 ${_var%%_PASS}_BMC 会拼成 "HGX_BMC_BMC"
        case "$_var" in HGX_BMC_PASS) _who="HGX 基板 BMC" ;; *) _who="BMC" ;; esac
        echo -e "${YELLOW}[WARN] ${_label} 未输入，${_who} 带外采集可能失败${NC}" >&2
    fi
    unset _p
}
# v1.68.4：判断候选 BMC 地址是否与某个本机网卡同网段（纯 awk，mawk 兼容——不用 and()）
#   用法: _ip_same_subnet <候选IP> <本机CIDR(ip/prefix)>；同网段返回 0
# v1.68.5：BMC 地址连通性测试——先试 TCP 443（Redfish HTTPS，通了就说明能采），再退回 ping
#   （有些平台禁 ICMP 但 443 通，反之亦然）。超时各 2s，绝不会拖慢采集。
_bmc_ip_reachable() {
    local _ip="$1"
    [ -n "$_ip" ] || return 1
    if command -v timeout >/dev/null 2>&1 && command -v bash >/dev/null 2>&1; then
        timeout 2 bash -c "exec 3<>/dev/tcp/${_ip}/443" 2>/dev/null && return 0
    fi
    if command -v ping >/dev/null 2>&1; then
        # Linux ping：-c1 -W1（1 秒超时）；外面再套 timeout 2 兜底
        if command -v timeout >/dev/null 2>&1; then
            timeout 2 ping -c1 -W1 "$_ip" >/dev/null 2>&1 && return 0
        else
            ping -c1 -W1 "$_ip" >/dev/null 2>&1 && return 0
        fi
        # Windows/git-bash 的 ping 语法不同（-n 1 -w 毫秒）——只在 Windows 内核下才试，
        #   在 Linux 上写 `-w 1000` 会被当成 1000 秒 deadline，直接卡死
        case "$(uname -s 2>/dev/null)" in
            MINGW*|MSYS*|CYGWIN*) ping -n 1 -w 1000 "$_ip" >/dev/null 2>&1 && return 0 ;;
        esac
    fi
    return 1
}

_ip_same_subnet() {
    awk -v a="$1" -v c="$2" 'BEGIN{
        split(c, t, "/"); if (t[2] == "") exit 1
        p = t[2] + 0
        split(a, x, "."); split(t[1], y, ".")
        full = int(p / 8); rem = p % 8
        for (i = 1; i <= full; i++) if ((x[i] + 0) != (y[i] + 0)) exit 1
        if (rem > 0) {
            d = 2 ^ (8 - rem)
            if (int((x[full + 1] + 0) / d) != int((y[full + 1] + 0) / d)) exit 1
        }
        exit 0
    }'
}

# ─── v1.54.5：带外 BMC 地址自动探测（仅当没给 --bmc-ip 时）───
#   依据：带内（KCS）读 BMC 的 LAN 配置**不需要密码**，所以本机采集能自己问出来。
#   **默认通道 1**（IPMI 规范第一个 LAN 通道，多数厂商把共享/专用口配在这里）；
#   只有通道 1 为空（0.0.0.0 / 169.254.x）才按 2→11 继续找（规范共 11 个通道）——实测有机器 ch1=0.0.0.0、
#   ch7=169.254.x、ch8=真实管理口，故取第一个「非 0.0.0.0 / 非 169.254.x」的 IPv4，
#   并把命中的通道号打印出来（1 命中时注明"默认通道"，非 1 时说明 1 为什么不可用）。
BMC_AUTO_CHANNEL=""; BMC_PASS_FROM_AUTO=0; HGX_PASS_FROM_AUTO=0
# v1.56.5：先判「本机到底有没有 BMC 硬件」——没有就**完全不问**带外地址。
#   实测痛点：无 BMC 平台（或 ipmitool 未装）时，下面的交互补录分支照样弹一次
#   「请手输带外 BMC IP」，20s 超时/需回车跳过，看着像"必须有 BMC 才能用"。
#   判据用硬件存在性（KCS 字符设备 / sysfs 类），与"带内能不能读"分开：
#   有 BMC 但 KCS 无响应的情况仍应询问（用户可能知道带外 IP）。
BMC_HW_PRESENT=0
[ -e /dev/ipmi0 ] && BMC_HW_PRESENT=1
if [ "$BMC_HW_PRESENT" -eq 0 ]; then
    for _f in /dev/ipmi*; do [ -e "$_f" ] && { BMC_HW_PRESENT=1; break; }; done 2>/dev/null
fi
if [ "$BMC_HW_PRESENT" -eq 0 ] && [ -d /sys/class/ipmi ]; then
    [ -n "$(ls -A /sys/class/ipmi 2>/dev/null)" ] && BMC_HW_PRESENT=1
fi
#   能力探测代替 uid 判断：先用一条 `ipmitool mc info`（带内 KCS）确认带内可用——
#   不可用就整块跳过（否则 14 个通道各等一次超时，白拖十几秒）。
if [ -z "${BMC_IP:-}" ] && [ "${BMC_AUTO:-1}" -eq 1 ] 2>/dev/null && check_cmd ipmitool \
   && timeout 5 ipmitool mc info >/dev/null 2>&1; then
    _cands=""
    # IPMI 规范里通道编号 1–11（通道 0 是"当前通道"，不是实体通道）；12 以上不存在，
    #   旧写法扫到 14 会白跑 3 次 Invalid channel，慢 BMC 上要多等几秒。
    for _ch in 1 2 3 4 5 6 7 8 9 10 11; do
        _ip=$(timeout "${IPMI_TIMEOUT_FAST:-30}" ipmitool lan print "$_ch" 2>/dev/null \
              | awk -F: '/^IP Address[ ]*:/ && $0 !~ /Source/ {v=$2; gsub(/[ \t]/,"",v); if (v != "" && v != "0.0.0.0" && v !~ /^169[.]254[.]/) print v; exit}')
        [ -n "$_ip" ] && _cands="${_cands}${_ch}|${_ip}\n"
    done
    if [ -n "$_cands" ]; then
        # v1.68.5：多个通道都有地址时**逐条做连通性测试**，用可达的那条（同网段优先排序）：
        #   · 通道 1 常是手工设的固定 IP（可能在旧网段/不可达），其它通道是 DHCP 到的本机网段；
        #   · 先按「与本机网段匹配」排序，再逐条测（TCP 443 或 ping），第一个可达的即选用；
        #   · **全部不可达** → 明确提示「IP 不可达」并清空 BMC_IP，12_bmc/16_power 因 BMC_IP 为空
        #     自动跳过带外 IPMI 与 Redfish（不再每条命令等 20s 超时、不再刷 exit=28 报错）。
        _host_cidrs=$(ip -o -4 addr show scope global 2>/dev/null | awk '{print $4}' | tr '\n' ' ')
        _first_cand=$(printf '%b' "$_cands" | head -1)
        _ordered=""
        while IFS='|' read -r _c _a; do
            [ -n "$_a" ] || continue
            for _cidr in $_host_cidrs; do
                if _ip_same_subnet "$_a" "$_cidr"; then _ordered="${_ordered}${_c}|${_a}\n"; break; fi
            done
        done < <(printf '%b' "$_cands")
        while IFS='|' read -r _c _a; do
            [ -n "$_a" ] || continue
            case "$_ordered" in *"${_c}|${_a}"*) continue ;; esac
            _ordered="${_ordered}${_c}|${_a}\n"
        done < <(printf '%b' "$_cands")

        _picked=""; _probe_log=""
        while IFS='|' read -r _c _a; do
            [ -n "$_a" ] || continue
            if [ "${HWSCOPE_SKIP_BMC_PROBE:-0}" = "1" ]; then _picked="${_c}|${_a}"; break; fi
            if _bmc_ip_reachable "$_a"; then _picked="${_c}|${_a}"; break; fi
            _probe_log="${_probe_log:+${_probe_log}；}通道${_c}=${_a} 不可达"
        done < <(printf '%b' "$_ordered")

        if [ -n "$_picked" ]; then
            BMC_AUTO_CHANNEL=$(printf '%s' "$_picked" | cut -d'|' -f1)
            BMC_IP=$(printf '%s' "$_picked" | cut -d'|' -f2)
            export BMC_IP
            _first_ch=$(printf '%s' "$_first_cand" | cut -d'|' -f1)
            _first_ip=$(printf '%s' "$_first_cand" | cut -d'|' -f2)
            echo -e "${CYAN}[INFO] 带内探测到 BMC 地址: ${BMC_IP}（通道 ${BMC_AUTO_CHANNEL}，连通性测试可达）${NC}"
            if [ "$BMC_AUTO_CHANNEL" != "$_first_ch" ]; then
                echo -e "${CYAN}[INFO] 通道 ${_first_ch} 的 ${_first_ip} 未选用（${_probe_log}）——已改用可达的通道 ${BMC_AUTO_CHANNEL}${NC}"
            fi
            _n=$(printf '%b' "$_cands" | grep -c .)
            if [ "$_n" -gt 1 ]; then
                echo -e "${CYAN}[INFO] 共 ${_n} 个通道配了地址: $(printf '%b' "$_cands" | tr '\n' ' ')（已取通道 ${BMC_AUTO_CHANNEL}；要指定请用 --bmc-ip）${NC}"
            fi
            BMC_PASS_FROM_AUTO=1
            BMC_PROBE_DONE=1     # 已按连通性选路，别再探一次
        else
            # 全部不可达：跳过带外（IPMI-LAN + Redfish），只采带内
            BMC_UNREACHABLE=1; export BMC_UNREACHABLE
            BMC_IP=""; unset BMC_IP
            BMC_AUTO_CHANNEL=""
            echo -e "${YELLOW}[WARN] BMC 地址不可达（已测试：${_probe_log}）——跳过带外 IPMI 与 Redfish 采集（不产生超时报错），只采带内${NC}"
            echo -e "${YELLOW}       如需带外采集：确认管理网接线后加 --bmc-ip <可达地址>，或先在本机 ping 一下 BMC 地址${NC}"
        fi
        # ─── v1.62.9：**BMC 账户也自动探测**（用户口径：一般取 ID 2）────────────────
        # 从同一通道的 `ipmitool user list <ch>` 挑真正能用的管理账户：
        #   要求 IPMI Msg = true 且 Channel Priv Limit = ADMINISTRATOR；优先账户名 admin
        #   （实测 B300/AMI BMC 通道 1 上 ID2=admin、ID3=Administrator 都可用 → 取 ID2），
        #   其次 ID 升序第一个可用账户；通道 8 上 ID3 的 IPMI Msg=false 不会被选中。
        # 仅在用户**没有显式给 --bmc-user** 时生效（BMC_USER_EXPLICIT=1 不覆盖）。
        # 只覆盖「默认 admin」：conf 里自定义过用户名（如 root/ADMIN）时尊重配置，不擅自替换
        if [ -n "${BMC_IP:-}" ] && [ "${BMC_USER_EXPLICIT:-0}" -eq 0 ] 2>/dev/null && [ "${BMC_USER:-admin}" = "admin" ]; then
            _bu=$(timeout "${IPMI_TIMEOUT_FAST:-30}" ipmitool user list "${BMC_AUTO_CHANNEL}" 2>/dev/null \
                  | awk 'NR > 1 && NF >= 6 && $5 == "true" && $6 == "ADMINISTRATOR" && $2 != "" {
                             r = ($2 == "admin") ? 0 : (tolower($2) == "administrator" ? 1 : 2)
                             printf "%d|%s|%s\n", r, $1, $2
                         }' | sort -t'|' -k1,1n -k2,2n | head -1)
            if [ -n "$_bu" ]; then
                _buid=$(printf '%s' "$_bu" | cut -d'|' -f2)
                _buname=$(printf '%s' "$_bu" | cut -d'|' -f3)
                if [ -n "$_buname" ]; then
                    if [ "$_buname" = "${BMC_USER:-admin}" ]; then
                        echo -e "${CYAN}[INFO] 带内探测到 BMC 账户: ${_buname}（ID ${_buid}，通道 ${BMC_AUTO_CHANNEL}；与默认一致）${NC}"
                    else
                        echo -e "${CYAN}[INFO] 带内探测到 BMC 账户: ${_buname}（ID ${_buid}，通道 ${BMC_AUTO_CHANNEL}）——已替代默认 ${BMC_USER:-admin}${NC}"
                    fi
                    BMC_USER="$_buname"; export BMC_USER
                fi
            fi
            unset _bu _buid _buname
        fi
    elif [ "$BMC_HW_PRESENT" -eq 1 ] && [ -r /dev/tty ]; then
        # 探测不到（未配置 / 全 0.0.0.0 / 无带内权限）→ 交互补录，超时不阻塞无人值守
        printf '[输入] 未从带内探测到 BMC IP（各通道均为 0.0.0.0 / 169.254 或未配置）。\n        请手输带外 BMC IP（直接回车 = 本次不采带外）: ' > /dev/tty
        _ans=""
        IFS= read -r -t "${BMC_IP_PROMPT_TIMEOUT:-20}" _ans < /dev/tty || true
        printf '\n' > /dev/tty
        # v1.54.9（审查 P4）：手输 IP 先做点分十进制校验——手误（多空格/非法字符/网关地址）
        #   会白跑一轮 5 条必失败的带外命令（每条最多 30s 超时）才暴露。
        _try=0
        while [ "$_try" -lt 2 ]; do
            _try=$((_try+1))
            [ -z "$_ans" ] && break
            _ans=$(printf '%s' "$_ans" | tr -d '[:space:]')
            if printf '%s' "$_ans" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
                break
            fi
            printf '[输入] "%s" 不像 IPv4 地址，请重输（直接回车跳过带外）: ' "$_ans" > /dev/tty
            _ans=""
            IFS= read -r -t "${BMC_IP_PROMPT_TIMEOUT:-20}" _ans < /dev/tty || true
            printf '\n' > /dev/tty
        done
        if [ -n "$_ans" ] && printf '%s' "$_ans" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
            BMC_IP="$_ans"; export BMC_IP
            echo -e "${CYAN}[INFO] 使用手工输入的 BMC 地址: ${BMC_IP}${NC}"
            BMC_PASS_FROM_AUTO=1
        else
            echo -e "${YELLOW}[INFO] 未提供 BMC IP — 本次只采带内（KCS），不做带外采集${NC}"
        fi
    fi
fi

# v1.56.5：没有 BMC 硬件时明确说一句（否则静默跳过会让人以为漏采了带外）
if [ -z "${BMC_IP:-}" ] && [ "${BMC_HW_PRESENT:-0}" -eq 0 ] && [ "${BMC_AUTO:-1}" -eq 1 ] 2>/dev/null; then
    [ "${QUIET:-0}" -eq 1 ] 2>/dev/null || echo -e "${CYAN}[INFO] 未检测到本机 BMC 硬件（无 /dev/ipmi*、/sys/class/ipmi 为空）——跳过带外，只采带内${NC}"
fi

# v1.68.5：显式 --bmc-ip 也做一次连通性测试（不可达就跳过带外/Redfish，并明确提示）
if [ -n "${BMC_IP:-}" ] && [ "${HWSCOPE_SKIP_BMC_PROBE:-0}" != "1" ] && [ "${BMC_PROBE_DONE:-0}" != "1" ]; then
    if ! _bmc_ip_reachable "$BMC_IP"; then
        echo -e "${YELLOW}[WARN] 指定的 BMC 地址不可达: ${BMC_IP}（TCP 443 与 ping 均不通）——跳过带外 IPMI 与 Redfish 采集；请检查管理网接线/网段或换 --bmc-ip${NC}"
        BMC_UNREACHABLE=1; export BMC_UNREACHABLE
        BMC_IP=""; unset BMC_IP
    fi
fi

[ -n "${BMC_IP:-}" ]     && _bmc_prompt_pass BMC_PASS     "BMC 密码"         "${BMC_PASS_FROM_AUTO:-0}"
[ -n "${HGX_BMC_IP:-}" ] && _bmc_prompt_pass HGX_BMC_PASS "HGX 基板 BMC 密码" "${HGX_PASS_FROM_AUTO:-0}"

# ─── 模块执行 ───
echo ""
echo "========================================"
# v1.57.0：横幅跟随帮助语言（默认英文，避免非 UTF-8 终端乱码）
if [ "$(hw_lang)" = "zh" ]; then
    echo -e "${BLUE}HwScope - 服务器硬件巡检采集${NC}  ${HWSCOPE_VERSION}"
    echo "平台: ${PLATFORM} (GPU: ${GPU_COUNT:-0})"
else
    echo -e "${BLUE}HwScope - Server hardware inspection${NC}  ${HWSCOPE_VERSION}"
    echo "Platform: ${PLATFORM} (GPU: ${GPU_COUNT:-0})"
fi
# v1.58.1：**只在真正"刚开机"（<60 秒）且没识别到 GPU 时提示**，不再用 180 秒阈值。
#   原因：PCI 枚举在 BIOS POST 阶段完成，开机 2 分钟时 PCI 上有什么就是有什么；
#   原 180 秒判据让同批同型号机器里"开机 2 分钟那台"多出一项 WARN，凭空产生差异。
_up_sec=$(awk '{print $1}' /proc/uptime 2>/dev/null | cut -d. -f1)
case "${_up_sec:-}" in
    ''|*[!0-9]*) : ;;
    *)
        if [ "$_up_sec" -lt 60 ] 2>/dev/null && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
            echo -e "${YELLOW}[WARN] 系统开机仅 ${_up_sec} 秒且未识别到 GPU——GPU/网卡可能尚未枚举完成，建议 ≥1 分钟后再采${NC}"
        fi
        ;;
esac
echo "输出: ${OUTPUT_BASE}"
echo "时间: $(date '+%Y-%m-%d %H:%M:%S')"
echo "========================================"
echo ""

TOTAL_COUNT=0; FILE_COUNT=0
# v1.49.20：单模块超时默认 300 → 600（conf 亦为 600）。原因见 conf/hwscope.conf 注释：
#   慢 BMC 上 sensor list + sdr list 两份共享快照本身就要 240+240s，300s 必然把模块杀在中途。
#   集中定义常量，避免四处 `:-300` 各自漂移（本次即顺手统一）。
MODULE_TIMEOUT_DEFAULT=600
START_TS=$(date +%s); MOD_TIMES=""
export SIM_DELAY   # 模拟模式秒数（conf 读取，--sim 覆盖），子 shell 继承
export HWSCOPE_VERSION   # 版本号（模块独立进程 source common.sh 时写日志 header，缺失则显示 unknown）
export MODULE_PARALLEL   # 模块内命令并行开关（--no-parallel 置 0；模块在独立 bash 子进程执行，必须 export 才能继承）
export QUIET             # 静默模式（--quiet 置 1；模块子进程 run_and_log 需继承以抑制逐命令输出）
export NO_MODULE         # 跳光模块开关（--no-module 置 1；07_network 子进程需继承才生效，v1.33.5 修复）
# v1.49.20：OUTPUT_BASE 必须 export——共享 IPMI 快照、以及其它依赖"这次采集的输出目录"的逻辑都在
#   模块子进程里跑，而模块只拿到位置参数（$1=output_dir），`OUTPUT_BASE` 在子进程里是空的。
#   后果实证（v1.49.9 引入共享快照时埋下）：子进程把快照落到 `${OUTPUT_BASE:-${OUT:-/tmp}}/.ipmi_snapshot`
#   = **/tmp/.ipmi_snapshot**（全机共用），而父进程末尾的 `ipmi_snapshot_cleanup` 删的是
#   `<OUTPUT_BASE>/.ipmi_snapshot`（不存在）→ 清理恒为空操作、快照残留；TTL 3600s 内二次采集
#   会**静默复用上一轮的 BMC 传感器数据**（写进新输出目录，报告当本次数据渲染）。
export OUTPUT_BASE
export PLATFORM          # v1.54.45：模块子进程按平台形态生成 GPU 跳过文案（此前未 export，模块内恒为空）
# v1.54.3：BMC 参数必须 export（真机实测 2026-10-22 发现的 bug）
#   模块全部在**独立 bash 子进程**执行，只拿到位置参数（输出目录）；父进程里
#   `--bmc-ip` 解析出的 BMC_IP / BMC_USER / BMC_PASS 若不 export 就不进子进程环境，
#   而 12_bmc.sh 会 source conf/hwscope.conf，那里写的是 `BMC_IP="${BMC_IP:-}"`
#   → 子进程里 BMC_IP 被重新置空 → 只采带内（KCS），带外永远不跑，
#   表现为「给了 --bmc-ip 却看不到 -H/-I lanplus 命令」（v1.53.45 的指令行 BMC 配置因此从未生效）。
export BMC_IP BMC_USER BMC_PASS BMC_INTERFACE HGX_BMC_IP HGX_BMC_USER HGX_BMC_PASS
# timeout 兜底：精简容器可能无 timeout（coreutils）——缺失时直接执行（无超时保护，但模块不会因命令缺失而静默失败）
TIMEOUT_PREFIX="timeout ${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}}"
# v1.65.3：深度固件模块（17_gpufw）逐设备读 EEPROM（每颗 10–30s，HGX 可到 16 个设备），
#   600s 默认时限可能不够 → 单独给 3 倍（下限 900s）。模块内部已各自 timeout，这里只兜总时长。
# v1.65.5：**尾部模块**（必须等其它模块全部采完才能跑）——目前只有 gpufw：
#   它会停 nvidia-dcgm/fabricmanager/persistenced 并卸载 nvidia 驱动，若与 04_gpu/05_nvswitch/14_dcgm
#   并行执行，后者会在驱动被卸载的窗口里采集失败（nvidia-smi 报错）。
TAIL_MODULES="gpufw"
GPUFW_TIMEOUT=$(( ${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}} * 3 ))
# v1.67.16：12/bmc 也放宽 —— Redfish 详细采集（redfish_extra 预算 480s）+ 慢 BMC 的
#   sensor/sdr（各最多 240s）叠加会超过 600s 默认值，被 timeout 杀掉就等于白采。
BMC_TIMEOUT=$(( ${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}} * 2 ))
[ "${BMC_TIMEOUT}" -lt 900 ] && BMC_TIMEOUT=900
[ "${GPUFW_TIMEOUT}" -lt 900 ] && GPUFW_TIMEOUT=900
check_cmd timeout || TIMEOUT_PREFIX=""

if [ "$PARALLEL" -eq 1 ]; then
    # ═══════════════ 并行模式 ═══════════════
    echo -e "${CYAN}[QUEUE]${NC} 并行启动全部模块"

    MODULE_INFO=(); TAIL_INFO=()
    for mod_info in "${MODULES[@]}"; do
        IFS=':' read -r num id fn desc <<< "$mod_info"
        [ -n "$SELECTED_MODULES" ] && ! echo ",${SELECTED_MODULES}," | grep -qi ",${id}," && continue
        [ -n "$SKIP_MODULES" ]     && echo ",${SKIP_MODULES}," | grep -qi ",${id}," && continue
        [ "${MODULE_SWITCH[$id]:-1}" -ne 1 ] && continue

        MODULE_SCRIPT="${SCRIPT_DIR}/modules/${num}_${id}.sh"
        if [ ! -f "$MODULE_SCRIPT" ]; then
            echo -e "${RED}[ERROR] 模块脚本不存在: ${MODULE_SCRIPT}${NC}" >&2
            continue
        fi
        # v1.65.5：尾部模块先不启动，等其它模块全部完成后再串行执行
        case " ${TAIL_MODULES} " in
            *" ${id} "*)
                TAIL_INFO+=("${num}|${id}|${desc}")
                [ "$QUIET" -eq 1 ] || echo -e "${CYAN}[QUEUE]${NC} ${id} 为尾部模块，待其它模块完成后单独执行"
                continue ;;
        esac
        # v1.52.3（C6）：不再 source 模块。模块顶层会做 MODULE_DIR 计算并 source
        #   lib/common.sh + lib/platform.sh，在 hwscope.sh 上下文里重复加载一遍；
        #   这里改为按"函数定义行"判定模块是否可用。定义形式非常规时退回 source 方式
        #   （保持兼容），两种情况模块本体都由独立 bash 子进程执行。
        _mod_fn_ok=0
        if grep -qE "^[[:space:]]*${fn}[[:space:]]*\\(\\)" "$MODULE_SCRIPT" 2>/dev/null; then
            _mod_fn_ok=1
        else
            source "$MODULE_SCRIPT"
            declare -F "$fn" >/dev/null 2>&1 && _mod_fn_ok=1
        fi

        if [ "$_mod_fn_ok" -eq 1 ]; then
            mkdir -p "${OUTPUT_BASE}/${id}"
            # 导出 OUTPUT_DIR 供 module_end 落盘 WARN 计数（跨进程读取）
            export OUTPUT_DIR="${OUTPUT_BASE}/${id}"
            # v1.54.45：MODULE_ID 供 module_skip 落"整模块跳过"标记 → 汇总表显示 SKIP
            export MODULE_ID="$id"
            (
                start_ts=$(date +%s)
                reset_warn_count
                # 模块级超时保护：默认 300s/模块，防止命令卡死导致主脚本永久等待。
                # 原实现同进程调用（WARN 计数正确）；此处模块脚本独立执行（自 source common.sh），
                # 计数经 module_end 写入 ${id}/.warn_count 文件，主脚本读文件。
                # v1.65.3：gpufw 逐设备读 ROM（每颗 10–30s），600s 不够 → 用 GPUFW_TIMEOUT
                if [ "$id" = "gpufw" ]; then _tp="timeout ${GPUFW_TIMEOUT}"; elif [ "$id" = "bmc" ]; then _tp="timeout ${BMC_TIMEOUT:-900}"; else _tp="$TIMEOUT_PREFIX"; fi
                $_tp bash "${MODULE_SCRIPT}" "$OUTPUT_BASE" 2>&1
                mod_rc=$?
                echo "$(( $(date +%s) - start_ts ))" > "${OUTPUT_BASE}/.${id}_time"
                warn=$(cat "${OUTPUT_BASE}/${id}/.warn_count" 2>/dev/null || echo 0)
                # 超时(124)/信号中断(128+)时 module_end 不执行、WARN 不落盘 → 补记，避免超时模块误显示 0 WARN/OK
                if [ "$mod_rc" -eq 124 ] 2>/dev/null || [ "$mod_rc" -gt 128 ] 2>/dev/null; then
                    warn=$((warn + 1))
                    echo "[WARN] 模块超时/中断（exit=${mod_rc}，时限 $([ "$id" = "gpufw" ] && echo "${GPUFW_TIMEOUT}s" || echo "${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}}s")）——采集可能不完整，请检查对应模块日志" >> "${OUTPUT_BASE}/.${id}_log" 2>/dev/null
                elif [ "${mod_rc:-0}" -ne 0 ] 2>/dev/null; then
                    warn=$((warn + 1))
                    echo "[WARN] 模块异常退出（exit=${mod_rc}），采集可能不完整"
                fi
                echo "$warn" > "${OUTPUT_BASE}/.${id}_warn"
                rm -f "${OUTPUT_BASE}/${id}/.warn_count"   # 不计入模块文件数
                find "${OUTPUT_BASE}/${id}" -type f 2>/dev/null | wc -l > "${OUTPUT_BASE}/.${id}_files"
                touch "${OUTPUT_BASE}/.${id}_done"
            ) > "${OUTPUT_BASE}/.${id}_log" 2>&1 &
            MODULE_INFO+=("${num}|${id}|${desc}")
        fi
    done

    # ─── 等待循环：动画 + 模块完成即输出该模块完整日志 ───
    total=${#MODULE_INFO[@]}
    declared=0; chars='/-\|'; i=0
    # 总 deadline 兜底：模块子 shell 异常死亡（OOM/无 timeout 挂死）时防止无限转圈
    WAIT_DEADLINE=$(( $(date +%s) + total * ${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}} + 120 ))
    while [ "$declared" -lt "$total" ]; do
        # 超时兜底：强制收尾缺失模块（打 WARN，不再等待）
        if [ "$(date +%s)" -gt "$WAIT_DEADLINE" ]; then
            for info in "${MODULE_INFO[@]}"; do
                IFS='|' read -r num id desc <<< "$info"
                [ -f "${OUTPUT_BASE}/.${id}_done" ] && continue
                echo -e "${YELLOW}[WARN] 模块 ${id} 未在时限内完成（子进程可能异常退出），跳过等待${NC}" >&2
                export MODULE_ID="$id"
                echo "0" > "${OUTPUT_BASE}/.${id}_warn" 2>/dev/null
                find "${OUTPUT_BASE}/${id}" -type f 2>/dev/null | wc -l > "${OUTPUT_BASE}/.${id}_files" 2>/dev/null
                touch "${OUTPUT_BASE}/.${id}_done" "${OUTPUT_BASE}/.${id}_printed"
            done
            break
        fi
        # 动画行（仅 TTY）
        [ "$IS_TTY" -eq 1 ] && printf "\r\033[36m%c\033[0m 正在并行采集... %s/%s 模块完成" "${chars:$((i%4)):1}" "$declared" "$total"
        # 新完成模块 → 立即输出该模块日志
        for info in "${MODULE_INFO[@]}"; do
            IFS='|' read -r num id desc <<< "$info"
            [ -f "${OUTPUT_BASE}/.${id}_done" ] || continue
            [ -f "${OUTPUT_BASE}/.${id}_printed" ] && continue
            [ "$IS_TTY" -eq 1 ] && printf "\r\033[K"
            if [ "$QUIET" -eq 1 ]; then
                # 静默：模块完成输出摘要行（耗时 + 状态）+ 异常细节
                mtime=$(cat "${OUTPUT_BASE}/.${id}_time" 2>/dev/null || echo 0)
                warn=$(cat "${OUTPUT_BASE}/.${id}_warn" 2>/dev/null || echo 0)
                fmt=$(printf "%d:%02ds" $((mtime/60)) $((mtime%60)))
                st="OK"; [ "${warn:-0}" -gt 0 ] 2>/dev/null && st="WARN"   # v1.54.38 与并行分支口径对齐（防空值报 integer expression expected）
                echo -e "${CYAN}[${id}]${NC} ${st} [ ${fmt} ]"
                grep -E "\[WARN\]|SKIP" "${OUTPUT_BASE}/.${id}_log" 2>/dev/null
            else
                cat "${OUTPUT_BASE}/.${id}_log" 2>/dev/null
            fi
            touch "${OUTPUT_BASE}/.${id}_printed"
            declared=$((declared+1))
        done
        [ "$declared" -ge "$total" ] && break
        i=$((i+1)); sleep 0.2
    done
    [ "$IS_TTY" -eq 1 ] && printf "\r\033[K"


    # ─── v1.65.5 / v1.65.6：尾部模块（独占 GPU）在**其它模块日志全部打印完之后**才执行。
    #   为什么放在这里而不是等待循环之前：放在前面时，等待 .done 期间屏幕没有任何输出（无动画、
    #   模块日志也还没打印），看起来像卡死；实测用户以为输出被「[QUEUE] gpufw 为尾部模块」那行遮住了。
    if [ ${#TAIL_INFO[@]} -gt 0 ]; then
        # 等所有已派发模块完成（只看 .done 标记，不打印——正式输出由下面的等待循环做）
        _tail_wait=$(( $(date +%s) + ${#MODULE_INFO[@]} * ${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}} + 180 ))
        while :; do
            _undone=0
            for info in "${MODULE_INFO[@]}"; do
                IFS='|' read -r _n _i _d <<< "$info"
                [ -f "${OUTPUT_BASE}/.${_i}_done" ] || _undone=$((_undone + 1))
            done
            [ "$_undone" -eq 0 ] && break
            [ "$(date +%s)" -gt "$_tail_wait" ] && { echo -e "${YELLOW}[WARN] 尾部模块前置等待超时（仍有 ${_undone} 个模块未完成），继续执行${NC}" >&2; break; }
            sleep 2
        done
        for info in "${TAIL_INFO[@]}"; do
            IFS='|' read -r num id desc <<< "$info"
            MODULE_SCRIPT="${SCRIPT_DIR}/modules/${num}_${id}.sh"
            echo ""   # v1.66.3：与上一条模块日志之间留空行（实测会粘在「[BMC] 采集完成」后面）
            echo -e "${CYAN}[QUEUE]${NC} 执行尾部模块 ${num}/${id}（独占 GPU：停服务并卸载驱动，完成后自动恢复）"
            (
                start_ts=$(date +%s)
                reset_warn_count
                export OUTPUT_DIR="${OUTPUT_BASE}/${id}"
                export MODULE_ID="$id"
                mkdir -p "${OUTPUT_BASE}/${id}"
                timeout ${GPUFW_TIMEOUT} bash "${MODULE_SCRIPT}" "$OUTPUT_BASE" 2>&1
                mod_rc=$?
                echo "$(( $(date +%s) - start_ts ))" > "${OUTPUT_BASE}/.${id}_time"
                warn=$(cat "${OUTPUT_BASE}/${id}/.warn_count" 2>/dev/null || echo 0)
                if [ "$mod_rc" -eq 124 ] 2>/dev/null || [ "$mod_rc" -gt 128 ] 2>/dev/null; then
                    warn=$((warn + 1))
                    echo "[WARN] 模块超时/中断（exit=${mod_rc}，时限 ${GPUFW_TIMEOUT}s）"
                elif [ "${mod_rc:-0}" -ne 0 ] 2>/dev/null; then
                    warn=$((warn + 1))
                    echo "[WARN] 模块异常退出（exit=${mod_rc}），采集可能不完整"
                fi
                echo "$warn" > "${OUTPUT_BASE}/.${id}_warn"
                rm -f "${OUTPUT_BASE}/${id}/.warn_count"
                find "${OUTPUT_BASE}/${id}" -type f 2>/dev/null | wc -l > "${OUTPUT_BASE}/.${id}_files"
                touch "${OUTPUT_BASE}/.${id}_done"
            ) > "${OUTPUT_BASE}/.${id}_log" 2>&1
            # v1.68.9（审查 P-01）：文件名原来少了前导点 → 永远没人读、清理也删不到（会随归档外发）。
            #   补上点，并在模块结束后按与等待循环一致的规则输出到控制台。
            if [ "${QUIET:-0}" -eq 1 ]; then
                grep -E "\[WARN\]|SKIP" "${OUTPUT_BASE}/.${id}_log" 2>/dev/null
            else
                cat "${OUTPUT_BASE}/.${id}_log" 2>/dev/null
            fi
            MODULE_INFO+=("${num}|${id}|${desc}")
        done
        # 汇总按注册序号：把合并后的 MODULE_INFO 排序（尾部模块仍显示在 17 的位置）
        mapfile -t MODULE_INFO < <(printf '%s\n' "${MODULE_INFO[@]}" | sort -t'|' -k1,1n)
    fi


    # 汇总（summary.txt 按注册表顺序）
    # SUMMARY_TABLE：**按模块注册序号**（01→16→99）的表行，循环后统一打印到控制台。
    # 为什么需要它：并行模式下模块日志是「谁先完成谁先输出」，屏幕顺序随耗时变化、
    #   同一台机器两次采集都不一样，导致两份日志无法直接对比。这张表顺序固定，
    #   弥补实时输出无法排序的固有代价（实时性本身要保留：慢机上先看到快模块完成）。
    SUMMARY_TABLE=""
    for info in "${MODULE_INFO[@]}"; do
        IFS='|' read -r num id desc <<< "$info"
        warn=$(cat "${OUTPUT_BASE}/.${id}_warn" 2>/dev/null || echo 0)
        files=$(cat "${OUTPUT_BASE}/.${id}_files" 2>/dev/null || echo 0)
        mtime=$(cat "${OUTPUT_BASE}/.${id}_time" 2>/dev/null || echo 0)
        FILE_COUNT=$((FILE_COUNT + files))
        summary_append "$SUMMARY_FILE" "${num}.${id} (${desc})" "${files} files, ${mtime}s, ${warn} WARN"
        MOD_TIMES="${MOD_TIMES}${num}.${id}|${mtime}"$'\n'
        TOTAL_COUNT=$((TOTAL_COUNT + 1))
        # v1.54.45：模块整体跳过时显示 SKIP（原先一律 OK，实测机头 04/05/14 被跳却显示 OK）
        _st="OK"
        [ -f "${OUTPUT_BASE}/.${id}_skip" ] && _st="SKIP"
        [ "$_st" = "OK" ] && [ "${warn:-0}" -gt 0 ] 2>/dev/null && _st="WARN"
        SUMMARY_TABLE="${SUMMARY_TABLE}$(printf '%-14s %-5s %9s %7s' "${num}/${id}" "$_st" "${mtime}s" "${files}")"$'\n'
        rm -f "${OUTPUT_BASE}/.${id}_log" "${OUTPUT_BASE}/.${id}_warn" "${OUTPUT_BASE}/.${id}_skip" "${OUTPUT_BASE}/.${id}_files" "${OUTPUT_BASE}/.${id}_time" "${OUTPUT_BASE}/.${id}_done" "${OUTPUT_BASE}/.${id}_printed"
    done
    if [ -n "$SUMMARY_TABLE" ]; then
        echo ""
        echo -e "${CYAN}════════════ 采集汇总（按模块序号，与上方输出顺序无关）════════════${NC}"
        # 表头列宽换算（踩过一次坑）：printf 的 %-Ns 对多字节字符是按**字节数**补齐的，
        #   不是按显示宽度——中文 1 字 = 3 字节 = 2 显示列。
        #   设目标显示列为 W、中文串有 C 个字，则宽度参数应取 W + C（字节），这样
        #   「3C 字节 + (W+C-3C)=W-2C 个空格」= 显示 2C+(W-2C) = W 列，与数据行对齐。
        #   数据行为 %-14s %-5s %9s %7s（纯 ASCII，字节=列），故表头取：
        #     模块(2字)→%-16s、状态(2字)→%-7s、耗时(2字)→%11s、文件数(3字)→%-10s
        printf '  %-16s %-7s %11s %-10s\n' "模块" "状态" "耗时" "文件数"
        printf '%s' "$SUMMARY_TABLE" | sed 's/^/  /'
        echo -e "${CYAN}════════════════════════════════════════════════════════════════${NC}"
    fi
else
    # ═══════════════ 串行模式 ═══════════════
    # v1.52.3（C1）：串行分支此前从未初始化、也从不打印 SUMMARY_TABLE（并行分支才有），
    #   set -u 下读它会直接 unbound variable；这里初始化，循环结束后统一打印。
    SUMMARY_TABLE=""; SERIAL_TAIL=()
    for mod_info in "${MODULES[@]}"; do
        IFS=':' read -r num id fn desc <<< "$mod_info"
        [ -n "$SELECTED_MODULES" ] && ! echo ",${SELECTED_MODULES}," | grep -qi ",${id}," && { [ "$QUIET" -eq 1 ] || echo -e "${YELLOW}[SKIP] ${id} - 未在 --modules 列表中${NC}"; continue; }
        [ -n "$SKIP_MODULES" ] && echo ",${SKIP_MODULES}," | grep -qi ",${id}," && { [ "$QUIET" -eq 1 ] || echo -e "${YELLOW}[SKIP] ${id} - 在 --skip 列表中${NC}"; continue; }
        [ "${MODULE_SWITCH[$id]:-1}" -ne 1 ] && { [ "$QUIET" -eq 1 ] || echo -e "${YELLOW}[SKIP] ${id} - 配置已禁用${NC}"; continue; }

        MODULE_SCRIPT="${SCRIPT_DIR}/modules/${num}_${id}.sh"
        [ ! -f "$MODULE_SCRIPT" ] && { echo -e "${RED}[ERROR] 模块脚本不存在: ${MODULE_SCRIPT}${NC}"; continue; }
        # v1.65.5：尾部模块（独占 GPU）延后到所有模块之后执行
        case " ${TAIL_MODULES} " in
            *" ${id} "*)
                SERIAL_TAIL+=("${num}|${id}|${desc}")
                [ "$QUIET" -eq 1 ] || echo -e "${CYAN}[QUEUE]${NC} ${id} 为尾部模块，将在所有模块之后单独执行"
                continue ;;
        esac
        # v1.52.3（C6）：不再 source 模块。模块顶层会做 MODULE_DIR 计算并 source
        #   lib/common.sh + lib/platform.sh，在 hwscope.sh 上下文里重复加载一遍；
        #   这里改为按"函数定义行"判定模块是否可用。定义形式非常规时退回 source 方式
        #   （保持兼容），两种情况模块本体都由独立 bash 子进程执行。
        _mod_fn_ok=0
        if grep -qE "^[[:space:]]*${fn}[[:space:]]*\\(\\)" "$MODULE_SCRIPT" 2>/dev/null; then
            _mod_fn_ok=1
        else
            source "$MODULE_SCRIPT"
            declare -F "$fn" >/dev/null 2>&1 && _mod_fn_ok=1
        fi

        if [ "$_mod_fn_ok" -eq 1 ]; then
            start_ts=$(date +%s); mkdir -p "${OUTPUT_BASE}/${id}"
            reset_warn_count
            export OUTPUT_DIR="${OUTPUT_BASE}/${id}"
            export MODULE_ID="$id"        # v1.54.45：供 module_skip 落 SKIP 标记
            if [ "$id" = "gpufw" ]; then _tp="timeout ${GPUFW_TIMEOUT}"; elif [ "$id" = "bmc" ]; then _tp="timeout ${BMC_TIMEOUT:-900}"; else _tp="$TIMEOUT_PREFIX"; fi
            $_tp bash "${MODULE_SCRIPT}" "$OUTPUT_BASE" 2>&1
            mod_rc=$?
            warn_count=$(cat "${OUTPUT_BASE}/${id}/.warn_count" 2>/dev/null || echo 0)
            # 超时/信号中断补记（并行分支同逻辑）
            if [ "$mod_rc" -eq 124 ] 2>/dev/null || [ "$mod_rc" -gt 128 ] 2>/dev/null; then
                warn_count=$((warn_count + 1))
                echo -e "${YELLOW}[WARN] 模块超时/中断（exit=${mod_rc}，时限 $([ "$id" = "gpufw" ] && echo "${GPUFW_TIMEOUT}s" || echo "${MODULE_TIMEOUT:-${MODULE_TIMEOUT_DEFAULT}}s")）——采集可能不完整${NC}"
            elif [ "${mod_rc:-0}" -ne 0 ] 2>/dev/null; then
                warn_count=$((warn_count + 1))
                echo -e "${YELLOW}[WARN] 模块异常退出（exit=${mod_rc}），采集可能不完整${NC}"
            fi
            rm -f "${OUTPUT_BASE}/${id}/.warn_count"
            end_ts=$(date +%s); elapsed=$((end_ts - start_ts))
            mod_file_count=$(find "${OUTPUT_BASE}/${id}" -type f 2>/dev/null | wc -l)
            FILE_COUNT=$((FILE_COUNT + mod_file_count))
            summary_append "$SUMMARY_FILE" "${num}.${id} (${desc})" "${mod_file_count} files, ${elapsed}s, ${warn_count} WARN"
            MOD_TIMES="${MOD_TIMES}${num}.${id}|${elapsed}"$'\n'
            TOTAL_COUNT=$((TOTAL_COUNT + 1))
            # v1.51.4：与并行分支一致，收集「按模块序号」的汇总表行（串行时顺序本就一致，表格仍便于纵览）
            _st="OK"
            [ -f "${OUTPUT_BASE}/.${id}_skip" ] && _st="SKIP"     # v1.54.45：整模块跳过
            [ "$_st" = "OK" ] && [ "${warn_count:-0}" -gt 0 ] 2>/dev/null && _st="WARN"
            SUMMARY_TABLE="${SUMMARY_TABLE}$(printf '%-14s %-5s %9s %7s' "${num}/${id}" "$_st" "${elapsed}s" "${mod_file_count}")"$'\n'
            rm -f "${OUTPUT_BASE}/.${id}_skip"
        else
            echo -e "${RED}[ERROR] 函数 ${fn} 未在 ${MODULE_SCRIPT} 中定义${NC}"
        fi

    done

    # ─── v1.65.5：串行分支同样把尾部模块放到最后执行（独占 GPU）───
    if [ ${#SERIAL_TAIL[@]} -gt 0 ]; then
        for info in "${SERIAL_TAIL[@]}"; do
            IFS='|' read -r num id desc <<< "$info"
            MODULE_SCRIPT="${SCRIPT_DIR}/modules/${num}_${id}.sh"
            [ -f "$MODULE_SCRIPT" ] || continue
            echo ""   # v1.66.3：串行分支同补空行
            echo -e "${CYAN}[QUEUE]${NC} 执行尾部模块 ${num}/${id}（独占 GPU：停服务并卸载驱动，完成后自动恢复）"
            start_ts=$(date +%s); mkdir -p "${OUTPUT_BASE}/${id}"
            reset_warn_count
            export OUTPUT_DIR="${OUTPUT_BASE}/${id}"
            export MODULE_ID="$id"
            timeout ${GPUFW_TIMEOUT} bash "${MODULE_SCRIPT}" "$OUTPUT_BASE" 2>&1
            mod_rc=$?
            warn_count=$(cat "${OUTPUT_BASE}/${id}/.warn_count" 2>/dev/null || echo 0)
            if [ "$mod_rc" -eq 124 ] 2>/dev/null || [ "$mod_rc" -gt 128 ] 2>/dev/null; then
                warn_count=$((warn_count + 1))
                echo -e "${YELLOW}[WARN] 模块超时/中断（exit=${mod_rc}，时限 ${GPUFW_TIMEOUT}s）${NC}"
            elif [ "${mod_rc:-0}" -ne 0 ] 2>/dev/null; then
                warn_count=$((warn_count + 1))
                echo -e "${YELLOW}[WARN] 模块异常退出（exit=${mod_rc}），采集可能不完整${NC}"
            fi
            rm -f "${OUTPUT_BASE}/${id}/.warn_count"
            end_ts=$(date +%s); elapsed=$((end_ts - start_ts))
            mod_file_count=$(find "${OUTPUT_BASE}/${id}" -type f 2>/dev/null | wc -l)
            FILE_COUNT=$((FILE_COUNT + mod_file_count))
            summary_append "$SUMMARY_FILE" "${num}.${id} (${desc})" "${mod_file_count} files, ${elapsed}s, ${warn_count} WARN"
            MOD_TIMES="${MOD_TIMES}${num}.${id}|${elapsed}"$'\n'
            TOTAL_COUNT=$((TOTAL_COUNT + 1))
            _st="OK"
            [ -f "${OUTPUT_BASE}/.${id}_skip" ] && _st="SKIP"
            [ "$_st" = "OK" ] && [ "${warn_count:-0}" -gt 0 ] 2>/dev/null && _st="WARN"
            SUMMARY_TABLE="${SUMMARY_TABLE}$(printf '%-14s %-5s %9s %7s' "${num}/${id}" "$_st" "${elapsed}s" "${mod_file_count}")"$'\n'
            rm -f "${OUTPUT_BASE}/.${id}_skip"
        done
    fi

    # v1.65.5：串行分支里尾部模块是最后补跑的，汇总表要按模块序号重排（否则 17 显示在 99 之后）
    if [ -n "$SUMMARY_TABLE" ]; then
        SUMMARY_TABLE=$(printf '%s' "$SUMMARY_TABLE" | sort -t/ -k1,1n)
    fi

    # v1.52.3（C1）：串行分支此前只收集不打印——--serial 下完全看不到「按模块序号」的
    #   汇总表（并行分支一直都有）。这里补上与并行分支一致的打印块
    #   （表头列宽的换算说明见并行分支的注释）。
    if [ -n "$SUMMARY_TABLE" ]; then
        echo ""
        echo -e "${CYAN}════════════ 采集汇总（按模块序号）════════════${NC}"
        printf '  %-16s %-7s %11s %-10s\n' "模块" "状态" "耗时" "文件数"
        printf '%s' "$SUMMARY_TABLE" | sed 's/^/  /'
        echo -e "${CYAN}════════════════════════════════════════════════${NC}"
        echo ""
    fi
fi

# ─── 最终汇总 ───
{
    echo ""; echo "============================================================"
    echo "采集完成汇总"; echo "============================================================"
    echo "执行模块数 : ${TOTAL_COUNT}"; echo "总日志文件 : ${FILE_COUNT}"
    echo "输出目录   : ${OUTPUT_BASE}"; echo "完成时间   : $(date '+%Y-%m-%d %H:%M:%S')"
    echo "============================================================"; echo ""
    echo "输出目录结构:"; echo "  ${OUTPUT_BASE}/"
    for mod_info in "${MODULES[@]}"; do
        IFS=':' read -r num id fn desc <<< "$mod_info"
        subdir="${OUTPUT_BASE}/${id}"
        [ -d "$subdir" ] && echo "  ├── ${id}/    ($(find "$subdir" -type f 2>/dev/null | wc -l) files)"
    done
    echo "  └── summary.txt"; echo ""
} >> "$SUMMARY_FILE"

# ─── 耗时统计（总时长 + 模块 Top5，写入 summary.txt） ───
TOTAL_ELAPSED=$(( $(date +%s) - START_TS ))
{
    echo ""
    echo "============================================================"
    echo "耗时统计"
    echo "============================================================"
    echo "总时长      : ${TOTAL_ELAPSED}s"
    echo "模块耗时 Top5:"
    echo "$MOD_TIMES" | grep -v "^$" | sort -t'|' -k2 -rn | head -5 | while IFS='|' read -r mt_name mt_sec; do
        pct="0%"
        [ "$TOTAL_ELAPSED" -gt 0 ] && pct=$(awk "BEGIN{printf \"%d%%\", $mt_sec*100/$TOTAL_ELAPSED}")
        printf "  %-16s %4ss  (%s)\n" "$mt_name" "$mt_sec" "$pct"
    done
    echo "============================================================"
} >> "$SUMMARY_FILE"

echo ""
echo "========================================"
echo -e "${GREEN}采集完成${NC}"; echo "输出目录: ${OUTPUT_BASE}"; echo "总日志数: ${FILE_COUNT}"; echo -e "${CYAN}总耗时: ${TOTAL_ELAPSED}s${NC}"
echo "========================================"
echo ""
find "${OUTPUT_BASE}" -type d | sort | while read d; do
    level=$(echo "$d" | tr -cd '/' | wc -c); prefix=""
    for ((i=0; i<level-1; i++)); do prefix="${prefix}  "; done
    [ "$level" -gt 0 ] && echo "${prefix}├── $(basename "$d")/"
done
echo ""
echo -e "${CYAN}日志文件: ${LOG_FILE}${NC}"
echo -e "${CYAN}汇总文件: ${SUMMARY_FILE}${NC}"

# ─── 生成汇总报告（json + md + txt） ───
if [ -f "${SCRIPT_DIR}/report/report.sh" ]; then
    echo ""
    # --test-dir 关联压测归档（报告新增"压测"章节；无则普通生成）
    if [ -n "$TEST_DIR" ]; then
        bash "${SCRIPT_DIR}/report/report.sh" "$OUTPUT_BASE" --test-dir "$TEST_DIR"
        bash "${SCRIPT_DIR}/report/report.sh" "$OUTPUT_BASE" --acceptance
    else
        bash "${SCRIPT_DIR}/report/report.sh" "$OUTPUT_BASE"
        bash "${SCRIPT_DIR}/report/report.sh" "$OUTPUT_BASE" --acceptance
    fi
fi

# ─── 共享 IPMI 快照清理（v1.49.9）───
# 快照是采集中间产物（sensor list / sdr list 的共用缓存，见 lib/common.sh），
# 归档前删掉：① 避免被打进 logs/ 归档（几 MB 冗余）② 防手工重跑时误用旧快照。
ipmi_snapshot_cleanup 2>/dev/null || true

# ─── 打包归档（与 REPORT 阶段分隔，独立排版；空行由 report.sh 末尾提供，避免双空行） ───
echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}[ARCHIVE] 开始打包归档...${NC}"
echo -e "${CYAN}========================================${NC}"
LOGS_DIR="${SCRIPT_DIR}/logs"
# 复用输出目录时间戳（179 行 local_timestamp）——输出目录/日志包/报告包三处时间戳必须一致，
# 独立调 date 会因采集跨秒产生不同时间戳，目录与压缩包对不上
ARCHIVE_TS="${local_timestamp:-$(date '+%Y%m%d%H%M%S')}"
ARCHIVE_NAME="${MACHINE_ID}-${ARCHIVE_TS}.tar.gz"
mkdir -p "$LOGS_DIR"
if check_cmd tar; then
    tar czf "${LOGS_DIR}/${ARCHIVE_NAME}" -C "$(dirname "$OUTPUT_BASE")" "$(basename "$OUTPUT_BASE")" 2>/dev/null
    echo -e "${GREEN}[ARCHIVE]${NC} 日志包: ${LOGS_DIR}/${ARCHIVE_NAME}"
fi

# 报告单独打包到 logs/report/（与详细日志包对应；HTML 件条件加入——旧数据/部分生成时可能缺失）
if check_cmd tar; then
    REPORT_DIR="${LOGS_DIR}/report"
    mkdir -p "$REPORT_DIR"
    if ls "${OUTPUT_BASE}"/hwscope_report.* >/dev/null 2>&1; then
        REPORT_ARCHIVE="${REPORT_DIR}/${MACHINE_ID}-${ARCHIVE_TS}-report.tar.gz"
        REPORT_FILES="hwscope_report.json hwscope_report.md hwscope_report.txt"
        [ -f "${OUTPUT_BASE}/hwscope_report.html" ] && REPORT_FILES="${REPORT_FILES} hwscope_report.html"
        [ -f "${OUTPUT_BASE}/hwscope_acceptance.md" ] && REPORT_FILES="${REPORT_FILES} hwscope_acceptance.md"
        [ -f "${OUTPUT_BASE}/hwscope_acceptance.html" ] && REPORT_FILES="${REPORT_FILES} hwscope_acceptance.html"
        # v1.63.0：硬件信息清单（第 5 件产出物）也随报告归档
        [ -f "${OUTPUT_BASE}/hwscope_hwinfo.md" ] && REPORT_FILES="${REPORT_FILES} hwscope_hwinfo.md"
        [ -f "${OUTPUT_BASE}/hwscope_hwinfo.html" ] && REPORT_FILES="${REPORT_FILES} hwscope_hwinfo.html"
        [ -f "${OUTPUT_BASE}/hwscope_hwinfo.csv" ] && REPORT_FILES="${REPORT_FILES} hwscope_hwinfo.csv"
        tar czf "$REPORT_ARCHIVE" -C "$OUTPUT_BASE" $REPORT_FILES
        echo -e "${GREEN}[ARCHIVE]${NC} 报告包: ${REPORT_ARCHIVE}"
    fi
fi
echo -e "${GREEN}[ARCHIVE] 归档完成${NC}"
echo ""

# ─── 清理 ANSI（放最后：sed -i 替换 inode 会令 tee 后续写入丢失，故须在所有输出之后） ───
# v1.68.9（审查 P-12）：tee 是异步子进程，直接 sed -i 会与它的写入竞态（日志末尾几行可能丢）。
#   先关掉本进程 stdout/stderr → tee 读到 EOF 退出 → 等它结束后再 sed。
if [ -f "${LOG_FILE:-}" ]; then
    exec 1>&- 2>&- 2>/dev/null || true
    if command -v pgrep >/dev/null 2>&1; then
        _wt=0
        while [ "$_wt" -lt 25 ] && pgrep -P "$$" tee >/dev/null 2>&1; do sleep 0.2; _wt=$((_wt + 1)); done
    else
        sleep 0.5
    fi
fi
if [ -f "$LOG_FILE" ] && check_cmd sed; then
    sed -i 's/\x1b\[[0-9;]*m//g' "$LOG_FILE" 2>/dev/null || true
fi
exit 0
