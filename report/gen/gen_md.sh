#!/bin/bash
# =============================================================================
# HwScope - Markdown 报告生成器 gen_md
# report/gen/gen_md.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
gen_md() {
    local f="${OUT}/hwscope_report.md"
    # 内存插槽明细 Markdown 表
    local dimms_md=""
    if [ -n "$MEM_DIMMS" ]; then
        # 位宽列动态隐藏（v1.45.13）：部件号能推断出 x4/x8 才显示该列（整列全空隐藏，动态列惯例）
        local d_width_any=0
        printf '%s\n' "$MEM_DIMMS" | grep -qE '\|x[0-9]+$' && d_width_any=1
        local dseq=0
        while IFS='|' read -r dslot dsize dmfr dsn dpn dnom dcur drank dwidth; do
            [ -z "$dslot" ] && continue
            # v1.50.3：空槽内部标记 -> 展示文案（统计端已排除该标记，仅渲染时转换）
            # v1.54.33：`（未插）`→`空槽`——配置单口径（"32 槽已插 16、空槽 16"），
            #   且「未插」易被读成"该插没插/漏件"，与真实缺件混淆；JSON 仍保留 EMPTY_SLOT 供程序消费
            [ "$dsize" = "EMPTY_SLOT" ] && dsize="空槽"
            dseq=$((dseq+1))
            if [ "$d_width_any" -eq 1 ]; then
                dimms_md="${dimms_md}| ${dseq} | ${dslot} | ${dsize} | ${dmfr} | ${dsn} | ${dpn} | ${dnom} | ${dcur} | ${drank:-N/A} | ${dwidth:-N/A} |"$'\n'
            else
                dimms_md="${dimms_md}| ${dseq} | ${dslot} | ${dsize} | ${dmfr} | ${dsn} | ${dpn} | ${dnom} | ${dcur} | ${drank:-N/A} |"$'\n'
            fi
        done < <(printf '%s\n' "$MEM_DIMMS")
    fi
    # GPU 每卡明细 Markdown 表
    local gpu_details_md=""
    if [ -n "$GPU_DETAILS" ]; then
        # 每卡显存显示 默认(额定)/可用（如 288GB/268.6 GiB 可用），防止客户误读检测值为卡容量
        local gmem_spec=""
        [ -n "$GPU_MEM_SPEC" ] && gmem_spec=$(echo "$GPU_MEM_SPEC" | grep -oE "[0-9]+GB" | head -1)
        while IFS='|' read -r gidx gname gsn gbdf gmem gdraw gtemp gutil gpcie gmax gused glimit gvb gifo gdev; do
            [ -z "$gidx" ] && continue
            # PCIe 合并：满速只显当前值，降速才标注能力（如 "5x8 (能力 5x16)"）
            gpcie_disp="$gpcie"
            if [ "$gpcie" != "N/A" ] && [ "$gmax" != "N/A" ] && [ -n "$gmax" ] && [ "$gpcie" != "$gmax" ]; then
                gpcie_disp="${gpcie} (能力 ${gmax})"
            fi
            # 显存 检测/额定（检测=采集可见值 GiB，额定=规格 GB，差异为 ECC/显存预留）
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
            gpu_details_md="${gpu_details_md}| ${gidx} | ${gname} | ${gsn} | ${gbdf:-N/A} | ${gdev:-N/A} | ${gmem_disp} | ${gdraw_disp} | ${gtemp} | ${gpcie_disp} | ${gvb:-N/A} | ${gifo:-N/A} |"$'\n'
        done < <(printf '%s\n' "$GPU_DETAILS")
    fi
    # 盘明细 Markdown 表
    local disk_details_md=""
    # 整列隐藏判定：寿命%/额定/健康 整列全为占位符（旧采集无 SMART 数据）时隐藏该列（有任一值即显示）
    local disk_has_spare=0 disk_has_spec=0 disk_has_health=0
    if [ -n "$DISK_DETAILS" ]; then
        while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec dhealth; do
            [ -z "$dname" ] && continue
            [ -n "$dspare" ] && [ "$dspare" != "—" ] && [ "$dspare" != "N/A" ] && disk_has_spare=1
            [ -n "$dspec" ] && [ "$dspec" != "—" ] && [ "$dspec" != "N/A" ] && disk_has_spec=1
            [ -n "$dhealth" ] && [ "$dhealth" != "—" ] && [ "$dhealth" != "N/A" ] && disk_has_health=1
        done < <(printf '%s\n' "$DISK_DETAILS")
        local dn=0
        while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec dhealth; do
            [ -z "$dname" ] && continue
            dn=$((dn + 1))
            # 动态列拼接（整列无值列省略，保持表头/数据行列一致；额定列紧跟容量便于检测/规格对比）
            _spare_col=""; [ "$disk_has_spare" -eq 1 ] && _spare_col=" | ${dspare}"
            _spec_col="";  [ "$disk_has_spec" -eq 1 ] && _spec_col=" | ${dspec#额定}"   # MD 有列头"额定"，值去前缀防重复
            _health_col=""; [ "$disk_has_health" -eq 1 ] && _health_col=" | ${dhealth}"
            disk_details_md="${disk_details_md}| ${dn} | ${dname} | ${dtype} | ${dsize}${_spec_col} | ${dmodel} | ${dsn} | ${dfw} | ${dbdf} | ${dpo} | ${dpc}${_spare_col}${_health_col} |"$'\n'
        done < <(printf '%s\n' "$DISK_DETAILS")
    fi
    # 网卡明细 Markdown 表（v1.44.0：端口列 = 同卡第 N 口/共 M 口；GPU直连列仅平台存在直连网卡时显示——
    # 无 H200/B200 类 1:1 直连形态时整列全 "—"，按动态列隐藏惯例隐藏并附注）
    local nic_details_md=""
    if [ -n "$NIC_DETAILS" ]; then
        local nn=0
        local _gd_col=0
        [ "${GPU_TOPO_AVAIL:-0}" -eq 1 ] && [ "${GPU_DIRECT_COUNT:-0}" -gt 0 ] && _gd_col=1
        while IFS='|' read -r nnic nnbdf nmac nsn npn nfw npcie npsid ngd nchip nport nlink nloc; do
            [ -z "$nnic" ] && continue
            nn=$((nn + 1))
            if [ "$_gd_col" -eq 1 ]; then
                # v1.45.17 修复：去掉尾部重复的 nlink 列（表头 13 列对齐——Link 状态仅 GPU直连 前一列）
                # v1.48.53：尾部追加物理位置列（槽位表上溯——SXM*_GPU*/SLOTn/LAN）
                nic_details_md="${nic_details_md}| ${nn} | ${nnic} | ${nnbdf} | ${nport:-—} | ${nmac} | ${nsn} | ${npn} | ${nchip:-} | ${nfw} | ${npcie} | ${npsid} | ${nlink:-—} | ${ngd:-} | ${nloc:-—} |"$'\n'
            else
                nic_details_md="${nic_details_md}| ${nn} | ${nnic} | ${nnbdf} | ${nport:-—} | ${nmac} | ${nsn} | ${npn} | ${nchip:-} | ${nfw} | ${npcie} | ${npsid} | ${nlink:-—} | ${nloc:-—} |"$'\n'
            fi
        done < <(printf '%s\n' "$NIC_DETAILS")
    fi
    # v1.48.53：NIC 表尾注——必须在函数内计算：nic_details_md 是 local，函数外的大 heredoc
    # 读不到（v1.45.15/v1.48.39 的注直接引用它 → 从未显示）；结果存入非 local 的 NIC_TAILNOTES
    NIC_TAILNOTES=""
    if [ -n "$nic_details_md" ]; then
        if printf '%s\n' "$nic_details_md" | grep -q "能力 "; then
            NIC_TAILNOTES="${NIC_TAILNOTES}> 注：PCIe(协商) 标注 \`(能力 …)\` 表示卡能力高于当前协商——多为平台通路设计（扩展板卡/端口按 x8 配置、BIOS 端口拆分），非链路故障；如疑可对照板卡规格确认"$'\n'
        fi
        if printf '%s\n' "$nic_details_md" | grep -qE '\| (Down|—) \| [^|]*\|$'; then
            NIC_TAILNOTES="${NIC_TAILNOTES}> 注：「MAC / GUID」列——以太口填 MAC；InfiniBand 口无 MAC，填的是**端口 GUID**（8 组十六进制字节，形如 xx:xx:xx:xx:xx:xx:xx:xx），可与厂商出货清单按 GUID 对账。
> 注：Link 状态 = 端口物理链路——Up=已连接；Down=未插线缆或对端关闭（交付场景 IB 卡未接线属预期形态，非故障；插线后应转 Up）"$'\n'
        fi
        if printf '%s\n' "$nic_details_md" | grep -qE '\| (SXM[0-9]+_GPU[0-9]+|SLOT[0-9]+|LAN|M2_[0-9]+) \|$'; then
            NIC_TAILNOTES="${NIC_TAILNOTES}> 注：物理位置 = 主板 SMBIOS 槽位表（Type 9）+ PCIe 上游桥链上溯所得——\`SXM<n>_GPU<m>\` 表示该网卡位于第 n 组 SXM 的第 m 号 GPU 模块处（板级物理位置名，非 nvidia-smi 逻辑编号），即「GPU 直连」的物理落点；\`SLOTn\`/\`LAN\`/\`M2_x\` 为标准槽位名"$'\n'
        fi
    fi
    # NVSwitch Markdown 表
    local nvs_md=""
    if [ -n "$NVS_DETAILS" ]; then
        while IFS='|' read -r nidx nstat ntemp nports; do
            [ -z "$nidx" ] && continue
            nvs_md="${nvs_md}| ${nidx} | ${nstat} | ${ntemp} | ${nports} |"$'\n'
        done < <(printf '%s\n' "$NVS_DETAILS")
    fi
    # CPU 每 Socket 明细 Markdown 表
    local cpu_details_md=""
    if [ -n "$CPU_DETAILS" ]; then
        while IFS='|' read -r csocket cmodel ccores cthreads cmaxspd ccurspd cstep; do
            [ -z "$csocket" ] && continue
            cpu_details_md="${cpu_details_md}| ${csocket} | ${cmodel} | ${ccores} | ${cthreads} | ${cmaxspd} | ${ccurspd} | ${cstep} |"$'\n'
        done < <(printf '%s\n' "$CPU_DETAILS")
    fi
    # SEL 最近事件 Markdown 表
    local sel_details_md=""
    if [ -n "$SEL_DETAILS" ]; then
        while IFS='|' read -r sid sdate stime stype sdesc; do
            [ -z "$sid" ] && continue
            sel_details_md="${sel_details_md}| ${sid} | ${sdate} | ${stime} | ${stype} | ${sdesc} |"$'\n'
        done < <(printf '%s\n' "$SEL_DETAILS")
    fi
    # 风扇明细 Markdown 表
    local fan_details_md=""
    if [ -n "$FAN_DETAILS" ]; then
        local fn=0
        while IFS='|' read -r fname frpm fstatus; do
            [ -z "$fname" ] && continue
            fn=$((fn + 1))
            fan_details_md="${fan_details_md}| ${fn} | ${fname} | ${frpm} | ${fstatus} |"$'\n'
        done < <(printf '%s\n' "$FAN_DETAILS")
    fi

    # ══════════════════════════════════════════════════════════════════════
    # v1.50.0 新增明细表（报告端聚合既有采集数据，零新采集；旧采集目录同样生效）
    #   ⚠️ 以下变量必须非 local：函数外的 heredoc 读不到 local 变量（v1.48.53 教训）
    # ══════════════════════════════════════════════════════════════════════

    # ── ① 网卡卡级明细（每张卡一行；按 BDF 去掉 function 后聚合端口级 NIC_DETAILS）
    #      口数 = 同 BDF 前缀的端口行数（物理口实测，非型号名推断）；叫法用行业术语
    NIC_CARD_MD=""
    # v1.61.5：SN 列是否显示 —— 只有存在"像真 SN"的值才显示（排除空/N/A、MAC 派生、纯 13 位占位值，
    #   后者是部分 Mellanox 固件回的是 PSID 派生数字，同型多卡全一样，摆出来会被当成真 SN）
    _nic_sn_ok=0
    if [ -n "$NIC_DETAILS" ]; then
        _nic_sn_ok=$(printf '%s\n' "$NIC_DETAILS" | awk -F'|' '
            {
                s = $4
                gsub(/^[ \t]+|[ \t]+$/, "", s)
                if (s == "" || s == "N/A" || s == "na") next
                if (s ~ /^([0-9a-fA-F]{2}-){5,}[0-9a-fA-F]{2}( \(MAC\))?$/) next   # MAC 派生
                if (s ~ /^[0-9]{13}$/) next                                          # 13 位占位值
                ok = 1
            }
            END { print ok ? 1 : 0 }')
    fi
    if [ -n "$NIC_DETAILS" ]; then
        NIC_CARD_MD=$(printf '%s\n' "$NIC_DETAILS" | awk -F'|' -v withsn="${_nic_sn_ok:-0}" -v vpdmap="${PCIE_VPD_MAP:-}" '
            BEGIN {
                nv = split(vpdmap, _V, "\n")
                for (_i = 1; _i <= nv; _i++) {
                    if (_V[_i] == "") continue
                    split(_V[_i], _f, "|")
                    if (_f[1] != "") { vpn[_f[1]] = _f[2]; vsn[_f[1]] = _f[3]; vec[_f[1]] = _f[4] }
                }
            }
            function ptxt(n) {
                if (n == 1) return "单口"
                if (n == 2) return "双口"
                if (n == 3) return "三口"
                if (n == 4) return "四口"
                if (n == 8) return "八口"
                return n " 口"
            }
            {
                bdf = $2
                sub(/\.[0-9]+$/, "", bdf)
                if (bdf == "") next
                if (!(bdf in seen)) {
                    seen[bdf] = 1
                    order[++n] = bdf
                    # 型号：去掉 60 段追加的「（双口）」类后缀——口数已有独立列，避免重复
                    m = $5
                    _i = index(m, "（")
                    if (_i > 0) m = substr(m, 1, _i - 1)
                    model[bdf] = m
                    chip[bdf] = $10
                    # 固件：去掉附带的 (PSID)——PSID 已有独立列
                    f = $6
                    _j = index(f, " (")
                    if (_j > 0) f = substr(f, 1, _j - 1)
                    fw[bdf] = f
                    psid[bdf] = $8; loc[bdf] = $13; bdf0[bdf] = $2
                    # v1.61.5：网卡 SN（取该卡首口的序列号，端口级表里逐口可见）
                    sn[bdf] = $4
                }
                cnt[bdf]++
            }
            END {
                # BDF 升序（格式等宽 xx:xx.x，字符串比较即可；n 很小，冒泡足够）
                for (i = 1; i <= n; i++)
                    for (j = i + 1; j <= n; j++)
                        if (order[j] < order[i]) { t = order[i]; order[i] = order[j]; order[j] = t }
                # v1.62.1：先统计 VPD SN 在同机内是否被多张卡共用——
                #   OEM 集成卡（B300 NVL8 的 CX-8 / CX-7 mezz）VPD 写的是模组级 SN，
                #   同机多卡同值；显示时必须标注，否则会被当成"每张卡的真 SN"去做对账。
                # 注意：VPD 表的键是**完整 BDF（含 function）**，而本表按去 function 的 kart 聚合，
                #   故必须用 bdf0[] 回查（首口 BDF）。
                for (i = 1; i <= n; i++) {
                    v = vsn[bdf0[order[i]]]
                    if (v != "") dup[v]++
                }
                for (i = 1; i <= n; i++) {
                    b = order[i]
                    fb = bdf0[b]
                    c = chip[b]; if (c == "") c = "—"
                    l = loc[b];  if (l == "") l = "—"
                    f = fw[b];   if (f == "") f = "—"
                    p = psid[b]; if (p == "") p = "—"
                    vp = vpn[fb]; if (vp == "") vp = "—"
                    ve = vec[fb]; if (ve == "") ve = "—"
                    # SN：优先网卡采集的 SN；无效（空/N/A/MAC/13 位占位）时回退 VPD SN
                    sv = sn[b]
                    bad = (sv == "" || sv == "N/A" || sv == "na" || sv ~ /^([0-9a-fA-F]{2}-){5,}[0-9a-fA-F]{2}( \(MAC\))?$/ || sv ~ /^[0-9]{13}$/)
                    if (bad) {
                        if (vsn[fb] != "") {
                            sv = vsn[fb]
                            if (dup[vsn[fb]] > 1) sv = sv "（VPD，同机 " dup[vsn[fb]] " 卡同值）"
                            else sv = sv "（VPD）"
                        } else sv = "—"
                    }
                    if (withsn == 1)
                        printf "| %d | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |\n", i, model[b], ptxt(cnt[b]), sv, bdf0[b], c, f, p, vp, ve, l
                    else
                        printf "| %d | %s | %s | %s | %s | %s | %s | %s | %s |\n", i, model[b], ptxt(cnt[b]), bdf0[b], c, f, p, vp, ve
                }
            }')
    fi

    # ── ② 功耗读数表（不同口径分行展示、不并排——AGENTS v1.48.97 立规）
    #      数据源均为既有文本变量（格式「标签: 值」），报告端拆分；旧采集目录同样生效
    PWR_TABLE_MD=""
    # 取「标签: 值」的值部分并去掉首尾空白（BMC 输出常带前导空格）
    _ptrim() { printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
    if [ -n "$PSU_EXTRA" ]; then
        case "$PSU_EXTRA" in
            *": "*) _pl="${PSU_EXTRA%%: *}"; _pv="$(_ptrim "${PSU_EXTRA#*: }")" ;;
            *)      _pl="整机功耗";          _pv="$(_ptrim "$PSU_EXTRA")" ;;
        esac
        # v1.54.11：口径按**真实来源**标注（BMC 单点总功率传感器 ≠ 各 PSU 相加）
        PWR_TABLE_MD="${PWR_TABLE_MD}| ${_pl} | ${_pv} | BMC 总功率传感器单点读数 |"$'\n'
    fi
      # v1.54.11：逐颗相加的合计单独一行（与上面 Total_Power 单点读数区分）
      if [ "${PSU_PIN_N:-0}" -ge 2 ] 2>/dev/null; then
          PWR_TABLE_MD="${PWR_TABLE_MD}| 各 PSU 输入功率合计 | ${PSU_PIN_SUM}W（${PSU_PIN_N} 颗有读数） | 逐颗「当前功耗」相加 |"$'\n'
      fi
      # v1.54.47：该平台 BMC 未暴露 PSU 输入功率传感器时，逐颗「当前功耗」全为 —，
      #   读者会以为是采集失败；此处显式说明原因，并指向整机功耗读数。
      if [ "${PSU_PIN_N:-0}" -eq 0 ] 2>/dev/null && [ -n "${PSU_DETAILS:-}" ]; then
          PWR_TABLE_MD="${PWR_TABLE_MD}| PSU 输入功率 | 未提供 | 该平台 BMC 未暴露 PSU 输入功率传感器；整机功耗见「BMC 总功率传感器」行 |"$'\n'
      fi
      [ -n "${PSU_REDUNDANCY:-}" ] && PWR_TABLE_MD="${PWR_TABLE_MD}| 电源冗余 | ${PSU_REDUNDANCY} | 来自 BMC 冗余传感器（平台不暴露时不显示本行） |"$'\n'
    if [ "${PSU_DCMI_ZERO:-0}" -eq 1 ] 2>/dev/null; then
        PWR_TABLE_MD="${PWR_TABLE_MD}| DCMI 平台功耗 | N/A（BMC 返回全 0） | 该平台 dcmi power reading 四个读数均为 0，疑未实现；整机功耗见「BMC 总功率传感器」行 |"$'\n'
    fi
    if [ -n "$PSU_DCMI" ]; then
        _dv="$(_ptrim "${PSU_DCMI#*: }")"; [ "$_dv" = "$PSU_DCMI" ] && _dv="$(_ptrim "$PSU_DCMI")"
        case "$_dv" in
            *"｜"*)
                PWR_TABLE_MD="${PWR_TABLE_MD}| DCMI 平台功耗（瞬时） | $(_ptrim "${_dv%%｜*}") | dcmi power reading 瞬时值（单点采样，与下方窗口统计的时间基准不同） |"$'\n'
                PWR_TABLE_MD="${PWR_TABLE_MD}| DCMI 窗口统计 | $(_ptrim "${_dv#*｜}") | BMC 采样窗口内 Min/Max/Avg |"$'\n'
                ;;
            *)
                PWR_TABLE_MD="${PWR_TABLE_MD}| DCMI 平台功耗 | ${_dv} | dcmi power reading |"$'\n'
                ;;
        esac
    fi
    if [ -n "$PSU_CPU_RAPL" ]; then
        case "$PSU_CPU_RAPL" in
            *": "*) _rl="${PSU_CPU_RAPL%%: *}"; _rv="$(_ptrim "${PSU_CPU_RAPL#*: }")" ;;
            *)      _rl="CPU 功耗（RAPL）";      _rv="$(_ptrim "$PSU_CPU_RAPL")" ;;
        esac
        PWR_TABLE_MD="${PWR_TABLE_MD}| ${_rl} | ${_rv} | CPU 内部 RAPL 计数器（不含 GPU）|"$'\n'
    fi

    # ── ③ IB 链路质量（逐 CA）/ 端口模式（逐端口）明细表
    #      数据源为 40/50 段既有汇总变量，从健康检查表的长串拆出为独立表（观感 + 可逐行读）
    IB_BER_TABLE_MD=""
    if [ -n "$IB_BER_SUMMARY" ]; then
        IB_BER_TABLE_MD=$(printf '%s\n' "$IB_BER_SUMMARY" | tr ' ' '\n' | awk -F':' '
            NF >= 2 && $1 != "" { printf "| %s | %s |\n", $1, $2 }')
    fi
    IB_PORTMODE_MD=""
    if [ -n "$LINKTYPE_SUMMARY" ]; then
        IB_PORTMODE_MD=$(printf '%s\n' "$LINKTYPE_SUMMARY" | tr ',' '\n' | awk '
            {
                c = index($0, ":")
                if (c == 0) next
                ca = substr($0, 1, c - 1)
                rest = substr($0, c + 1)
                nb = split(rest, pp, " ")
                for (i = 1; i <= nb; i++) {
                    e = index(pp[i], "=")
                    if (e == 0) continue
                    printf "| %s | %s | %s |\n", ca, substr(pp[i], 1, e - 1), substr(pp[i], e + 1)
                }
            }')
    fi
    # IB 链路质量摘要（健康检查行用，替代原来的整串 BER）
    IB_BER_BRIEF=""
    if [ -n "$IB_BER_SUMMARY" ]; then
        _bnb=$(printf '%s\n' "$IB_BER_SUMMARY" | tr ' ' '\n' | awk -F':' 'NF >= 2 { print $2 }' | sed '/^$/d')
        _bcnt=$(printf '%s\n' "$_bnb" | grep -c .)
        _bbest=$(printf '%s\n' "$_bnb" | sort -g | head -1)
        _bworst=$(printf '%s\n' "$_bnb" | sort -g | tail -1)
        IB_BER_BRIEF="${_bcnt} 个 CA 有读数 · 最优 ${_bbest} / 最差 ${_bworst}"
    fi

    # ── ④ 板载 / 外部接口表（VGA、USB、板载网口；BMC 管理口行在渲染时用 BMC_IP/BMC_MAC 补）
    #      数据源：10 段从 lspci_all/lsusb 解析所得（零新采集）
    BOARD_IFACE_MD=""
    if [ -n "$BOARD_IFACE" ]; then
        # v1.54.51：板载网口行与「网络适配器明细」会重复同一 BDF（实测 Intel X550 2d:00.0/2d:00.1
        #   两段都列且名称不一致）——此处按 BDF 去重：已在网卡明细出现的 BDF 不再进板载表。
        BOARD_IFACE_MD=$({ printf '%s\n' "${NIC_DETAILS:-}"; printf '%s' "$BOARD_IFACE"; } | awk -F'|' '
            # NIC_DETAILS 字段序：1 接口 / 2 BDF / 3 MAC / 4 SN / 5 型号 …（见 60_nic_fan_temp.sh:492）
            NF >= 8  { b = $2; gsub(/^[ \t]+|[ \t]+$/, "", b); if (b != "") nicbdf[b] = 1; next }
            NF >= 4  { b = $3; gsub(/^[ \t]+|[ \t]+$/, "", b)
                       if (b != "" && b != "—" && (b in nicbdf)) next
                       printf "| %s | %s | %s | %s |\n", $1, $2, $3, $4 }')
    fi
    BOARD_USB_MD=""
    if [ -n "$BOARD_USB_DEV" ]; then
        BOARD_USB_MD=$(printf '%s\n' "$BOARD_USB_DEV" | awk -F'|' 'NF >= 4 { printf "| %s | %s | %s | %s |\n", $1, $2, $3, $4 }')
    fi

    # v1.62.5：主板 SN 显示值规范化——Dell 的 dmidecode 复合串形如「.系统SN.主板SN.」，
    #   直接把整串摆进客户报告的 SN 行不专业；优先用 BMC FRU 的 Board Serial，
    #   其次从复合串取第 3 段。原始串仍保留在采集日志（dmidecode_baseboard.log）里可追溯。
    # v1.67.7：规范化抽到 report/lib/report_common.sh 的 hw_board_sn_disp()（md/json/hwinfo 共用）
    MB_BOARD_SN_DISP=$(hw_board_sn_disp)

    cat > "$f" << EOF
# HwScope 硬件巡检报告

**采集版本:** ${VERSION:-unknown} · **报告生成器:** ${REPORT_VERSION:-unknown} · **平台:** ${PLATFORM_LABEL:-unknown}${PLATFORM_CORRECTED:+；}${PLATFORM_CORRECTED:-} · **时间:** ${TIMESTAMP:-unknown}

## 环境
| 项 | 值 |
|----|----|
| 设备形态 | ${MACHINE_CLASS_LABEL:-${MACHINE_CLASS:-N/A}}$(if [ -n "${MACHINE_CLASS_NOTE:-}" ]; then printf ' ｜ %s' "${MACHINE_CLASS_NOTE}"; fi) |
| OS | ${OS_NAME:-N/A} |
| 内核 | ${KERNEL:-N/A} |
| 驱动 | $(if [ -f "${OUT}/os/fld_active.log" ] && [ -z "${GPU_DRIVER:-}" ]; then echo "N/A（NVIDIA 诊断态：FLD/one-diag 的诊断驱动 mods.ko 接管 GPU，nvidia 驱动未加载）"; elif [ -n "${GPU_DRIVER:-}" ]; then echo "${GPU_DRIVER}"; elif [ "${GPU_MODULE_STATE:-present}" = "unknown" ] 2>/dev/null && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then echo "N/A（未识别到 GPU 模组，驱动信息不可用；${GPU_MODULE_REASON}）"; elif [ "${HEAD_NODE:-0}" -eq 1 ] 2>/dev/null; then echo "N/A（未识别到 GPU 模组，驱动信息不可用；采集时系统已运行 ${COLLECT_UPTIME_DISP:-较长时间}，PCI 未枚举到加速卡）"; elif [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then echo "N/A（未检测到 GPU，驱动信息不适用）"; else echo "N/A（未取到驱动版本，见 GPU 段）"; fi) |$(if [ -n "${GPU_CUDA:-}" ] || [ "${GPU_PLATFORM:-}" = "nvidia" ] 2>/dev/null; then echo "
| 生态 | CUDA ${GPU_CUDA:-N/A} |"; fi)
| 采集耗时 | ${TIMING_TOTAL:-N/A} |

## 主板
| 项 | 值 |
|----|----|
| 制造商 | ${MB_MANUFACTURER:-N/A} |
| 整机型号 | ${MB_PRODUCT:-N/A} |
| 整机 SN | ${MB_SN:-N/A} |
| 整机 P/N | ${BMC_PRODUCT_PN:-N/A} |
| 主机基板型号 | ${MB_BOARD_MODEL:-N/A} |
| 主机基板 SN | ${MB_BOARD_SN_DISP:-N/A} |
| 主机基板 P/N | ${BMC_BOARD_PN:-N/A} |
| 机箱类型 | ${BMC_CHASSIS_TYPE:-${DMI_CHASSIS_TYPE:-N/A}}$( [ "${BMC_CHASSIS_TYPE:-${DMI_CHASSIS_TYPE:-}}" = "Other" ] && echo "（SMBIOS 未填具体形态，设备形态按模组/加速卡判定）" ) |
| 机箱 SN | ${CHASSIS_SN:-N/A} |
| 机箱 P/N | ${BMC_CHASSIS_PN:-N/A} |
| UUID | ${SYSTEM_UUID:-N/A}$(case "${SYSTEM_UUID:-}" in 00000000-0000-0000-0000-*) echo "（BIOS 未填，后 6 字节为 BMC MAC，属 BMC 生成值）" ;; esac) |
| BIOS | ${BIOS_VERSION:-N/A} |
| BMC IP | ${BMC_IP:-N/A} |
| BMC MAC | ${BMC_MAC:-N/A} |

## PCIe 拓扑与链路
$(if [ -n "$PCIE_PEX_DETAILS" ] || [ -n "$PCIE_SLOW_LINKS" ] || [ "$PCIE_LINKS_TOTAL" -gt 0 ]; then
    # v1.67.29：补表头——原实现只有「Fabric Switch / 链路统计」两行裸数据，
    #   中间还夹 echo ""，渲染出来是两个互不相连的碎片表
    echo "| 项 | 值 |"
    echo "|----|----|"
    if [ -n "$PCIE_PEX_DETAILS" ]; then
        echo "| Fabric Switch | ${PCIE_PEX_DETAILS} |"
    fi
    # v1.44.0 摘要 + 异常明细（v1.44.1）：满速链路不逐条列（全量明细见文末附录）
    if [ "$PCIE_LINKS_TOTAL" -gt 0 ] && [ -n "$PCIE_LINK_TABLE" ]; then
        _full=$((PCIE_LINKS_TOTAL - PCIE_SLOW_COUNT - PCIE_MGMT_COUNT - ${PCIE_BRIDGE_NEG_COUNT:-0} - ${PCIE_PERIPH_COUNT:-0} - ${PCIE_ONBOARD_LOW_COUNT:-0}))
        _peri=""
        [ "${PCIE_PERIPH_COUNT:-0}" -gt 0 ] 2>/dev/null && _peri=" · 外设 ${PCIE_PERIPH_COUNT}"
        # v1.56.0：板载设备（无 SMBIOS 槽位声明）的宽度由主板走线决定 → 单列展示、不计异常
        _ob=""
        [ "${PCIE_ONBOARD_LOW_COUNT:-0}" -gt 0 ] 2>/dev/null && _ob=" · 板载低速位 ${PCIE_ONBOARD_LOW_COUNT}"
        echo "| 链路统计 | ${PCIE_LINKS_TOTAL} 条 · 满速 ${_full} · 降速/降宽 ${PCIE_SLOW_COUNT} · bridge 协商 ${PCIE_BRIDGE_NEG_COUNT:-0} · 管理芯片 ${PCIE_MGMT_COUNT}${_peri}${_ob} |"
        echo ""
        if [ "$PCIE_SLOW_COUNT" -gt 0 ] 2>/dev/null; then
            echo "### ⚠️ 降速/降宽链路"
            echo ""
            echo "| BDF | 设备 | LnkCap | LnkSta | 判定 |"
            echo "|-----|------|--------|--------|------|"
            printf '%s\n' "$PCIE_LINK_TABLE" | while IFS='|' read -r lbdf ldesc lcap lsta lverdict; do
                [ -z "$lbdf" ] && continue
                case "$lverdict" in *⚠️*) echo "| ${lbdf} | ${ldesc} | ${lcap} | ${lsta} | ${lverdict} |" ;; esac
            done
            echo ""
        fi
        if [ "$PCIE_MGMT_COUNT" -gt 0 ] 2>/dev/null; then
            echo "> 管理芯片（BMC VGA 桥等）${PCIE_MGMT_COUNT} 条固有低速为正常现象，不计链路异常"
            echo ""
        fi
        if [ "${PCIE_PERIPH_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            echo "> 外设控制器（USB 主控等）${PCIE_PERIPH_COUNT} 条按主板设计协商带宽，不计链路异常"
            echo ""
        fi
        # v1.56.0：板载设备低速位说明（无 SMBIOS 槽位声明 → 主板走线宽度，非插槽卡降级）
        if [ "${PCIE_ONBOARD_LOW_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            echo "> 板载设备（BOSS/内置 NVMe、板载网口等，无独立槽位声明）${PCIE_ONBOARD_LOW_COUNT} 条链路宽度低于设备自身能力——由主板走线决定，不计链路异常（前提：SMBIOS Type 9 槽位声明完整；白牌/ODM 机型槽位表常不全，遇此类平台请人工复核该几行）"
            echo ""
        fi
        if [ "$PCIE_SLOW_COUNT" -eq 0 ] 2>/dev/null; then
            echo "> 全部插槽设备链路满速（全量明细见文末附录）"
            echo ""
        fi
    elif [ -n "$PCIE_SLOW_LINKS" ]; then
        echo "### ⚠️ 降速/降宽链路（LnkSta < LnkCap）"
        echo ""
        printf '%s\n' "$PCIE_SLOW_LINKS" | while IFS= read -r line; do
            echo "- \`$line\`"
        done
        echo ""
    elif [ "$PCIE_LINKS_TOTAL" -gt 0 ]; then
        echo "| 链路状态 | ✅ 全部 ${PCIE_LINKS_TOTAL} 条链路满速（无降速/降宽） |"
    fi
else
    echo "| 链路数据 | N/A（旧采集无 pcie_full 全量日志，链路检测需重新采集） |"
fi)
## CPU
| 项 | 值 |
|----|----|
$( _cpu_mc0=$(grep -m1 -iE '^microcode' "${OUT}/cpu/proc_cpuinfo_full.log" 2>/dev/null | awk -F': *' '{print $2}' | tr -d ' \r')
   _thr0=$(printf '%s\n' "${CPU_DETAILS:-}" | head -1 | awk -F'|' '{print $4}')
   _cpu_mc_s=""; [ -n "${_cpu_mc0:-}" ] && _cpu_mc_s="${_cpu_mc0}"
   _thr_total=""; if [ -n "${_thr0:-}" ] && [ -n "${CPU_SOCKETS:-}" ]; then _thr_total=$(( _thr0 * CPU_SOCKETS )); fi
   printf '| CPU 型号 | %s |\n' "${CPU_MODEL:-N/A}"
   printf '| 插槽数 | %s |\n' "${CPU_SOCKETS:-N/A}"
   printf '| 核心 / 线程 | %s 核 × %s 路 = %s 核 ｜ %s 线程/颗 = %s 线程 |\n' "${CPU_CORES:-N/A}" "${CPU_SOCKETS:-N/A}" "${CPU_TOTAL_CORES:-N/A}" "${_thr0:-N/A}" "${_thr_total:-N/A}"
   printf '| Stepping / 微码补丁 | %s ｜ %s |\n' "${CPU_STEPPING:-N/A}" "${_cpu_mc_s:-—}"
   printf '| 最大频率 | %s MHz（当前 %s MHz 为采集瞬间值） |\n' "${CPU_MAX_SPEED:-N/A}" "${CPU_CUR_SPEED:-N/A}"
)
$(if [ -n "${CPU_FREQ_POLICY:-}" ]; then echo "| 频率策略 | ${CPU_FREQ_POLICY} |"; fi)
$(if [ -n "$CPU_DETAILS" ]; then
    cseq=0
    local c_has_sn=0
    # 检测是否有任何 CPU 有真实 SN（Not Specified 已置空）
    while IFS='|' read -r cs cm cc ct cmx ccur cstep csn; do
        [ -z "$cs" ] && continue
        [ -n "$csn" ] && c_has_sn=1
    done < <(printf '%s\n' "$CPU_DETAILS")
    echo "### 处理器明细（CPU）"
    _cpu_mc=$(grep -m1 -iE '^microcode' "${OUT}/cpu/proc_cpuinfo_full.log" 2>/dev/null | awk -F': *' '{print $2}' | tr -d ' \r')
    _mc_hdr=""; [ -n "${_cpu_mc:-}" ] && _mc_hdr=" | 微码补丁"
    _mc_sep=""; [ -n "${_cpu_mc:-}" ] && _mc_sep="|-------"
    _mc_cell=""; [ -n "${_cpu_mc:-}" ] && _mc_cell=" | ${_cpu_mc}"      # 独立单元格（原写法把微码并进了 Stepping）
    if [ "$c_has_sn" -eq 1 ]; then
    # v1.67.30：加「微码」列——AMD EPYC 等平台 BIOS 不提供 Type 4 序列号，
    #   微码版本是这类平台唯一有运维意义的 CPU 级字段（微码未更新是常见隐患）
        echo "| # | Socket | 型号 | 核心 | 线程 | 最大频率 | 当前频率 | Stepping${_mc_hdr} | 标识（DMI） |"
        echo "|---|--------|------|------|------|---------|---------|--------${_mc_sep}|------------|"
        echo "$CPU_DETAILS" | while IFS='|' read -r cs cm cc ct cmx ccur cstep csn; do
            cseq=$((cseq + 1))
            echo "| ${cseq} | ${cs} | ${cm} | ${cc} | ${ct} | ${cmx} | ${ccur} | ${cstep}${_mc_cell} | ${csn:-} |"
        done
        echo ""
        echo "> **标识（DMI）**：SMBIOS Type 4 Serial Number（BIOS 提供），随 CPU 走、不随机器走，可用于配件流转核对；部分平台不提供（该列自动隐藏）。定义见文末「术语说明」。"
        echo ""
        echo "> **微码补丁**：CPU 固件补丁版本（/proc/cpuinfo 的 microcode），同一型号共享、换芯片不变，**不是唯一标识**；"
        echo "> 同机型内多台微码不一致，说明 BIOS / 补丁未同步，需统一后再交付。"
    else
        echo "| # | Socket | 型号 | 核心 | 线程 | 最大频率 | 当前频率 | Stepping${_mc_hdr} |"
        echo "|---|--------|------|------|-----------|------|---------${_mc_sep}|"
        echo "$CPU_DETAILS" | while IFS='|' read -r cs cm cc ct cmx ccur cstep csn; do
            cseq=$((cseq + 1))
            echo "| ${cseq} | ${cs} | ${cm} | ${cc} | ${ct} | ${cmx} | ${ccur} | ${cstep}${_mc_cell} |"
        done
        echo ""
        # v1.67.30：平台不提供 CPU 序列号时，说明用什么做配件核对（避免被当采集失败）
        echo "> **标识（DMI）列未显示**：本平台 BIOS 未填充 SMBIOS Type 4 Serial Number（AMD EPYC 等常见）。"
        echo "> 配件流转以 **整机 SN + 主机基板 SN** 为准；同型号多颗 CPU 可用「型号 + Stepping」核对型号/步进是否一致。"
        echo ""
        echo "> **微码补丁**：CPU 固件补丁版本（/proc/cpuinfo 的 microcode），同一型号共享、换芯片不变，**不是唯一标识**；"
        echo "> 同机型内多台微码不一致，说明 BIOS / 补丁未同步，需统一后再交付。"
        # `*` = 最大频率非取自 SMBIOS（BIOS 值不可信）而取自 lscpu；只说明一次
        case "$CPU_DETAILS" in
            *"*|"*)
                echo ""
                echo "> **最大频率的 \`*\`**：BIOS 的 SMBIOS Type 4 \`Max Speed\` 未给出可信值（个别平台填 25500 MHz 之类），故取 lscpu 的 \`CPU max MHz\`（内核视角平台上限），不是规格书睿频值。"
                ;;
        esac
    fi
fi)

## 内存
| 项 | 值 |
|----|----|
| 总量 | ${MEM_TOTAL:-N/A}（检测）/ $(printf '%s' "${MEM_TOTAL_PHYS:-${MEM_TOTAL:-N/A}}" | sed 's/^[0-9.]*/& /; s/  */ /g' | sed 's/ $//')（额定） |
| 插槽 | ${MEM_POPULATED:-0}/${MEM_SLOTS:-N/A} |
| 类型 | ${MEM_TYPE:-N/A} |
| 速率 | ${MEM_SPEED:-N/A} |
$(if [ -n "${MEM_SPEED_NOTE:-}" ]; then printf '\n> **内存速率说明**：%s\n' "${MEM_SPEED_NOTE}"; fi)

### 内存模块明细（DIMM）
$(if printf '%s\n' "$MEM_DIMMS" | grep -qE '\|x[0-9]+$' 2>/dev/null; then
    echo "| # | 插槽 | 容量 | 厂商 | SN | 部件号 | 额定速率 | 当前速率 | Rank | 位宽 |"
    echo "|----|------|------|------|----|--------|--------|--------|------|------|"
else
    echo "| # | 插槽 | 容量 | 厂商 | SN | 部件号 | 额定速率 | 当前速率 | Rank |"
    echo "|----|------|------|------|----|--------|--------|--------|------|"
fi)
$(printf '%s' "$dimms_md")

$(if [ "$GPU_COUNT" -gt 0 ] || [ "$HEAD_NODE" -eq 1 ] || [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
    echo "## GPU"
    if [ "$GPU_COUNT" -eq 0 ]; then
        if [ "${GPU_MODULE_STATE:-present}" = "unknown" ] 2>/dev/null; then
            # v1.53.41：读不到 GPU ≠ 没装模组——把「未知」如实说出来，别替客户下结论
            echo "| 项 | 值 |"
            echo "|----|----|"
            echo "| 状态 | ⚠️ **未识别到 GPU 模组**：本次采集未枚举到任何加速卡（${GPU_MODULE_REASON}）——GPU 相关项无法判定；若现场确应装有模组，请核查模组在位/上电/PCIe 链路 |"
        elif [ "$HEAD_NODE" -eq 1 ]; then
        echo "| 项 | 值 |"
        echo "|----|----|"
            echo "| 状态 | ⚠️ **未识别到 GPU 模组**：本次采集 PCI 未枚举到任何加速卡（采集时系统已运行 ${COLLECT_UPTIME_DISP:-较长时间}）——如本机应有模组，请核查模组在位/上电/PCIe 链路；模组经 PCIe Fabric 接入时亦需单独采集 |"
        elif [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
            echo "| 项 | 值 |"
            echo "|----|----|"
            echo "| 状态 | ⚠️ 检测到 ${GPU_PCI_PRESENT} 个 GPU（${GPU_PCI_VENDORS:-${GPU_PCI_VENDOR:-未知}}），但对应管理工具无数据（驱动未安装或异常） |"
        else
            echo "<!-- GPU: 无 GPU 平台，整段隐藏（v1.46.0） -->"
        fi
    else
        echo "| 项 | 值 |"
    echo "|----|----|"
    # v1.56.12：PCI 枚举数与驱动可用数不一致时明确写出差额——实测 A100 掉卡机
    #   PCI 仍枚举 8 张、nvidia-smi 只有 7 张，报告只写 7 会让读者以为平台就是 7 卡。
    if [ "${GPU_PCI_PRESENT:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then
        echo "| ⚠️ 未接管 | BDF ${GPU_MISSING_BDFS:-未知}（PCI 有设备、驱动未接管${GPU_MISSING_CAUSE:+；dmesg: ${GPU_MISSING_CAUSE}}）——处置：重插该卡/查供电与固件，必要时 RMA |"
    fi
    echo "| GPU 型号 | ${GPU_NAMES:-N/A} |"
    echo "| GPU 数量 | 驱动可用 ${GPU_COUNT:-0}$([ "${GPU_PCI_N:-0}" -gt 0 ] 2>/dev/null && echo " / PCI 枚举 ${GPU_PCI_N}")$([ -n "${GPU_MISSING_BDFS:-}" ] && echo " ⚠️") |"
    # v1.59.0：检测值与额定值分别标注单位，并说明 GiB/GB 是同一容量的两种口径——
    #   原来「2149 GiB/2304GB」并排只标「检测/额定」，读者会以为检测比额定少了 155。
    #   注意**不要**把 GiB 换算成 GB 再摆一起：换算得 2307 GB（nvidia-smi 自身按 268.6 GiB/卡取整），
    #   与额定 2304 GB 差 3 GB，反而更像"容量不符"。
    # v1.62.39：原注释写「1 GiB≈1.074 GB」会引导读者把 558 GiB 换算成 599 GB 再与额定 560 对比，
    #   越看越像"容量不符"。实际口径是：检测=驱动可用显存（GiB），额定=厂商标称×可用卡数（GB 标法），
    #   差额来自 ECC 与驱动保留显存。改为直接说明口径，不再给换算系数。
    # v1.67.30：原为嵌套 case（内层 `esac ;;`）——在 bash 命令替换里解析失败，改单层判断
    echo "| 显存总量 | 检测 ${GPU_MEM:-N/A} ｜ 额定 ${GPU_MEM_SPEC_TOTAL:-${GPU_MEM:-N/A}}${GPU_MEM_SPEC:+（${GPU_MEM_SPEC}）} |"
    if [ -n "${GPU_AMD_SUSPECT:-}" ]; then
        echo "| 显存异常 | ⚠️ ${GPU_AMD_SUSPECT%, }（疑似显存魔改或伪装，需核实） |"
    fi
    echo "| 额定功耗 | ${GPU_POWER:-N/A} |"
    [ -n "${GPU_PL_MISMATCH:-}" ] && echo "| ⚠️ 功耗上限 | **被改过**：${GPU_PL_MISMATCH}<br>满载时这些卡只有相应比例的功耗预算（掉频、各卡算力不均）；若非刻意设置，执行 sudo nvidia-smi -pl ${GPU_PL_DEFAULT:-默认值} 恢复后复测 |"
    _vb_note=""
    [ "${GPU_VBIOS_MISS:-0}" -gt 0 ] 2>/dev/null && _vb_note="（${GPU_VBIOS_COVER}/${GPU_COUNT:-0} 张取到值，${GPU_VBIOS_MISS} 张无 VBIOS 日志）"
    echo "| VBIOS | ${GPU_VBIOS:-N/A}${_vb_note} |"
    # v1.54.51：Compute Mode 原在「环境」段——它描述 GPU 运行模式，与 ECC/功耗同段才读得通
    # v1.48.36: 厂商感知字段——NVIDIA 显示 ECC/退役行（nvidia-smi 字段），AMD 显示 RAS（ECC 对应物），其余平台隐藏（NVIDIA 专属概念）
    case "${GPU_PLATFORM:-}" in
        amd)
            echo "| RAS | ${GPU_RAS:-N/A} |"
            # v1.68.31：AMD 显存坏页（= NVIDIA 退役行语义）单独一行，不与 RAS(ECC) 计数混算
            [ -n "${GPU_BADPAGES_SUMMARY:-}" ] && echo "| 显存坏页 | ${GPU_BADPAGES_SUMMARY} |"
            ;;
        nvidia)
            _ecc_note=""
            [ "${GPU_PCI_PRESENT:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null && _ecc_note="（仅统计可用 ${GPU_COUNT} 张）"
            echo "| ECC | ${GPU_ECC:-N/A}${_ecc_note} |"
    [ -n "${DCGM_ECC_MODE:-}" ] && echo "| ECC Mode | ${DCGM_ECC_MODE} |"
            # v1.59.0：退役行是**永久记录**（复位/重启不清零），与 volatile 计数语义不同；
            #   任一卡有计数就加 ⚠️ 并在同一格点名，避免"整体 PASS + 一行 UE:1 无人看"。
            if [ "${GPU_REMAP_UE:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_REMAP_FAIL:-0}" -gt 0 ] 2>/dev/null \
               || [ "${GPU_REMAP_PEND:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_REMAP_CE:-0}" -gt 0 ] 2>/dev/null; then
                echo "| 退役行 | ⚠️ ${GPU_REMAP:-N/A}（行已重映射隐藏，**永久记录、重启不清零**；含义见术语表） |"
            else
                echo "| 退役行 | ${GPU_REMAP:-N/A} |"
            fi
    echo "| 温度 | ${GPU_TEMP:-N/A} |"
            ;;
    esac
        if [ -n "${GPU_ASCEND_NOTE:-}" ]; then
            echo "| 昇腾 | ${GPU_ASCEND_NOTE} |"
        fi
        if [ -n "$NV_LINK_SUMMARY" ] && [ "$NV_LINK_SUMMARY" != "N/A" ]; then
            echo "| NVLink | ${NV_LINK_SUMMARY} |"
    [ -n "${DCGM_COMPUTE_MODE:-}" ] && echo "| Compute Mode | ${DCGM_COMPUTE_MODE} |"   # v1.67.30
        fi
        # v1.62.33：**可纠正错误也凸显** —— 只列有计数的卡；⚠️ 前缀会让 HTML 单元格着色
        #   （cell_class 认 ⚠），客户不会只看到「另有 1 项提示」却找不到是哪张卡。
        if [ -n "${GPU_ECC_CARDS_MD:-}" ]; then
            echo ""
            # v1.62.33：只有达到告警级（UE>0 或累计 CE ≥1000）才用 ⚠️ 强调；
            #   少量可纠正错误（同批正常机 0~122）用中性「注：」，避免把正常机标成告警。
            # v1.62.36：三档——不可纠正(UE) → ❌；CE ≥10 → ⚠️；CE 1~9 → ℹ️
            if [ "${GPU_ECC_UNCORR_VOL:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_ECC_UNCORR_AGG:-0}" -gt 0 ] 2>/dev/null; then
                echo "> ❌ 下列 GPU 存在**不可纠正错误（UE）**，详见「验收清单 · GPU ECC」项（判 FAIL）"
            elif [ "${GPU_ECC_CE_LEVEL:-ok}" = "high" ]; then
                echo "> ⚠️ 下列 GPU 累计可纠正错误 ≥10 次，详见「验收清单 · GPU ECC」项"
            else
                echo "> ℹ️ 下列 GPU 存在可纠正错误（CE，已被 ECC 纠正、不影响数据完整性），详见「验收清单 · GPU ECC」项"
            fi
            echo ""
            echo "| 卡 | 累计 CE | 累计 UE | 说明 |"
            echo "|----|---------|---------|------|"
            printf '%s\n' "${GPU_ECC_CARDS_MD}"
        fi
        if [ -n "${GPU_XGMI_SUMMARY:-}" ]; then
            echo "| xGMI | ${GPU_XGMI_SUMMARY} |"
        fi
        if [ -n "${GPU_XID:-}" ]; then
            _xl=$(xid_level "${GPU_XID_CODES:-}")
            # v1.62.39：此行**就在 GPU 段里**，原来写「→ 处置见 GPU 段」是自指；改为指向本段内的 XID 明细
            echo "| XID 错误 | $([ "$_xl" = "info" ] && echo "ℹ️" || echo "⚠️") XID ${GPU_XID_CODES:-?} × ${GPU_XID_TOTAL:-?} 条（${GPU_XID_DEVS:-?} 张卡 · ${GPU_XID_SRC}）——逐条见本段「GPU XID 事件」，原始行见日志 |"
        fi
    fi
fi)
$(if [ -n "$gpu_details_md" ]; then
    echo ""
    case "${GPU_MEM:-}${GPU_MEM_SPEC_TOTAL:-}" in
        *GiB*GB*) echo "> **显存口径**：检测=驱动可用显存（GiB）；额定=厂商标称×可用卡数（GB 标法）；差额来自 ECC 与驱动保留显存" ;;
    esac

    echo "### 图形处理器明细（GPU）"
    # v1.44.0 SXM 适配：SXM 平台模组无 CPU 直连 PCIe 链路，nvidia-smi 链路协商值实为 NVLink 通道
    # v1.52.16：取消 SXM 平台把该列改名为 `NVLink(协商)` 的特殊处理。
    #   该列取的是 nvidia-smi `GPU Link Info` 的 `PCIe Generation` / `Link Width`——
    #   即便在 SXM 模组上也是**货真价实的 PCIe 链路**（模组到 host/NVSwitch 的 PCIe 通路，
    #   输出里 `Host Max : 5` / `Device Max : 6` 即是 PCIe 代数），与 NVLink 无关
    #   （NVLink 带宽在 NVLink 章节与 `nvlink -s` 里）。原改名会误导：实测一台 B300 的
    #   GPU5 PCIe 降宽（x16→x8）被渲染成 `NVLink(协商) 6x8 (能力 6x16)`，读者会误判成 NVLink 降级。
    _gpu_link_col="PCIe(协商)"
    # v1.53.36：`Inforom`（inforom image version）是 **NVIDIA 概念**——非 NVIDIA 平台整列隐藏
    #   （实测 8×MI300X 明细 8 行该列全 N/A，纯噪音；与「占位列整列隐藏」的既有口径一致）
    _gpu_show_inforom=1
    case "${GPU_PLATFORM:-none}" in
        amd|ascend|intel|cambricon|biren|moorethreads|metax|iluvatar|other) _gpu_show_inforom=0 ;;
    esac
    if [ "$_gpu_show_inforom" -eq 1 ]; then
        echo "| 卡 | 型号 | SN | PCIe 地址(BDF) | 设备 ID | 显存(检测/额定) | 功耗(检测/额定) | 温度 | ${_gpu_link_col} | VBIOS | Inforom |"
        echo "|----|------|----|---------------|--------|----|------|------|----------|-------|---------|"
        printf '%s' "$gpu_details_md"
    else
        echo "| 卡 | 型号 | SN | PCIe 地址(BDF) | 设备 ID | 显存(检测/额定) | 功耗(检测/额定) | 温度 | ${_gpu_link_col} | VBIOS |"
        echo "|----|------|----|---------------|--------|----|------|------|----------|-------|"
        printf '%s' "$gpu_details_md" | sed 's/[[:space:]]*[^|]*|[[:space:]]*$//'
        echo ""
    fi
fi)
$(if [ -n "${GPU_XID:-}" ]; then
    echo ""
    _xl2=$(xid_level "${GPU_XID_CODES:-}")
    echo "> $([ "$_xl2" = "info" ] && echo "ℹ️" || echo "⚠️") **GPU XID 事件（来源: ${GPU_XID_SRC}）** —— $(xid_advice "${GPU_XID_CODES:-}")"
    # v1.55.1：只列**本次命中**的码义（原先把 5 条码义常驻，多数与本次无关且拉宽版面）
    _xid_mean=""
    for _c in $(printf '%s' "${GPU_XID_CODES:-}" | tr ',;/ ' '\n\n\n\n'); do
        case "$_c" in
            149)  _xid_mean="${_xid_mean}XID 149=NVSwitch/NVLink Fabric 管理事件（Nonfatal，非卡故障）；" ;;
            79)   _xid_mean="${_xid_mean}XID 79=GPU 掉出总线；" ;;
            48)   _xid_mean="${_xid_mean}XID 48=ECC 双bit不可纠正；" ;;
            63)   _xid_mean="${_xid_mean}XID 63=显存行重映射；" ;;
            62)   _xid_mean="${_xid_mean}XID 62=显存页退役；" ;;
            74)   _xid_mean="${_xid_mean}XID 74=NVLink 错误；" ;;
            13|31) _xid_mean="${_xid_mean}XID ${_c}=显存/指令非法访问；" ;;
            94|95) _xid_mean="${_xid_mean}XID ${_c}=已纠正 ECC；" ;;
        esac
    done
    [ -n "$_xid_mean" ] && echo "> 本次命中含义：${_xid_mean}"
    echo "> 检出记录（按卡去重；原始行见附录）"
    echo ""
    echo '```'
    printf '%s\n' "$GPU_XID"
    echo '```'
