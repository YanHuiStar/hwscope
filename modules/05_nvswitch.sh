#!/bin/bash
# =============================================================================
#EN: nvswitch module — NVSwitch / fabric-manager state, NVLink counters
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/nvswitch/).
#EN:
#EN: Usage:
#EN:   bash modules/05_nvswitch.sh <output-dir>      # collect into <output-dir>/nvswitch/
#EN:   bash modules/05_nvswitch.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only: no hardware state is changed.
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 05_nvswitch.sh — NVSwitch 信息采集
# 输出目录: <OUTPUT_DIR>/nvswitch/
# =============================================================================

MODULE_NAME="NVSwitch"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_nvswitch() {
    local output_dir="$1"
    local dir="${output_dir}/nvswitch"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    # v1.53.34：NVSwitch/NVLink 是 NVIDIA 专有能力。非 NVIDIA 平台（AMD/昇腾/国产）此模块无意义——
    #   原实现照跑 nvswitch-audit / nvidia-smi nvlink / fabricmanager 检查，全部 exit≠0，
    #   summary 记 9 条 WARN，报告还会渲染「NVSwitch 域未建立：Fabric Manager 未运行」误导客户
    #   （实测 8×MI300X 整机即此情形）。按「平台无此能力」跳过，不计 WARN。
    if ! has_nvidia_gpu; then
        module_skip "NVSwitch 仅适用于 NVIDIA 平台（本机未识别到 NVIDIA GPU）"
        { echo "# --- SKIP: 本机无 NVIDIA GPU（AMD/昇腾等平台无 NVSwitch/NVLink），模块按平台能力跳过 ---" ; } \
            > "${dir}/00_skip_no_nvidia_gpu.log"
        module_end "$MODULE_NAME"
        return 0
    fi

    # 1~3. NVSwitch 视图（v1.51.3 换数据源）
    #
    # 【为什么换】原主路径是 `nvswitch`（独立 CLI）—— 但 **NVIDIA 根本没有这个名字的命令**：
    #   目标机实测 `command -v nvswitch` 找不到、`find /` 找不到、apt 也无对应包，
    #   于是 check_cmd 恒假，整段主路径**从未执行过一次**（每次都走 else 的 fallback）。
    #
    # 【换用什么】`nvswitch-audit` —— 真实存在，属 `nvidia-fabricmanager-*` 包，
    #   输出 NVSwitch 层面的 **GPU 可达性矩阵**（每对 GPU 之间实际编程了多少条 NVLink；
    #   `-1` = 无路径、`0` = 非 GPU 槽位、`X` = 自身）。这是「整机 NVSwitch 组网是否完整」
    #   的直接证据，比 nvidia-smi 侧的链路状态更接近 switch 视角。三份各有用途：
    #     默认输出  人读的矩阵（行列对齐）
    #     -c        CSV，报告端按字段解析
    #     -v        带 `Switch Arch = N` 与 devId/phyid/switchId 表（NVSwitch 颗数一目了然）
    if check_cmd nvswitch-audit; then
        # v1.52.17：平台探测 —— Blackwell（B200/B300）的 NVSwitch **集成在 GPU 内**，无独立交换芯片，
        #   于是 nvswitch-audit 以 exit=255 报
        #   "nvswitch-audit is not supported on this system, because no supported NVSwitch is found."
        #   这是平台固有形态（NVLink 走 nvidia-smi / nv-fabricmanager 判定），**不是采集失败**——
        #   实测一台 8×B300 机因此白记 3 个 WARN（三条命令各一），既污染 summary 又让报告看着像有问题。
        #   探测命中 → 三条都不跑；但**仍产出同名日志**（写说明）以保证 manifest 声明与产出一致（v1.52.4 教训）。
        _nvsa_probe=$(nvswitch-audit 2>&1 | head -3)
        if printf '%s' "$_nvsa_probe" | grep -qi "no supported NVSwitch is found"; then
            # v1.67.9：措辞纠正 —— NVSwitch 是**独立芯片**，只是焊在 GPU 基板上、不在主机 PCIe 总线上、
            #   由 HMC 管理（HMC 的 Redfish 里有 HGX_FW_NVSwitch_0/1）。原写"集成于 GPU 内"是错的：
            #   那会让读者以为这个平台根本没有 NVSwitch。
            echo -e "${YELLOW}[SKIP] nvswitch-audit：本机主机侧无 NVSwitch PCI 设备（NVSwitch 芯片在 GPU 基板上、由 HMC 管理，不暴露给主机）→ 其固件见报告「深度固件」段的 NVSwitch 固件（HMC/Redfish）${NC}"
            for _f in nvswitch_audit.log nvswitch_audit_csv.log nvswitch_audit_verbose.log; do
                { echo "# Command : nvswitch-audit（平台探测：无独立 NVSwitch）"
                  echo "# 说明    : 主机侧无 NVSwitch PCI 设备（NVSwitch 芯片在 GPU 基板上、由 HMC 管理），nvswitch-audit 只认主机侧 PCI 设备，故不适用（平台形态，非采集失败）；版本请查 HMC Redfish 的 HGX_FW_NVSwitch_*"
                  echo "# 以下为探测原始输出："
                  printf '%s\n' "$_nvsa_probe"; } > "${dir}/${_f}"
            done
        else
            run_and_log "nvswitch-audit" "${dir}/nvswitch_audit.log"
            run_and_log "nvswitch-audit -c" "${dir}/nvswitch_audit_csv.log"
            run_and_log "nvswitch-audit -v" "${dir}/nvswitch_audit_verbose.log"
        fi
    else
        echo -e "${YELLOW}[SKIP] nvswitch-audit not found（属 nvidia-fabricmanager 包）${NC}"
    fi

    # NVSwitch 域健康的 nvidia-smi 侧数据（无条件采；与上一段互补，非重复）
    #   nvidia-smi -q        → Fabric 段（State / Status / CliqueId / ClusterUUID）
    #   nvidia-smi nvlink -R → 各链路对端设备（NVSwitch 连通性；FM 未运行时为 FFFFFFFF）
    #   nvidia-smi nvlink -e → 逐链路错误计数与流量（选项名是 -e，不是 --error_count）
    if check_cmd nvidia-smi; then
        run_and_log "nvidia-smi -q 2>&1" "${dir}/nvswitch_fabric_q.log"
        run_and_log "nvidia-smi nvlink -R 2>&1" "${dir}/nvlink_remote_info.log"
        run_and_log "nvidia-smi nvlink -e 2>&1" "${dir}/nvlink_error_count.log"
    fi

    # 4~5. Fabric Manager 相关（独立于 NVSwitch 工具，条件执行）
    if check_cmd nv-fabricmanager || check_cmd nvidia-fabricmanager; then
        run_and_log "nv-fabricmanager --version 2>&1 || nvidia-fabricmanager --version 2>&1" "${dir}/fabricmanager_version.log"
    fi
    if check_cmd systemctl; then
        # v1.56.11：去掉 head -40——AGENTS v1.41.1 要求 systemctl status 采全量（99_os 的
        #   service_* 已是全量），此处是同一规则漏改的调用点；截断会丢失败单元的上下文。
        run_and_log "systemctl status nvidia-fabricmanager 2>&1" "${dir}/fabricmanager_service.log"
    fi

# NOTE: nvswitch_audit*.log 为 NVSwitch 可达性矩阵（v1.51.3 起，替代不存在的 nvswitch CLI）
#       nvswitch_fabric_q.log / nvlink_remote_info.log / nvlink_error_count.log
#       为 nvidia-smi 侧的 NVSwitch 域健康数据（v1.48.61 起）
    write_manifest "${dir}/manifest.txt" \
        "nvswitch_audit" "nvswitch_audit.log" \
        "nvswitch_audit_csv" "nvswitch_audit_csv.log" \
        "nvswitch_audit_verbose" "nvswitch_audit_verbose.log" \
        "fabricmanager_version" "fabricmanager_version.log" \
        "fabricmanager_service" "fabricmanager_service.log" \
        "nvswitch_fabric_q" "nvswitch_fabric_q.log" \
        "nvlink_remote_info" "nvlink_remote_info.log" \
        "nvlink_error_count" "nvlink_error_count.log"

    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_nvswitch "$1"
fi
