#!/bin/bash
# =============================================================================
# HwScope - GPU 适配器：AMD（amd-smi/rocm-smi + rocminfo，ROCm 生态）
# modules/gpu/adapter_amd.sh — 由 modules/04_gpu.sh source 装配
# 契约: run_gpu_amd <gpu_dir> [prefix]
# 单厂商模式：输出与 v1.46.x 完全一致（JSON + 全量日志，报告走 AMD JSON 解析分支）
# mixed 模式：额外从 JSON 提取生成 gpu_inventory_amd.csv（供合并统一 CSV，AMD 卡数据不丢）
# =============================================================================

# v1.68.15：新版 amd-smi 转换函数抽到 lib/amd_schema.sh（报告端也要用同一份实现）
if ! command -v amd_new_schema_flat >/dev/null 2>&1; then
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/amd_schema.sh" 2>/dev/null || true
fi

# v1.68.36：AMD 采集全量兜底辅助 ─────────────────────────────────────────────
#   原因：此前只有 rocm-smi 路径有完整 show* 组合，新版 amd-smi（ROCm 7+）只采了
#   static/metric/topology/firmware/bad-pages/process；list / xgmi / partition / metric -e
#   没采；rocm-smi 的 pages/xgmierr/partition/metrics/energy/driver 也没采；
#   且 static/metric/bad-pages/process 直接 `>` 落盘没有命令头与退出码（不合 run_and_log 约定）。
#   现在所有工具查询统一走 run_and_log(_parallel)（带头部与退出码），并按各版本
#   `--help` 探测子命令/选项存在性后再采（老版本缺选项不会产生无谓 WARN）。
#   不采 event（会阻塞等待事件）、不采 ras --cper（7.x 无 --folder 只打 warning，
#   写 --folder 会落盘 CPER 文件，不符合只读采集口径）。
_amd_build_new_schema() {   # 从 run_and_log 的 static/metric 日志重建 converter 用的 new_schema.log
    local dir="$1" st="${dir}/gpu_amd_static.log" mt="${dir}/gpu_amd_metric.log"
    [ -f "$st" ] || return 1
    grep -q '"gpu_data"' "$st" 2>/dev/null || return 1
    {
        echo "# 新版 amd-smi 原始输出（ROCm 7+ static/metric schema）"
        echo "# --- amd-smi static ---"
        grep -v '^#' "$st" 2>/dev/null
        if [ -f "$mt" ]; then
            echo "# --- amd-smi metric ---"
            grep -v '^#' "$mt" 2>/dev/null
        fi
    } > "${dir}/gpu_amd_new_schema.log"
    return 0
}

_amd_help_has_cmd() {   # $1=help 文本 $2=子命令名（按行首命令词精确匹配；避免 desc 里出现同词误判）
    printf '%s\n' "$1" | grep -qE "^[[:space:]]*${2}([[:space:]]|$)"
}

