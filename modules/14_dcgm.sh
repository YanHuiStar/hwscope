#!/bin/bash
# =============================================================================
#EN: dcgm module — DCGM discovery and level-1 diagnostics
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/dcgm/).
#EN:
#EN: Usage:
#EN:   bash modules/14_dcgm.sh <output-dir>      # collect into <output-dir>/dcgm/
#EN:   bash modules/14_dcgm.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only with two exceptions: it may switch GPU persistence mode on
#EN:     (restored card by card afterwards) and it may start the DCGM hostengine
#EN:     when it was not running (stopped again at the end).
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 14_dcgm.sh — DCGM (Data Center GPU Manager) 诊断
# 输出目录: <OUTPUT_DIR>/dcgm/
# 说明：需要安装 datacenter-gpu-manager，无则静默跳过
# =============================================================================

MODULE_NAME="DCGM"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_dcgm() {
    local output_dir="$1"
    local dir="${output_dir}/dcgm"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    # v1.53.34：DCGM 只服务 NVIDIA GPU。AMD/昇腾机上即便装了 DCGM（用于管理其他机器或历史遗留），
    #   对本机也是无意义——实测 8×MI300X 整机 dcgmi_config/diag 全部 exit≠0 记 WARN，
    #   报告还会出现「DCGM 诊断」行。按平台能力跳过。
    if ! has_nvidia_gpu; then
        module_skip "DCGM 仅适用于 NVIDIA 平台（本机未识别到 NVIDIA GPU）"
        { echo "# --- SKIP: 本机无 NVIDIA GPU（DCGM 为 NVIDIA 工具），模块按平台能力跳过 ---" ; } \
            > "${dir}/00_skip_no_nvidia_gpu.log"
        module_end "$MODULE_NAME"
        return 0
    fi

    if ! check_cmd dcgmi; then
        module_skip "未安装 dcgmi（apt install datacenter-gpu-manager）"
        module_end "$MODULE_NAME"
        return 0
    fi

    # DCGM hostengine 自动启动：discovery/stats/config 依赖 hostengine 服务，
    # 未启动时全部报 "unable to establish a connection"（diag 会自动拉起，不受影响）。
    # 验收/交付场景 root 跑，默认自动启动（DCGM_AUTO_START=1 可关）。
    DCGM_AUTO_START=${DCGM_AUTO_START:-1}
    DCGM_NOT_STARTED=0
    # v1.68.9（审查 P-03）：记录 hostengine 是否由本次采集拉起 —— 采集结束要按需停掉，
    #   否则巡检会给机器留下一个原本没在跑的服务。
    DCGM_STARTED_BY_US=0; DCGM_START_METHOD=""
    if [ "$DCGM_AUTO_START" -eq 1 ]; then
        if ! dcgmi discovery -l >/dev/null 2>&1; then
            # 尝试 systemd 服务，失败再试 nv-hostengine 直接启动
            if check_cmd systemctl && systemctl start nvidia-dcgm 2>/dev/null; then
                sleep 1; DCGM_STARTED_BY_US=1; DCGM_START_METHOD="systemd"
            elif check_cmd nv-hostengine; then
                nv-hostengine -s >/dev/null 2>&1 || true
                sleep 1; DCGM_STARTED_BY_US=1; DCGM_START_METHOD="nv-hostengine"
            fi
            # 启动后仍未通 → 记录提示（root 下一般能起，失败多为未安装 hostengine 包）
            dcgmi discovery -l >/dev/null 2>&1 || DCGM_NOT_STARTED=1
        fi
    fi

    # nvidia-persistenced 临时开关（v1.44.2，用户方案）：DCGM 诊断依赖 persistence mode 稳定性——
    # 原状态已开启则不动；原状态关闭则临时开启（nvidia-smi -pm 1），DCGM 采集后恢复原状（只读无害，不留状态变更）
    # v1.44.3 加固：逐卡记录原状态（混插平台可能部分卡已开启，全局 -pm 0 会误关）+ trap 兜底（采集被 kill 时防 -pm 1 残留）
    PERSIST_TOUCHED=0
    PERSIST_ORIG=()        # 每项形如 "索引|状态"（v1.68.9 审查 P-07：原来只存状态，过滤 N/A 后下标/索引就错位）
    __dcgm_restore_persist() {
        [ "${PERSIST_TOUCHED:-0}" -eq 1 ] || return 0
        local _pair _idx _st
        for _pair in "${PERSIST_ORIG[@]}"; do
            _idx="${_pair%%|*}"; _st="${_pair#*|}"
            case "$_idx" in ''|*[!0-9]*) continue ;; esac
            [ "$_st" = "Disabled" ] && nvidia-smi -i "$_idx" -pm 0 >/dev/null 2>&1
        done
        PERSIST_TOUCHED=0
        echo "[INFO] 已还原 GPU persistence mode 原状态（逐卡）"
    }
    if check_cmd nvidia-smi; then
        while IFS=, read -r _pgidx _pmst; do
            _pgidx=$(printf '%s' "$_pgidx" | tr -d ' ')
            _pmst=$(printf '%s' "$_pmst" | sed 's/^ *//; s/ *$//')
            case "$_pgidx" in ''|*[!0-9]*) continue ;; esac
            case "$_pmst" in *N/A*|*unknown*|*Unknown*|'') continue ;; esac
            PERSIST_ORIG+=("${_pgidx}|${_pmst}")
        done < <(nvidia-smi --query-gpu=index,persistence_mode --format=csv,noheader 2>/dev/null)
        _pm_off=0
        for _pair in "${PERSIST_ORIG[@]}"; do [ "${_pair#*|}" = "Disabled" ] && _pm_off=1; done
        if [ "$_pm_off" -eq 1 ]; then
            if nvidia-smi -pm 1 >/dev/null 2>&1; then
                PERSIST_TOUCHED=1
                echo "[INFO] 已临时启用 GPU persistence mode（nvidia-smi -pm 1），DCGM 采集结束后逐卡还原"
                # 兜底：脚本被 kill/Ctrl-C 时 EXIT 触发恢复；函数正常路径恢复后 TOUCHED=0，trap 触发为空操作
                trap '__dcgm_restore_persist' EXIT
            else
                echo -e "${YELLOW}[WARN] 启用 persistence mode 失败（nvidia-smi -pm 1 返回非 0：权限不足或平台不支持），DCGM 将在未启用状态下运行${NC}" >&2
            fi
            sleep 1
        fi
    fi

    # 1~5. DCGM 诊断信息（并行采集；串行模式自动降级）
    # v1.48.59 命令修正——实测 dcgmi 3.3.9 与 4.4.0 均报 PARSE ERROR，原两个采集项长期为空：
    #   ① 原 `dcgmi stats -v` → 语法错（stats 必须带 {pid|enable|disable|jstart|jstop|job|...}，
    #      没有"全量只读视图"）。其看似全量的 `dcgmi stats -a -v` 实测会执行
    #      "Successfully removed all jobs"（清除 job 记录，有副作用，不可用于采集）→ 移除该采集项
    #   ② 原 `dcgmi config --list` → 无 --list 参数；正确用法为 `config -g 0 --get`（group 0 =
    #      DCGM 内建 DCGM_ALL_SUPPORTED_GPUS），输出 Compute Mode / ECC Mode / 应用时钟 / Power Limit，只读
    #   ③ 新增 `dcgmi group -l`：列出内建 group（含 DCGM_ALL_SUPPORTED_NVSWITCHES），NVSwitch 平台可核对域内交换机
    # v1.68.9（审查 P-03）：诊断（dcgmi diag -r 1）会压 GPU —— 先查有没有计算进程占用，
    #   有占用就不跑诊断（与 17_gpufw.sh 的 busy 检查同一口径），避免干扰业务或拿到失真结果。
    _dcgm_busy=0
    if check_cmd nvidia-smi; then
        _dcgm_busy=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader 2>/dev/null | grep -c . || true)
        case "${_dcgm_busy:-0}" in ''|*[!0-9]*) _dcgm_busy=0 ;; esac
    fi
    if [ "${_dcgm_busy:-0}" -gt 0 ] 2>/dev/null; then
        { echo "# --- SKIP: 有 ${_dcgm_busy} 个计算进程占用 GPU，未运行 DCGM 诊断（避免干扰业务）"
          nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader 2>/dev/null
        } > "${dir}/00_skip_diag_busy.log"
        echo "[WARN] 有 ${_dcgm_busy} 个计算进程占用 GPU —— 跳过 dcgmi diag -r 1（其余 DCGM 只读项照采）"
        run_and_log_parallel 4 \
            "dcgmi discovery -l 2>&1" "${dir}/dcgmi_discovery.log" \
            "dcgmi group -l 2>&1" "${dir}/dcgmi_group.log" \
            "dcgmi config -g 0 --get 2>&1" "${dir}/dcgmi_config.log" \
            "dcgmi --version 2>&1" "${dir}/dcgmi_version.log"
    else
        run_and_log_parallel 5 \
            "dcgmi discovery -l 2>&1" "${dir}/dcgmi_discovery.log" \
            "dcgmi group -l 2>&1" "${dir}/dcgmi_group.log" \
            "dcgmi config -g 0 --get 2>&1" "${dir}/dcgmi_config.log" \
            "dcgmi diag -r 1 2>&1" "${dir}/dcgmi_diag_level1.log" \
            "dcgmi --version 2>&1" "${dir}/dcgmi_version.log"
    fi

    # 恢复 nvidia-persistenced 原状态（逐卡还原；恢复后 trap 为空操作）
    __dcgm_restore_persist
    trap - EXIT

