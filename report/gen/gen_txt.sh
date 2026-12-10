#!/bin/bash
# =============================================================================
# HwScope - TXT 报告生成器 gen_txt
# report/gen/gen_txt.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
gen_txt() {
    local f="${OUT}/hwscope_report.txt"
    # 内存插槽明细纯文本（紧凑单行）
    local dimms_txt=""
    if [ -n "$MEM_DIMMS" ]; then
        local dseq=0
        while IFS='|' read -r dslot dsize dmfr dsn dpn dnom dcur drank dwidth; do
            [ -z "$dslot" ] && continue
            # v1.50.3：空槽内部标记 -> 展示文案
            # v1.54.33：`（未插）`→`空槽`——配置单口径（"32 槽已插 16、空槽 16"），
            #   且「未插」易被读成"该插没插/漏件"，与真实缺件混淆；JSON 仍保留 EMPTY_SLOT 供程序消费
            [ "$dsize" = "EMPTY_SLOT" ] && dsize="空槽"
            dseq=$((dseq+1))
            dimms_txt="${dimms_txt}    ${dseq}. ${dslot}  ${dsize}  ${dmfr}  SN:${dsn}  P/N:${dpn}  额定${dnom}/现${dcur}  Rank:${drank:-N/A}${dwidth:+ ${dwidth}}"$'\n'
        done < <(printf '%s\n' "$MEM_DIMMS")
    fi
    # GPU 每卡明细纯文本
    local gpu_details_txt=""
    if [ -n "$GPU_DETAILS" ]; then
        # 每卡显存 可用/总 + 功耗 当前/上限（双值让客户看到余量）
        local gmem_spec=""
        [ -n "$GPU_MEM_SPEC" ] && gmem_spec=$(echo "$GPU_MEM_SPEC" | grep -oE "[0-9]+GB" | head -1)
        while IFS='|' read -r gidx gname gsn gbdf gmem gdraw gtemp gutil gpcie gmax gused glimit gvb gifo gdev; do
            [ -z "$gidx" ] && continue
            # PCIe 合并：满速只显当前值，降速才标注能力（如 "5x8 (能力 5x16)"）
            gpcie_disp="$gpcie"
            if [ "$gpcie" != "N/A" ] && [ "$gmax" != "N/A" ] && [ -n "$gmax" ] && [ "$gpcie" != "$gmax" ]; then
                gpcie_disp="${gpcie} (能力 ${gmax})"
            fi
            # 显存 检测/额定（检测=采集可见值 GiB，额定=规格 GB）
            gmem_disp="${gmem:-N/A}"
            if [ -n "$gmem_spec" ] && [ "$gmem" != "N/A" ] && [ -n "$gmem" ]; then
                gmem_disp="${gmem}/${gmem_spec}"
            fi
            # 功耗 检测/额定（检测=当前功耗，额定=规格最大功耗）
            gdraw_disp="${gdraw:-N/A}"
            if [ -n "$gdraw" ] && [ -n "$glimit" ] && [ "$gdraw" != "N/A" ] && [ "$glimit" != "N/A" ]; then
                _gl=$(echo "$glimit" | grep -oE "[0-9.]+" | head -1 | awk '{printf "%g", $1}')
                gdraw_disp="${gdraw}/${_gl}W"
            fi
            # v1.44.0 SXM 适配：SXM 平台该值实为 NVLink 通道协商（模组无 CPU 直连 PCIe 链路）
            _gpu_link_lbl="PCIe(协商)"   # v1.52.16：取消 SXM 改名 NVLink(协商)——该值本就是 PCIe 链路（见 gen_md.sh 同处说明）
            # v1.53.36：Inforom 是 NVIDIA 概念（同 gen_md.sh），非 NVIDIA 平台不输出该字段
            _gifo_txt=""
            case "${GPU_PLATFORM:-none}" in
                amd|ascend|intel|cambricon|biren|moorethreads|metax|iluvatar|other) : ;;
                *) _gifo_txt="  Inforom:${gifo:-N/A}" ;;
            esac
            gpu_details_txt="${gpu_details_txt}    GPU${gidx}  ${gname}  SN:${gsn}  BDF:${gbdf:-N/A}  ID:${gdev:-N/A}  显存:${gmem_disp}  功耗:${gdraw_disp}  ${gtemp}  ${_gpu_link_lbl}:${gpcie_disp}  VBIOS:${gvb:-N/A}${_gifo_txt}"$'\n'
        done < <(printf '%s\n' "$GPU_DETAILS")
    fi
    # 盘明细纯文本
    local disk_details_txt=""
    # 整列隐藏判定（同 MD）：寿命%/额定/健康 整列无值省略字段（旧采集无 SMART）
    local disk_has_spare=0 disk_has_spec=0 disk_has_health=0
    if [ -n "$(printf '%s' "$DISK_DETAILS" | tr -d ' 
')" ]; then
        while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec dhealth; do
            [ -z "$dname" ] && continue
            [ -n "$dspare" ] && [ "$dspare" != "—" ] && [ "$dspare" != "N/A" ] && disk_has_spare=1
            [ -n "$dspec" ] && [ "$dspec" != "—" ] && [ "$dspec" != "N/A" ] && disk_has_spec=1
            [ -n "$dhealth" ] && [ "$dhealth" != "—" ] && [ "$dhealth" != "N/A" ] && disk_has_health=1
        done < <(printf '%s\n' "$DISK_DETAILS")
        while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec dhealth; do
            [ -z "$dname" ] && continue
            _spare_txt=""; [ "$disk_has_spare" -eq 1 ] && _spare_txt="  spare:${dspare}"
            _spec_txt="";  [ "$disk_has_spec" -eq 1 ] && _spec_txt="  ${dspec:-}"
            _health_txt=""; [ "$disk_has_health" -eq 1 ] && _health_txt="  健康:${dhealth}"
            disk_details_txt="${disk_details_txt}    ${dname}  ${dtype}  ${dsize}${_spec_txt}  ${dmodel}  SN:${dsn}  FW:${dfw}  ${dbdf}  ${dpo}h  cyc:${dpc}${_spare_txt}${_health_txt}"$'\n'
        done < <(printf '%s\n' "$DISK_DETAILS")
    fi
    # 网卡明细纯文本（TXT 专用；PSID/MST 提示并入开头，避免命令替换剥尾换行粘连）
    local nic_details_txt=""
    [ -n "$PSID_NOTICE" ] && nic_details_txt="  ${PSID_NOTICE}"$'\n'
    if [ -n "$MST_NOTICE" ]; then
        case "$MST_NOTICE" in
            ℹ️*) nic_details_txt="${nic_details_txt}  ${MST_NOTICE}"$'\n' ;;
            *)   nic_details_txt="${nic_details_txt}  ⚠️ ${MST_NOTICE}"$'\n' ;;
        esac
    fi
    if [ -n "$NIC_DETAILS" ]; then
        local _gd_col=0
        [ "${GPU_TOPO_AVAIL:-0}" -eq 1 ] && [ "${GPU_DIRECT_COUNT:-0}" -gt 0 ] && _gd_col=1
        while IFS='|' read -r nnic nnbdf nmac nsn npn nfw npcie npsid ngd nchip nport nlink nloc; do
            [ -z "$nnic" ] && continue
            if [ "$_gd_col" -eq 1 ]; then
                nic_details_txt="${nic_details_txt}    ${nnic}  ${nnbdf}  口:${nport:-—}  ${nmac}  SN:${nsn}  ${npn}  FW:${nfw}  PCIe(协商):${npcie}  PSID:${npsid}  ${ngd:-}${nchip:+ 芯片:${nchip}}  Link:${nlink:-—}  位置:${nloc:-—}"$'\n'
            else
                nic_details_txt="${nic_details_txt}    ${nnic}  ${nnbdf}  口:${nport:-—}  ${nmac}  SN:${nsn}  ${npn}  FW:${nfw}  PCIe(协商):${npcie}  PSID:${npsid}${nchip:+ 芯片:${nchip}}  Link:${nlink:-—}  位置:${nloc:-—}"$'\n'
            fi
        done < <(printf '%s\n' "$NIC_DETAILS")
        if [ "${GPU_TOPO_AVAIL:-0}" -eq 1 ] && [ "${GPU_DIRECT_COUNT:-0}" -eq 0 ]; then
            nic_details_txt="${nic_details_txt}  (本机无 GPU 直连网卡，GPU直连列隐藏)"$'\n'
        fi
    fi
    # USB 外接网卡（非 PCIe）追加到明细末尾，独立成段
    if [ -n "$USB_NICS" ]; then
        nic_details_txt="${nic_details_txt}  -- USB 外接网卡（非 PCIe，不参与统计） --"$'\n'
        while IFS='|' read -r unnic unmac unpn unfw; do
            [ -z "$unnic" ] && continue
            _upn="${unpn:-}"; case "$_upn" in N/A|n/a|NA|na|"") _upn="N/A（USB 网卡，无 PCI 芯片信息）";; esac
            nic_details_txt="${nic_details_txt}    ${unnic}  ${unmac}  ${_upn}  FW:${unfw:-—}"$'\n'
        done < <(printf '%s\n' "$USB_NICS")
    fi
    # NVSwitch 纯文本
    local nvs_txt=""
    if [ -n "$NVS_DETAILS" ]; then
        while IFS='|' read -r nidx nstat ntemp nports; do
            [ -z "$nidx" ] && continue
            nvs_txt="${nvs_txt}    NVSwitch${nidx}  ${nstat}  ${ntemp}  端口:${nports}"$'\n'
        done < <(printf '%s\n' "$NVS_DETAILS")
    fi
    # CPU 每 Socket 明细纯文本
    local cpu_details_txt=""
    if [ -n "$CPU_DETAILS" ]; then
        while IFS='|' read -r csocket cmodel ccores cthreads cmaxspd ccurspd cstep; do
            [ -z "$csocket" ] && continue
            cpu_details_txt="${cpu_details_txt}    ${csocket}  ${cmodel}  ${ccores}C/${cthreads}T  ${cmaxspd}/${ccurspd}  ${cstep}"$'\n'
        done < <(printf '%s\n' "$CPU_DETAILS")
    fi
    # SEL 最近事件纯文本
    local sel_details_txt=""
    if [ -n "$SEL_DETAILS" ]; then
        while IFS='|' read -r sid sdate stime stype sdesc; do
            [ -z "$sid" ] && continue
            sel_details_txt="${sel_details_txt}    ${sid}  ${sdate} ${stime}  ${stype}  ${sdesc}"$'\n'
        done < <(printf '%s\n' "$SEL_DETAILS")
    fi
    # 风扇明细纯文本
    local fan_details_txt=""
    if [ -n "$FAN_DETAILS" ]; then
        while IFS='|' read -r fname frpm fstatus; do
            [ -z "$fname" ] && continue
            fan_details_txt="${fan_details_txt}    ${fname}  ${frpm} RPM  ${fstatus}"$'\n'
        done < <(printf '%s\n' "$FAN_DETAILS")
    fi
    # ── v1.50.0：卡级网卡文本明细（每张卡一行；口数为同 BDF 前缀端口统计）──
    #    ⚠️ 非 local：函数外 heredoc 读不到（v1.48.53 教训）
    NIC_CARD_TXT=""
    if [ -n "$NIC_DETAILS" ]; then
        NIC_CARD_TXT=$(printf '%s\n' "$NIC_DETAILS" | awk -F'|' '
            function ptxt(n) {
                if (n == 1) return "单口"
                if (n == 2) return "双口"
                if (n == 3) return "三口"
                if (n == 4) return "四口"
                if (n == 8) return "八口"
                return n " 口"
            }
            {
                bdf = $2; sub(/\.[0-9]+$/, "", bdf)
                if (bdf == "") next
                if (!(bdf in seen)) {
                    seen[bdf] = 1; order[++n] = bdf
                    m = $5; _i = index(m, "（")
                    if (_i > 0) m = substr(m, 1, _i - 1)
                    model[bdf] = m; chip[bdf] = $10; bdf0[bdf] = $2; loc[bdf] = $13
                }
                cnt[bdf]++
            }
            END {
                for (i = 1; i <= n; i++)
                    for (j = i + 1; j <= n; j++)
                        if (order[j] < order[i]) { t = order[i]; order[i] = order[j]; order[j] = t }
                for (i = 1; i <= n; i++) {
                    b = order[i]
                    c = chip[b]; if (c == "") c = "—"
                    l = loc[b];  if (l == "") l = "—"
                    printf "    %d. %s  %s  BDF:%s  芯片:%s  位置:%s\n", i, model[b], ptxt(cnt[b]), bdf0[b], c, l
                }
            }')
    fi

    cat > "$f" << EOF
============================================
HwScope 硬件巡检报告
============================================
采集版本: ${VERSION:-unknown}    报告生成器: ${REPORT_VERSION:-unknown}    主机: ${HOSTNAME:-unknown}
平台: ${PLATFORM_LABEL:-unknown}   时间: ${TIMESTAMP:-unknown}

[环境]
  OS     : ${OS_NAME:-N/A}
  内核   : ${KERNEL:-N/A}
  驱动   : ${GPU_DRIVER:-N/A}
形态   : ${MACHINE_CLASS_LABEL:-${MACHINE_CLASS:-N/A}}$(if [ -n "${DCGM_COMPUTE_MODE:-}" ]; then printf '\n  Compute Mode : %s' "${DCGM_COMPUTE_MODE}"; fi)$(if [ -n "${DCGM_ECC_MODE:-}" ]; then printf '\n  ECC Mode     : %s%s' "${DCGM_ECC_MODE}" "${DCGM_CONFIG_NOTE:-}"; fi)
  CUDA   : ${GPU_CUDA:-N/A}
  采集耗时 : ${TIMING_TOTAL:-N/A}

[主板]
  制造商 : ${MB_MANUFACTURER:-N/A}
  型号   : ${MB_PRODUCT:-N/A}
  SN     : ${MB_SN:-N/A}
  主板SN : ${MB_BOARD_SN:-N/A}
  BIOS   : ${BIOS_VERSION:-N/A}
  机箱SN : ${CHASSIS_SN:-N/A}$(if [ -n "$FABRIC_SW" ] && [ "$GPU_COUNT" -eq 0 ]; then printf '\n  PCIe Fabric Switch: %s（模组互联通道，NVIDIA HGX 或 AMD OAM 通用）' "$FABRIC_SW"; fi)

-- PCIe 拓扑与链路 --$(if [ -n "$PCIE_PEX_DETAILS" ] || [ -n "$PCIE_SLOW_LINKS" ] || [ "$PCIE_LINKS_TOTAL" -gt 0 ]; then
    if [ -n "$PCIE_PEX_DETAILS" ]; then printf '\n  Fabric Switch : %s' "$PCIE_PEX_DETAILS"; fi
    if [ "$PCIE_LINKS_TOTAL" -gt 0 ] && [ -n "$PCIE_LINK_TABLE" ]; then
        _fullp=$((PCIE_LINKS_TOTAL - PCIE_SLOW_COUNT - PCIE_MGMT_COUNT - ${PCIE_BRIDGE_NEG_COUNT:-0} - ${PCIE_PERIPH_COUNT:-0}))
        _perip=""
        [ "${PCIE_PERIPH_COUNT:-0}" -gt 0 ] 2>/dev/null && _perip=" · 外设 ${PCIE_PERIPH_COUNT}"
        printf '\n  链路统计     : %s 条 · 满速 %s · 降速/降宽 %s · bridge 协商 %s · 管理芯片 %s%s' "$PCIE_LINKS_TOTAL" "$_fullp" "$PCIE_SLOW_COUNT" "${PCIE_BRIDGE_NEG_COUNT:-0}" "$PCIE_MGMT_COUNT" "$_perip"
        if [ "$PCIE_SLOW_COUNT" -gt 0 ] 2>/dev/null; then
            printf '\n  ⚠️ 降速/降宽链路:'
            printf '%s\n' "$PCIE_LINK_TABLE" | while IFS='|' read -r lbdf ldesc lcap lsta lverdict; do
                [ -z "$lbdf" ] && continue
                case "$lverdict" in *⚠️*) printf '\n    %-9s %-42s %-9s %-9s %s' "$lbdf" "$(printf '%.40s' "$ldesc")" "$lcap" "$lsta" "$lverdict" ;; esac
            done
        else
            printf '\n  链路状态     : 全部非管理芯片链路满速（全量明细见文末附录）'
        fi
        if [ "$PCIE_MGMT_COUNT" -gt 0 ] 2>/dev/null; then
            printf '\n  管理芯片     : %s 条固有低速为正常现象，不计链路异常' "$PCIE_MGMT_COUNT"
        fi
        if [ "${PCIE_PERIPH_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            printf '\n  外设控制器   : %s 条按主板设计协商带宽，不计链路异常' "$PCIE_PERIPH_COUNT"
        fi
    elif [ -n "$PCIE_SLOW_LINKS" ]; then
        printf '\n  ⚠️ 降速/降宽链路:'
        printf '%s\n' "$PCIE_SLOW_LINKS" | while IFS= read -r line; do printf '\n    - %s' "$line"; done
    elif [ "$PCIE_LINKS_TOTAL" -gt 0 ]; then
        printf '\n  链路状态     : ✅ 全部 %s 条链路满速（无降速/降宽）' "$PCIE_LINKS_TOTAL"
    fi
else
    printf '\n  链路数据     : N/A（旧采集无 pcie_full 全量日志，链路检测需重新采集）'
fi)

[CPU]
  型号   : ${CPU_MODEL:-N/A}
$(if [ -n "${CPU_FREQ_POLICY:-}" ]; then printf "  频率策略: %s\n" "${CPU_FREQ_POLICY}"; fi)
  核心数 : ${CPU_CORES:-N/A}/颗 × ${CPU_SOCKETS:-N/A} 路 = ${CPU_TOTAL_CORES:-N/A} 总核
  插槽数 : ${CPU_SOCKETS:-N/A}
  Stepping: ${CPU_STEPPING:-N/A}
  频率   : ${CPU_MAX_SPEED:-N/A} MHz (当前 ${CPU_CUR_SPEED:-N/A} MHz)
$(if [ -n "$CPU_DETAILS" ]; then
    echo "  CPU明细:"
    echo "$CPU_DETAILS" | while IFS='|' read -r cs cm cc ct cmx ccur cstep csn; do
        if [ -n "$csn" ]; then
            printf "    %-6s %-30s %sC/%sT  %s/%s  %s  标识(DMI):%s\n" "$cs" "$cm" "$cc" "$ct" "$cmx" "$ccur" "$cstep" "$csn"
        else
            printf "    %-6s %-30s %sC/%sT  %s/%s  %s\n" "$cs" "$cm" "$cc" "$ct" "$cmx" "$ccur" "$cstep"
        fi
    done
fi)

[内存]
  总量   : ${MEM_TOTAL_PHYS:-${MEM_TOTAL:-N/A}}/${MEM_TOTAL:-N/A} 可见
  类型   : ${MEM_TYPE:-N/A}
  速率   : ${MEM_SPEED:-N/A} ${MEM_SPEED_NOTE:-}
  插槽   : ${MEM_POPULATED:-0}/${MEM_SLOTS:-N/A}
$(printf '%s' "$dimms_txt")

[GPU]
$(if [ "$GPU_COUNT" -eq 0 ]; then
    if [ "${GPU_MODULE_STATE:-present}" = "unknown" ] 2>/dev/null && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
        echo "  ⚠️ 未识别到 GPU 模组（本次采集未枚举到加速卡：${GPU_MODULE_REASON}）——如现场应有模组请核查在位/上电"
    elif [ "$HEAD_NODE" -eq 1 ]; then
        echo "  未识别到 GPU 模组（PCI 未枚举到加速卡，采集时系统已运行 ${COLLECT_UPTIME_DISP:-较长时间}）——如本机应有模组请现场核查在位/上电"
    elif [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
        echo "  ⚠️ 检测到 ${GPU_PCI_PRESENT} 个 ${GPU_PCI_VENDOR:-} GPU（PCI 3D controller/加速卡），但管理工具无数据（驱动未安装或异常）"
    else
        echo "  N/A (无 GPU)"
    fi
else
    echo "  数量   : ${GPU_COUNT:-0}"
    echo "  型号   : ${GPU_NAMES:-N/A}"
    echo "  显存   : ${GPU_MEM:-N/A}/${GPU_MEM_SPEC_TOTAL:-${GPU_MEM:-N/A}}（检测/额定${GPU_MEM_SPEC:+，${GPU_MEM_SPEC}}）${GPU_MEM_SPEC_NOTE:+ ${GPU_MEM_SPEC_NOTE}}"
   if [ -n "${GPU_AMD_SUSPECT:-}" ]; then
       echo "  显存异常: ⚠️ ${GPU_AMD_SUSPECT%, }（疑似显存魔改或伪装，需核实）"
   fi
    echo "  功耗   : ${GPU_POWER:-N/A}（额定）"
    [ -n "${GPU_PL_MISMATCH:-}" ] && echo "$(printf '  ⚠️ 功耗上限: 被改过（%s）\n              恢复 sudo nvidia-smi -pl %s 后复测' "${GPU_PL_MISMATCH}" "${GPU_PL_DEFAULT:-默认值}")"
    echo "  温度   : ${GPU_TEMP:-N/A}"
    case "${GPU_PLATFORM:-}" in
        amd)
            echo "  RAS    : ${GPU_RAS:-N/A}"
            ;;
        nvidia)
            echo "  ECC    : ${GPU_ECC:-N/A}"
            if [ "${GPU_REMAP_UE:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_REMAP_FAIL:-0}" -gt 0 ] 2>/dev/null \
               || [ "${GPU_REMAP_PEND:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_REMAP_CE:-0}" -gt 0 ] 2>/dev/null; then
                echo "  退役行 : ⚠️ ${GPU_REMAP:-N/A}（永久记录，重启不清零）"
            else
                echo "  退役行 : ${GPU_REMAP:-N/A}"
            fi
            ;;
    esac
    echo "  VBIOS  : ${GPU_VBIOS:-N/A}"
    if [ -n "${GPU_ASCEND_NOTE:-}" ]; then
        echo "  昇腾   : ${GPU_ASCEND_NOTE}"
    fi
fi)$(if [ -n "$NV_LINK_SUMMARY" ] && [ "$NV_LINK_SUMMARY" != "N/A" ]; then echo "  NVLink   : ${NV_LINK_SUMMARY}"; fi)$(if [ -n "${GPU_XGMI_SUMMARY:-}" ]; then echo "  xGMI     : ${GPU_XGMI_SUMMARY}"; fi)$(if [ "$GPU_COUNT" -gt 0 ]; then printf '%s' "$gpu_details_txt"; fi)$(if [ -n "$nvs_txt" ]; then printf '\n[NVSwitch]\n'; printf '%s' "$nvs_txt"; fi)$(if [ -n "${NVSWITCH_FABRIC:-}" ]; then printf '\n[NVSwitch 域/Fabric]\n  %s\n' "${NVSWITCH_FABRIC}"; fi)$(if [ "${FW_COMPLIANCE_ACTIVE:-0}" -eq 1 ] 2>/dev/null; then
    # v1.53.43：恢复「未启用不显示」——无推荐基线时整段不出（与 MD 同口径）
    printf '\n[固件合规]\n'
    echo "$FW_COMPLIANCE_DETAILS" | while IFS='|' read -r fc fd fcur fbase fst fnote; do
        [ -z "$fc" ] && continue
        case "$fst" in
            落后) fst="⚠️ $fst" ;;
            合规) fst="✅ $fst" ;;
            未知) fst="— 未知（无基线）" ;;
        esac
        printf '  %-10s %-26s 当前:%s  推荐:%s  %s  %s\n' "$fc" "$fd" "$fcur" "$fbase" "$fst" "$fnote"
    done
    [ -n "$FW_SUMMARY" ] && printf '  %s\n' "$FW_SUMMARY"