_amd_collect_smi_all() {    # $1=dir $2=amd-smi $3=only|flat（only=无 rocm-smi，主数据源就是新版 amd-smi）
    local dir="$1" smi="$2" mode="${3:-flat}"
    local helps jobs=()
    helps=$("$smi" --help 2>&1 || true)
    jobs+=(
        "$smi static --json"    "${dir}/gpu_amd_static.log"
        "$smi metric --json"    "${dir}/gpu_amd_metric.log"
        "$smi bad-pages --json" "${dir}/gpu_amd_badpages.log"
        "$smi process --json"   "${dir}/gpu_amd_process.log"
    )
    _amd_help_has_cmd "$helps" list      && jobs+=("$smi list -e --json" "${dir}/gpu_amd_list.log")
    _amd_help_has_cmd "$helps" xgmi      && jobs+=("$smi xgmi --json"    "${dir}/gpu_amd_xgmi.log")
    _amd_help_has_cmd "$helps" partition && jobs+=("$smi partition --json" "${dir}/gpu_amd_partition.log")
    _amd_help_has_cmd "$helps" metric    && jobs+=("$smi metric -e --json" "${dir}/gpu_amd_metric_e.log")
    # v1.68.37：help 里还发现 node（ROCm 7.2.4+/10：节点电源 + UBB 底板温度/gtt）与 fabric（ROCm 10：UALoE/UALink）
    _amd_help_has_cmd "$helps" node      && jobs+=("$smi node --json"    "${dir}/gpu_amd_node.log")
    _amd_help_has_cmd "$helps" fabric    && jobs+=("$smi fabric --json"  "${dir}/gpu_amd_fabric.log")
    if [ "$mode" = "only" ]; then
        _amd_help_has_cmd "$helps" topology && jobs+=("$smi topology --json" "${dir}/gpu_amd_topo.log")
        _amd_help_has_cmd "$helps" firmware && jobs+=("$smi firmware --json" "${dir}/gpu_amd_fw.log")
    else
        # 平铺路径主口径仍是 rocm-smi（gpu_amd_topo/fw.log）——amd-smi 版本另存 _amdsmi 后缀，不覆盖
        _amd_help_has_cmd "$helps" topology && jobs+=("$smi topology --json" "${dir}/gpu_amd_topo_amdsmi.log")
        _amd_help_has_cmd "$helps" firmware && jobs+=("$smi firmware --json" "${dir}/gpu_amd_fw_amdsmi.log")
    fi
    run_and_log_parallel 6 "${jobs[@]}"
    _amd_build_new_schema "$dir" || true
}

_amd_collect_rocm_extras() {   # $1=dir $2=rocm-smi；支持性按 --help 探测（老版本缺选项不产生 WARN）
    local dir="$1" smi="$2"
    local helps jobs=()
    helps=$("$smi" --help 2>&1 || true)
    [[ "$helps" == *"--showdriverversion"* ]]    && jobs+=("$smi --showdriverversion --json" "${dir}/gpu_amd_driver.log")
    [[ "$helps" == *"--showpagesinfo"* ]]        && jobs+=("$smi --showpagesinfo --json" "${dir}/gpu_amd_pages.log")
    [[ "$helps" == *"--showxgmierr"* ]]          && jobs+=("$smi --showxgmierr --json" "${dir}/gpu_amd_xgmierr.log")
    [[ "$helps" == *"--showcomputepartition"* ]] && jobs+=("$smi --showcomputepartition --json" "${dir}/gpu_amd_cpart.log")
    [[ "$helps" == *"--showmemorypartition"* ]] && jobs+=("$smi --showmemorypartition --json" "${dir}/gpu_amd_mpart.log")
    [[ "$helps" == *"--showmetrics"* ]]          && jobs+=("$smi --showmetrics --json" "${dir}/gpu_amd_metrics.log")
    [[ "$helps" == *"--showenergycounter"* ]]    && jobs+=("$smi --showenergycounter --json" "${dir}/gpu_amd_energy.log")
    # v1.68.37：把 help 里其余只读 show 选项合并成一条 misc 采集（排除会阻塞的 --showevents、
    #   不兼容 JSON 的 --showhw、图形界面 --showtempgraph；按 help 探测存在才加入）
    local _misc=() _f
    for _f in --showvbios --showid --showbw --showgpuclocks --showprofile --showmaxpower \
              --showmemoverdrive --showoverdrive --showperflevel --showclkvolt --showclkfrq \
              --showmemuse --showvoltage --showreplaycount --showvc --shownodesbw; do
        [[ "$helps" == *"$_f"* ]] && _misc+=("$_f")
    done
    [ "${#_misc[@]}" -gt 0 ] && jobs+=("$smi ${_misc[*]} --json" "${dir}/gpu_amd_rocm_misc.log")
    # --showhw 不支持 --json（NOT_SUPPORTED），只读表格（node/DID/GUID/GFX ver/RAS 使能/VBIOS/BUS/分区）单独存文本
    [[ "$helps" == *"--showhw"* ]] && jobs+=("$smi --showhw" "${dir}/gpu_amd_hw.log")
    [ "${#jobs[@]}" -gt 0 ] && run_and_log_parallel 6 "${jobs[@]}"
    return 0
}