write_manifest "${dir}/manifest.txt" \
        "dcgmi_discovery" "dcgmi_discovery.log" \
        "dcgmi_group" "dcgmi_group.log" \
        "dcgmi_config" "dcgmi_config.log" \
        "dcgmi_diag_level1" "dcgmi_diag_level1.log" \
        "dcgmi_version" "dcgmi_version.log"

    # DCGM hostengine 未启动提示（discovery/stats 降级，仅 diag 可用）
    if [ "$DCGM_NOT_STARTED" -eq 1 ]; then
        echo "⚠️ DCGM hostengine 未启动（sudo systemctl start nvidia-dcgm 可启用）：discovery/stats 未采集，diag 结果正常" > "${dir}/dcgm_notice.log"
        write_manifest --append "${dir}/manifest.txt" "dcgm_notice" "dcgm_notice.log"
    fi

    # v1.68.9（审查 P-03）：本次采集拉起的 hostengine 在结束后停掉（还原采集前状态）
    if [ "${DCGM_STARTED_BY_US:-0}" = "1" ]; then
        case "${DCGM_START_METHOD:-}" in
            systemd) systemctl stop nvidia-dcgm >/dev/null 2>&1 || true ;;
            nv-hostengine) pkill -x nv-hostengine >/dev/null 2>&1 || true ;;
        esac
        echo "[INFO] 已停止本次采集自动启动的 DCGM hostengine（采集前未运行）"
    fi

    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_dcgm "$1"
fi