fi)

[存储]
  盘数   : ${STORAGE_COUNT:-0}
  总容量 : ${STORAGE_TOTAL:-N/A}
  盘型号 : ${STORAGE_MODELS:-N/A}
  系统盘 : ${SYS_DISK_DISP:-${SYS_DISK:-N/A}} (已从统计排除)$(if [ -n "$(printf '%s' "$disk_details_txt" | tr -d ' \n')" ]; then printf '\n%s' "$disk_details_txt"; fi)$(if [ -n "$RAID_VD_DETAILS" ]; then
$(if [ -n "${USB_LIST:-}" ]; then printf '  外置介质: %s (不计入硬盘数量与寿命判定)\n' "${USB_LIST}"; fi)$(if [ "${VIRT_DEV:-0}" -gt 0 ] 2>/dev/null; then printf '  虚拟介质: %s 个 BMC 虚拟盘（0B，未接入实体盘）\n' "${VIRT_DEV}"; fi)
    printf '\n  RAID虚拟盘（逻辑盘）:\n'
    echo "$RAID_VD_DETAILS" | while IFS='|' read -r rvdname rvdmodel rvdsize rvdsn; do
        [ -z "$rvdname" ] && continue
        printf '    %s  %s  %s  SN(LUN):%s\n' "$rvdname" "$rvdmodel" "$rvdsize" "${rvdsn:-N/A}"
    done
fi)$(if [ -n "$RAID_DETAILS" ]; then
    printf '\n[RAID控制器]\n'
    echo "$RAID_DETAILS" | while IFS='|' read -r ridx rmodel rsn rfw rvd rvd_list; do
        [ -z "$ridx" ] && continue
        printf '  %s  %s  SN:%s  固件:%s  虚拟盘:%s\n' "$ridx" "$rmodel" "$rsn" "$rfw" "$rvd"
        if [ -n "$rvd_list" ]; then
            echo "$rvd_list" | tr ';' '\n' | while IFS= read -r vdline; do
                [ -z "$vdline" ] && continue
                vdname="${vdline%%:*}"
                vdrest="${vdline#*:}"
                printf '    %s  %s\n' "$vdname" "$vdrest"
            done
        fi
    done
fi)$(if [ -z "$RAID_DETAILS" ] && [ -n "$RAID_PCI_PRESENT" ]; then
    printf '\n[RAID控制器]\n'
    printf '  ⚠️ 检测到 RAID 控制器（%s），但 storcli64 未安装或采集失败——RAID 配置/虚拟盘/底层盘信息不可用，需现场安装 storcli64 后重采\n' "$(echo "$RAID_PCI_PRESENT" | sed 's/.*: //' | xargs)"
elif [ -z "$RAID_DETAILS" ] && [ -n "$MD_RAID_LIST" ]; then
    printf '\n[RAID控制器]\n'
    printf '  ℹ️ Linux 软件 RAID（mdadm）: %s（系统级软 RAID，非硬件 RAID 卡）\n' "$MD_RAID_LIST"
    if [ -n "${MD_RAID_DETAILS:-}" ]; then
        printf '\n  [软 RAID 明细]\n'
        echo "$MD_RAID_DETAILS" | while IFS='|' read -r mdev mlvl mst mmem mratio mhealth mcap mchunk; do
            [ -z "$mdev" ] && continue
            _tib=$(awk "BEGIN{printf \"%.2f\", ${mcap:-0}/1024/1024/1024}" < /dev/null)
            _mh_txt=$(printf '%s %s' "$mratio" "$mhealth" | sed 's/  */ /g; s/^ //; s/ $//')
            [ -z "$_mh_txt" ] && _mh_txt="—"
            printf '    %-8s %-7s %-22s 成员:%-46s 健康:%s  容量:%s blocks (≈%s TiB)  条带:%s\n' \
                "$mdev" "${mlvl:-—}" "${mst:-—}" "${mmem:-—}" "$_mh_txt" "${mcap:-0}" "$_tib" "${mchunk:-—}"
        done
        printf '    （健康 [UU]=成员全在线；含 _ 表示成员掉线、阵列降级；auto-read-only 属正常状态）\n'
    fi
elif [ -z "$RAID_DETAILS" ] && [ "${RAID_VMD_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
    printf '\n[RAID控制器]\n'
    printf '  ℹ️ 检测到 Intel VMD NVMe RAID（虚拟 RAID，非独立卡，由系统管理）\n'
fi)$(if [ -n "$HBA_DETAILS" ]; then
    printf '\n[HBA直通卡]\n'
    echo "$HBA_DETAILS" | while IFS='|' read -r hname htype hfw hsn hstat hsas hports; do
        [ -z "$hname" ] && continue
        printf '  %s  %s  固件:%s  SN:%s  状态:%s  SAS:%s  端口:%s\n' "$hname" "$htype" "$hfw" "$hsn" "$hstat" "$hsas" "$hports"
    done
fi)$(if [ -z "$HBA_DETAILS" ] && [ -n "$HBA_PCI_PRESENT" ]; then
    printf '\n[HBA直通卡]\n'
    printf '  ⚠️ 检测到 SAS HBA（%s），但 sas3ircu/sas2ircu 未安装或采集失败——HBA 型号/固件/端口信息不可用\n' "$(echo "$HBA_PCI_PRESENT" | sed 's/.*: //' | xargs)"
fi)

[网络]
  端口总览: $(if [ "${NIC_PORT_TOTAL:-0}" -gt 0 ]; then printf '%s 口｜Up %s / Down %s%s' "${NIC_PORT_TOTAL}" "${NIC_PORT_UP:-0}" "${NIC_PORT_DOWN:-0}" "$([ "${IB_UNPLUGGED:-0}" -gt 0 ] 2>/dev/null && printf '（未插线缆 %s）' "$IB_UNPLUGGED")"; else printf '%s 个 CA（无端口级数据）' "${IB_COUNT:-0}"; fi)
  协议分布: ${NIC_LINKTYPE_SUMMARY:-未识别（无 mlxconfig 数据）}
  速率   : 额定 ${IB_NOMINAL:-N/A}${IB_ACTIVE_SPEED:+ · 协商 ${IB_ACTIVE_SPEED}}$(if [ -n "${IB_FW_INCONSISTENT}" ]; then printf '\n  固件一致性: [警告] 同型号卡固件版本不一致（仅供核对）: %s' "${IB_FW_INCONSISTENT}"; fi)
$(if [ "${ACC_NIC_IB_NONE:-0}" = "1" ]; then echo "  计算网卡: 无（本机网卡均为通用 PCIe 网卡）"; elif [ "${ACC_NIC_IB_INFERRED:-0}" = "1" ]; then printf '  计算网卡: %s 张 / %s 口（按设备配置推定）\n' "${ACC_NIC_IB_COUNT}" "${ACC_NIC_IB_PORT}"; elif [ "${ACC_NIC_IB_UNKNOWN:-0}" = "1" ]; then if [ "${GPU_TOPO_STATE:-none}" = "none" ]; then echo "  计算网卡: 未判定（本次未采集到 GPU 拓扑输出）"; else echo "  计算网卡: 未判定（本次采集的 GPU 拓扑输出不含网卡列）"; fi; elif [ "${ACC_NIC_IB_COUNT:-0}" -gt 0 ]; then printf '  计算网卡: %s 张 / %s 口（GPU 直连，与硬件概览同源）\n' "${ACC_NIC_IB_COUNT}" "${ACC_NIC_IB_PORT}"; fi)
$(if [ -n "${NIC_LINKTYPE_SUMMARY:-}" ]; then printf "  协议模式: %s\n" "${NIC_LINKTYPE_SUMMARY}"; fi)$(if [ -n "${NIC_SRIOV_SUMMARY:-}" ]; then printf "  SR-IOV  : %s\n" "${NIC_SRIOV_SUMMARY}"; fi)
  网口up : ${ETH_LINK_UP:-0}$(net_extra_txt)
  网卡(卡级):$(if [ -n "$NIC_CARD_TXT" ]; then printf '\n%s' "$NIC_CARD_TXT"; else printf ' N/A'; fi)$(if [ -n "$nic_details_txt" ]; then printf '\n  网卡(端口级):%s' "$nic_details_txt"; fi)$(if printf '%s\n' "$nic_details_txt" | grep -q "能力 " 2>/dev/null; then printf '\n  注: PCIe(协商) 标"(能力 …)"= 卡能力高于当前协商，多为平台通路设计（扩展板卡/端口按 x8 配置、BIOS 端口拆分），非链路故障\n'; fi)$(if [ -z "$nic_details_txt" ] && [ -n "$NIC_FALLBACK_DETAILS" ]; then
    printf '\n  网卡明细（ibstat 回退，旧采集无 nic_inventory）:\n'
    echo "$NIC_FALLBACK_DETAILS" | while IFS='|' read -r fca ftype fguid fstate; do
        [ -z "$fca" ] && continue
        printf '    %s  %s  GUID:%s  %s\n' "$fca" "$ftype" "$fguid" "$fstate"
    done
fi)

[BMC]
  型号   : ${BMC_FRU:-N/A}
  固件   : ${BMC_FW:-N/A}
  IP     : ${BMC_IP:-N/A}${BMC_IP_SRC:+（${BMC_IP_SRC}）}
  MAC    : ${BMC_MAC:-N/A}
  FRU    : $(if [ "${FRU_DATA_OK:-0}" -ne 1 ] 2>/dev/null; then echo "N/A（未取到 FRU 数据）"; elif [ "${FRU_BAD_N:-0}" -gt 0 ] 2>/dev/null; then if [ "${SEL_FRU_FAIL:-0}" -gt 0 ] 2>/dev/null; then echo "⚠️ ${FRU_BAD_N} 个读不出（${FRU_BAD_LIST}）——BMC 报 FRU failure"; else echo "ℹ️ ${FRU_BAD_N} 个内容为空（${FRU_BAD_LIST}）——BMC 未报 FRU failure"; fi; elif [ "${FRU_POP_N:-0}" -gt 0 ] 2>/dev/null; then echo "${FRU_POP_N} 个在位部件全部可读"; else echo "N/A（未枚举到在位部件）"; fi)
  SEL    : $(if [ "${SEL_DATA_VALID:-0}" -eq 1 ] 2>/dev/null; then echo "${SEL_TOTAL:-0} (未解除 Critical ${SEL_CRIT_UNRESOLVED:-0}${SEL_CRIT_RECOVERED:+，已自愈 $SEL_CRIT_RECOVERED})"; else echo "⚠️ 数据不可用"; fi)
$(if [ "${SEL_DATA_VALID:-0}" -eq 0 ] 2>/dev/null; then
    echo "  ⚠️ SEL 数据不可用（ipmitool 采集失败或无权限），事件列表不完整"
elif [ -n "$SEL_DETAILS" ]; then
    echo "  SEL告警事件:"
    echo "$SEL_DETAILS" | while IFS='|' read -r sid sdate stime stype sdesc; do
        printf "    %-4s %-12s %-10s %-25s %s\n" "$sid" "$sdate" "$stime" "$stype" "$sdesc"
    done
else
    echo "  告警事件: 无"
fi)$(if [ -n "$BMC_CONSISTENCY" ]; then
    printf '\n  BMC 一致性校验（OS vs BMC，零新采集）:\n'
    echo "$BMC_CONSISTENCY" | while IFS='|' read -r bitem bos bbmc bres; do
        [ -z "$bitem" ] && continue
        printf '    %-8s OS:%s  BMC:%s  %s\n' "$bitem" "$bos" "$bbmc" "$bres"
    done
    printf '    （不一致 = 潜在刷 SN/换件/固件不匹配风险）\n'
fi)

[风扇]
  数量   : $(if [ "${FAN_DATA_OK:-0}" -eq 1 ] 2>/dev/null; then echo "${FAN_COUNT_BREAKDOWN:-${FAN_COUNT:-0}}"; else echo "N/A（未取到数据）"; fi)
  转速   : ${FAN_SPEED:-N/A（该平台风扇转速未经标准 IPMI 传感器暴露）}
$(if [ -n "${FAN_REDUNDANCY:-}" ]; then printf "  冗余   : %s\n" "${FAN_REDUNDANCY}"; fi)
  温度   : ${TEMP_SUMMARY:-N/A}（IPMI 传感器）    CPU(OS): ${TEMP_SUMMARY_OS:-N/A}
$(if [ -n "$FAN_DETAILS" ]; then echo "  来源   : ${FAN_SOURCE:-IPMI}"; fi)
$(if [ -n "$FAN_DETAILS" ]; then
    echo "  风扇明细:"
    echo "$FAN_DETAILS" | while IFS='|' read -r fname fval fstatus; do
        printf "    %-16s %8s RPM  %s\n" "$fname" "$fval" "$fstatus"
    done
elif [ "${FAN_DATA_OK:-0}" -eq 0 ] 2>/dev/null; then
    echo "  ⚠️ 风扇数据采集失败（ipmitool 风扇传感器命令超时/不可读，非平台无风扇）——建议复核 BMC 响应速度"
elif [ "${FAN_COUNT:-0}" -eq 0 ] 2>/dev/null; then
    echo "  已采集到传感器表但无风扇转速项（该平台风扇可能不经标准 IPMI 传感器暴露）"
fi)

[电源PSU]
$(if [ -n "$PSU_DETAILS" ]; then
    pseq=0
    while IFS='|' read -r pdesc pmodel ppn psn pcap ppower; do
        [ -z "$pdesc" ] && continue
        pseq=$((pseq+1))
        pcap_d="${pcap:-}"; case "$pcap_d" in N/A|n/a|"") pcap_d="—" ;; esac
        ppwr_d="${ppower:-}"; case "$ppwr_d" in N/A|n/a|"") ppwr_d="—" ;; esac
        printf '  %s. %s  %s  PN:%s  SN:%s  容量:%s  当前功耗:%s\n' "$pseq" "$pdesc" "$pmodel" "$ppn" "$psn" "$pcap_d" "$ppwr_d"
    done < <(printf '%s\n' "$PSU_DETAILS")