fi)

$( _ml=0; [ "${GPU_COUNT:-0}" -ge 4 ] 2>/dev/null && _ml=1; printf '%s' "${PLATFORM:-}" | grep -qE 'SXM|OAM|_head' && _ml=1
   # v1.68.32：AMD 平台不走 HGX/HMC 口径——单独输出 AMD OAM 模组段；仅 NVIDIA/其它平台保留「带外未采集」提示
   if [ "${GPU_PLATFORM:-}" = "amd" ]; then
       if [ -n "${AMD_UBB_MODEL:-}${AMD_UBB_SN:-}${AMD_BOARD_ROWS:-}" ]; then
           echo "## 模组"; echo ""
           echo "> **AMD OAM 平台没有 HMC**（HMC 是 NVIDIA HGX 模组的带外管理控制器，本平台不适用）。"
           echo ""
           if [ -n "${AMD_UBB_MODEL:-}${AMD_UBB_SN:-}" ]; then
               echo "### 模组底板（UBB）"; echo ""
               echo "| 项 | 值 |"; echo "|----|----|"
               [ -n "${AMD_UBB_MODEL:-}" ] && echo "| 型号 | ${AMD_UBB_MODEL} |"
               [ -n "${AMD_UBB_SN:-}" ] && echo "| SN | ${AMD_UBB_SN} |"
               [ -n "${AMD_UBB_PN:-}" ] && echo "| P/N | ${AMD_UBB_PN} |"
               [ -n "${AMD_UBB_SRC:-}" ] && echo "| 来源 | ${AMD_UBB_SRC} |"
               echo ""
           else
               echo "> 模组底板（UBB）的 FRU 序列号：带内未暴露（IPMI FRU 仅 Builtin、amd-smi 无 UBB 字段）；"
               echo "> 该平台只有 BMC Redfish `/redfish/v1/Chassis/UBB` 有（重采时加 `--bmc-ip <BMC地址>`）。"
               echo ""
           fi
           if [ -n "${AMD_BOARD_ROWS:-}" ]; then
               echo "### GPU 模组（OAM 卡）"; echo ""
               echo "> 每张 OAM 卡的板级 FRU（取自 amd-smi static board：product_name / model_number / fru_id / product_serial）。"
               # 与 BMC Redfish Chassis OAM_* 的 SN 逐卡核对（v1.68.33）
               if [ -n "${AMD_RF_OAMS:-}" ]; then
                   _rf_sns=$(printf '%s\n' "${AMD_RF_OAMS}" | awk -F'|' 'NF>=4 && $4!="" && $4!="-"{print $4}' | sort -u)
                   _am_sns=$(printf '%s\n' "${AMD_BOARD_ROWS}" | awk -F'|' '$5!=""{print $5}' | sort -u)
                   _rf_n=$(printf '%s\n' "${AMD_RF_OAMS}" | grep -c '|')
                   if [ -n "${_rf_sns:-}" ] && [ "${_rf_sns}" = "${_am_sns}" ]; then
                       echo "> 与 BMC Redfish Chassis OAM_*（${_rf_n} 条）的 SN 逐卡核对一致。"
                   elif [ -n "${_rf_sns:-}" ]; then
                       echo "> ⚠️ BMC Redfish Chassis OAM_*（${_rf_n} 条）的 SN 与 amd-smi board.product_serial **不一致**——见 bmc/redfish_chassis.log 与 gpu_amd_new_schema.log。"
                   fi
               fi
               echo ""
               echo "| # | GPU 模组 | 板号 (model_number) | FRU ID | SN (board.product_serial) |"
               echo "|---|----------|----------------------|--------|---------------------------|"
               printf '%s\n' "${AMD_BOARD_ROWS}" | while IFS='|' read -r _bg _bpn _bmn _bfi _bsn; do
                   [ -z "${_bg:-}" ] && continue
                   echo "| ${_bg} | ${_bpn:-—} | ${_bmn:-—} | ${_bfi:-—} | ${_bsn:-—} |"
               done
               echo ""
           fi
       fi
   elif [ "$_ml" -eq 1 ] && [ "${REDFISH_OK:-0}" -ne 1 ] && [ -z "${HGX_BOARD_SN:-}" ] && [ -z "${HMC_CARD_SN:-}" ]; then
       echo "## 模组"; echo ""; echo "> 本次**未采集带外（Redfish）**：模组底板 / HMC 的 SN 与部件号只能从 BMC 带外读取，当前只有带内数据。"; echo "> 如需该段信息，重采时加 --bmc-ip <BMC地址>，或用 --gpu-baseboard-sn 手工录入底板 SN。"; echo ""
   fi )