_amd_manifest_existing() {  # $1=dir 之后为 key file 成对出现；只登记实际存在的文件
    local dir="$1"; shift
    while [ $# -ge 2 ]; do
        [ -f "${dir}/$2" ] && gpu_adapter_manifest "$dir" "$1" "$2"
        shift 2
    done
    return 0
}

run_gpu_amd() {
    local dir="$1" prefix="${2:-}"
    local amd_smi_cmd="" amd_tool_kind="" JOPT="--json" new_smi_bin=""
    # ─── v1.53.35：工具探测三档 + 版本落盘（amd-smi 新旧版兼容）───
    # 报告端解析的是 **rocm-smi 风格平铺 JSON**（{"card0":{"Device Name":…,"Unique ID":…}}）：
    #   · amd-smi **旧版**（扁平参数时代）输出同构 JSON → 可直用；
    #   · amd-smi **新版**（ROCm 7+ 子命令 static/metric）JSON 结构完全不同 → 现有解析器读不了，
    #     若让它顶掉 rocm-smi，报告会凭空变空 → 故新式只**留档原始 JSON 并标注待支持**，不抢主路径；
    #   · 旧实现只试 `--showproductname --json` 一档：早期 amd-smi/rocm-smi 只认 `-j` 短选项时会误判不可用。
    _amd_try() {  # $1=可执行文件 $2=json 选项
        "$1" --showproductname "$2" 2>/dev/null | grep -qiE '"card[0-9]+"'
    }
    local _cand=""
    if check_cmd_flex amd-smi /opt/rocm/bin /usr/local/bin /opt/amdgpu/bin; then
        _cand="${CMD_FLEX_PATH:-amd-smi}"
        if _amd_try "$_cand" --json; then
            amd_smi_cmd="$_cand"; amd_tool_kind="amd-smi（扁平参数）"; JOPT="--json"
        elif _amd_try "$_cand" -j; then
            amd_smi_cmd="$_cand"; amd_tool_kind="amd-smi（扁平参数/短选项）"; JOPT="-j"
        else
            new_smi_bin="$_cand"      # 新版 amd-smi 候选（可能是 ROCm 7+，也可能参数不兼容）
        fi
    fi
    if [ -z "$amd_smi_cmd" ] && check_cmd_flex rocm-smi /opt/rocm/bin /usr/local/bin /opt/amdgpu/bin; then
        _cand="${CMD_FLEX_PATH:-rocm-smi}"
        if _amd_try "$_cand" --json; then
            amd_smi_cmd="$_cand"; amd_tool_kind="rocm-smi"; JOPT="--json"
        elif _amd_try "$_cand" -j; then
            amd_smi_cmd="$_cand"; amd_tool_kind="rocm-smi（短选项）"; JOPT="-j"
        fi
    fi
    if [ -z "$amd_smi_cmd" ]; then
        # 没有「能出平铺 JSON」的工具：① 若存在新版 amd-smi（ROCm 7+ static/metric），
        #   v1.68.0 起按新 schema 解析成 rocm-smi 风格平铺 JSON（报告端只认平铺格式）
        #   ② 解析失败仍产基础 PCI 清单
        if [ -n "$new_smi_bin" ]; then
            echo -e "${CYAN}[INFO] 仅检测到新版 amd-smi（ROCm 7+ 子命令式），按新 schema 解析${NC}"
            { echo "# AMD GPU 采集工具"; echo "tool: amd-smi（新版子命令 schema）"; echo "path: ${new_smi_bin}"; \
              echo "version:"; { "$new_smi_bin" version 2>&1 || "$new_smi_bin" --version 2>&1; } | head -3; } > "${dir}/gpu_amd_tool.log"
            # v1.68.36：新版 amd-smi 全量兜底（static/metric/list/xgmi/partition/metric -e/
            #   topology/firmware/bad-pages/process，全部经 run_and_log 带命令头与退出码）
            _amd_collect_smi_all "$dir" "$new_smi_bin" only
            # v1.68.0：new schema → 平铺 JSON + full + RAS（报告端 20_gpu.sh 按 rocm-smi 字段名解析）
            if [ -f "${dir}/gpu_amd_new_schema.log" ] && amd_new_schema_flat "${dir}/gpu_amd_new_schema.log" \
                    "${dir}/gpu_amd_inventory.json" "${dir}/gpu_amd_full.log" "${dir}/gpu_amd_ras.log"; then
                if check_cmd rocminfo; then
                    run_and_log "rocminfo" "${dir}/gpu_amd_rocminfo.log"
                fi
                gpu_adapter_manifest "$dir" \
                    "gpu_amd_tool" "gpu_amd_tool.log" \
                    "gpu_amd_full" "gpu_amd_full.log" \
                    "gpu_amd_inventory" "gpu_amd_inventory.json" \
                    "gpu_amd_ras" "gpu_amd_ras.log" \
                    "gpu_amd_new_schema" "gpu_amd_new_schema.log"
                _amd_manifest_existing "$dir" \
                    "gpu_amd_rocminfo" "gpu_amd_rocminfo.log" \
                    "gpu_amd_static" "gpu_amd_static.log" \
                    "gpu_amd_metric" "gpu_amd_metric.log" \
                    "gpu_amd_list" "gpu_amd_list.log" \
                    "gpu_amd_xgmi" "gpu_amd_xgmi.log" \
                    "gpu_amd_partition" "gpu_amd_partition.log" \
                    "gpu_amd_metric_e" "gpu_amd_metric_e.log" \
                    "gpu_amd_node" "gpu_amd_node.log" \
                    "gpu_amd_fabric" "gpu_amd_fabric.log" \
                    "gpu_amd_topo" "gpu_amd_topo.log" \
                    "gpu_amd_fw" "gpu_amd_fw.log" \
                    "gpu_amd_badpages" "gpu_amd_badpages.log" \
                    "gpu_amd_process" "gpu_amd_process.log"
                return 0
            fi
            echo -e "${YELLOW}[WARN] 新版 amd-smi schema 解析失败（输出格式可能已变），退回 PCI 清单${NC}"
        else
            echo -e "${YELLOW}[SKIP] AMD GPU 已检测但 rocm-smi/amd-smi 均未找到（无 ROCm 环境；装 /opt/rocm 或配好环境后重试）${NC}"
            { echo "# AMD GPU 采集工具"; echo "tool: (none)"; } > "${dir}/gpu_amd_tool.log"
        fi
        gpu_fallback_pci "$dir" "$prefix" "amd-smi/rocm-smi" "Advanced Micro Devices|AMD|ATI"
        # v1.68.0：manifest 键对齐实际产出文件名（gpu_fallback_pci 写的是 gpu_pci_only.log，
        #   旧代码注册的 gpu_amd_pci_only.log 只在「无工具」分支才生成 → 这条路径恒指空）
        gpu_adapter_manifest "$dir" "gpu_amd_tool" "gpu_amd_tool.log" "gpu_pci_only" "gpu_pci_only.log"
        return 1
    fi

    # 工具与版本落盘（事后判断「旧版/新版兼容性」的唯一依据；此前只有屏幕上一行 INFO，不落盘）
    { echo "# AMD GPU 采集工具"; echo "tool: ${amd_tool_kind}"; echo "path: ${amd_smi_cmd}"; \
      echo "json_option: ${JOPT}"; echo "version:"; "${amd_smi_cmd}" --version 2>&1 | head -3; } \
        > "${dir}/gpu_amd_tool.log"
    [ "${QUIET:-0}" -eq 1 ] 2>/dev/null || echo -e "${CYAN}[INFO] 检测到 AMD GPU（${amd_smi_cmd} · ${amd_tool_kind} · $("${amd_smi_cmd}" --version 2>&1 | head -1)），走 ROCm 采集路径${NC}"

    # 全量落盘（并行）
    local amd_jobs=()
    amd_jobs+=(
        "${amd_smi_cmd} --showallinfo ${JOPT}"        "${dir}/gpu_amd_full.log"
        "${amd_smi_cmd} --showproductname --showuniqueid --showmeminfo vram --showtemp --showpower --showuse --showclocks --showpids ${JOPT}" "${dir}/gpu_amd_inventory.json"
        "${amd_smi_cmd} --showmeminfo all ${JOPT}"    "${dir}/gpu_amd_meminfo.log"
        "${amd_smi_cmd} --showtemp ${JOPT}"           "${dir}/gpu_amd_temp.log"
        "${amd_smi_cmd} --showpower ${JOPT}"          "${dir}/gpu_amd_power.log"
        "${amd_smi_cmd} --showuse ${JOPT}"            "${dir}/gpu_amd_use.log"
        "${amd_smi_cmd} --showclocks ${JOPT}"         "${dir}/gpu_amd_clocks.log"
        "${amd_smi_cmd} --showfwinfo ${JOPT}"         "${dir}/gpu_amd_fw.log"
        "${amd_smi_cmd} --showrasinfo ${JOPT}"        "${dir}/gpu_amd_ras.log"
        "${amd_smi_cmd} --showtopo ${JOPT}"           "${dir}/gpu_amd_topo.log"
    )
    # rocminfo 型号/架构（对标 nvidia-smi -q）
    if check_cmd rocminfo; then
        amd_jobs+=("rocminfo" "${dir}/gpu_amd_rocminfo.log")
    fi
    run_and_log_parallel 6 "${amd_jobs[@]}"
    case "${amd_tool_kind:-}" in
        rocm-smi*) _amd_collect_rocm_extras "$dir" "$amd_smi_cmd" ;;
    esac

    # v1.68.26/36：即使走了 rocm-smi 平铺路径（ROCm 7 同时带 rocm-smi + 新版 amd-smi），也补采
    #   新版 amd-smi 的 static/metric 原始 JSON 与全部子命令日志 —— ROCm 7 的 rocm-smi 对 MI355
    #   等新型号报 Card Series/Device Name=N/A、--showrasinfo 为空；报告端用这份做型号/VBIOS/
    #   最大功耗/RAS 兜底，使 ROCm 7 与 ROCm 10 两代工具口径一致；list/xgmi/partition/metric -e/
    #   topology(_amdsmi)/firmware(_amdsmi) 等为 v1.68.36 补齐的全量留档。
    if [ -n "$new_smi_bin" ]; then
        _amd_collect_smi_all "$dir" "$new_smi_bin" flat
    fi

    # v1.48.37：RAS/ECC 专项兜底——rocm-smi --showrasinfo 在 MI300X 常空（"No JSON data to report"，
    # deprecated 工具支持不全）；ROCm 7+ 的 amd-smi 新版用子命令 metric -e -P（表格：
    # GPU/XCP/SINGLE_ECC/DOUBLE_ECC/PCIE_REPLAY），rocm-smi 有效参数为 --query-ecc。先探测是否已拿到
    # 有效 RAS 数据，无则逐候选覆盖落盘（全量日志保留为 .ras_orig，专项提取并存不截断）
    if ! grep -qiE "SINGLE_ECC|DOUBLE_ECC|Correctable|Uncorrectable|corr_err|total_err" "${dir}/gpu_amd_ras.log" 2>/dev/null; then
        [ -f "${dir}/gpu_amd_ras.log" ] && cp "${dir}/gpu_amd_ras.log" "${dir}/gpu_amd_ras.orig.log" 2>/dev/null
        if check_cmd_flex amd-smi /opt/rocm/bin /usr/local/bin /opt/amdgpu/bin; then
            "${CMD_FLEX_PATH:-amd-smi}" metric -e -P > "${dir}/gpu_amd_ras.log" 2>&1 || true
        fi
        if ! grep -qiE "SINGLE_ECC|DOUBLE_ECC|Correctable|Uncorrectable" "${dir}/gpu_amd_ras.log" 2>/dev/null; then
            # v1.48.38：裸 check_cmd 只查 PATH——rocm-smi 常装 /opt/rocm/bin 非标准目录（v1.48.16 场景），
            # 与 61 行 amd-smi 探测一致用 check_cmd_flex 三阶降级
            if check_cmd_flex rocm-smi /opt/rocm/bin /usr/local/bin /opt/amdgpu/bin; then
                "${CMD_FLEX_PATH:-rocm-smi}" --query-ecc > "${dir}/gpu_amd_ras.log" 2>&1 || true
            fi
        fi
    fi

    # 每卡明细（按卡数循环）——v1.68.36：卡数改为从 inventory JSON 的 cardN 键取
    #   （旧判据 grep unique_id|uniqueid 对 rocm-smi 的 "Unique ID" 大小写/空格恒不匹配 → amd_count=0，明细从未生成）
    local amd_count=0 _ai=0
    amd_count=$(grep -oE '"card[0-9]+"' "${dir}/gpu_amd_inventory.json" 2>/dev/null | sort -u | wc -l | tr -d ' ')
    [ -z "$amd_count" ] && amd_count=0
    if [ "$amd_count" -gt 0 ] 2>/dev/null; then
        local _det_jobs=()
        while [ "$_ai" -lt "$amd_count" ]; do
            _det_jobs+=("${amd_smi_cmd} -d $_ai --showallinfo ${JOPT}" "${dir}/gpu_amd_${_ai}_detail.json")
            _ai=$((_ai + 1))
        done
        run_and_log_parallel 4 "${_det_jobs[@]}"
    fi

    # mixed 模式：从 JSON 提取统一 CSV（单厂商模式不写，报告走 AMD JSON 解析分支）
    if [ -n "$prefix" ]; then
        _amd_csv_from_json "$dir" "$prefix"
    fi

    # v1.52.4（D8）：manifest 与实际产出对齐。原来注册的 gpu_amd_pci_only.log 只在
    #   「检测到 AMD 卡但 rocm-smi/amd-smi 都没有」的 fallback 分支生成，而那条分支在
    #   写 manifest 之前就 return 了——所以这个 key 在任何路径下都指不到真实文件
    #   （有 ROCm 的机器上文件不存在，无 ROCm 的机器上 manifest 压根没写）。
    #   同时补齐常态落盘的 6 个全量日志（此前落盘了却没进 manifest）。
    gpu_adapter_manifest "$dir" \
        "gpu_amd_tool" "gpu_amd_tool.log" \
        "gpu_amd_full" "gpu_amd_full.log" \
        "gpu_amd_inventory" "gpu_amd_inventory.json" \
        "gpu_amd_rocminfo" "gpu_amd_rocminfo.log" \
        "gpu_amd_ras" "gpu_amd_ras.log" \
        "gpu_amd_topo" "gpu_amd_topo.log" \
        "gpu_amd_meminfo" "gpu_amd_meminfo.log" \
        "gpu_amd_temp" "gpu_amd_temp.log" \
        "gpu_amd_power" "gpu_amd_power.log" \
        "gpu_amd_use" "gpu_amd_use.log" \
        "gpu_amd_clocks" "gpu_amd_clocks.log" \
        "gpu_amd_fw" "gpu_amd_fw.log"
    # v1.68.26/36：新版 amd-smi / rocm-smi 补采产物（有才登记，manifest 与实际产出对齐）
    _amd_manifest_existing "$dir" \
        "gpu_amd_new_schema" "gpu_amd_new_schema.log" \
        "gpu_amd_static" "gpu_amd_static.log" \
        "gpu_amd_metric" "gpu_amd_metric.log" \
        "gpu_amd_badpages" "gpu_amd_badpages.log" \
        "gpu_amd_process" "gpu_amd_process.log" \
        "gpu_amd_list" "gpu_amd_list.log" \
        "gpu_amd_xgmi" "gpu_amd_xgmi.log" \
        "gpu_amd_partition" "gpu_amd_partition.log" \
        "gpu_amd_metric_e" "gpu_amd_metric_e.log" \
        "gpu_amd_topo_amdsmi" "gpu_amd_topo_amdsmi.log" \
        "gpu_amd_fw_amdsmi" "gpu_amd_fw_amdsmi.log" \
        "gpu_amd_driver" "gpu_amd_driver.log" \
        "gpu_amd_pages" "gpu_amd_pages.log" \
        "gpu_amd_xgmierr" "gpu_amd_xgmierr.log" \
        "gpu_amd_cpart" "gpu_amd_cpart.log" \
        "gpu_amd_mpart" "gpu_amd_mpart.log" \
        "gpu_amd_metrics" "gpu_amd_metrics.log" \
        "gpu_amd_energy" "gpu_amd_energy.log" \
        "gpu_amd_node" "gpu_amd_node.log" \
        "gpu_amd_fabric" "gpu_amd_fabric.log" \
        "gpu_amd_hw" "gpu_amd_hw.log" \
        "gpu_amd_rocm_misc" "gpu_amd_rocm_misc.log" \
        "gpu_amd_ras_orig" "gpu_amd_ras.orig.log"
    for _df in "${dir}"/gpu_amd_*_detail.json; do
        [ -f "$_df" ] || continue
        _bn=$(basename "$_df" .json)
        gpu_adapter_manifest "$dir" "$_bn" "${_bn}.json"
    done
}