else
    # v1.49.18：无 FRU/型号明细 ≠ 平台没有电源（同 gen_md.sh）
    if [ "${PSU_SENSOR_SEEN:-0}" -gt 0 ] 2>/dev/null; then
        echo "  N/A（未取到单电源 FRU/型号明细；但 IPMI PS*_Status 可见 ${PSU_SENSOR_SEEN} 颗电源在位，供电状态见下方说明）"
    else
        echo "  N/A（无 PSU 数据：无电源 FRU 且电源传感器为空，可能采集时 BMC 传感器不可读）"
    fi
fi)$(if [ -n "${PSU_REDUNDANCY:-}" ]; then printf '  电源冗余: %s\n' "${PSU_REDUNDANCY}"; fi)$(if [ -n "$PSU_NOTE_TXT" ]; then printf '\n%s' "$PSU_NOTE_TXT"; fi)$(if [ -n "$PWR_CUR" ] || [ -n "$PWR_ENERGY" ]; then
    printf '\n[能耗台账]\n'
    [ -n "$PWR_CUR" ] && printf '  当前功耗 : %s\n' "$PWR_CUR"
    [ -n "$PWR_MIN" ] && printf '  采样最小 : %s\n' "$PWR_MIN"
    [ -n "$PWR_MAX" ] && printf '  采样最大 : %s\n' "$PWR_MAX"
    [ -n "$PWR_AVG" ] && printf '  采样平均 : %s\n' "$PWR_AVG"
    [ -n "$PWR_ENERGY" ] && printf '  累计能耗 : %s%s\n' "$PWR_ENERGY" "${PWR_ENERGY_SRC:+（${PWR_ENERGY_SRC}）}"
    [ -n "$PWR_NOTE" ] && printf '  %s\n' "$PWR_NOTE"
fi)