$(if [ -n "${HGX_BOARD_MODEL:-}${HGX_BOARD_SN:-}${CHASSIS_ROWS:-}${HMC_CARD_SN:-}" ]; then
    echo ""
    echo "## 模组"
    echo ""
    echo "> 与上方「主板」段的区别：**主板/主机基板是 CPU 所在的板**（SMBIOS Type 2 / FRU Builtin）；"
    echo "> 本段是 **GPU 所在的模组底板（HGX baseboard）及其上的 GPU 模组、HMC**，"
    echo "> 二者是不同物理板卡，序列号不可混用。"
    echo ""
    echo "### 模组底板"
    echo ""
    echo "| 项 | 值 |"
    echo "|----|----|"
    if [ -n "${HGX_BOARD_MODEL:-}" ]; then echo "| 型号 | ${HGX_BOARD_MODEL} |"; fi
    if [ -n "${HGX_BOARD_SN:-}" ]; then
        echo "| SN | ${HGX_BOARD_SN} |"
        echo "| P/N | ${HGX_BOARD_PN:-N/A} |"
    else
        echo "| SN | ⚠️ 未取到（BMC 未填充或该平台不暴露） |"
        echo "| P/N | ${HGX_BOARD_PN:-—} |"
    fi
    # v1.67.30：逐表不列「来源」，改段末统一说明
    echo ""
    # v1.67.10：系统级装配件（P/N 935- 开头）与模组底板（699-26xx 板卡）分开列，别混成一个 SN
    if [ -n "${HGX_SYS_ASM_SN:-}" ]; then
        echo "### HGX 系统装配件"
        echo ""
        echo "| 项 | 值 |"
        echo "|----|----|"
        [ -n "${HGX_SYS_ASM_MODEL:-}" ] && [ "${HGX_SYS_ASM_MODEL}" != "-" ] && echo "| 型号 | ${HGX_SYS_ASM_MODEL} |"
        echo "| SN | ${HGX_SYS_ASM_SN} |"
        echo "| P/N | ${HGX_SYS_ASM_PN:-N/A} |"
        echo ""
        echo "> 注：模组底板与 HMC 的 SN / P/N 取自 BMC 的 Chassis Assembly（模组装配记录）；主机 SMBIOS / IPMI FRU 无这两块板。"
        echo ""
        echo "> 这是 HGX 系统级装配件（P/N 935- 开头，由整机厂/NVIDIA 装配），与上面的「模组底板」"
        echo "> （P/N 699-26xx 板卡级）不是同一张板，序列号不可互换。"
        # v1.67.41：型号一致性——实测 Supermicro HGX：8 张卡报 H100，而系统装配件写 HGX H200（底板属 H200），
        #   两个型号并存却不说明，客户会以为采集错了。
        _asm_gen=$(printf '%s' "${HGX_SYS_ASM_MODEL:-}" | grep -oE 'H100|H200|H800|B200|B300|GB200|GB300|A100|A800|MI[0-9]+' | head -1)
        _gpu_gen=$(printf '%s' "${GPU_NAMES:-}" | grep -oE 'H100|H200|H800|B200|B300|GB200|GB300|A100|A800|MI[0-9]+' | head -1)
        if [ -n "${_asm_gen:-}" ] && [ -n "${_gpu_gen:-}" ] && [ "$_asm_gen" != "$_gpu_gen" ]; then
            echo "> ⚠️ **型号不一致**：加速卡报 ${_gpu_gen}，而系统装配件/底板报 ${_asm_gen}"
            echo "> （常见于换过 GPU 模组、或 BMC 装配件信息未更新）——建议现场核对实际模组型号后再交付。"
            echo ""
        fi
        echo ""
    fi
    if [ "${HMC_STATE:-}" = "absent" ] || [ "${HMC_STATE:-}" = "present_no_sn" ]; then
        echo "### HMC"
        echo ""
        echo "| 项 | 值 |"
        echo "|----|----|"
        if [ "${HMC_STATE:-}" = "present_no_sn" ]; then
            echo "| 状态 | 在位（BMC 固件清单登记 HGX_FW_BMC_0） |"
            [ -n "${HMC_FW_VER:-}" ] && echo "| 固件版本 | ${HMC_FW_VER} |"
            echo "| 型号 / SN | BMC 未暴露（Chassis 集合 / 直查 / AMI BMC API 均未给出 SN；可用 --hmc-sn / --hmc-pn 人工录入） |"
        else
            echo "| 状态 | 未发现（已尝试：Chassis 集合成员 / HGX_BMC_0 直查 / 固件清单 / Managers / IPMI FRU） |"
        fi
        echo ""
    elif [ -n "${HMC_CARD_SN:-}" ] || [ -n "${HMC_CARD_MODEL:-}" ]; then
        echo "### HMC"
        echo ""
        echo "| 项 | 值 |"
        echo "|----|----|"
        [ -n "${HMC_CARD_MODEL:-}" ] && echo "| 型号 | ${HMC_CARD_MODEL} |"
        echo "| SN | ${HMC_CARD_SN:-未取到} |"
        [ -n "${HMC_FW_VER:-}" ] && echo "| 固件版本 | ${HMC_FW_VER} |"
        # v1.67.30：同上（来源见段末注）
        echo ""
    fi
    if [ -n "${CHASSIS_ROWS:-}" ]; then
        echo "### GPU 平台部件清单（Redfish Chassis / HMC）"
        echo ""
        echo "| 部件 | 类型 | 型号 | 部件号 | SN |"
        echo "|------|------|------|--------|----|"
        # v1.67.29：底板 FRU 未填充（BMC 给全 0）时，用 Assembly 拿到的 SN/P-N 回填——
        #   否则同段上方「模组底板」已有 SN、本表却写「未填充」，自相矛盾。
        _cr="$CHASSIS_ROWS"
        if [ -n "${HGX_BOARD_SN:-}" ]; then
            _cr=$(printf '%s\n' "$_cr" | awk -v pn="${HGX_BOARD_PN:-—}" -v sn="${HGX_BOARD_SN}" \
                '/HGX_Chassis_0/ && /未填充/ { sub(/\| 未填充 \| 未填充 \|$/, "| " pn " | " sn " |"); printed=1 }
                 { print }')
        fi
        printf '%s\n' "$_cr"
        if printf '%s' "$CHASSIS_ROWS" | grep -q 'HGX_NVSwitch_'; then
            echo ""
            echo "> 注：多条 NVSwitch 记录的 SN / 部件号与「HGX 系统装配件」相同——BMC 按模组级标识回填、未逐芯片编程，"
            echo "> 属正常现象，不是采集重复。逐芯片唯一标识见 ERoT 组件（HGX_ERoT_NVSwitch_0 / _1，各自独立）。"
        fi
        echo ""
    fi
    if [ "${HGX_BOARD_PLACEHOLDER:-0}" = "1" ] 2>/dev/null; then
        echo "> ⚠️ 模组底板的 SN / 部件号由 BMC 报告为占位值（全 0），**属 BMC 未填充**，不是序列号为 0；"
        echo "> 需向整机厂商索取该底板序列号，或用 HMC 管理界面导出。"
        echo ""
    fi
    if [ "${CHASSIS_SELF_ONLY:-0}" = "1" ] 2>/dev/null; then
        echo "> 该 BMC 未提供 Chassis 明细（Redfish Chassis 集合仅返回 Self），因此无 GPU 模组逐件清单；"
        echo "> 模组底板 / HMC 的信息以上表为限（来源见采集日志；可用 --gpu-baseboard-sn / --hmc-sn 人工补录）。"
        echo ""
    fi
fi)
$(if [ -n "$nvs_md" ]; then
    echo ""
    echo "## NVSwitch"
    echo "| 编号 | 状态 | 温度 | 活动/总端口 |"
    echo "|------|------|------|-------------|"
    printf '%s' "$nvs_md"
fi)$(if [ -n "${NVSWITCH_FABRIC:-}" ]; then
    echo ""
    echo "## NVSwitch 域（Fabric）"
    echo "${NVSWITCH_FABRIC}"
elif [ -z "${NVS_DETAILS:-}" ] && [ "${GPU_PLATFORM:-}" = "nvidia" ] && [ "${GPU_COUNT:-0}" -ge 4 ] 2>/dev/null; then
    # v1.62.1：**无数据也要有这一段**——旧实现整段消失，读者分不清「该机型没有 NVSwitch」
    #   还是「采集没取到」。实测 8×B200 的机头/整机上 nvswitch 与 fabric 均为空，
    #   报告里 NVSwitch 段直接不见。这里显式写「未采到 + 可能原因」，并指路 NVLink 行。
    echo ""
    # v1.66.10：先判「主机侧是否根本没有 NVSwitch PCI 设备」——比笼统说"驱动不支持"准确。
    #   实测 B300 SXM6：lspci 只有 8 张加速卡、没有任何 NVSwitch PCI 条目，nvswitch-audit 亦报
    #   "no supported NVSwitch"。**注意措辞**（v1.67.9 纠正）：NVSwitch 是**独立芯片**，只是焊在
    #   GPU 基板上、不经主机 PCIe、由 HMC 管理 —— 不能说"集成进 GPU"，那会被读成"这平台没有 NVSwitch"。
    _nvs_pci=$(lspci 2>/dev/null | grep -ciE 'NVSwitch' || true)
    _nvs_pci=${_nvs_pci:-0}
    # v1.67.27：主机侧无 NVSwitch PCI 设备（集成式平台，B200/B300 等）不再单列本节——
    #   正文原本只有一段"看不到 NVSwitch"的解释，读者拿不到数据；该说明已放在「深度固件」的
    #   NVSwitch 固件表下（v1.66.12），固件版本在那里可查。仅当主机侧确实有 NVSwitch 时保留本节。
    if [ "${_nvs_pci:-0}" -eq 0 ] 2>/dev/null; then
        :
    else
        echo "## NVSwitch 域（Fabric）"
        echo "本次未采集到 NVSwitch 信息（无 nvswitch 查询数据、也无可达性矩阵）——常见原因：驱动/工具不支持该子命令（如部分 B300/B200 驱动无 \`nvidia-smi nvswitch\`），或 fabricmanager 未运行；GPU 间 NVLink 状态仍见 GPU 段。"
    fi
fi)



## 存储
| 项 | 值 |
|----|----|
| 盘数 | ${STORAGE_COUNT:-0} |
| 总容量 | ${STORAGE_TOTAL:-N/A} |
| 盘型号 | ${STORAGE_MODELS:-N/A} |
$(if [ "${SYS_DISK_EXT:-0}" -eq 1 ] 2>/dev/null; then :; else echo "| 系统盘(已排除) | ${SYS_DISK_DISP:-${SYS_DISK:-N/A}} |"; fi; if [ -n "${USB_LIST:-}${VIRT_DEV:+x}" ]; then echo "| 外置/USB 介质 | ${USB_LIST:-无}${USB_LIST:+（不计入硬盘数量与寿命判定）}${VIRT_DEV:+${USB_LIST:+ · }另有 ${VIRT_DEV} 个 BMC 虚拟介质（0B，未接入实体盘）} |"; fi)

$(if [ -n "$(printf '%s' "$disk_details_md" | tr -d ' \n')" ]; then
    # v1.49.17：无数据盘（HGX 模组等）时整块不输出——原实现标题/表头/分隔行无条件渲染，
    #   只把数据行留空，MD 会渲染成一张空表格（实测 B300 台 phys 盘数 0）。
    echo "### 存储盘明细"
    echo "| # | 设备 | 类型 | 容量(检测)$(if [ "$disk_has_spec" -eq 1 ]; then echo " | 额定(标称)"; fi) | 型号 | SN | 固件 | BDF | 通电(h) | 通电次数$(if [ "$disk_has_spare" -eq 1 ]; then echo " | 寿命%"; fi)$(if [ "$disk_has_health" -eq 1 ]; then echo " | 健康"; fi) |"
    echo "|---|------|------|------$(if [ "$disk_has_spec" -eq 1 ]; then echo "|------"; fi)|------|------|----|------|---------|----------$(if [ "$disk_has_spare" -eq 1 ]; then echo "|-------"; fi)$(if [ "$disk_has_health" -eq 1 ]; then echo "|------"; fi)|"
    printf '%s\n' "$disk_details_md"
fi)
$(if [ -n "$(printf '%s' "$DISK_DETAILS" | tr -d ' \n')" ] && { [ "$disk_has_spare" -eq 0 ] || [ "$disk_has_health" -eq 0 ]; }; then
    echo "> 注：$(if [ "$disk_has_spare" -eq 0 ]; then echo "寿命%"; fi)$(if [ "$disk_has_spare" -eq 0 ] && [ "$disk_has_health" -eq 0 ]; then echo "、"; fi)$(if [ "$disk_has_health" -eq 0 ]; then echo "健康"; fi) 列因旧采集无 SMART 数据而隐藏"
fi)

$(if [ -n "$RAID_VD_DETAILS" ]; then
    echo "### RAID 虚拟盘明细（VD）"
    echo "| # | 设备 | RAID 卡 | 容量 | SN(LUN) |"
    echo "|---|------|---------|------|---------|"
    rvd_seq=0
    echo "$RAID_VD_DETAILS" | while IFS='|' read -r rvdname rvdmodel rvdsize rvdsn; do
        [ -z "$rvdname" ] && continue
        rvd_seq=$((rvd_seq+1))
        echo "| ${rvd_seq} | ${rvdname} | ${rvdmodel} | ${rvdsize} | ${rvdsn:-N/A} |"
    done
fi)

$(if [ -n "$RAID_DETAILS" ]; then
    echo "## RAID 控制器"
    echo "| # | 控制器 | 型号 | SN | 固件 | 虚拟盘 |"
    echo "|---|--------|------|----|------|--------|"
    echo "$RAID_DETAILS" | while IFS='|' read -r ridx rmodel rsn rfw rvd rvd_list; do
        [ -z "$ridx" ] && continue
        rseq=$((rseq + 1))
        echo "| ${rseq} | ${ridx} | ${rmodel} | ${rsn} | ${rfw} | ${rvd} |"
        # 虚拟盘明细行（VD0:RAID1/1.817 TB/Optimal; 分隔）
        if [ -n "$rvd_list" ]; then
            echo "$rvd_list" | tr ';' '\n' | while IFS= read -r vdline; do
                [ -z "$vdline" ] && continue
                vdname="${vdline%%:*}"
                vdrest="${vdline#*:}"
                echo "|   | ${vdname} | ${vdrest} | | | |"
            done
        fi
    done
else
    if [ -n "$RAID_PCI_PRESENT" ]; then
        echo "## RAID 控制器"
        if [ -n "${RAID_OS_ROWS:-}" ]; then
            echo "| # | BDF | 型号 | 驱动 | 控制器状态 | 机框(Enclosure) | 直连盘数 |"
            echo "|---|-----|------|------|-----------|----------------|---------|"
            _ri=0
            while IFS='|' read -r _rbdf _rdesc _rdrv _rstate _rencl _rdsk; do
                [ -z "$_rbdf" ] && continue
                _ri=$((_ri+1))
                echo "| ${_ri} | ${_rbdf} | ${_rdesc} | ${_rdrv:-—} | ${_rstate:-—} | ${_rencl:-—} | ${_rdsk:-0} |"
            done < <(printf '%s\n' "$RAID_OS_ROWS")
            echo ""
            echo "> 以上来自系统侧（lspci / dmesg）。"
            _rdisk_sum=$(printf '%s\n' "${RAID_OS_ROWS:-}" | awk -F'|' '{s+=$6} END{print s+0}')
            if [ "${_rdisk_sum:-0}" -eq 0 ] 2>/dev/null; then
                echo "> **未见该控制器下的物理盘**（dmesg 无 Direct-Access 盘）：若现场已插盘，请检查背板线缆与盘位供电；"
                echo "> 若确实未接线，属**装配未完成**，不影响本机 NVMe 直连存储的使用。"
            fi
            echo "> **缓存电池（BBU/超级电容）状态需 storcli64 才能读取** —— 本报告「未读到」不代表电池缺失或故障。"
            echo "> 虚拟盘（VD）/ 端口 / 逐盘明细同样需 storcli64：安装后重跑 report 即可补全。"
        else
            echo "> ⚠️ 检测到 RAID 控制器（$(echo "$RAID_PCI_PRESENT" | sed 's/.*: //' | xargs)），但 storcli64 未安装或采集失败——RAID 配置/虚拟盘/底层盘信息不可用，需现场安装 storcli64 后重采"
        fi
    elif [ -n "$MD_RAID_LIST" ]; then
        echo "## RAID 控制器"
        echo "> ℹ️ Linux 软件 RAID（mdadm）: ${MD_RAID_LIST}（系统级软 RAID，非硬件 RAID 卡）"
        # v1.52.12：软 RAID 明细表 —— 原实现只写设备名一行，级别/成员盘/阵列健康/容量全丢，
        #   交付时看不出「几块盘、降级没有、丢一块会怎样」。数据取自 /proc/mdstat（零新采集）。
        if [ -n "${MD_RAID_DETAILS:-}" ]; then
            echo ""
            echo "### 软 RAID 明细（mdadm）"
            echo "| 设备 | 级别 | 状态 | 成员盘 | 阵列健康 | 容量 | 条带 |"
            echo "|------|------|------|--------|----------|------|------|"
            echo "$MD_RAID_DETAILS" | while IFS='|' read -r mdev mlvl mst mmem mratio mhealth mcap mchunk; do
                [ -z "$mdev" ] && continue
                # 容量：mdstat 给的是 1K blocks，折算 TiB 便于读（保留原值可追溯）
                _mcap_disp="${mcap:-—}"
                if [ -n "$mcap" ] && [ "$mcap" -gt 0 ] 2>/dev/null; then
                    _tib=$(awk "BEGIN{printf \"%.2f\", $mcap/1024/1024/1024}" < /dev/null)
                    _mcap_disp="${mcap} blocks (≈${_tib} TiB)"
                fi
                # 健康：[UU] 全在线；含 _ 表示该成员掉线（降级）—— 这才是要一眼看到的
                #   RAID0 无冗余，mdstat 不给 [U/U] 与 [UU]，两者皆空时显示单个 —（勿输出 "— —"）
                _mh_disp=$(printf '%s %s' "$mratio" "$mhealth" | sed 's/  */ /g; s/^ //; s/ $//')
                [ -z "$_mh_disp" ] && _mh_disp="—"
                echo "| ${mdev} | ${mlvl:-—} | ${mst:-—} | ${mmem:-—} | ${_mh_disp} | ${_mcap_disp} | ${mchunk:-—} |"
            done
            echo ""
            echo "> 阵列健康列：\`[UU]\` = 成员盘全部在线；出现 \`_\`（如 \`[U_]\`）表示该位成员掉线、阵列降级。"
            echo "> 状态列出现 \`auto-read-only\` 属正常（软 RAID 未发生首次写入前保持只读），非故障。"
        fi
    elif [ "${RAID_VMD_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
        echo "## RAID 控制器"
        echo "> ℹ️ 检测到 Intel VMD NVMe RAID（虚拟 RAID，非独立卡，由系统管理）"
    fi
fi)

$(if [ -n "$HBA_DETAILS" ]; then
    echo "## 主机总线适配器明细（HBA）"
    echo "| # | 控制器 | 型号 | 固件 | SN | 状态 | SAS地址 | 端口 |"
    echo "|---|--------|------|------|----|------|---------|------|"
    echo "$HBA_DETAILS" | while IFS='|' read -r hname htype hfw hsn hstat hsas hports; do
        [ -z "$hname" ] && continue
        hseq=$((hseq + 1))
        echo "| ${hseq} | ${hname} | ${htype} | ${hfw} | ${hsn} | ${hstat} | ${hsas} | ${hports} |"
    done
else
    if [ -n "$HBA_PCI_PRESENT" ]; then
        echo "## 主机总线适配器明细（HBA）"
        echo "> ⚠️ 检测到 SAS HBA（$(echo "$HBA_PCI_PRESENT" | sed 's/.*: //' | xargs)），但 sas3ircu/sas2ircu 未安装或采集失败——HBA 型号/固件/端口信息不可用"
    fi
fi)

## 网络
| 项 | 值 |
|----|----|
| 端口总览 | $(if [ "${NIC_PORT_TOTAL:-0}" -gt 0 ]; then printf '%s 口｜Up %s / Down %s' "${NIC_PORT_TOTAL}" "${NIC_PORT_UP:-0}" "${NIC_PORT_DOWN:-0}"; _unp=${IB_UNPLUGGED:-0}; _oth=$(( ${NIC_PORT_DOWN:-0} - _unp )); if [ "$_unp" -gt 0 ] 2>/dev/null && [ "$_oth" -gt 0 ] 2>/dev/null; then printf '（未插线缆 %s，其余 %s 口未连通：以太口未接或 IB 未起）' "$_unp" "$_oth"; elif [ "$_unp" -gt 0 ] 2>/dev/null; then printf '（未插线缆 %s）' "$_unp"; elif [ "$_oth" -gt 0 ] 2>/dev/null; then printf '（%s 口未连通：以太口未接或 IB 未起）' "$_oth"; fi; else printf '%s' "${IB_COUNT:-0} 个 CA（无端口级数据）"; fi) |
| 协议分布 | $(if [ -n "${NIC_LINKTYPE_SUMMARY:-}" ]; then printf '%s（按网卡固件 mlxconfig 统计，与上面接口数不同源）' "${NIC_LINKTYPE_SUMMARY}"; elif [ "${IB_COUNT:-0}" -gt 0 ] 2>/dev/null; then printf '未识别（无 mlxconfig 数据）——本机有 %s 个 Mellanox CA，需安装 MFT（DOCA/ofed 自带）并执行 `mst start` 后复采；失败原因见 network/mst_notice.log' "${IB_COUNT}"; else printf '未识别（无 mlxconfig 数据）'; fi) |
| 速率 | $(if [ "${NIC_LT_IB:-0}" -eq 0 ] 2>/dev/null && [ "${NIC_LT_ETH:-0}" -gt 0 ] 2>/dev/null; then printf 'N/A（当前 %s 口全部为以太模式，无 IB 链路；网卡硬件支持 %s）' "${NIC_LT_ETH}" "${IB_NOMINAL:-N/A}"; else printf '%s%s' "${IB_NOMINAL_BREAKDOWN:-${IB_NOMINAL:-N/A}}" "${IB_ACTIVE_SPEED:+ ｜ 实际协商 ${IB_ACTIVE_SPEED}}"; fi) |$(if [ -n "${IB_FW_INCONSISTENT}" ]; then printf '\n| IB 固件一致性 | ⚠️ 同型号卡固件版本不一致（仅供核对，非故障判定）：%s |' "${IB_FW_INCONSISTENT}"; fi)
$(if [ "${ACC_NIC_IB_NONE:-0}" = "1" ]; then echo "| 计算网卡（GPU 直连） | 无（本机网卡均为通用 PCIe 网卡） |"; elif [ "${ACC_NIC_IB_UNKNOWN:-0}" = "1" ]; then echo "| 计算网卡（GPU 直连） | 待确认（$(if [ "${GPU_TOPO_STATE:-none}" = "none" ]; then echo '本次未采集到 GPU 拓扑输出'; else echo 'GPU 拓扑输出未含网卡列'; fi)，无法判定直连关系） |"; elif [ "${ACC_NIC_IB_INFERRED:-0}" = "1" ]; then echo "| 计算网卡（GPU 直连） | ${ACC_NIC_IB_COUNT} 张 / ${ACC_NIC_IB_PORT} 口（按设备配置推定） |"; elif [ "${ACC_NIC_IB_COUNT:-0}" -gt 0 ]; then echo "| 计算网卡（GPU 直连） | ${ACC_NIC_IB_COUNT} 张 / ${ACC_NIC_IB_PORT} 口（与硬件概览同源口径） |"; fi; if [ "${ACC_NIC_DPU_COUNT:-0}" -gt 0 ] 2>/dev/null; then echo "| DPU | ${ACC_NIC_DPU:-N/A}（${ACC_NIC_DPU_COUNT} 张 / ${ACC_NIC_DPU_PORT:-0} 口）——BlueField 系列，按 DPU 归类，不计入计算网卡 |"; fi; if [ -n "${NIC_SRIOV_SUMMARY:-}" ]; then echo "| SR-IOV | ${NIC_SRIOV_SUMMARY} |"; fi)
$( [ "${NIC_LT_IB:-0}" -eq 0 ] 2>/dev/null && [ "${NIC_LT_ETH:-0}" -gt 0 ] 2>/dev/null && echo "| 计算网卡协议 | 当前 ${NIC_LT_ETH} 口全部以太模式，未跑 IB/RDMA（GPU 直连是物理连接属性，与协议模式无关） |" )
$(net_extra_md)

$(if [ "${ACC_NIC_IB_INFERRED:-0}" = "1" ]; then echo "> 计算网卡按 GPU 直连归类；本次采集未包含 GPU↔网卡拓扑信息，数量按设备配置推定。"; echo ""; fi)
### 网络适配器明细（卡级）
$(if [ -n "$NIC_CARD_MD" ]; then
    # v1.61.5：卡 SN 若退化为 Node GUID，说明 mstflint 读真 SN 失败——把失败卡数一并写出来
    _mst_fail_n=0
    _mstf="${NET_DIR}/mstflint_failed.log"
    if [ -f "$_mstf" ]; then
        _mst_fail_n=$(grep -oE '[0-9]+ 张 Mellanox 卡的 mstflint 查询失败' "$_mstf" 2>/dev/null | grep -oE '^[0-9]+' | head -1)
        [ -z "$_mst_fail_n" ] && _mst_fail_n=$(grep -c '^--- BDF' "$_mstf" 2>/dev/null)
    fi
    if [ "${_nic_sn_ok:-0}" = "1" ]; then
        echo "| # | 型号 | 口数 | SN | BDF | 芯片 | 固件 | PSID | 部件号(VPD) | EC | 物理位置 |"
        echo "|---|------|------|----|-----|------|------|------|-----------|----|-----------|"
    else
        echo "| # | 型号 | 口数 | BDF | 芯片 | 固件 | PSID | 部件号(VPD) | EC | 物理位置 |"
        echo "|---|------|------|-----|------|------|------|-----------|----|-----------|"
        # 隐藏时说明原因（动态列惯例：整列无有效值时隐藏并附注）
        echo ""
        echo "> SN 列未显示：本次采集的网卡序列号为 MAC 派生或 13 位占位值（部分 Mellanox 固件如此），非真实 SN"
    fi
    # v1.62.1：说明「型号」与「部件号(VPD)」的区别——前者是驱动/型号串，后者是 lspci VPD 里
    #   厂商声明的 IEEE P/N，可直接对采购单；无 VPD 的设备（部分板载控制器）该列为 —
    printf '%s' "$NIC_CARD_MD"
    echo ""
    echo "> 部件号(VPD) 取自 \`lspci -vv\` 的 Vital Product Data（\`[PN] Part number\`），EC = \`[EC] Engineering changes\`；无 VPD 的设备该列为 —"
    echo ""
    if [ "${_nic_sn_ok:-0}" = "1" ] && printf '%s' "$NIC_CARD_MD" | grep -q 'GUID:'; then
        # v1.62.2：**按证据分流**说明——旧文案一律写「请确认 MFT 已安装并 mst start」，
        #   在 B300 的 CX-8 上是错的：MFT 已装、mst start 成功、mlxfwmanager 也能读，
        #   但这些卡固件里**根本没有 Serial 字段**（PN 为通用 P6612_Ax），mstflint 又打不开该型号
        #   （`Unable to parse device name` / `MFE_CMDIF_NOT_READY`）。照旧文案会让运维反复折腾 MFT。
        _mstf_log="${NET_DIR}/mstflint_failed.log"
        _mlxfw="${NET_DIR}/mlxfwmanager.log"
        _sn_hint="如需出厂 SN，请确认 MFT 已安装并 \`mst start\` 后重采。"
        if [ -f "$_mstf_log" ] && grep -qi 'Unable to parse device name' "$_mstf_log" 2>/dev/null; then
            _sn_hint="\`mstflint\` 报 \`Unable to parse device name\`（当前 MFT 版本无法访问该型号的 flash，CX-8 一代常见）——需升级 MFT/DOCA 后再试；这类卡通常也只能用 GUID 对账。"
        fi
        if [ -f "$_mlxfw" ] && ! grep -qi 'Serial' "$_mlxfw" 2>/dev/null && grep -qE 'Part Number:[[:space:]]*P[0-9]+_A' "$_mlxfw" 2>/dev/null; then
            _sn_hint="\`mlxfwmanager\` 输出中**没有 Serial 字段**、Part Number 为通用型号（如 P6612_Ax）→ **该卡固件未烧写逐卡 SN**（OEM 整机集成卡的供货形态，非采集失败）；对账请用 Node GUID。"
        fi
        echo "> SN 标注为 \`GUID:0x…\` 的为**卡内 Node GUID**（每卡唯一）：该卡 \`mstflint\` 读取出厂 SN 失败${_mst_fail_n:+（本次 ${_mst_fail_n} 张卡失败）}，驱动 sysfs 只回占位值。${_sn_hint}"
        echo ""
    fi
    # v1.53.3：仅当端口级表**真的带 GPU直连 列**时（TOPO 可用 且 存在 GPU 直连网卡）才提它。
    #   三种形态对照（见下方 NIC 段）：TOPO=1&COUNT=0 → 列被隐藏且已单独说明；
    #   TOPO=0（无 GPU 拓扑信息，如 AMD 平台 / HGX 机头）→ 表头本就无此列。
    #   旧实现无条件声称"标记在端口级表中"，在上述两种形态下指向不存在的列。
    if [ "${GPU_TOPO_AVAIL:-0}" -eq 1 ] && [ "${GPU_DIRECT_COUNT:-0}" -gt 0 ]; then
        echo "> 口数 = 该卡在系统中实际呈现的物理端口数（按同 BDF 前缀的端口行统计）；逐口链路状态见下表。GPU 直连标记在端口级表中"
    else
        echo "> 口数 = 该卡在系统中实际呈现的物理端口数（按同 BDF 前缀的端口行统计）；逐口链路状态见下表"
    fi
    echo ""
fi)

### 网络适配器明细（NIC）
$(if [ "${GPU_TOPO_AVAIL:-0}" -eq 1 ] && [ "${GPU_DIRECT_COUNT:-0}" -eq 0 ]; then
    echo "> GPU直连 列已隐藏：本机无 GPU 直连网卡（网卡均不与 GPU 同 PCIe Switch；H200/B200 类 1:1 直连或 B300 板载网卡形态才会标记）"
    echo ""
    echo "| # | 接口 | BDF | 端口 | MAC / GUID | SN | 型号 | 芯片 | 固件 | PCIe(协商) | PSID | Link 状态 | 物理位置 |"
    echo "|---|------|-----|------|-----|----|------|------|-----------|------|------|------|-----------|"
elif [ "${GPU_TOPO_AVAIL:-0}" -eq 1 ]; then
    echo "| # | 接口 | BDF | 端口 | MAC / GUID | SN | 型号 | 芯片 | 固件 | PCIe(协商) | PSID | Link 状态 | GPU直连 | 物理位置 |"
    echo "|---|------|-----|------|-----|----|------|------|-----------|------|------|------|-----------|-----------|"
else
    echo "| # | 接口 | BDF | 端口 | MAC / GUID | SN | 型号 | 芯片 | 固件 | PCIe(协商) | PSID | Link 状态 | 物理位置 |"
    echo "|---|------|-----|------|-----|----|------|------|-----------|------|------|------|-----------|"
fi)
$(printf '%s' "$nic_details_md")
$(printf '%s' "$NIC_TAILNOTES")
$(if [ -z "$nic_details_md" ] && [ -n "$NIC_FALLBACK_DETAILS" ]; then
    echo "### 网络适配器明细（NIC，ibstat 回退，旧采集无 nic_inventory）"
    echo "| # | CA | 型号 | Node GUID | Link 状态 |"
    echo "|---|----|------|-----------|-----------|"
    nfb=0
    echo "$NIC_FALLBACK_DETAILS" | while IFS='|' read -r fca ftype fguid fstate; do
        [ -z "$fca" ] && continue
        nfb=$((nfb+1))
        echo "| ${nfb} | ${fca} | ${ftype} | ${fguid} | ${fstate} |"
    done
fi)

$(if [ -n "$IB_BER_TABLE_MD" ]; then
    echo "### IB 链路质量（每 CA）"
    echo "| CA | 物理 BER |"
    echo "|----|---------|"
    printf '%s' "$IB_BER_TABLE_MD"
    echo ""
    echo "> 取自 mlxlink 的 Raw Physical BER 原始计数器值，未设阈值判定（数值越小越好）；Link Down 累计 ${IB_LINK_DOWN_EVENTS:-0} 次为该机所有 CA 合计。以太模式端口无 IB BER 读数${IB_ETH_MODE_PORTS:+（本机 ${IB_ETH_MODE_PORTS}）}"
    echo ""
fi)

$(if [ -n "$IB_PORTMODE_MD" ]; then
    echo "### 端口模式（每端口）"
    echo "| CA | 端口 | 模式 |"
    echo "|----|------|------|"
    printf '%s' "$IB_PORTMODE_MD"
    echo ""
    echo "> 取自 \`mlxconfig\` 的 LINK_TYPE_P1/P2：ETH = 以太模式，IB = InfiniBand，「未配置」= 该口未启用（交付时按采购配置核对）"
    echo ""
fi)

$(if [ -n "$USB_NICS" ]; then
    echo "另发现 USB 外接网卡（非 PCIe，不参与网卡统计）:"
    echo ""
    echo "| 接口 | MAC | 型号 | 固件 |"
    echo "|------|-----|------|------|"
    while IFS='|' read -r unnic unmac unpn unfw; do
        [ -z "$unnic" ] && continue
        _upn="${unpn:-}"; case "$_upn" in N/A|n/a|NA|na|"") _upn="N/A（USB 网卡，无 PCI 芯片信息）";; esac
        echo "| ${unnic} | ${unmac} | ${_upn} | ${unfw:-—} |"
    done < <(printf '%s\n' "$USB_NICS")
fi)

## BMC
| 项 | 值 |
|----|----|
| 型号 | ${BMC_FRU:-N/A} |
| 固件 | ${BMC_FW:-N/A} |
$(rf_line=""
[ -n "${RF_FW_BIOS:-}" ] && rf_line="${rf_line}BIOS=${RF_FW_BIOS}, "
[ -n "${RF_FW_CPLD:-}" ] && rf_line="${rf_line}CPLD=${RF_FW_CPLD}, "
[ -n "${RF_FW_PSU:-}" ] && rf_line="${rf_line}PSU=${RF_FW_PSU}, "
[ -n "${RF_FW_OTHER:-}" ] && rf_line="${rf_line}${RF_FW_OTHER}"
if [ "${RF_FW_HGX_N:-0}" -gt 0 ] 2>/dev/null; then
    if [ "${HGX_FW_SRC_AMI:-0}" = "1" ]; then
        rf_line="${rf_line}另有 ${RF_FW_HGX_N} 项 HGX 组件固件（经 AMI BMC API 读取，见「HGX 底板组件固件」表）"
    else
        rf_line="${rf_line}另有 ${RF_FW_HGX_N} 项 HGX 组件固件（见「HGX 底板组件固件」表）"
    fi
fi
if [ -n "$rf_line" ]; then echo "| Redfish 固件明细 | $(echo "$rf_line" | sed 's/, $//') |"; fi)
| IP | $(if [ "${BMC_IP:-}" = "0.0.0.0" ]; then echo "0.0.0.0（未配置）"; else printf '%s' "${BMC_IP:-N/A}$([ -n "${BMC_IP_SRC:-}" ] && printf '（%s）' "${BMC_IP_SRC}")"; fi) |
| MAC | ${BMC_MAC:-N/A} |
$(if [ "${RFX_PCIE_N:-0}" -gt 0 ] 2>/dev/null || [ "${RFX_NIC_N:-0}" -gt 0 ] 2>/dev/null || [ "${RFX_MEM_N:-0}" -gt 0 ] 2>/dev/null || [ "${RFX_FABRIC_N:-0}" -gt 0 ] 2>/dev/null; then
    printf '| 带外清单（Redfish） | PCIe 设备 %s ｜ 网卡 %s ｜ 内存条 %s ｜ 存储控制器 %s ｜ Fabric %s ｜ 软件组件 %s ｜ 遥测定义 %s ｜ 完整性度量 %s |
'         "${RFX_PCIE_N:-0}" "${RFX_NIC_N:-0}" "${RFX_MEM_N:-0}" "${RFX_DRIVE_N:-0}" "${RFX_FABRIC_N:-0}" "${RFX_SW_N:-0}" "${RFX_TELEM_N:-0}" "${RFX_CI_N:-0}"
fi)
| SEL 事件 | $(if [ "${SEL_DATA_VALID:-0}" -eq 1 ] 2>/dev/null; then echo "${SEL_TOTAL:-0} 条（未解除告警 ${SEL_CRIT_UNRESOLVED:-0}${SEL_CRIT_RECOVERED:+$([ "${SEL_CRIT_RECOVERED}" -gt 0 ] 2>/dev/null && printf "；已解除历史记录 %s" "$SEL_CRIT_RECOVERED")}${SEL_NONCRIT_NOTES:+；$SEL_NONCRIT_NOTES}）"; else echo "⚠️ 数据不可用"; fi) |
| FRU 部件 | $(if [ -z "${FRU_DEVICES:-}" ]; then echo '未取到逐设备清单（见 FRU 完整性）'; else _n=$(printf '%s
' "$FRU_DEVICES" | grep -c .); _bad=$(printf '%s
' "$FRU_DEVICES" | awk -F'|' '$3 != "可读" {printf "%s(ID %s,%s) ", $2, $1, $3}'); if [ -z "$_bad" ]; then echo "${_n} 个设备全部可读"; else echo "${_n} 个设备，其中异常: ${_bad% }"; fi; fi) |
| 掉电/重启统计 | $(if [ "${SEL_DATA_VALID:-0}" -eq 1 ] 2>/dev/null; then _t=""; [ "${SEL_AC_LOST:-0}" -gt 0 ] 2>/dev/null && _t="${_t}AC 断电 ${SEL_AC_LOST} 次 ｜ "; [ "${SEL_PWR_OFF:-0}" -gt 0 ] 2>/dev/null && _t="${_t}关机 ${SEL_PWR_OFF} 次 ｜ "; [ "${SEL_WARM_RESET:-0}" -gt 0 ] 2>/dev/null && _t="${_t}重启 ${SEL_WARM_RESET} 次 ｜ "; [ "${SEL_HW_CHANGE:-0}" -gt 0 ] 2>/dev/null && _t="${_t}硬件变更记录 ${SEL_HW_CHANGE} 次 ｜ "; _t="${_t% ｜ }"; if [ -z "$_t" ]; then echo "无掉电/重启记录"; elif [ "${SEL_AC_LOST:-0}" -ge 3 ] 2>/dev/null; then echo "${_t}（AC 断电次数偏多，多为验收过程反复上下电，非硬件故障；建议交付记录中写明）"; else echo "$_t"; fi; else echo "N/A（SEL 不可用）"; fi) |

$(if [ -n "${FRU_TABLE:-}" ]; then
    echo ""
    echo "### FRU 部件清单（IPMI 侧）"
    echo ""
    echo ""
    echo "| ID | 部件 | 型号/名称 | 部件号 | SN |"
    echo "|----|------|-----------|--------|----|"
    printf '%s\n' "$FRU_TABLE" | while IFS='|' read -r fid fname fprod fpn fsn; do
        [ -z "$fname" ] && continue
        printf '| %s | %s | %s | %s | %s |\n' "${fid:-—}" "${fname}" "${fprod:-—}" "${fpn:-—}" "${fsn:-—}"
    done
    echo ""
    if [ -n "${HGX_BOARD_MODEL:-}${HGX_BOARD_SN:-}${CHASSIS_ROWS:-}${HMC_CARD_SN:-}" ]; then
        echo "> 本表为 IPMI FRU 能读到的部件；模组侧 HMC / GPU / NVSwitch 见「模组」段的 GPU 平台部件清单"
    else
        echo "> 本表为 IPMI FRU 能读到的部件（本平台 BMC Redfish 未暴露模组/HMC 信息，故无「模组」段）"
    fi
fi)
$(if [ "${SEL_DATA_VALID:-0}" -eq 0 ] 2>/dev/null; then
    echo "> ⚠️ SEL 数据不可用（ipmitool 采集失败或无权限），事件列表不完整"
elif [ -n "$SEL_DETAILS" ]; then
    echo "### SEL 告警事件"
    echo "| # | 日期 | 时间 | 类型 | 描述 |"
    echo "|---|------|------|-----------|------|"
    sel_seq=0
    echo "$SEL_DETAILS" | while IFS='|' read -r sid sdate stime stype sdesc; do
        sel_seq=$((sel_seq+1))
        echo "| ${sid} | ${sdate} | ${stime} | ${stype} | ${sdesc} |"
    done
else
    if [ "${SEL_TOTAL:-0}" -gt 0 ] 2>/dev/null; then
        echo "> 告警事件: 无（另有 ${SEL_TOTAL} 条非告警历史事件，如开机传感器状态记录，无需处理）"
    else
        echo "> 告警事件: 无"
    fi
fi)

$(if [ -n "$BMC_CONSISTENCY" ]; then
    echo ""
    echo "### BMC 数据一致性校验（OS vs BMC）"
    echo "> OS 层采集 vs BMC 层交叉校验（只读既有日志，零新采集）；不一致 = 潜在刷 SN/换件/固件不匹配风险"
    echo ""
    echo "| 对比项 | OS 侧 | BMC 侧 | 结果 |"
    echo "|--------|-------|--------|------|"
    echo "$BMC_CONSISTENCY" | while IFS='|' read -r bitem bos bbmc bres; do
        [ -z "$bitem" ] && continue
        echo "| ${bitem} | ${bos} | ${bbmc} | ${bres} |"
    done
fi)

## 板载与外部接口
$(if [ -n "$BOARD_IFACE_MD" ] || [ -n "$BMC_IP" ]; then
    echo "| 类型 | 设备 | BDF | 说明 |"
    echo "|------|------|-----|------|"
    # ⚠️ 必须 printf '%s\n'：BOARD_IFACE_MD 由 $( ) 命令替换赋值，尾换行已被剥掉，
    #    用 %s 会让最后一行与下一行（BMC 管理口）黏成一行 → 表列数不一致
    printf '%s\n' "$BOARD_IFACE_MD"
    [ -n "$BMC_IP" ] && echo "| BMC 管理口 | 带外管理网口 | — | IP ${BMC_IP}${BMC_IP_SRC:+（${BMC_IP_SRC}）}${BMC_MAC:+ · MAC ${BMC_MAC}}（远程管理/KVM，不经操作系统）|"
    echo ""
    echo "> 仅列出 lspci/lsusb 可见的接口；机箱后面板的具体接口数量与形态（USB 口数、VGA 口位、串口）以厂商机箱规格为准"
    echo ""
fi)
$(if [ -n "$BOARD_USB_MD" ]; then
    echo "### USB 已接设备"
    echo "| 总线 | 设备 | VID:PID | 描述 |"
    echo "|------|------|---------|------|"
    printf '%s' "$BOARD_USB_MD"
    echo ""
fi)

## 风扇
| 项 | 值 |
|----|----|
| 数量 | $(if [ "${FAN_DATA_OK:-0}" -eq 1 ] 2>/dev/null; then echo "${FAN_COUNT_BREAKDOWN:-${FAN_COUNT:-0}}"; else echo "N/A（未取到数据）"; fi) |
| 转速 | ${FAN_SPEED:-N/A（该平台风扇转速未经标准 IPMI 传感器暴露，详见下方说明）} |
| CPU 温度（OS） | ${TEMP_SUMMARY_OS:-—}$(if [ -n "${TEMP_SUMMARY_OS:-}" ] && [ -z "${TEMP_SUMMARY:-}" ]; then echo ""; fi) |
| 温度（IPMI 传感器） | ${TEMP_SUMMARY:-—} |$(if [ -n "$FAN_DETAILS" ]; then echo "
| 数据来源 | ${FAN_SOURCE:-IPMI} |"; fi)
$(if [ -n "${FAN_REDUNDANCY:-}" ]; then echo "| 冗余 | ${FAN_REDUNDANCY} |"; fi)
$(if [ -n "$FAN_DETAILS" ]; then
    echo "### 散热风扇明细"
    echo "| # | 风扇 | 转速(RPM) | 状态 |"
    echo "|---|------|----------|------|"
    fan_seq=0
    echo "$FAN_DETAILS" | while IFS='|' read -r fname fval fstatus; do
        fan_seq=$((fan_seq+1))
        echo "| ${fan_seq} | ${fname} | ${fval} | ${fstatus} |"
    done
elif [ "${FAN_DATA_OK:-0}" -eq 0 ] 2>/dev/null; then
    echo "> ⚠️ 风扇数据**采集失败**（ipmitool 风扇传感器命令超时或不可读，非平台无风扇）——建议复核 BMC 响应速度，或手动执行 \`ipmitool sensor list | grep -i fan\` 确认"
elif [ "${FAN_COUNT:-0}" -eq 0 ] 2>/dev/null; then
    echo "> 已采集到传感器表但无风扇转速项（该平台风扇可能不经标准 IPMI 传感器暴露）"
fi)

## 电源 PSU
$(_pc="${PSU_COUNT_FINAL:-0}"; [ "${_pc:-0}" -gt 0 ] 2>/dev/null || _pc="${PSU_COUNT_DMI:-0}"; _ps="${PSU_SLOT_TOTAL:-0}"; _cfg=""
    if [ "${_pc:-0}" -gt 0 ] 2>/dev/null; then
        if [ "${_ps:-0}" -gt 0 ] 2>/dev/null; then
            if [ "$_pc" -eq "$_ps" ] 2>/dev/null; then _cfg="| 电源配置 | ${_pc} / ${_ps} 个槽位（全部在位） |"
            elif [ "$_pc" -gt "$_ps" ] 2>/dev/null; then _cfg="| 电源配置 | ${_pc} 颗在位（SMBIOS/FRU 实装；槽位字段只记 ${_ps} 个，来源不一致，建议现场核对） |"
            else _cfg="| 电源配置 | ${_pc} / ${_ps} 个槽位在位 |"; fi
        else _cfg="| 电源配置 | ${_pc} 颗（SMBIOS/FRU 实装） |"; fi
    fi
    _red=""; [ -n "${PSU_REDUNDANCY:-}" ] && _red="| 冗余状态 | ${PSU_REDUNDANCY} |"
    if [ -n "$_cfg$_red" ]; then printf '| 项 | 值 |
|----|----|
'; [ -n "$_cfg" ] && printf '%s
' "$_cfg"; [ -n "$_red" ] && printf '%s
' "$_red"; fi)

### 电源模块明细（PSU）
| # | 描述 | 型号 | 部件号 | 序列号 | 额定容量 | 当前功耗 |
|----|------|------|-----------|--------|-----------|--------|
$(if [ -n "$PSU_DETAILS" ]; then
    pseq=0; _pnomodel=0
    while IFS='|' read -r pdesc pmodel ppn psn pcap ppower; do
        [ -z "$pdesc" ] && continue
        pseq=$((pseq+1))
        pcap_d="${pcap:-}"; case "$pcap_d" in N/A|n/a|"") pcap_d="—" ;; esac
          ppwr_d="${ppower:-}"; case "$ppwr_d" in N/A|n/a|"") ppwr_d="—" ;; esac
          case "${pmodel:-}" in ""|N/A|n/a|—) _pnomodel=$((_pnomodel+1)) ;; esac
          printf '| %s | %s | %s | %s | %s | %s | %s |\n' "$pseq" "$pdesc" "$pmodel" "$ppn" "$psn" "$pcap_d" "$ppwr_d"
    done < <(printf '%s\n' "$PSU_DETAILS" | awk -F'|' '{n=$1; sub(/^PSU/,"",n); if(n=="")n=9999; printf "%06d\t%s\n", n, $0}' | sort -k1,1n | cut -f2-)   # v1.67.41：按 PSU 编号顺序渲染
    # v1.54.10：型号/部件号/序列号**整列皆空**时给出平台说明，避免看起来像采集失败。
    #   实测 NVIDIA DGX A100：BMC 只有 MID/IOEL/IOER/PDB/GB/M.2/SW 七段 FRU，**没有 PSU 独立 FRU 段**，
    #   容量（3315W）与实时功率均来自 IPMI 传感器（PSUx_PIN/PSUx_POUT）→ 三列必然为空。
    if [ "$pseq" -gt 0 ] && [ "$_pnomodel" -eq "$pseq" ]; then
        echo ""
        echo "> 该平台 PSU **无独立 FRU 记录**（型号/部件号/序列号不可得）；额定容量与实时功率取自 IPMI 传感器读数。"
    fi
else
    # v1.49.18：无 FRU/型号明细 ≠ 平台没有电源——IPMI 状态传感器可见在位颗数时如实区分
    if [ "${PSU_SENSOR_SEEN:-0}" -gt 0 ] 2>/dev/null; then
        echo "| — | N/A（未取到单电源 FRU/型号明细；但 IPMI PS*_Status 可见 ${PSU_SENSOR_SEEN} 颗电源在位，供电状态见下方说明） | — | — | — | — | — |"
    else
        echo "| — | N/A（无 PSU 数据：无电源 FRU 且电源传感器为空，可能采集时 BMC 传感器不可读） | — | — | — | — | — |"
    fi
fi)
$(
    # PSU 尾注（电源冗余/平台说明）；功耗读数移至下方独立表（v1.50.0）
    if [ "$PSU_REDUNDANT" != "N/A" ] || [ -n "$PSU_PLATFORM_NOTE" ]; then
        echo ""
    fi
    [ "$PSU_REDUNDANT" != "N/A" ] && echo "**电源冗余: ${PSU_REDUNDANT}**"
    # v1.50.0：在位/槽位对比——场地供电受限时可能不满配，如实标注供验收人核对，不做硬判定
    if [ -n "$PSU_SLOT_TOTAL" ]; then
        _pn=${PSU_SENSOR_SEEN:-0}
        [ "$_pn" -eq 0 ] 2>/dev/null && _pn=${PSU_COUNT_DMI:-0}
        # v1.61.2：三源冲突（SMBIOS/FRU 条数 ≠ IPMI 状态覆盖 ≠ 槽位字段）时不报「X / Y 在位」——
        #   实测一台机 8 颗实装、状态传感器只覆盖 2 颗、槽位字段记 7 个，原逻辑按传感器数写「2 / 7 在位」，
        #   与本段另一行「SMBIOS 确认 8 颗在位」自相矛盾。取 SMBIOS/FRU 条数为实装数，其余只作说明。
        _slot_conflict=0
        if [ "${PSU_COUNT_DMI:-0}" -gt 0 ] 2>/dev/null && [ "${PSU_COUNT_DMI}" -ne "${PSU_SENSOR_SEEN:-0}" ] 2>/dev/null; then
            _pn=${PSU_COUNT_DMI}
            if [ "${PSU_COUNT_DMI}" -gt "${PSU_SLOT_TOTAL}" ] 2>/dev/null; then
                printf '> ⚠️ 电源配置来源不一致：SMBIOS/FRU 实装 %s 颗；槽位字段记 %s 个、IPMI 状态覆盖 %s 颗——建议现场核对
' "$_pn" "$PSU_SLOT_TOTAL" "${PSU_SENSOR_SEEN:-0}"
                _slot_conflict=1
            fi
        fi
        if [ "$_slot_conflict" = "1" ]; then
            :    # 已输出冲突说明，跳过比值
        elif [ "$_pn" -gt 0 ] 2>/dev/null; then
            if [ "$_pn" -lt "$PSU_SLOT_TOTAL" ] 2>/dev/null; then
                :   # v1.67.29：配置行已移到段首汇总表
                printf '> ⚠️ 该机型共 %s 个电源槽位、当前 %s 个在位。若因场地供电限制（机柜单路/双路供电等）降配运行，请确认仍满足当前负载的冗余要求（N+1 / N+N），并在验收单备注\n' "$PSU_SLOT_TOTAL" "$_pn"
            else
                :   # v1.67.29：配置行已移到段首汇总表
            fi
        fi
    fi
    # v1.62.20：说明性注解（来源口径，如「型号/SN 取自 FRU，容量取自 SMBIOS」）不加 ⚠️ 图标——
    #   它不是在报问题，标成警告会让人以为电源有异常。
    if [ -n "$PSU_PLATFORM_NOTE" ]; then
        if [ "${PSU_PLATFORM_NOTE_LEVEL:-}" = "info" ]; then
            echo "> 注：${PSU_PLATFORM_NOTE}"
        else
            echo "> ⚠️ ${PSU_PLATFORM_NOTE}"
        fi
    fi
)
$(if [ -n "$PWR_TABLE_MD" ]; then
    echo ""
    echo "### 功耗读数"
    echo "| 来源 | 读数 | 口径 |"
    echo "|------|------|------|"
    printf '%s' "$PWR_TABLE_MD"
    echo ""
    [ -n "${PSU_PIN_WARN:-}" ] && echo "> ⚠️ ${PSU_PIN_WARN}"
    echo "> 各读数口径与时间基准不同（PSU 输入合计 / BMC DCMI 瞬时与窗口统计 / CPU 内部计数器），仅作对照参考，不互相印证；逐颗 PSU 实时功率见上表"
fi)

$(if [ -n "$PWR_ENERGY" ]; then   # v1.67.29：无累计能耗传感器时不再单列台账段——
    #   原实现把「当前/最小/最大/平均」四个数字与「功耗读数」段重复了一遍
    echo ""
    echo "## 能耗台账"
    echo "| 项 | 值 |"
    echo "|----|----|"
    [ -n "$PWR_CUR" ] && echo "| 当前功耗 | ${PWR_CUR} |"
    [ -n "$PWR_MIN" ] && echo "| 采样最小 | ${PWR_MIN} |"
    [ -n "$PWR_MAX" ] && echo "| 采样最大 | ${PWR_MAX} |"
    [ -n "$PWR_AVG" ] && echo "| 采样平均 | ${PWR_AVG} |"
    [ -n "$PWR_ENERGY" ] && echo "| 累计能耗 | ${PWR_ENERGY}${PWR_ENERGY_SRC:+（${PWR_ENERGY_SRC}）} |"
    [ -n "$PWR_NOTE" ] && echo ""
    [ -n "$PWR_NOTE" ] && echo "> ${PWR_NOTE}"
fi)

$(if [ "${FW_COMPLIANCE_ACTIVE:-0}" -eq 1 ] 2>/dev/null; then
    # v1.53.43：**恢复"未启用不显示"**——固件合规段只在「已配置推荐版本基线」时输出
    #   （v1.48.25 原行为）。v1.53.38 曾改成"有清单就显示"，结果未录基线的机器每人一份
    #   「未知（无基线）」表，属噪音。现在：① 无基线 → 整段不显示（数据仍在
    #   firmware/fw_versions.log 与 JSON 里可查）② 有基线 → 正常出合规表。
    #   位置也移到「能耗台账」之后、「健康检查」之前（与报告阅读顺序一致）。
    echo ""
    echo "## 固件合规"
    echo "> 对照 conf/fw_required.txt（厂商推荐版本基线）逐项判定；无基线条目判未知（仅记录）"
    echo ""
    echo "| 组件 | 设备 | 当前版本 | 推荐版本 | 状态 | 说明 |"
    echo "|------|------|---------|---------|------|------|"
    echo "$FW_COMPLIANCE_DETAILS" | while IFS='|' read -r fc fd fcur fbase fst fnote; do
        [ -z "$fc" ] && continue
        case "$fst" in
            合规) fst_disp="✅ 合规" ;;
            落后) fst_disp="⚠️ 落后" ;;
            较新) fst_disp="✅ 较新" ;;
            未知) fst_disp="— 未知（无基线）" ;;
            *)    fst_disp="$fst" ;;
        esac
        echo "| ${fc} | ${fd} | ${fcur} | ${fbase} | ${fst_disp} | ${fnote:-} |"
    done
    [ -n "$FW_SUMMARY" ] && echo ""
    [ -n "$FW_SUMMARY" ] && echo "> ${FW_SUMMARY}"
