#!/bin/bash
# =============================================================================
#EN: pcie module — PCIe topology, negotiated speed/width, IOMMU and NUMA mapping
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/pcie/).
#EN:
#EN: Usage:
#EN:   bash modules/06_pcie.sh <output-dir>      # collect into <output-dir>/pcie/
#EN:   bash modules/06_pcie.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only: no hardware state is changed.
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 06_pcie.sh — PCIe 拓扑/速率信息采集
# 输出目录: <OUTPUT_DIR>/pcie/
# =============================================================================

MODULE_NAME="PCIe"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_pcie() {
    local output_dir="$1"
    local dir="${output_dir}/pcie"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    if ! check_cmd lspci; then
        echo -e "${YELLOW}[SKIP] lspci not found, install pciutils${NC}"
        echo "[SKIP] lspci not found (install pciutils) — PCIe 模块跳过" > "${dir}/00_skip_lspci.log"
        write_manifest "${dir}/manifest.txt" "skip_lspci" "00_skip_lspci.log"
        module_end "$MODULE_NAME"
        return 0
    fi

    # 1~6. 基础 PCIe 信息（独立命令，并行采集；串行模式自动降级）
    # v1.48.1：lspci 加 -nn（输出兼容普通格式，仅多 [vendor:device] ID）——报告端 OAM 判定读日志
    # 即可得 device ID，不再实时补查 lspci（报告只读原则；旧采集无 ID 时 OAM 判定安全降级为 0）
    run_and_log_parallel 6 \
        "lspci -nn" "${dir}/lspci_all.log" \
        "lspci -t -vv" "${dir}/lspci_tree.log" \
        "lspci -v | grep -A 30 'NVIDIA'" "${dir}/lspci_nvidia.log" \
        "lspci -v -d ::0302" "${dir}/lspci_gpu_class.log" \
        "lspci | grep --line-buffered -E 'PCI bridge|Host Bridge|PCIe'" "${dir}/pcie_bridge.log" \
        "lspci -vvv 2>/dev/null | grep --line-buffered -E 'LnkSta:|LnkCap:'" \
            "${dir}/pcie_speed_width.log" \
        "lspci -vvv" "${dir}/pcie_full.log"

    # 6. 按 GPU 提取 PCIe 速率（需先获取 GPU 总线列表，串行执行）
    local gpu_buses
    # v1.52.2（E2）：改为按 PCI class 过滤，不再只按厂商名。
    #   现网 8 台样本上两种写法结果一致（ConnectX 在 lspci 里的厂商串是 "Mellanox Technologies"，
    #   不匹配 NVIDIA），但按厂商名过滤本身不牢靠：厂商串随型号/驱动变化，且它靠 `grep -v NVSwitch`
    #   挡 NVSwitch——那只对名字里带 NVSwitch 的型号有效（A100 是 "GA100 [A100 NVSwitch]"，
    #   其余平台的 NVSwitch 若换了名字就会被当成 GPU）。
    #   class 过滤与名字无关：GPU 是 0302（3D controller，HGX 模组与多数 AI 卡）或 0300（VGA，桌面卡）；
    #   0300 必须排除 BMC 显卡（ASPEED/Matrox，服务器主板标配），否则 BMC 会被算成一块 GPU。
    gpu_buses=$(
        {
            lspci -D -d ::0302 2>/dev/null
            lspci -D -d ::0300 2>/dev/null | grep -viE 'ASPEED|Matrox|Graphics Family'
        } | awk '{print $1}' | sort -u
    )
    if [ -n "$gpu_buses" ]; then
        local count=0
        while IFS= read -r bus; do
            run_and_log "lspci -vvv -s '$bus' 2>/dev/null | grep --line-buffered -E 'Region|LnkSta:|LnkCap:|LnkSta2:'" \
                "${dir}/gpu_pcie_${count}.log"
            ((count++))
        done < <(printf '%s\n' "$gpu_buses")
        # 汇总 GPU PCIe 位置（用 cat -n 避免 awk $0 逃脱引号的问题）
        run_and_log "{ lspci -D -d ::0302 2>/dev/null; lspci -D -d ::0300 2>/dev/null | grep -viE 'ASPEED|Matrox|Graphics Family'; } | cat -n" \
            "${dir}/gpu_pcie_bus_map.log"
    fi

    # 7~8. NUMA 拓扑 + IOMMU 分组（独立命令，并行采集；IOMMU 未启用时 glob 不匹配，输出说明而非垃圾行）
    run_and_log_parallel 2 \
        "if [ -d /sys/bus/pci/devices ]; then for d in /sys/bus/pci/devices/*/numa_node; do [ -e \"\$d\" ] || continue; echo \"\$(basename \$(dirname \$d)) -> node \$(cat \$d)\"; done 2>/dev/null; fi" \
            "${dir}/pci_numa_map.log" \
        "if [ -d /sys/kernel/iommu_groups ]; then for g in /sys/kernel/iommu_groups/*; do echo \"IOMMU Group \$(basename \$g):\"; for d in \$g/devices/*; do echo \"  \$(basename \$d) - \$(lspci -n -s \$(basename \$d) 2>/dev/null)\"; done; done 2>/dev/null; else echo 'IOMMU not enabled (BIOS VT-d off)'; fi" \
            "${dir}/iommu_groups.log"

# NOTE: gpu_pcie_N.log are generated per GPU bus (N=0,1,...)
    write_manifest "${dir}/manifest.txt" \
        "lspci_all" "lspci_all.log" \
        "lspci_tree" "lspci_tree.log" \
        "lspci_nvidia" "lspci_nvidia.log" \
        "pcie_bridge" "pcie_bridge.log" \
        "pcie_speed_width" "pcie_speed_width.log" \
        "pcie_full" "pcie_full.log" \
        "gpu_pcie_bus_map" "gpu_pcie_bus_map.log" \
        "pci_numa_map" "pci_numa_map.log" \
        "iommu_groups" "iommu_groups.log"

    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_pcie "$1"
fi
