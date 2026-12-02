#!/bin/bash
# =============================================================================
#EN: nvsm module — NVIDIA NVSM subsystem data (MGX platforms only)
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/nvsm/).
#EN:
#EN: Usage:
#EN:   bash modules/13_nvsm.sh <output-dir>      # collect into <output-dir>/nvsm/
#EN:   bash modules/13_nvsm.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only: no hardware state is changed.
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 13_nvsm.sh — NVSM (NVIDIA System Management) 信息采集
# 输出目录: <OUTPUT_DIR>/nvsm/
# 说明：仅 NVIDIA MGX 认证整机（DGX OS / MGX 出厂镜像）预装，无 NVSM 则静默跳过。
#   v1.51.3 实测：标准 Ubuntu 24.04 上**不存在** nvsm（command -v 找不到、文件系统也没有、
#   apt 里无此包）。本项目目标机统一 Ubuntu，故本模块当前**恒走 SKIP 分支**；
#   保留是为了将来验 DGX 原厂整机（DGX OS）时可直接生效——那时才有真实数据。
# =============================================================================

MODULE_NAME="NVSM"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_nvsm() {
    local output_dir="$1"
    local dir="${output_dir}/nvsm"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    if ! check_cmd nvsm; then
        module_skip "未安装 nvsm（仅 MGX 认证平台提供）"
        module_end "$MODULE_NAME"
        return 0
    fi

    # 1~5 + 6~9. 全部独立 NVSM 查询命令（并行采集；串行模式自动降级）
    # GPU/NVSwitch 组件动态枚举：GPU 按 nvidia-smi 数量（无 nvidia-smi 保持 8）；
    # NVSwitch 逐个探测至不存在即停（B300 无独立 NVSwitch/4-GPU MGX 机型自动适配，避免硬编码报错噪音）
    local nvsm_jobs=()
    nvsm_jobs+=("nvsm dump system 2>&1" "${dir}/nvsm_dump_system.log")
    nvsm_jobs+=("nvsm dump health 2>&1" "${dir}/nvsm_dump_health.log")
    nvsm_jobs+=("nvsm list components 2>&1" "${dir}/nvsm_components.log")
    nvsm_jobs+=("nvsm list sensors 2>&1" "${dir}/nvsm_sensors.log")
    nvsm_jobs+=("nvsm show asset 2>&1" "${dir}/nvsm_asset.log")
    local ns_gpu_max=8 _i
    if check_cmd nvidia-smi; then
        _ng=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | wc -l)
        [ "${_ng:-0}" -gt 0 ] 2>/dev/null && ns_gpu_max=$_ng
    fi
    for ((_i=1; _i<=ns_gpu_max; _i++)); do
        nvsm_jobs+=("nvsm show component GPU_SXM_${_i} 2>&1" "${dir}/nvsm_gpu_sxm_${_i}.log")
    done
    local _ns=1 _nso
    while [ "$_ns" -le 8 ]; do
        _nso=$(nvsm show component NVSwitch_${_ns} 2>&1)
        if [ $? -ne 0 ] || echo "$_nso" | grep -qiE "not found|invalid|does not exist"; then break; fi
        nvsm_jobs+=("nvsm show component NVSwitch_${_ns} 2>&1" "${dir}/nvsm_nvswitch_${_ns}.log")
        ((_ns++))
    done
    nvsm_jobs+=("nvsm show component NIC 2>&1" "${dir}/nvsm_nic.log")
    nvsm_jobs+=("nvsm show component MEMORY 2>&1" "${dir}/nvsm_memory.log")
    nvsm_jobs+=("nvsm show component PSU 2>&1" "${dir}/nvsm_psu.log")
    nvsm_jobs+=("nvsm show component FAN 2>&1" "${dir}/nvsm_fan.log")
    nvsm_jobs+=("nvsm --version 2>&1" "${dir}/nvsm_version.log")
    run_and_log_parallel 22 "${nvsm_jobs[@]}"

    # manifest 动态声明（GPU/NVSwitch 数量随探测结果）
    local mf=("${dir}/manifest.txt"
        "nvsm_dump_system" "nvsm_dump_system.log"
        "nvsm_dump_health" "nvsm_dump_health.log"
        "nvsm_components" "nvsm_components.log"
        "nvsm_sensors" "nvsm_sensors.log"
        "nvsm_asset" "nvsm_asset.log")
    for ((_i=1; _i<=ns_gpu_max; _i++)); do
        mf+=("nvsm_gpu_sxm_${_i}" "nvsm_gpu_sxm_${_i}.log")
    done
    for ((_j=1; _j<_ns; _j++)); do
        mf+=("nvsm_nvswitch_${_j}" "nvsm_nvswitch_${_j}.log")
    done
    mf+=("nvsm_nic" "nvsm_nic.log" "nvsm_memory" "nvsm_memory.log"
        "nvsm_psu" "nvsm_psu.log" "nvsm_fan" "nvsm_fan.log" "nvsm_version" "nvsm_version.log")
    write_manifest "${mf[@]}"

    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_nvsm "$1"
fi