fi)


## 健康检查
| 项 | 状态 |
|----|------|
$(
    # v1.54.32：内存 ECC（EDAC）——原来 MEM_EDAC 解析了却"报告不输出"，
    #   而内存可纠正错误积累是内存条劣化最早的信号。平台未暴露计数时不显示本行。
    if [ -n "${MEM_EDAC:-}" ] && [ "${MEM_EDAC}" != "N/A" ]; then
        _ce=$(printf '%s' "$MEM_EDAC" | sed -n 's/.*CE:\([0-9]*\).*/\1/p')
        _ue=$(printf '%s' "$MEM_EDAC" | sed -n 's/.*UE:\([0-9]*\).*/\1/p')
        if [ "${_ue:-0}" -gt 0 ] 2>/dev/null; then
            echo "| ❌ 内存 ECC | 不可纠正 ${_ue} / 可纠正 ${_ce:-0}（EDAC 内存控制器计数，UE>0 需立即处理） |"
        elif [ "${_ce:-0}" -gt 0 ] 2>/dev/null; then
            echo "| ⚠️ 内存 ECC | 可纠正 ${_ce} / 不可纠正 0（EDAC）；建议复查该内存条 |"
        else
            echo "| 内存 ECC | ✓ 无错误（EDAC CE 0 / UE 0） |"
        fi
    fi
    if [ "$GPU_COUNT" -eq 0 ]; then
        if [ "${GPU_MODULE_STATE:-present}" = "unknown" ] 2>/dev/null && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
            echo "| GPU PCIe 链路 | N/A（未识别到 GPU 模组——${GPU_MODULE_REASON}；需复采确认） |"
        elif [ "$HEAD_NODE" -eq 1 ]; then
            echo "| GPU PCIe 链路 | N/A（未识别到 GPU 模组——PCI 未枚举到加速卡） |"
        else
            echo "| GPU PCIe 链路 | N/A（无 GPU） |"
        fi
    else
        echo "| GPU PCIe 链路 | ${GPU_DEGRADED:-✓ 全部正常} |"
    fi
    if [ "${NVLINK_HEALTH:-N/A}" != "N/A" ]; then
        echo "| NVLink | ${NVLINK_HEALTH}${NVLINK_CRC:+ (存在CRC错误)} |"
    fi
    if [ -n "${GPU_PLATFORM:-}" ] && [ "$GPU_PLATFORM" != "nvidia" ] && [ "$GPU_PLATFORM" != "mixed" ] && [ "$GPU_PLATFORM" != "none" ]; then
        # v1.53.34：非 NVIDIA 平台（AMD/昇腾/国产）**不输出 DCGM 行**——DCGM 是 NVIDIA 工具，
        #   在这类机器上写 N/A 也是噪音；旧采集里 DCGM_SUMMARY 还可能写着「无 GPU/无测试实体」，
        #   在 8×MI300X 上自相矛盾（GPU 明明 8 张），客户会当成诊断失败。
        :
    elif [ -n "$DCGM_SUMMARY" ] && [ "$DCGM_SUMMARY" != "N/A" ]; then
        echo "| DCGM 诊断 | ${DCGM_SUMMARY} |"
    elif [ "${GPU_MODULE_STATE:-present}" = "unknown" ] 2>/dev/null && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
        echo "| DCGM 诊断 | N/A（未识别到 GPU 模组；需复采确认） |"
    elif [ "$HEAD_NODE" -eq 1 ]; then
        echo "| DCGM 诊断 | N/A（未识别到 GPU 模组——PCI 未枚举到加速卡） |"
    fi
    if [ -n "$DCGM_NOTICE" ]; then
        echo "| ⚠️ DCGM | ${DCGM_NOTICE} |"
    fi
    # ─── v1.48.90：新增健康项（XID / MCE / IB 误码 / NVMe 错误 / RAID 缓存电池）───
    # 集中放在健康检查段：这五类都是「曾经出过事」的直接证据，客户/供应商谈判时最先看这里。
    if [ -n "${GPU_XID:-}" ]; then
        # v1.55.1：这一行在报告末尾「健康检查」段，同样压短 + 按分档图标
        _xl3=$(xid_level "${GPU_XID_CODES:-}")
        echo "| $([ "$_xl3" = "info" ] && echo "ℹ️" || echo "⚠️") GPU XID | XID ${GPU_XID_CODES:-?} × ${GPU_XID_TOTAL:-?} 条（${GPU_XID_DEVS:-?} 张卡）→ 处置见 GPU 段 |"
    fi
    if [ -n "${MCE_HITS:-}" ]; then
        echo "| ⚠️ CPU MCE | 检出 ${MCE_COUNT} 条机器检查异常（来源: ${MCE_SRC}） |"
    fi
    # v1.53.37：PCIe AER 可纠正/不可纠正错误（仅在检出时出这一行——不改变无故障机的行数）
    #   「GPU PCIe 链路」只判协商速率/宽度，看不到 AER 计数，单看那一行会漏掉持续纠错的链路。
    if [ "${PCIE_AER_UNCORR:-0}" -gt 0 ] 2>/dev/null; then
        echo "| ❌ PCIe AER | **不可纠正 ${PCIE_AER_UNCORR} 处**、可纠正 ${PCIE_AER_CORR} 处（来源: ${PCIE_AER_SRC}；主要 BDF: ${PCIE_AER_BDFS}） |"
    elif [ "${PCIE_AER_CORR:-0}" -gt 0 ] 2>/dev/null; then
        echo "| ⚠️ PCIe AER | 可纠正错误 ${PCIE_AER_CORR} 处（来源: ${PCIE_AER_SRC}；主要 BDF: ${PCIE_AER_BDFS}）——链路在持续纠错，见下方处置建议 |"
    fi
    if [ -n "${IB_PERF_NONZERO:-}" ]; then
        echo "| ⚠️ IB 链路误码 | ${IB_PERF_NONZERO} |"
    else
        case "${IB_COUNT:-0}" in
            ''|0) ;;
            # v1.51.1：**文件存在 ≠ 取到数据**——perfquery 失败时日志里只有 ibwarn/超时行，
            #   旧实现据此断言「✓ 性能计数器全部为 0」是**假 PASS**（链路未起/参数错都落到这里）。
            #   先确认真有计数器行，再有条件地报「全部为 0」；否则如实报未取到。
            *)
                _pqf="${NET_DIR:-}/perfquery.log"
                if [ -f "$_pqf" ]; then
                    if grep -qE 'Counter' "$_pqf" 2>/dev/null; then
                        echo "| IB 链路误码 | ✓ 性能计数器全部为 0 |"
                    else
                        # v1.62.0：**按原因分流**文案——原实现一律写「IB 口未加入子网（LID=65535），链路未起」，
                        #   但实测 12 台 Dell XE9680 的 Mellanox 口全部工作在**以太模式**（mlxconfig 12 口 ETH / 0 口 IB），
                        #   压根没有 IB 链路，写「未加入子网」既非事实也会让客户去查子网管理器。
                        #   三态：① 固件显示无 IB 口（全 ETH）② perfquery 读取失败（超时/无 SM）③ IB 口无活动链路。
                        _ib_why=""
                        if [ -n "${NIC_LT_IB:-}" ] && [ "${NIC_LT_IB:-0}" -eq 0 ] 2>/dev/null; then
                            _ib_why="Mellanox 网卡工作在以太模式（固件 mlxconfig：${NIC_LINKTYPE_SUMMARY:-N/A}），无 IB 链路性能计数器"
                        elif grep -qiE 'timed out|failed|iberror|ibwarn' "$_pqf" 2>/dev/null; then
                            _ib_err=$(grep -viE '^#' "$_pqf" 2>/dev/null | grep -oiE 'Connection timed out|iberror: failed[^,]*|mad_rpc[^;]*' | head -1)
                            _ib_why="perfquery 读计数器失败（${_ib_err:-超时}）——链路未起或无子网管理器（SM）"
                        elif [ "${IB_ACTIVE:-0}" -eq 0 ] 2>/dev/null; then
                            _ib_why="IB 口无活动链路（${IB_COUNT:-?} 个 CA，Active 0），性能计数器不可读"
                        else
                            _ib_why="未取到端口计数器（perfquery 无有效输出）"
                        fi
                        echo "| IB 链路误码 | N/A（${_ib_why}） |"
                    fi
                fi
                ;;
        esac
    fi
    # v1.48.96：NVMe 错误按 status_field 分类呈现——
    #   介质类（Write Fault/Unrecovered Read/Data Protection…）与掉电类（Unsafe Shutdown）
    #   才报 ⚠️；纯命令类（Invalid Field/Opcode/Namespace，主机侧命令不兼容）作提示，
    #   因为它**不是盘故障**（实测 opcode=0、lba 全 F，无任何读写失败）。
    if [ "${NVME_ERR_MEDIA:-0}" -gt 0 ] 2>/dev/null; then
        echo "| ⚠️ NVMe 介质错误 | ${NVME_ERR_MEDIA_D}（介质/盘自身类错误，建议复查该盘） |"
    fi
    if [ "${NVME_ERR_SHUTDOWN:-0}" -gt 0 ] 2>/dev/null; then
        echo "| ⚠️ NVMe 非正常掉电 | ${NVME_ERR_SHUTDOWN_D}（Unsafe Shutdown，建议排查供电/拔盘历史） |"
    fi
    if [ "${NVME_ERR_CMD:-0}" -gt 0 ] 2>/dev/null; then
        echo "| NVMe 命令兼容性 | ${NVME_ERR_CMD_D} Invalid Field（主机侧命令参数不被固件支持，非介质故障） |"
    fi
    if [ -n "${RAID_BBU_SUMMARY:-}" ]; then
        if [ "${RAID_BBU_WARN:-0}" -eq 1 ] 2>/dev/null; then
            echo "| ⚠️ RAID 缓存电池 | ${RAID_BBU_SUMMARY}（异常——与写缓存策略同看） |"
        else
            echo "| RAID 缓存电池 | ${RAID_BBU_SUMMARY} |"
        fi
    fi
    if [ "${GPUFW_ACTIVE:-0}" -eq 1 ] 2>/dev/null && [ -n "${GPUFW_DETAIL:-}" ]; then
        case "${GPUFW_VERDICT:-}" in
            WARN) echo "| ⚠️ 固件一致性 | ${GPUFW_DETAIL} |" ;;
            INFO) echo "| ℹ️ 固件一致性 | ${GPUFW_DETAIL} |" ;;
            *)    echo "| 固件一致性 | ${GPUFW_DETAIL} |" ;;
        esac
    fi
    if [ -n "${RAID_CACHE_POLICY:-}" ]; then
        echo "| RAID 写缓存策略 | ${RAID_CACHE_POLICY} |"
    fi
    if [ "${GPUFW_VER_MISMATCH:-0}" = "1" ] 2>/dev/null; then
        echo "| ⚠️ 驱动/FM 版本 | 驱动与 fabricmanager 主次版本不同：可能导致 NVSwitch SXid 10001 / post init 失败；若确认是配套安装，请排查残留旧进程/旧二进制后重启复查 |"
    fi
    if [ -n "${PSU_REDUNDANCY:-}" ]; then echo "| 电源状态 | ${PSU_REDUNDANCY} |";     elif [ "${PSU_COUNT_DMI:-0}" -gt 0 ] 2>/dev/null || [ -n "${PSU_DETAILS:-}" ]; then         _psu_n=$(printf '%s
' "${PSU_DETAILS:-}" | grep -c .);         echo "| 电源状态 | ${_psu_n:-0} 颗在位（该平台无冗余状态传感器） |"; fi
    if [ "${FAN_COUNT:-0}" -gt 0 ] 2>/dev/null; then echo "| 风扇 | ${FAN_COUNT} 个（${FAN_SPEED:-转速 N/A}${FAN_SOURCE:+，数据源 ${FAN_SOURCE}}）${FAN_REDUNDANCY:+；冗余 ${FAN_REDUNDANCY}} |"; elif [ "${FAN_DATA_OK:-1}" = "0" ]; then echo "| 风扇 | N/A（未取到数据，需复核 BMC 响应） |"; fi
)
$(printf '%s\n
' "| SEL PCIe 错误 | ${SEL_PCIE_ERR:-0} 条${SEL_PCIE_ERR_NOTE:-} |"; if [ "${SYS_DISK_EXT:-0}" -eq 1 ] 2>/dev/null; then printf '| 启动介质 | 系统运行在外置介质（%s）——流动测试盘/临时装机常见做法，非故障；长期交付建议迁至内置盘（性能与可靠性更稳） |
' "${SYS_DISK_DISP:-$SYS_DISK}"; fi)

$(if [ "${GPUFW_ACTIVE:-0}" -eq 1 ] 2>/dev/null; then
    echo ""
    echo "> 固件明细（GPU / NVSwitch / PEX / 底板组件）见文末附录「深度固件」。"
fi)
$(if [ -n "$TEST_DETAILS" ]; then
    echo ""
    echo "## 压测归档"
    echo "> 压测目录: ${TEST_DIR_LABEL}（test/ 压测脚本落盘，report 只读解析，不重跑）"
    echo ""
    echo "| 测试项 | 结果 | 耗时 | 详情文件 |"
    echo "|--------|------|------|-----------|"
    echo "$TEST_DETAILS" | while IFS='|' read -r tname tstatus telapsed tfile; do
        [ -z "$tname" ] && continue
        case "$tstatus" in
            通过) tst_disp="✅ 通过" ;;
            异常*) tst_disp="❌ ${tstatus}" ;;
            工具缺失) tst_disp="— 工具缺失" ;;
            *) tst_disp="$tstatus" ;;
        esac
        echo "| ${tname} | ${tst_disp} | ${telapsed}s | ${tfile} |"
    done