# ─── AMD JSON → 统一 CSV（mixed 模式；解析逻辑与报告 20_gpu.sh AMD 分支一致）───
_amd_csv_from_json() {
    local dir="$1" prefix="$2" json="${dir}/gpu_amd_inventory.json"
    local csv="${dir}/gpu_inventory_${prefix}.csv"
    [ -f "$json" ] || { gpu_csv_from_lspci "$dir" "$prefix" "Advanced Micro Devices|AMD|ATI"; return 1; }
    local _cards
    _cards=$(grep -oE '"card[0-9]+"' "$json" 2>/dev/null | sort -u)
    if [ -z "$_cards" ]; then
        gpu_csv_from_lspci "$dir" "$prefix" "Advanced Micro Devices|AMD|ATI"
        return 1
    fi
    gpu_csv_header > "$csv"
    local _i=0
    while IFS='|' read -r _cardn _an _auid _amem _atmp _apwr _autl; do
        [ -z "$_cardn" ] && continue
        # 显存 B → MiB（报告口径）
        local _mib="N/A"
        if [ -n "$_amem" ] && [ "$_amem" != "0" ] && [[ "$_amem" =~ ^[0-9]+$ ]]; then
            _mib=$(awk -v b="$_amem" 'BEGIN{printf "%.0f MiB", b/1048576}')
        fi
        gpu_csv_row "${prefix}_${_i}" "${_an:-N/A}" "${_auid:-N/A}" "N/A" "${_auid:-N/A}" \
            "$_mib" "N/A" "N/A" "${_apwr:-N/A}" "${_atmp:-N/A}" "${_autl:-N/A}" "N/A" "N/A" "N/A" \
            "N/A" "N/A" "N/A" "N/A" >> "$csv"
        _i=$((_i + 1))
    done < <(awk '
        /"card[0-9]+"/ {
            cn=$0; sub(/.*"card/,"",cn); sub(/".*/,"",cn)
            an=$0; sub(/.*"Product Name":[[:space:]]*"/,"",an); sub(/".*/,"",an)
            uid=$0; sub(/.*"Unique ID":[[:space:]]*"/,"",uid); sub(/".*/,"",uid)
            mem=$0; sub(/.*"VRAM Total Memory \(B\)":[[:space:]]*"/,"",mem); sub(/".*/,"",mem)
            tmp=$0; sub(/.*"Temperature \(Sensor edge\) \(C\)":[[:space:]]*"/,"",tmp); sub(/".*/,"",tmp)
            pwr=$0; sub(/.*"Average Graphics Package Power Consumption \(W\)":[[:space:]]*"/,"",pwr); sub(/".*/,"",pwr)
            utl=$0; sub(/.*"GPU use \(%\)":[[:space:]]*"/,"",utl); sub(/".*/,"",utl)
            printf "%s|%s|%s|%s|%s|%s|%s\n", cn, an, uid, mem, tmp, pwr, utl
        }
    ' "$json")
}