[健康检查]
$(printf '%s' "$HEALTH_TXT")
$(if [ -n "${MEM_EDAC:-}" ] && [ "${MEM_EDAC}" != "N/A" ]; then printf '  内存 ECC : %s（EDAC）\n' "${MEM_EDAC}"; fi)
$(if [ -n "${PSU_REDUNDANCY:-}" ]; then printf '  电源冗余 : %s\n' "${PSU_REDUNDANCY}"; fi)$(if [ -n "${FAN_REDUNDANCY:-}" ]; then printf '  风扇冗余 : %s\n' "${FAN_REDUNDANCY}"; fi)
  SEL PCIe : ${SEL_PCIE_ERR:-0} 条错误${SEL_PCIE_ERR_NOTE:-}$(if [ "${PCIE_AER_UNCORR:-0}" -gt 0 ] 2>/dev/null; then printf '\n  PCIe AER : ❌ 不可纠正 %s 处 / 可纠正 %s 处（%s；来源 %s）' "${PCIE_AER_UNCORR}" "${PCIE_AER_CORR}" "${PCIE_AER_BDFS}" "${PCIE_AER_SRC}"; elif [ "${PCIE_AER_CORR:-0}" -gt 0 ] 2>/dev/null; then printf '\n  PCIe AER : ⚠️ 可纠正 %s 处（%s；来源 %s）——链路持续纠错，建议重插/换槽/查线缆后复测' "${PCIE_AER_CORR}" "${PCIE_AER_BDFS}" "${PCIE_AER_SRC}"; fi)
    printf '\n\n[压测归档]  目录: %s\n' "$TEST_DIR_LABEL"
    echo "$TEST_DETAILS" | while IFS='|' read -r tname tstatus telapsed tfile; do
        [ -z "$tname" ] && continue
        case "$tstatus" in
            通过) tst="✅ 通过" ;;
            异常*) tst="❌ $tstatus" ;;
            工具缺失) tst="— 工具缺失" ;;
            *) tst="$tstatus" ;;
        esac
        printf '  %-24s %-16s %5ss  %s\n' "$tname" "$tst" "$telapsed" "$tfile"
    done