fi)

$(if [ -n "$FLD_SUMMARY" ]; then
    echo ""
    echo "## FLD 诊断参考"
    echo "> 目录: ${FLD_DIR_LABEL} · ${FLD_SUMMARY}"
    _fld_res=""
    case "$FLD_RESULT" in
        PASS) _fld_res="✅ PASS" ;;
        FAIL) _fld_res="❌ FAIL" ;;
        *)    _fld_res="${FLD_RESULT:-N/A}" ;;
    esac
    echo "> **最终结果: ${_fld_res}**"
    echo ""
    echo "| 测试项 | 结果 | 组件数 |"
    echo "|--------|------|--------|"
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
        echo "| ${fvid} | ${fst} | ${fcnt} |"
    done
    # 非 OK 明细（FAIL/跳过 逐组件列出，PASS 行不展开）
    if printf '%s\n' "$FLD_DETAILS" | grep -vqE '\|OK'; then
        echo ""
        echo "### 非通过项明细"
        echo "| 测试项 | 组件 | 结果 | 说明 |"
        echo "|--------|------|------|-----------|"
        printf '%s\n' "$FLD_DETAILS" | while IFS='|' read -r fvid fcomp fres fnote; do
            [ -z "$fvid" ] && continue
            case "$fres" in
                OK*) continue ;;
                *skip*) fdisp="— 跳过" ;;
                *) fdisp="❌ ${fres}" ;;
            esac
            echo "| ${fvid} | ${fcomp} | ${fdisp} | ${fnote} |"
        done
    fi
fi)

$(if [ -n "$BASELINE_COMPARE" ]; then
    echo ""
    echo "## 基线对比"
    echo "> ${BASELINE_COMPARE_NOTE}"
    echo ""
    echo "| 项 | 状态 | 当前 | 基线 |"
    echo "|----|------|------|-----------|"
    echo "$BASELINE_COMPARE" | while IFS='|' read -r bitem bst bcur bbase; do
        [ -z "$bitem" ] && continue
        case "$bst" in
            变化|新增) bst_disp="⚠️ ${bst}" ;;
            移除) bst_disp="❌ ${bst}" ;;
            *) bst_disp="$bst" ;;
        esac
        echo "| ${bitem} | ${bst_disp} | ${bcur} | ${bbase} |"
    done
fi)

---
## PCIe 链路明细（附录）
$(if [ "$PCIE_LINKS_TOTAL" -gt 0 ] 2>/dev/null && [ -n "$PCIE_LINK_TABLE" ]; then
    echo "> 全量 ${PCIE_LINKS_TOTAL} 条链路逐条状态（交付核对扩展板卡通路/模组接口用；异常行见「PCIe 拓扑与链路」摘要）"
    echo ""
    echo "| BDF | 设备 | LnkCap | LnkSta | 判定 |"
    echo "|-----|------|--------|--------|------|"
    printf '%s\n' "$PCIE_LINK_TABLE" | while IFS='|' read -r lbdf ldesc lcap lsta lverdict; do
        [ -z "$lbdf" ] && continue
        echo "| ${lbdf} | ${ldesc} | ${lcap} | ${lsta} | ${lverdict} |"
    done
    echo ""
else
    echo "| 数据 | N/A（旧采集无 pcie_full 全量日志） |"
fi)