fi)$(if [ -n "$FLD_SUMMARY" ]; then
    printf '\n\n[FLD 诊断参考]  %s\n' "$FLD_SUMMARY"
    printf '最终结果: '
    case "$FLD_RESULT" in
        PASS) echo "✅ PASS" ;;
        FAIL) echo "❌ FAIL" ;;
        *)    echo "${FLD_RESULT:-N/A}" ;;
    esac
    printf '%-24s %s\n' "测试项" "结果"
    printf '%s\n' "$FLD_DETAILS" | awk -F'|' '{
        cnt[$1]++
        if ($3 ~ /^OK/) ok[$1]++
        else if ($4 ~ /skip/ || $3 ~ /skip/) sk[$1]++
        else { fail[$1]++; failc[$1] = failc[$1] ($2 != "" ? $2 : "-") "," }
    } END {
        for (v in cnt) {
            st = "✅ PASS"
            if (fail[v] > 0) st = "❌ FAIL (" failc[v] ")"
            else if (sk[v] > 0) st = "— 跳过 (" sk[v] ")"
            printf "%s|%s|%d\n", v, st, cnt[v]
        }
    }' | sort | while IFS='|' read -r fvid fst fcnt; do
        printf '  %-22s %s\n' "$fvid" "$fst"
    done
    if printf '%s\n' "$FLD_DETAILS" | grep -vqE '\|OK'; then
        echo "非通过项明细:"
        printf '%s\n' "$FLD_DETAILS" | while IFS='|' read -r fvid fcomp fres fnote; do
            [ -z "$fvid" ] && continue
            case "$fres" in
                OK*) continue ;;
                *skip*) fdisp="— 跳过" ;;
                *) fdisp="❌ ${fres}" ;;
            esac
            printf '  %-22s %-12s %s  %s\n' "$fvid" "$fcomp" "$fdisp" "$fnote"
        done
    fi