$(if [ "${GPUFW_ACTIVE:-0}" -eq 1 ] 2>/dev/null; then
    _fw_title="HGX 固件（HMC，附录）"
    [ "${GPUFW_NVFLASH:-0}" = "1" ] && _fw_title="深度固件（nvflash，附录）"
    _hgx_src_txt="Redfish FirmwareInventory"
    [ "${HGX_FW_SRC_AMI:-0}" = "1" ] && _hgx_src_txt="BMC 私有 Web API /api/host_inventory/deltanext_fw_info，数据源为 HMC"
echo ""
echo "---"
echo "## ${_fw_title}"
echo ""
if [ "${GPUFW_NVFLASH:-0}" = "1" ]; then
    echo ""
    echo "> 以下为 nvflash 深度采集明细（VBIOS / InfoROM / 构建日期 / NVSwitch / PEX）"
    echo ""
    # 注意：这里不能出现反引号——双引号内的反引号会被 bash 当命令替换执行（实测把整段 nvidia-smi 输出塞进了说明行）
    echo "> 采集时开启深度模式（停 GPU 服务后由 nvflash 直接读 ROM）：这部分版本 nvidia-smi 读不到，含 NVSwitch 与 PEX 交换机固件。"
    echo ""
    echo "> 与 BMC 固件清单的关系：VBIOS 与 NVSwitch 固件 Redfish 也能给出；nvflash 补齐 InfoROM 版本与构建日期（BMC 不提供）。"
    echo ""
fi
    if [ -n "${GPUFW_DEV_ROWS:-}" ]; then
        echo "### GPU 固件"
        echo ""
        echo "| # | BDF | VBIOS | InfoROM | 构建日期 |"
        echo "|---|-----|-------|---------|----------|"
        printf '%s' "$GPUFW_DEV_ROWS"
        echo ""
    fi
    if [ -n "${GPUFW_NS_ROWS:-}" ]; then
        echo "### NVSwitch 固件"
        echo ""
        echo "| # | BDF | 固件版本 | InfoROM | 构建日期 |"
        echo "|---|-----|---------|---------|----------|"
        printf '%s' "$GPUFW_NS_ROWS"
        echo ""
    elif [ -n "${NVS_REDFISH_ROWS:-}" ]; then
        # v1.66.12：集成式平台（B200/B300）主机侧无 NVSwitch PCI 设备，固件从 HMC Redfish 取
        echo "### NVSwitch 固件（HMC）"
        echo ""
        echo "| 组件 | 固件版本 |"
        echo "|------|---------|"
        printf '%s\n' "$NVS_REDFISH_ROWS"
        echo ""
        echo "> 本机主机侧无独立 NVSwitch PCI 设备（集成式平台），版本取自 HMC 的固件清单（${_hgx_src_txt}）。"
        echo ""
    fi
    if [ -n "${HGFW_ROWS:-}" ]; then
        # v1.66.13：HMC/Redfish 的 HGX 底板组件固件（HMC/SMA/FPGA/CPLD/ConnectX/ERoT 等）
        echo "### HGX 底板组件固件（HMC）"
        echo ""
        echo "| 组件 | 固件版本 |"
        echo "|------|---------|"
        printf '%s\n' "$HGFW_ROWS"
        echo ""
        echo "> 数据来源：HMC 固件清单（${_hgx_src_txt}）。这些部件不在主机 PCIe 上，主机侧工具取不到；"
        if [ "${GPUFW_NVFLASH:-0}" = "1" ]; then
            echo "> NVSwitch 见上表，GPU VBIOS 以上表 nvflash 结果为准。"
        else
            echo "> GPU VBIOS 见 GPU 明细表的 VBIOS 列。"
        fi
        echo ""
    fi
    if [ -n "${GPUFW_PEX_ROWS:-}" ]; then
        echo "### PEX 交换机固件"
        echo ""
        echo "| # | BDF | 型号 | 固件版本 |"
        echo "|---|-----|------|---------|"
        printf '%s' "$GPUFW_PEX_ROWS"
        echo ""
    fi
    if [ -n "${GPUFW_DETAIL:-}" ]; then
        case "${GPUFW_VERDICT:-}" in
            WARN) echo "> ⚠️ ${GPUFW_DETAIL}（验收清单中并入「GPU VBIOS 版本一致」项呈现，不重复计数）" ;;
            INFO) echo "> ℹ️ ${GPUFW_DETAIL}" ;;
            *)    echo "> ✅ ${GPUFW_DETAIL}" ;;
        esac
    fi
fi)

## 术语说明

| 术语 | 说明 |
|------|------|
$(glossary_md)
$(if [ -n "$NIC_MLX" ]; then
    echo ""
    echo "### 网卡型号对照表"
    echo ""
    echo "| MT 编号 | 型号 |"
    echo "|---------|------|"
    echo "| MT4131 | ConnectX-8 |"
    echo "| MT4129 / MT2910 / MT4125 | ConnectX-7 |"
    echo "| MT4124 | ConnectX-6 Lx |"
    echo "| MT4123 | ConnectX-6 Dx |"
    echo "| MT4121 / MT4122 | ConnectX-6 |"
    echo "| MT2892 / MT2893 | ConnectX-5 |"
    echo "| MT2884 / MT2883 | ConnectX-4 |"
    echo ""
    echo "> ConnectX-9 / BlueField-4（NVIDIA Rubin 平台配套，SuperNIC 达 1.6 Tb/s RoCE）已发布，其 MT 编号待厂商资料确认后补入——未确认前不猜编号，避免误标"
fi)
---
*由 HwScope ${REPORT_VERSION:-unknown} 报告生成器生成（数据采集版本: ${VERSION:-unknown}）*

> 数据来源：只读解析采集日志（不重新采集）；"额定"为硬件规格，检测值为采集时刻实际状态；明细见 output/&lt;SN&gt;/&lt;模块&gt;/。
EOF
    echo -e "${GREEN}[REPORT] MD: ${f}${NC}"
}