fi)$(if [ -n "$BASELINE_COMPARE" ]; then
    printf '\n[基线对比]  %s\n' "$BASELINE_COMPARE_NOTE"
    echo "$BASELINE_COMPARE" | while IFS='|' read -r bitem bst bcur bbase; do
        [ -z "$bitem" ] && continue
        printf '  %-26s %-6s 当前:%s  基线:%s\n' "$bitem" "$bst" "$bcur" "$bbase"
    done
fi)

-- PCIe 链路明细（附录） --$(if [ "$PCIE_LINKS_TOTAL" -gt 0 ] 2>/dev/null && [ -n "$PCIE_LINK_TABLE" ]; then
    printf '\n  全量 %s 条链路逐条状态（交付核对扩展板卡通路/模组接口用；异常行见「PCIe 拓扑与链路」摘要）' "$PCIE_LINKS_TOTAL"
    printf '%s\n' "$PCIE_LINK_TABLE" | while IFS='|' read -r lbdf ldesc lcap lsta lverdict; do
        [ -z "$lbdf" ] && continue
        printf '\n    %-9s %-42s %-9s %-9s %s' "$lbdf" "$(printf '%.40s' "$ldesc")" "$lcap" "$lsta" "$lverdict"
    done
else
    printf '\n  数据: N/A（旧采集无 pcie_full 全量日志）'
fi)

[术语说明]
$(glossary_txt)
$(if [ -n "$NIC_MLX" ]; then
    echo ""
    echo "网卡型号对照 (MT 编号 → 型号, lspci 直读优先):"
    echo "  MT4131=ConnectX-8  MT4129/MT2910/MT4125=ConnectX-7  MT4124=ConnectX-6 Lx"
    echo "  MT4123=ConnectX-6 Dx  MT4121/MT4122=ConnectX-6  MT2892/MT2893=ConnectX-5  MT2884/MT2883=ConnectX-4"
fi)
--------------------------------------------
数据来源: 只读解析采集日志（不重新采集）；"额定"为硬件规格，检测值为采集时刻实际状态；明细见 output/<SN>/<模块>/。
--------------------------------------------
由 HwScope ${REPORT_VERSION:-unknown} 报告生成器生成（数据采集版本: ${VERSION:-unknown}）
EOF
    echo -e "${GREEN}[REPORT] TXT: ${f}${NC}"
}

# ─── HTML 报告（MD → HTML，md2html.awk 内嵌专业样式；交付/展示用）───
