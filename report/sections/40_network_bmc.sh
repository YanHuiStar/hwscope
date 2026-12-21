#!/bin/bash
# =============================================================================
# HwScope - 变量解析：网络 IB/线缆 + BMC + SEL + 线缆配对
# report/sections/40_network_bmc.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
# ─── 网络 ───
NET_DIR="${OUT}/network"
load_manifest "${NET_DIR}" ibstat "ibstat.log"
load_manifest "${NET_DIR}" ibdev2netdev "ibdev2netdev.log"
load_manifest "${NET_DIR}" nic_inventory "nic_inventory.csv"
load_manifest "${NET_DIR}" mst_notice "mst_notice.log"
# MST 未启动提示（Mellanox SN 兜底说明）
MST_NOTICE=""
[ -f "${mst_notice}" ] && MST_NOTICE=$(grep -v "^#" "${mst_notice}" | head -1)
# IB 设备口径（v1.44.0）：ibstat CA 含以太模式 CA（如 CX5 双口以太也被枚举为 CA，State: Down 属正常）
# ——真 IB 设备按 ibdev2netdev 映射到 ibp*/ibs* 接口的 CA 计数；无映射数据回退 ibstat CA 总数（旧口径）
IB_CA_LIST=""
if [ -f "${ibdev2netdev}" ]; then
    IB_CA_LIST=$(grep -v "^#" "${ibdev2netdev}" 2>/dev/null | awk '$5 ~ /^ibp[0-9]|^ibs/ {print $1}' | sort -u | tr '\n' ',' | sed 's/,$//')
fi
if [ -n "$IB_CA_LIST" ]; then
    _ib_stats=$(awk -v cas="${IB_CA_LIST}" '
        BEGIN { n=split(cas, arr, ","); for (i=1; i<=n; i++) want[arr[i]]=1 }
        /^CA / { ca=substr($2, 2, length($2)-2); inib=(ca in want); if (inib) total++; next }
        inib && /State: Active/{active++}
        # v1.48.58：补 Initializing（IB 链路协商中，既非 Active 也非 Down）——此前漏计导致
        # "Active N / Down 0" 摘要与实际不符（其余口状态消失，易误读为仅 N 口有问题）
        inib && /State: Initializing/{init++}
        inib && /State: Down/{down++}
        END { printf "%d %d %d %d", total+0, active+0, init+0, down+0 }
    ' "${ibstat}" 2>/dev/null)
    read -r IB_COUNT IB_ACTIVE IB_INITIALIZING IB_LINK_DOWN < <(printf '%s\n' "${_ib_stats:-0 0 0 0}")
    # 未插线缆统计同样限定 IB CA（CX5 以太口 mlxlink "unplugged" 不算 IB 线缆缺失）
    # 排除 *_module.log / *_counters.log（同前缀的伴随文件，非链路主输出）
    IB_UNPLUGGED=$(for f in "${NET_DIR}"/mlxlink_mlx5_*.log; do
        [ -f "$f" ] || continue
        case "$f" in *_module.log|*_counters.log) continue;; esac
        _ca=$(basename "$f" .log | sed 's/^mlxlink_//')
        echo ",${IB_CA_LIST}," | grep -q ",${_ca}," || continue
        grep -c "Cable is unplugged" "$f" 2>/dev/null
    done | awk '{s+=$1} END{print s+0}')
else
    IB_COUNT=$(grep -c "^CA '" "${ibstat}" 2>/dev/null)
    # v1.50.2：只统计「IB 模式且 Active」的端口。旧实现直接数 "State: Active"，
    #   把以太模式的 RDMA 口也算成 IB 活动口——实测 CX8/CX6 跑 ETH 的机器被报成
    #   「IB 活动口 4 (100 Gb/s ×4)」，而 ibstat 里这些口是 Link layer: Ethernet。
    #   判据用 ibstat 自带的 Link layer 字段（per-port、驱动当前状态、不依赖 mlxconfig 查询成功）。
    IB_ACTIVE=$(awk '
        /State:/{ st=$2 }
        /Link layer:/{ if (st == "Active" && $3 == "InfiniBand") n++ }
        END{ print n+0 }' "${ibstat}" 2>/dev/null)
    # 以太模式口数（同一判据；报告用于说明「为何活动口少于设备数」）
    IB_ETH_MODE_PORTS_CNT=$(awk '
        /Link layer:/{ if ($3 == "Ethernet") n++ }
        END{ print n+0 }' "${ibstat}" 2>/dev/null)
    # v1.48.58：Initializing 单独计数（见上）
    IB_INITIALIZING=$(grep -c "State: Initializing" "${ibstat}" 2>/dev/null)
    # Link 状态统计：Down（未连）+ 未插线缆（mlxlink Recommendation，排除 module/counters 文件）
    IB_LINK_DOWN=$(grep -c "State: Down" "${ibstat}" 2>/dev/null)
    IB_UNPLUGGED=$(for f in "${NET_DIR}"/mlxlink_mlx5_*.log; do [ -f "$f" ] || continue; case "$f" in *_module.log|*_counters.log) continue;; esac; grep -c "Cable is unplugged" "$f" 2>/dev/null; done | awk '{s+=$1} END{print s+0}')
fi
# v1.48.58：Initializing=0 时留空——报告行按需显示（避免 "Initializing 0" 占位）
[ "${IB_INITIALIZING:-0}" -eq 0 ] 2>/dev/null && IB_INITIALIZING=""
# 活动口的速率分布（如 "100 Gb/s ×4"；无活动口显示 Down）
IB_ACTIVE_SPEED=""
if [ "${IB_ACTIVE:-0}" -gt 0 ] 2>/dev/null; then
        # v1.50.2：与 IB_ACTIVE 同源（只取 IB 模式端口），避免「计数 4 却列出 12 个速率」
    IB_ACTIVE_SPEED=$(awk '
        /State:/{ st=$2 }
        /Rate:/{ rt=$2 }
        /Link layer:/{ if (st == "Active" && $3 == "InfiniBand") cnt[rt]++ }
        END{
            n=0; for (r in cnt) key[++n]=r+0
            for (i=1;i<=n;i++) for (j=i+1;j<=n;j++) if (key[j]<key[i]) { x=key[i]; key[i]=key[j]; key[j]=x }
            for (i=1;i<=n;i++) printf "%s Gb/s ×%d ", key[i], cnt[key[i]]
        }' "${ibstat}" 2>/dev/null | sed 's/ $//')
fi
    # v1.50.2：同上，只取 IB 模式端口的最高速率
    IB_SPEED=$(awk '
        /Rate:/{ rt=$2 }
        /Link layer:/{ if ($3 == "InfiniBand" && rt+0 > mx) mx = rt+0 }
        END{ if (mx > 0) print mx }' "${ibstat}" 2>/dev/null)
[ -n "$IB_SPEED" ] && IB_SPEED="${IB_SPEED} Gb/s"

# ─── IB 链路性能计数器（perfquery，v1.48.90）───
# 为什么必需：ibstat/ibstatus 只给链路状态与速率，**看不见误码**——「ACTIVE 400Gb」也可能是
#   在坏线缆/脏光模块上反复纠错才达成的。只有性能计数器能反映真实链路质量。
# 关注计数（非零即需留意，持续增长 = 线缆/光模块/交换机端口问题）：
#   SymbolErrorCounter 符号错误 / LinkDownedCounter 链路掉线次数 /
#   PortRcvErrors 接收错误 / PortXmitDiscards 发送丢弃 /
#   LocalLinkIntegrityErrors 本地链路完整性 / PortRcvRemotePhysicalErrors 对端物理错误。
# perfquery -x 每项形如 "SymbolErrorCounter:................0"，按冒号与点切分取末段数值。
IB_PERF_NONZERO=""; IB_PERF_COUNT=0
if [ -f "${NET_DIR}/perfquery.log" ]; then
    IB_PERF_NONZERO=$(grep -vE "^#|^$" "${NET_DIR}/perfquery.log" 2>/dev/null \
        | awk -F'[:.]+' '
            { k=$1; gsub(/[^A-Za-z]/,"",k)
              v=$NF; gsub(/[^0-9]/,"",v)
              if (k == "SymbolErrorCounter" || k == "LinkDownedCounter" || k == "PortRcvErrors" \
                  || k == "PortXmitDiscards" || k == "LocalLinkIntegrityErrors" \
                  || k == "PortRcvRemotePhysicalErrors" || k == "PortRcvSwitchRelayErrors") {
                  seen[k] += v
              } }
            END { for (x in seen) if (seen[x] + 0 > 0) printf "%s=%d ", x, seen[x] }
        ')
    IB_PERF_COUNT=$(printf '%s' "$IB_PERF_NONZERO" | grep -o '=' | wc -l)
fi

# 额定速率（卡能力，无需接线）：解析 mlxlink Enabled Link Speed 位图，取最大速率族
# Mellanox 位图: bit0=SDR(10G) bit1=DDR(20G) bit2=QDR(40G) bit3=FDR10(40G) bit4=FDR(56G)
#                bit5=EDR(100G) bit6=HDR(200G) bit7=NDR(400G) bit8=XDR(800G) bit9=GDR(1600G)
IB_NOMINAL="N/A"; IB_NOMINAL_BREAKDOWN=""
_NOMINAL_SPEEDS=()
# 只统计 IB HCA 口（ibdev2netdev 映射 hca → ibp* 接口；CX5 以太的 mlxlink Enabled Link Speed 宣传 NDR 位，
# 混入会误判 400G NDR——v1.43.10 实测：mlx5_2/3=CX5 以太 0xf8f1f0d3 vs IB CX6 0x75）
_IB_HCAS=""
if [ -f "${NET_DIR}/ibdev2netdev.log" ]; then
    _IB_HCAS=$(grep -E "port 1.*==> ib" "${NET_DIR}/ibdev2netdev.log" 2>/dev/null | awk '{print $1}')
fi
for f in "${NET_DIR}"/mlxlink_mlx5_*.log; do
    [ -f "$f" ] || continue
    case "$f" in *_module.log|*_counters.log) continue;; esac
    _dev=$(basename "$f" | sed 's/mlxlink_//; s/\.log//')
    if [ -n "$_IB_HCAS" ] && ! echo "$_IB_HCAS" | grep -qw "$_dev"; then continue; fi
    _hex=$(grep -m1 "Enabled Link Speed" "$f" 2>/dev/null | grep -oE "0x[0-9a-fA-F]+" | head -1)
    [ -z "$_hex" ] && continue
    # v1.67.41：额定速率——mlxlink 该行带 ANSI 色码，速率列表是「400G_4X,200G_2X,…」这种数值形态
    #   （不含 NDR/HDR 字样），而位掩码在以太模式下会误判（0x00013ff2 取低 10 位 → bit9 → 「1600G (GDR)」，
    #   实际硬件为 400G）。改为：剥色码 → 取该行所有 <N>G_ 数值 → 最大一个映射代际。
    _ext=$(grep -m1 "Enabled Link Speed" "$f" 2>/dev/null \
           | sed 's/\x1b\[[0-9;]*m//g' | grep -oE '[0-9]+G_' | tr -d 'G_' | sort -n | tail -1)
    case "${_ext:-}" in
        1600) _nom="1600G (GDR)" ;;
        800)  _nom="800G (XDR)" ;;
        400)  _nom="400G (NDR)" ;;
        200)  _nom="200G (HDR)" ;;
        100)  _nom="100G (EDR)" ;;
        56)   _nom="56G (FDR)" ;;
        50)   _nom="50G (HDR100)" ;;
        40)   _nom="40G (QDR)" ;;
        25)   _nom="25G" ;;
        20)   _nom="20G (DDR)" ;;
        10)   _nom="10G (SDR)" ;;
        *)    _nom="" ;;
    esac
    if [ -n "${_nom:-}" ]; then _NOMINAL_SPEEDS+=("$_nom"); continue; fi
    # 纯 bash 十六进制解码（兼容 mawk/gawk）
    _v=$((_hex & 0x3ff)) 2>/dev/null || continue
    # 解码最大速率族（从高位往下找第一个置位 bit）
    _nom="N/A"
    if [ $((_v & 0x200)) -ne 0 ]; then _nom="1600G (GDR)"
    elif [ $((_v & 0x100)) -ne 0 ]; then _nom="800G (XDR)"
    elif [ $((_v & 0x80)) -ne 0 ]; then _nom="400G (NDR)"
    elif [ $((_v & 0x40)) -ne 0 ]; then _nom="200G (HDR)"
    elif [ $((_v & 0x20)) -ne 0 ]; then _nom="100G (EDR)"
    elif [ $((_v & 0x10)) -ne 0 ]; then _nom="56G (FDR)"
    elif [ $((_v & 0x08)) -ne 0 ]; then _nom="40G (FDR10)"
    elif [ $((_v & 0x04)) -ne 0 ]; then _nom="40G (QDR)"
    elif [ $((_v & 0x02)) -ne 0 ]; then _nom="20G (DDR)"
    elif [ $((_v & 0x01)) -ne 0 ]; then _nom="10G (SDR)"
    fi
    _NOMINAL_SPEEDS+=("$_nom")
done
# 取所有口中最大额定速率
if [ "${#_NOMINAL_SPEEDS[@]}" -gt 0 ]; then
    for _s in "${_NOMINAL_SPEEDS[@]}"; do
        _g=$(echo "$_s" | grep -oE "^[0-9]+" || echo 0)
        _cur=$(echo "$IB_NOMINAL" | grep -oE "^[0-9]+" || echo 0)
        [ "${_g:-0}" -gt "${_cur:-0}" ] 2>/dev/null && IB_NOMINAL="$_s"
    done
    # v1.54.51：只报「最大额定」会误导混合卡型机型（实测 ConnectX-6 200G ×4 + ConnectX-5 100G ×2
    #   + Intel X550 10G，写「额定 200G (HDR)」让客户以为全部端口都是 200G）
    #   → 各口速率一致时报该值 + 口数；不一致时给按口分布。
    _dist=$(printf '%s\n' "${_NOMINAL_SPEEDS[@]}" | sort -u | wc -l)
    if [ "${_dist:-0}" -eq 1 ] 2>/dev/null; then
        IB_NOMINAL_BREAKDOWN="额定 ${IB_NOMINAL}（${#_NOMINAL_SPEEDS[@]} 个 IB 口一致；以太/管理口另计）"
    else
        _brk=$(printf '%s\n' "${_NOMINAL_SPEEDS[@]}" | sort | uniq -c \
            | awk '{c=$1; $1=""; sub(/^ +/,""); out = out (NR>1 ? " · " : "") $0 " ×" c} END{printf "%s", out}')
        IB_NOMINAL_BREAKDOWN="按口分布：${_brk}（仅 IB 口；以太/管理口另计）"
    fi
fi
ETH_LINK_UP=$(grep -h "Link detected: yes" "${NET_DIR}"/ethtool_*.log 2>/dev/null | wc -l)

# 线缆类型检测（DAC 铜缆 / 光模块 / 空口）
CABLE_SUMMARY=""
for f in "${NET_DIR}"/mlxlink_mlx5_*_module.log; do
    [ -f "$f" ] || continue
    dev=$(basename "$f" | sed 's/mlxlink_\(.*\)_module.log/\1/')
    [ -z "$dev" ] && continue
    # v1.48.97：原实现 `tr -d ' \t'` 会把 "Passive copper cable" 压成 "Passivecoppercable"
    #   （实测 B300 B300-sample-a 报告出现该黏连字符串），且压掉空格后 `*Copper*` 也匹配不到
    #   小写的 copper，连归一化都失效、直接把原始串回显进表格。改为只去首尾空白，
    #   归一化匹配用大小写无关字符类（mlxlink 各版本首字母大小写不一致）。
    cable=$(grep -iE "Cable Type|cable type" "$f" | head -1 | cut -d':' -f2- | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    if [ -n "$cable" ] && [ "$cable" != "N/A" ]; then
        case "$cable" in
            *[Cc]opper*) CABLE_SUMMARY="${CABLE_SUMMARY}${dev}:DAC," ;;
            *[Oo]ptical*|*[Ff]iber*) CABLE_SUMMARY="${CABLE_SUMMARY}${dev}:Optical," ;;
            *) CABLE_SUMMARY="${CABLE_SUMMARY}${dev}:${cable}," ;;
        esac
    fi
done
CABLE_SUMMARY=$(echo "$CABLE_SUMMARY" | sed 's/,$//')

# ─── v1.48.58：IB 固件一致性检查（只提示、不判定） ───
# 动机：同 part_number + 同 PSID 的卡本应固件统一。实测 B300 机器 8 张 MCX75310AAS-NEAT
# (PSID MT_0000000838) 出现 3 种固件（28.39.4082×5 / 28.41.1000×1 / 28.43.3608×2），
# 报告中毫无提示。口径刻意保守：仅"同型号+同 PSID"分组内出现多于 1 个固件版本时提示，
# 措辞为"建议核对"——批次混装/分批升级属正常可能，因此不进验收红绿灯、不作故障判定。
IB_FW_INCONSISTENT=""
if [ -f "${NET_DIR}/nic_inventory.csv" ]; then
    IB_FW_INCONSISTENT=$(grep -v "^#" "${NET_DIR}/nic_inventory.csv" 2>/dev/null | \
        awk -F'|' '$9 ~ /^MT_/ && $5 != "" && $6 != "" { v=$6; sub(/ \(.*/, "", v); print $5 "|" $9 "|" v }' | \
        sort -u | \
        awk -F'|' '{ k=$1 "|" $2; c[k]++; v[k]=v[k] (c[k]>1 ? "、" : "") $3 }
                   END { for (k in c) if (c[k] > 1) { split(k, p, "|"); printf "%s (%s) %d 种: %s; ", p[1], p[2], c[k], v[k] } }' \
        2>/dev/null | sed 's/; $//')
fi

# ─── v1.48.58：IB 链路质量（物理计数器与 BER；仅展示原始数值，不作 pass/fail 判定） ───
# 数据源：mlxlink -c 的 "Physical Counters and BER Info"（Symbol/Raw Physical BER、Link Down Counter）
# 说明：Raw Physical BER 含未纠错前的原始误码，NDR 下受 FEC 保护，正常机器也可能非零——
#       故只呈现数值供对比，不设阈值、不进验收项，避免误判。
IB_BER_SUMMARY=""
IB_LINK_DOWN_EVENTS=0
IB_ETH_MODE_PORTS=""
# v1.49.0：曾尝试读取 BER 的口数——全口都读不到时也要如实显示，不能因滤掉字面量 N/A 而整行消失。
IB_BER_TRIED=0
for f in "${NET_DIR}"/mlxlink_mlx5_*_counters.log; do
    [ -f "$f" ] || continue
    _bd=$(basename "$f" | sed 's/^mlxlink_//; s/_counters\.log$//')
    IB_BER_TRIED=$((IB_BER_TRIED + 1))
    _ber=$(grep -m1 "Raw Physical BER" "$f" 2>/dev/null | awk -F':' '{print $NF}' | tr -d ' \t')
    _ldc=$(grep -m1 "Link Down Counter" "$f" 2>/dev/null | awk -F':' '{print $NF}' | tr -d ' \t')
    # v1.49.0：滤掉字面量 "N/A"——以太模式口（mlxlink 报 `Physical state : ETH_AN_FSM_ENABLE`）
    #   没有 IB 的 BER，输出为 `Effective Physical BER : N/A`。原实现只判 `-n` 与 `!= 0`，
    #   于是把字符串 N/A 当成误码值写进摘要（实测 B300 报告出现 `mlx5_2:N/A mlx5_3:N/A`）。
    #   同时记录下来，供报告标注「这些口为以太模式、无 IB BER」而非留一个裸 N/A。
    case "$_ber" in
        N/A|n/a|NA|na|"") _ber="" ;;
    esac
    if [ -z "$_ber" ] && grep -qiE "ETH_AN_FSM_ENABLE|ETH.*FSM" "$f" 2>/dev/null; then
        IB_ETH_MODE_PORTS="${IB_ETH_MODE_PORTS}${_bd} "
    fi
    # 过滤 mlxlink 无效哨兵：15E-255 为下溢/未初始化占位（非真实误码，避免误读为"极低误码"）；
    # 通用判据 = 指数 > 40 视为无效
    _exp=$(printf '%s' "$_ber" | sed -n 's/.*[Ee]-\([0-9]*\)$/\1/p')
    if [ -n "$_exp" ] && [ "$_exp" -gt 40 ] 2>/dev/null; then _ber=""; fi
    [ -n "$_ldc" ] && [ "$_ldc" -eq "$_ldc" ] 2>/dev/null && IB_LINK_DOWN_EVENTS=$((IB_LINK_DOWN_EVENTS + _ldc))
    [ -n "$_ber" ] && [ "$_ber" != "0" ] && IB_BER_SUMMARY="${IB_BER_SUMMARY}${_bd}:${_ber} "
done
IB_BER_SUMMARY=$(echo "$IB_BER_SUMMARY" | sed 's/ $//')
# v1.49.0：BER 行文案预计算——区分「有读数」与「全口读不到」。
#   注意不能写成 ${IB_BER_SUMMARY:-${IB_BER_TRIED:+...}}：${VAR:-X} 在 VAR 非空时返回 VAR 的值，
#   会导致行内内容重复两遍（实测 B300 报告出现重复的 BER 列表）。
IB_BER_TEXT=""
if [ -n "$IB_BER_SUMMARY" ]; then
    IB_BER_TEXT="Raw Physical BER ${IB_BER_SUMMARY}"
elif [ "${IB_BER_TRIED:-0}" -gt 0 ]; then
    IB_BER_TEXT="Raw Physical BER 未取到（${IB_BER_TRIED} 个口均无读数）；"
fi

# ─── BMC ───
BMC_DIR="${OUT}/bmc"
load_manifest "${BMC_DIR}" ipmi_fru_summary "ipmi_fru_summary.log"
load_manifest "${BMC_DIR}" ipmi_mc "ipmi_mc.log"
load_manifest "${BMC_DIR}" ipmi_lan1 "ipmi_lan1.log"
# v1.52.1 修复：ipmi_lan2 此前从未 load_manifest（:266 使用处 [ -f "" ] 恒假）——
#   采集端确实产出该文件（12_bmc.sh lan print 2），BMC 管理口识别少一路数据源
load_manifest "${BMC_DIR}" ipmi_lan2 "ipmi_lan2.log"
load_manifest "${BMC_DIR}" ipmi_lan_all "ipmi_lan_all.log"
load_manifest "${BMC_DIR}" ipmi_sel_elist "ipmi_sel_elist.log"
load_manifest "${BMC_DIR}" redfish_system "redfish_system.log"
BMC_FRU=$(extract "Product Name|Product Part Number" "${ipmi_fru_summary}" | head -c 80 \
    | sed 's/[[:space:]]*-/-/g; s/^[[:space:]]*//; s/[[:space:]]*$//')
# v1.62.1：主板 P/N —— 取自 IPMI FRU 的 `Board Part Number`。
#   为什么必须从 FRU 取：dmidecode 的 baseboard Serial Number 在 Dell 板上是复合串
#   `.系统SN.主板SN.`（实测 `.3KD8B74.CNIVC005310535.`），其中第三段是**主板 SN**、
#   不是 P/N；真实 P/N（同批 12 台均为 0HVHKXA07）只在 FRU 里。旧报告只显示复合串，
#   读者既拿不到主板 P/N，也分不清哪段是 SN。
# v1.62.6：**必须按 FRU 段取**——`ipmitool fru print` 里除整机段外还有 PSU/背板等段，
#   旧的 `grep -m1` 会取到**第一段**，在英业达某机上就把电源的 Product Part Number
#   （CRPS2000D2W）当成整机 P/N 展示。改为：按空行切段解析，
#   整机 P/N 只认「Product Serial 与本机 SN 相同」的那段；主板字段取第一段带 Board Part Number 的段。
BMC_BOARD_PN=""; BMC_BOARD_SN=""; BMC_PRODUCT_PN=""
if [ -s "${ipmi_fru_summary}" ]; then
    # 结构（实测）：`=== Product (整机) ===` 段 → 整机字段；`=== Board (主板) ===` 段 →
    #   第一块**未必是主板**（英业达只列 4Nvme BP/Rear Riser/SW Board；华硕列子板+电源）。
    #   故：
    #     · 整机 P/N 只在 Product 段取，且要求该段 Product Serial == 系统 SN（否则说明该段是
    #       电源/子板记录，取到会把 PSU 型号（如 CRPS2000D2W）当成整机 P/N）；
    #     · 主板 P/N 用 dmidecode 主板型号（MB_BOARD_PRODUCT，如「P9000G7 MLB」）去匹配
    #       FRU Board 段的 Board Product，匹配不到就留空（N/A）——宁缺勿错，不拿背板顶替。
    eval "$(awk -v mbsn="${MB_SN:-}" -v mbprod="${MB_BOARD_PRODUCT:-}" '
        /^=== *Product/ { inprod = 1; inboard = 0; next }
        /^=== *Board/   { inprod = 0; inboard = 1; next }
        /^===/          { inprod = 0; inboard = 0; next }
        /^#/            { next }
        inprod && /Product Part Number[ \t]*:/ && prod_pn == "" { ln = $0; sub(/.*Product Part Number[ \t]*:[ \t]*/, "", ln); prod_pn = ln }
        inprod && /Product Serial[ \t]*:/      && prod_sn == "" { prod_sn = $0; sub(/.*Product Serial[ \t]*:[ \t]*/, "", prod_sn) }
        inboard && /Board Product[ \t]*:/      { cur = $0; sub(/.*Board Product[ \t]*:[ \t]*/, "", cur) }
        inboard && /Board Serial[ \t]*:/       { cur_sn = $0; sub(/.*Board Serial[ \t]*:[ \t]*/, "", cur_sn) }
        inboard && /Board Part Number[ \t]*:/  {
            pn = $0; sub(/.*Board Part Number[ \t]*:[ \t]*/, "", pn)
            gsub(/[ \t]+$/, "", cur); gsub(/[ \t]+$/, "", cur_sn); gsub(/[ \t]+$/, "", pn)
            # 主板判定：型号串互相包含（去掉空格比较），或明确含 MLB/Mother/Main Board
            a = tolower(cur); gsub(/[ \t]/, "", a)
            b = tolower(mbprod); gsub(/[ \t]/, "", b)
            hit = 0
            if (b != "" && (index(a, b) || index(b, a))) hit = 1
            if (a ~ /mlb|mother|mainboard|systemboard/) hit = 1
            is_sub = (a ~ /psu|sply|riser|bp|nvme|swboard|fan|cdrom|backplane|bridge|oem/) ? 1 : 0
            if (hit && brd_pn == "" && !is_sub) { brd_pn = pn; brd_sn = cur_sn; brd_name = cur }
            # 名字匹配不到时留一个「候选」：FRU 里唯一不像子板的板卡（Dell 的主板就叫 PowerEdge XE9680，
            #   与 dmidecode 的 baseboard Product 不一致，靠这条兜底取到真实 P/N）
            if (!is_sub && cand_pn == "") { cand_pn = pn; cand_sn = cur_sn }
        }
        END {
            gsub(/[ \t]+$/, "", prod_pn); gsub(/[ \t]+$/, "", prod_sn)
            if (mbsn != "" && prod_sn != mbsn) prod_pn = ""
            if (brd_pn == "" && cand_pn != "") { brd_pn = cand_pn; brd_sn = cand_sn }
            printf "BMC_BOARD_SN=%s\nBMC_BOARD_PN=%s\nBMC_PRODUCT_PN=%s\n", sh(brd_sn), sh(brd_pn), sh(prod_pn)
        }
        function sh(s) { gsub(/'\''/, "", s); gsub(/[ \t]+$/, "", s); return "\047" s "\047" }
    ' "${ipmi_fru_summary}" 2>/dev/null)"
fi
# v1.62.14（审查）：占位 P/N 清洗——实测某 B200 整机 FRU 里 Board Part Number = `123456789AB`、
#   Product Part Number = `000000000001`（BIOS 未填，写的是示例/顺序值）。原实现会把它们当真实
#   部件号展示，客户拿去对采购单必然对不上。判据：全 0、或明显顺序串（123456789…），或长度<4。
for _pnv in BMC_BOARD_PN BMC_PRODUCT_PN; do
    eval "_cur=\${$_pnv:-}"
    [ -n "$_cur" ] || continue
    _bad=0
    case "$_cur" in
        0*|123456789*|0123456789*) _bad=1 ;;
        ?|??|???) [ "${#_cur}" -lt 4 ] && _bad=1 ;;
    esac
    printf '%s' "$_cur" | grep -qE '^0+$' && _bad=1
    if [ "$_bad" -eq 1 ]; then
        eval "$_pnv=\"\""
        BMC_PN_PLACEHOLDER=1
    fi
done
unset _pnv _cur _bad

# ─── v1.62.19：Chassis 区域 + FRU 逐设备清单（零新采集，全部来自 ipmi_fru_all.log）───────
# 背景：`ipmitool fru print`（不带 ID）会列出该 BMC 暴露的**全部** FRU 设备，ID 因厂商而异
#   （Dell：0/1-6/9/17；华硕：0/2/3/6-8/12/16/88-90/192/193/224-233）。此前报告只用了
#   ID 0 的 Product/Board 区与 PSU 设备，Chassis 区（机箱 P/N、机箱 SN）与其余设备的可读性
#   从未展示——客户在 BMC 页面能看到机箱部分编号，报告里却没有。
BMC_CHASSIS_PN=""; BMC_CHASSIS_SN=""; BMC_CHASSIS_TYPE=""
FRU_DEVICES=""
# v1.62.23：判空必须看**是否有非注释内容**——旧采集里空日志仍有 366 字节命令头（`-s` 判为"非空"），
#   导致回退条件恒不成立（实测机箱 P/N 明明在摘要里，报告却是 N/A）。
_fru_has_content() { grep -qvE '^[[:space:]]*(#|$)' "$1" 2>/dev/null; }
_fru_full="${BMC_DIR}/ipmi_fru_all.log"
_fru_has_content "$_fru_full" || _fru_full="${BMC_DIR}/ipmi_fru.log"
# v1.67.3：**清洗无效字节**——未编程的 FRU EEPROM 会被 ipmitool 逐字节映成 U+FFFD（EF BF BD），
#   原样读进报告会让 hwscope_report.md 含非法 UTF-8 字节（grep 直接判为 binary、HTML 也乱码）。
#   这里只把「清洗后的副本」喂给解析用（原始日志保持不动，仍可回溯）。
_fru_sanitize() {
    local src="$1" dst="$2"
    [ -s "$src" ] || return 1
    if command -v iconv >/dev/null 2>&1; then
        iconv -f UTF-8 -t UTF-8 -c "$src" > "$dst" 2>/dev/null && return 0
    fi
    tr -d '\000' < "$src" > "$dst" 2>/dev/null
}
_FRU_RAW="$_fru_full"     # v1.67.3：awk 用原件（严格判据要看高位字节），grep 用清洗副本
_FRU_TMP=""
if [ -s "$_fru_full" ]; then
    _FRU_TMP=$(mktemp "${TMPDIR:-/tmp}/fru_san_XXXXXX" 2>/dev/null || mktemp /tmp/fru_san_XXXXXX)
    _fru_sanitize "$_fru_full" "$_FRU_TMP" || cp "$_fru_full" "$_FRU_TMP" 2>/dev/null
    [ -s "$_FRU_TMP" ] && _fru_full="$_FRU_TMP"
fi
# v1.62.23：全量与 fru.log 都空时回退摘要——旧采集（<v1.62.19）里常见「全量超时为空、
#   摘要（只查 Product/Board/Chassis）成功」，实测某机 all/fru 各 0 行、摘要 25 行有整机/主板/机箱
#   全部字段，报告却判「未取到 FRU 数据」。摘要没有逐设备块（FRU 设备清单仍为空，如实标注）。
if ! _fru_has_content "$_fru_full"; then
    _fru_sum="${BMC_DIR}/ipmi_fru_summary.log"
    _fru_has_content "$_fru_sum" && grep -qE "^[[:space:]]*(Product|Board|Chassis)" "$_fru_sum" 2>/dev/null && _fru_full="$_fru_sum"
fi
if [ -s "$_fru_full" ]; then
    BMC_CHASSIS_PN=$(grep -v '^#' "$_fru_full" 2>/dev/null | grep -m1 'Chassis Part'   | cut -d: -f2- | xargs 2>/dev/null)
    BMC_CHASSIS_SN=$(grep -v '^#' "$_fru_full" 2>/dev/null | grep -m1 'Chassis Serial' | cut -d: -f2- | xargs 2>/dev/null)
    BMC_CHASSIS_TYPE=$(grep -v '^#' "$_fru_full" 2>/dev/null | grep -m1 'Chassis Type' | cut -d: -f2- | xargs 2>/dev/null)
    # 逻辑放在 report/lib/fru_devices.awk（独立文件，避免 shell 转义层破坏 awk 程序）
    FRU_DEVICES=$(LC_ALL=C awk -f "$(dirname "${BASH_SOURCE[0]}")/../lib/fru_devices.awk" "$_FRU_RAW" 2>/dev/null)
    # v1.66.8：逐部件明细（设备 | 型号/名称 | 部件号 | SN）—— HMC 卡 / PDB / FCB / IOEL / IOER / GPU_MB
    #   这些子板的 SN 一直采到了（ipmi_fru_all.log 全量），但报告只写「N 个设备全部可读」，客户无法逐块对 SN。
    FRU_TABLE=$(LC_ALL=C awk -f "$(dirname "${BASH_SOURCE[0]}")/../lib/fru_table.awk" "$_FRU_RAW" 2>/dev/null)
fi
# v1.67.3：清理清洗用临时文件（原始日志不动）
[ -n "${_FRU_TMP:-}" ] && rm -f "$_FRU_TMP" 2>/dev/null

# ─── HGX 底板 / HMC 小卡序列号（Redfish Chassis + IPMI FRU 双来源，v1.67.0 / 强化 v1.67.6）───
#   HGX 平台（B200/B300）的**模组底板**不在主机 PCIe 上：底板在 HMC 的 Redfish Chassis 树里
#   以 ChassisType:Zone 出现（如 HGX_Chassis_0），HMC 小卡本体既可能是 IPMI FRU 的 HMC_FRU，
#   也可能只在 Redfish 的 HGX_BMC_0 里（实测 Gigabyte B200 的 FRU 只有 Builtin/FRU01 两段）。
#   老平台（DGX A100）BMC 不提供 Chassis 明细，底板的 SN 在 IPMI FRU 的 GB_FRU（=GPU Baseboard）。
#   故：**FRU 优先、Redfish 兜底、两条都查**，并统一过滤占位值。
#   日志：bmc/redfish_chassis.log，行格式 `Id|类型|型号|P/N|SN`（tools/redfish_chassis_list.sh）

# 占位值判据（与 report/lib/chassis_table.awk、fru_table.awk 同口径）：
#   空 / "-" / NA / N/A / Not Specified / To Be Filled… / Default string / 全 0 /
#   连号占位（0123456789…）/ 全同一字符(>=6)
#   返回 0 = 是占位值（不可当真实标识展示）
_is_placeholder() {
    local v="${1:-}" first same=1 i
    v=$(printf '%s' "$v" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -z "$v" ] && return 0
    case "$v" in
        -|NA|N/A|na|Na|None|none|"Not Specified"|"Not Available"|"Default string"|"System Serial Number"|"To Be Filled By O.E.M."|"To be filled by O.E.M.") return 0 ;;
    esac
    printf '%s' "$v" | grep -qE '^0+$' && return 0
    printf '%s' "$v" | grep -qE '^0123456789' && return 0
    if [ "${#v}" -ge 6 ]; then
        first="${v:0:1}"
        for ((i = 1; i < ${#v}; i++)); do
            [ "${v:i:1}" != "$first" ] && { same=0; break; }
        done
        [ "$same" -eq 1 ] && return 0
    fi
    return 1
}

load_manifest "${BMC_DIR}" redfish_chassis "redfish_chassis.log"
# v1.67.44：是否真的采到带外（Redfish）数据——82/86 个历史目录没有 redfish 日志，
#   这种"没采"和"采了但平台不提供"必须分开说，不能都写成"未发现/未取到"。
REDFISH_OK=0
if [ -f "${redfish_chassis:-}" ] && grep -qav '^#' "${redfish_chassis}" 2>/dev/null; then REDFISH_OK=1; fi
if [ "$REDFISH_OK" -eq 0 ] && [ -f "${BMC_DIR}/redfish_extra.log" ]    && grep -qav '^#' "${BMC_DIR}/redfish_extra.log" 2>/dev/null; then REDFISH_OK=1; fi
HGX_BOARD_SN=""; HGX_BOARD_PN=""; HGX_BOARD_MODEL=""; HGX_BOARD_SRC=""
HGX_BOARD_PLACEHOLDER=0; CHASSIS_ROWS=""; CHASSIS_SELF_ONLY=0
HMC_CARD_SN=""; HMC_CARD_MODEL=""; HMC_CARD_SRC=""; HMC_STATE=""

# ⓿ HMC 人工录入优先（--hmc-sn / --hmc-pn）——文件由采集端写：bmc/hmc_manual.log
_man_hmc="${BMC_DIR}/hmc_manual.log"
if [ -f "$_man_hmc" ]; then
    _hsn=$(grep -a '^SN=' "$_man_hmc" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r' | sed 's/^ *//; s/ *$//')
    _hpn=$(grep -a '^PN=' "$_man_hmc" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r' | sed 's/^ *//; s/ *$//')
    if [ -n "${_hsn:-}" ]; then
        HMC_CARD_SN="$_hsn"; HMC_CARD_MODEL="${_hpn:-}"; HMC_CARD_SRC="人工录入（参数）"
    fi
fi

# ── v1.67.41：三态判定必须放在**所有来源解析之后**（Chassis 集合/Assembly/FRU 都跑完）——
#   原来放在 FRU 之后、Chassis 解析之前，导致「集合里有 HGX_BMC_0 带 SN」的机器被判成「未发现」。


# ⓿ 人工录入优先（--gpu-baseboard-sn / conf: GPU_BASEBOARD_SN）——厂商铭牌/维修单为准
#   文件由采集端写：bmc/gpu_baseboard_manual.log，内容 `SN=…` / `PN=…`
_man_bb="${BMC_DIR}/gpu_baseboard_manual.log"
if [ -f "$_man_bb" ]; then
    _msn=$(grep -a '^SN=' "$_man_bb" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r' | sed 's/^ *//; s/ *$//')
    _mpn=$(grep -a '^PN=' "$_man_bb" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r' | sed 's/^ *//; s/ *$//')
    if [ -n "${_msn:-}" ] && ! _is_placeholder "$_msn"; then
        HGX_BOARD_SN="$_msn"
        HGX_BOARD_PN="${_mpn:-}"
        HGX_BOARD_SRC="人工录入（参数/conf）"
    fi
fi

# ①' Redfish Chassis **Assembly** 侧（v1.67.10）——实测这是 HGX 底板 SN 最靠谱的落点：
#     Gigabyte B200 的 HGX_Chassis_0/Assembly 有 3 条装配件记录：
#       0: P6612-A04             / 699-26612-0000-P00 / SN <示例·模组底板SN>  ← GPU 模组底板
#       1: NVIDIA HGX B200 8 GPU / 935-26287-00A0-000 / SN <示例·系统装配件SN>  ← HGX 系统级装配件
#       2: 全 0 占位
#     判据：P/N 以 699-26 开头的装配件 = NVIDIA GPU 底板（板卡级）；935- 开头的是系统级装配件，
#     两者都保留但分开标注，避免把"系统装配件 SN"当成"模组底板 SN"。
load_manifest "${BMC_DIR}" redfish_extra "redfish_extra.log"
# v1.67.14：带外（Redfish）清单条数 —— 用于报告里给出"BMC 侧看到多少"，与带内数据对账
RFX_PCIE_N=0; RFX_NIC_N=0; RFX_MEM_N=0; RFX_DRIVE_N=0; RFX_FABRIC_N=0; RFX_SW_N=0; RFX_TELEM_N=0; RFX_CI_N=0
if [ -f "${redfish_extra}" ]; then
    RFX_PCIE_N=$(grep -ac '^\[PCIeDevices\]' "${redfish_extra}" 2>/dev/null || true)
    RFX_NIC_N=$(grep -ac '^\[NetworkAdapters\]' "${redfish_extra}" 2>/dev/null || true)
    RFX_MEM_N=$(grep -ac '^\[Memory\] ' "${redfish_extra}" 2>/dev/null || true)
    RFX_DRIVE_N=$(grep -ac '^\[Storage\] ' "${redfish_extra}" 2>/dev/null || true)
    RFX_FABRIC_N=$(grep -ac '^\[Fabrics\]' "${redfish_extra}" 2>/dev/null || true)
    RFX_SW_N=$(grep -ac '^\[SoftwareInventory\]' "${redfish_extra}" 2>/dev/null || true)
    RFX_TELEM_N=$(grep -ac '^\[TelemetryService_MetricDefinitions\]' "${redfish_extra}" 2>/dev/null || true)
    RFX_CI_N=$(grep -ac '^\[ComponentIntegrity\] [A-Za-z0-9_.-]* |' "${redfish_extra}" 2>/dev/null || true)
fi
HGX_SYS_ASM_SN=""; HGX_SYS_ASM_PN=""; HGX_SYS_ASM_MODEL=""
if [ -f "${redfish_extra}" ]; then
    _asm_dump=$(grep -a '^\[Assembly\] ' "${redfish_extra}" 2>/dev/null)
    _pick_asm() {   # $1 = awk 匹配条件（对 P/N 字段 $4）；输出第一条命中的整行
        printf '%s\n' "$_asm_dump" | awk -F'|' "$1" | while IFS='|' read -r _c _mid _md _pn _sn; do
            _is_placeholder "${_sn:-}" && continue
            printf '%s|%s|%s|%s\n' "${_md:--}" "${_pn:--}" "${_sn}" "${_c#\[Assembly\] }"
            break
        done
    }
    _bb=$(_pick_asm '$4 ~ /^699-26/ {print; exit}')
    if [ -z "$_bb" ]; then
        # 没有 699-26 的板卡级记录时，退一步：Zone chassis 的第一条非占位装配件
        _bb=$(printf '%s\n' "$_asm_dump" | awk -F'|' '$1 ~ /Zone|HGX_Chassis/ {print}' | while IFS='|' read -r _c _mid _md _pn _sn; do
            _is_placeholder "${_sn:-}" && continue
            printf '%s|%s|%s|%s\n' "${_md:--}" "${_pn:--}" "${_sn}" "${_c#\[Assembly\] }"
            break
        done)
    fi
    if [ -z "$HGX_BOARD_SN" ] && [ -n "$_bb" ]; then
        IFS='|' read -r _m _p _s _c <<< "$_bb"
        HGX_BOARD_SN="$_s"; HGX_BOARD_PN="$_p"; [ -n "$_m" ] && [ "$_m" != "-" ] && HGX_BOARD_MODEL="$_m"
        HGX_BOARD_SRC="Redfish Chassis Assembly (${_c})"
    fi
    # 系统级装配件（935- 等）：单独留一份，报告里与模组底板分开展示
    _sys=$(_pick_asm '$4 ~ /^935-/ {print; exit}')
    if [ -n "$_sys" ] && [ "$_sys" != "$_bb" ]; then
        IFS='|' read -r _m2 _p2 _s2 _c2 <<< "$_sys"
        HGX_SYS_ASM_SN="$_s2"; HGX_SYS_ASM_PN="$_p2"; HGX_SYS_ASM_MODEL="$_m2"
    fi
    # HMC 小卡 SN 兜底：Assembly 里 HGX_BMC_* 那条
    if [ -z "$HMC_CARD_SN" ]; then
        _hm=$(_pick_asm '$1 ~ /HGX_BMC_[0-9]+$/ {print; exit}')
        if [ -n "$_hm" ]; then
            IFS='|' read -r _m3 _p3 _s3 _c3 <<< "$_hm"
            HMC_CARD_SN="$_s3"; [ -n "$_m3" ] && HMC_CARD_MODEL="$_m3"; HMC_CARD_SRC="Redfish Chassis Assembly"
        fi
    fi
fi

# ① IPMI FRU 侧：GB_FRU / GPU_MB_FRU / HGX_Board…（GPU 底板）+ HMC_FRU
if [ -n "${FRU_TABLE:-}" ]; then
    while IFS='|' read -r _fid _fname _fprod _fpn _fsn; do
        [ -z "${_fname:-}" ] && continue
        # 底板：DGX A100 叫 GB_FRU，B200/B300 叫 GPU_MB_FRU，其它平台可能用 HGX_Board/Baseboard
        if [ -z "$HGX_BOARD_SN" ]; then
            case "$_fname" in
                GB_FRU|GPU_MB_FRU|HGX_Board*|*GPU*Baseboard*|*GPU_MB*)
                    _is_placeholder "$_fsn" || {
                        HGX_BOARD_SN="$_fsn"
                        HGX_BOARD_PN="${_fpn:-}"
                        [ -n "${_fprod:-}" ] && HGX_BOARD_MODEL="$_fprod"
                        HGX_BOARD_SRC="IPMI FRU ${_fname}"
                    } ;;
            esac
        fi
        # HMC 小卡
        if [ -z "$HMC_CARD_SN" ]; then
            case "$_fname" in
                HMC_FRU|*HMC*)
                    _is_placeholder "$_fsn" || {
                        HMC_CARD_SN="$_fsn"
                        HMC_CARD_MODEL="${_fprod:-}"
                        HMC_CARD_SRC="IPMI FRU ${_fname}"
                    } ;;
            esac
        fi
    done < <(printf '%s\n' "$FRU_TABLE")
fi

# ── v1.67.34：HMC 三态（有 SN / 在位但 SN 未暴露 / 未发现）──────────────────
#   依据采集端写的注释行：`# hmc-probe: … HGX_FW_BMC_0 → HMC 在位`。


# ② Redfish Chassis 侧：底板(Zone) + HMC 本体(HGX_BMC_*) + 明细表
if [ -f "${redfish_chassis}" ]; then
    # 只有一条 Self 行 = 该 BMC 不提供 Chassis 明细（实测 DGX A100 的 BMC 如此）
    _ch_n=$(grep -vc '^#' "${redfish_chassis}" 2>/dev/null || true)
    [ "${_ch_n:-0}" -le 1 ] 2>/dev/null && CHASSIS_SELF_ONLY=1

    _zone=$(grep -v '^#' "${redfish_chassis}" 2>/dev/null | awk -F'|' '$2 == "Zone" {print; exit}')
    if [ -n "$_zone" ]; then
        local_zone_sn=$(printf '%s' "$_zone"    | awk -F'|' '{print $5}')
        local_zone_pn=$(printf '%s' "$_zone"    | awk -F'|' '{print $4}')
        local_zone_md=$(printf '%s' "$_zone"    | awk -F'|' '{print $3}')
        [ -z "$HGX_BOARD_MODEL" ] && [ -n "$local_zone_md" ] && HGX_BOARD_MODEL="$local_zone_md"
        if [ -z "$HGX_BOARD_SN" ]; then
            if _is_placeholder "$local_zone_sn"; then
                HGX_BOARD_PLACEHOLDER=1          # BMC 给了 Zone，但 SN/P/N 是占位值（实测 B200 全 0）
                [ -z "$HGX_BOARD_PN" ] && ! _is_placeholder "$local_zone_pn" && HGX_BOARD_PN="$local_zone_pn"
            else
                HGX_BOARD_SN="$local_zone_sn"
                HGX_BOARD_PN="$local_zone_pn"
                HGX_BOARD_SRC="Redfish Chassis (Zone)"
            fi
        fi
    fi

    if [ -z "$HMC_CARD_SN" ]; then
        _hmc=$(grep -v '^#' "${redfish_chassis}" 2>/dev/null | awk -F'|' '$1 ~ /^HGX_BMC_[0-9]+$/ {print; exit}')
        if [ -n "$_hmc" ]; then
            _hmc_sn=$(printf '%s' "$_hmc" | awk -F'|' '{print $5}')
            _hmc_md=$(printf '%s' "$_hmc" | awk -F'|' '{print $3}')
            if ! _is_placeholder "$_hmc_sn"; then
                HMC_CARD_SN="$_hmc_sn"; HMC_CARD_MODEL="$_hmc_md"; HMC_CARD_SRC="Redfish Chassis (HGX_BMC)"
            fi
        fi
    fi

    CHASSIS_ROWS=$(grep -v '^#' "${redfish_chassis}" 2>/dev/null \
        | awk -f "$(dirname "${BASH_SOURCE[0]}")/../lib/chassis_table.awk")
fi

# ── v1.68.33：AMD OAM 平台的 BMC Redfish Chassis（ASRockRack AMI 实测）──
#   /Chassis 集合里有 UBB（ChassisType=Enclosure，模组底板）+ OAM_0..7（Card，GPU 模组）：
#     UBB   |Enclosure|AMD Instinct MI355 AC UBB|<PN>|<SN>
#     OAM_0 |Card     |MI355 AC|<PN>|<SN>
#   带内 IPMI FRU 只有 Builtin ID 0、amd-smi 无 UBB 字段 → 模组底板 SN/PN 只有 BMC Redfish 有。
#   chassis_table.awk 只保留 Zone/HGX_* 行（AMD 行会被滤掉）→ 这里直接解析原始 redfish_chassis.log。
AMD_UBB_MODEL=""; AMD_UBB_PN=""; AMD_UBB_SN=""; AMD_UBB_SRC=""; AMD_RF_OAMS=""
if [ "${GPU_PLATFORM:-}" = "amd" ] && [ -f "${redfish_chassis:-}" ]; then
    while IFS='|' read -r _cid _cty _cmn _cpn _csn; do
        case "${_cid:-}" in
            ""|\#*) continue ;;
            UBB|UBB_*|*_UBB)
                if [ -z "${AMD_UBB_SN:-}" ] || [ "${AMD_UBB_SN}" = "-" ]; then
                    AMD_UBB_MODEL="${_cmn:-}"; AMD_UBB_PN="${_cpn:-}"; AMD_UBB_SN="${_csn:-}"
                    AMD_UBB_SRC="Redfish Chassis (${_cid})"
                fi ;;
            OAM_*|*_OAM*)
                AMD_RF_OAMS="${AMD_RF_OAMS}${_cid}|${_cmn:-}|${_cpn:-}|${_csn:-}"$'\n' ;;
        esac
    done < <(grep -v '^#' "${redfish_chassis}" 2>/dev/null)
    # 占位值/空值清理（"-" 是 redfish 脚本的空值占位）
    case "${AMD_UBB_MODEL:-}" in ""|"-"|" ") AMD_UBB_MODEL="" ;; esac
    case "${AMD_UBB_PN:-}" in ""|"-"|" ") AMD_UBB_PN="" ;; esac
    case "${AMD_UBB_SN:-}" in ""|"-"|" ") AMD_UBB_SN="" ;; esac
fi

# ── v1.68.25：AMI BMC Web API 的模组底板信息（Redfish / IPMI FRU 都不暴露时的来源）──
#   实测 ASUS ESC N8-E11（H100×8）：Redfish Chassis 只有 Self、IPMI FRU 只有 Builtin，
#   但 BMC 私有 API /api/host_inventory/gpubaseboard_info 给出
#     Product FRU Assembly = NVIDIA HGX H100 8-GPU / Board FRU Assembly = P5612-B00
#   采集端落盘 bmc/ami_gpubaseboard.log（`Name|ModelName`）；这里只补空位（不覆盖 FRU/Redfish）。
_ami_gbl="${BMC_DIR}/ami_gpubaseboard.log"
if [ -f "$_ami_gbl" ]; then
    _ami_gb_prod=$(awk -F'|' '$1 ~ /Product FRU Assembly/ {print $2; exit}' "$_ami_gbl" 2>/dev/null | sed 's/^ *//; s/ *$//')
    _ami_gb_pn=$(awk -F'|' '$1 ~ /Board FRU Assembly/ {print $2; exit}' "$_ami_gbl" 2>/dev/null | sed 's/^ *//; s/ *$//')
    if [ -z "${HGX_BOARD_MODEL:-}" ] && [ -n "${_ami_gb_prod:-}" ] && ! _is_placeholder "$_ami_gb_prod"; then
        HGX_BOARD_MODEL="$_ami_gb_prod"
    fi
    if [ -z "${HGX_BOARD_PN:-}" ] && [ -n "${_ami_gb_pn:-}" ] && ! _is_placeholder "$_ami_gb_pn"; then
        HGX_BOARD_PN="$_ami_gb_pn"
    fi
fi

# v1.54.50：与主板型号同样规范化——FRU Product Name 亦可能带多余空格
#   （实测 Supermicro 写成 "AS -4124GO-NART"），BMC 段因此与主板段显示不一致
BMC_FW=$(extract "Firmware Revision" "${ipmi_mc}")
# v1.48.46：Redfish FirmwareInventory——AMI BMC 固件完整版（ipmitool mc info 只给主次 1.01，
# FirmwareInventory 给完整号如 1.01.00）；BIOS/CPLD/PSU 成员 Version 空 = AMI 实现不填——如实标注不伪造
# ─── Redfish 固件清单（含 HGX 底板组件）─────────────────────────────────────
load_manifest "${BMC_DIR}" redfish_fw_versions "redfish_fw_versions.log"
RF_FW_BMC=""; RF_FW_BIOS=""; RF_FW_CPLD=""; RF_FW_PSU=""; RF_FW_OTHER=""; RF_FW_HGX_N=0
if [ -f "${redfish_fw_versions}" ]; then
    # v1.54.20：只认「名字=版本」且版本以数字开头。旧采集/异常输出（整行被 | 拼一起、混入
    #   "# Command"/"# --- output end ---"）一律忽略——原来会把命令行本身塞进表格，渲染成
    #   "BIOS=BMCImage1|BMCImage2|CPLD|PSU|#---outputend---, # Command : for _m in ..." 这种垃圾。
    while IFS='=' read -r _rfname _rfver; do
        [ -z "${_rfname:-}" ] && continue
        case "$_rfname" in \#*|\|*) continue ;; esac
        case "$_rfname" in *"|"*) continue ;; esac
        _rfname=$(printf '%s' "$_rfname" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        _rfver=$(printf '%s' "${_rfver:-}" | tr -d ' \r' | head -c 40)
        case "$_rfver" in [0-9]*) : ;; *) continue ;; esac
        # v1.67.3：**HGX_FW_* 不进明细行** —— 它们在「深度固件」段已有专门表
        #   （NVSwitch 固件 / HGX 底板组件固件）。旧实现把它们全丢进 OTHER，
        #   实测 B300 一行里挤了 38 条，客户向报告变成噪音；这里只计数。
        case "$_rfname" in
            HGX_FW_*) RF_FW_HGX_N=$((RF_FW_HGX_N + 1)); continue ;;
        esac
        # 名字用两侧通配：Redfish 的 Name 常带前缀（"System BIOS" / "BMC Firmware" / "PSU 1"）
        case "$_rfname" in
            *BMC*)  [ -n "$_rfver" ] && RF_FW_BMC="$_rfver" ;;
            *BIOS*) [ -n "$_rfver" ] && RF_FW_BIOS="$_rfver" ;;
            *CPLD*) [ -n "$_rfver" ] && RF_FW_CPLD="$_rfver" ;;
            *PSU*)  [ -n "$_rfver" ] && RF_FW_PSU="$_rfver" ;;
            *)      [ -n "$_rfver" ] && RF_FW_OTHER="${RF_FW_OTHER}${_rfname}=${_rfver}, " ;;
        esac
    done < "${redfish_fw_versions}"
fi
# v1.68.25：AMI BMC Web API 的 HGX 固件清单（Redfish FirmwareInventory 不暴露 HGX 时兜底）
#   采集端落盘 bmc/ami_fw_versions.log（`NAME=Version`，来自 /api/host_inventory/deltanext_fw_info）
AMI_FW_LOG="${BMC_DIR}/ami_fw_versions.log"
if [ -f "$AMI_FW_LOG" ] && [ "${RF_FW_HGX_N:-0}" -eq 0 ] 2>/dev/null; then
    _ami_hgx_n=$(grep -acE '^HGX_FW_[A-Za-z0-9_]+=' "$AMI_FW_LOG" 2>/dev/null || true)
    RF_FW_HGX_N=${_ami_hgx_n:-0}
fi
# Redfish 完整版优先（比 ipmitool 主次号信息量大）；空则回退 ipmitool
[ -n "$RF_FW_BMC" ] && BMC_FW="$RF_FW_BMC"
# v1.48.31：BMC 管理 IP 多通道——lan print 1 可能是 Shared 口（DHCP 未接=0.0.0.0），Dedicated 管理口
# 通道不定（Compal/AMI 常见通道 8；lan_all 遍历 1-14）——取首个有效地址（非 0.0.0.0/非 169.254 APIPA）
BMC_IP="0.0.0.0"; BMC_MAC=""
for _lf in "${ipmi_lan1}" "${ipmi_lan2}" "${ipmi_lan_all}"; do
    [ -f "$_lf" ] || continue
    # 有效管理地址（非 0.0.0.0/非 169.254 APIPA）→ 采用并结束；仅 0.0.0.0/APIPA → 记录但不结束（继续找 Dedicated 通道）
    _lip=$(grep "IP Address " "$_lf" 2>/dev/null | grep -oE "[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" | grep -vE "^(0\.0\.0\.0|169\.254\.)" | head -1)
    if [ -n "$_lip" ]; then
        BMC_IP="$_lip"
        # MAC 取 _lip 所在通道段（lan_all 多通道：=== Channel 8 === 段内 MAC；单通道文件直接取首个）
        _lm=$(awk -v ip="$_lip" '/=== Channel/{inseg=0} $0 ~ ip {inseg=1} inseg && /MAC Address/{print $NF; exit}' "$_lf" 2>/dev/null)
        [ -z "$_lm" ] && _lm=$(grep -m1 "MAC Address" "$_lf" 2>/dev/null | awk '{print $NF}')
        [ -n "$_lm" ] && BMC_MAC="$_lm"
        break
    elif [ "$BMC_IP" = "0.0.0.0" ]; then
        _lip0=$(grep "IP Address " "$_lf" 2>/dev/null | grep -oE "[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" | head -1)
        if [ -n "$_lip0" ]; then
            BMC_IP="$_lip0"
            _lm=$(awk -v ip="$_lip0" '/=== Channel/{inseg=0} $0 ~ ip {inseg=1} inseg && /MAC Address/{print $NF; exit}' "$_lf" 2>/dev/null)
            [ -z "$_lm" ] && _lm=$(grep -m1 "MAC Address" "$_lf" 2>/dev/null | awk '{print $NF}')
            [ -n "$_lm" ] && BMC_MAC="$_lm"
        fi
    fi

# ── v1.67.41：HMC 的型号/PN/SN 也可能**直接出现在 /Chassis 集合成员里** ─────────
#   实测 Supermicro HGX H100/H200：集合里有 `HGX_BMC_0|Component|P2312-A04|965-22312-0001-000|<SN>`，
#   而 Assembly 里没有该条、IPMI FRU 也没有 → 旧实现只认 Assembly/FRU，于是报「未发现 HMC」，
#   但 SN 就在同一份日志里。这里补第三路：集合成员行。
if [ -z "$HMC_CARD_SN" ] && [ -n "${CHASSIS_ROWS:-}" ]; then
    _hmc_row=$(printf '%s\n' "$CHASSIS_ROWS" | awk -F'|' '$1 ~ /HGX_BMC_[0-9]+|HGX_HMC_|^HMC/ {print; exit}')
    if [ -n "${_hmc_row:-}" ]; then
        IFS='|' read -r _hid _hty _hmn _hpn _hsn <<< "$_hmc_row"
        _hsn=$(printf '%s' "${_hsn:-}" | sed 's/^ *//; s/ *$//')
        if [ -n "$_hsn" ] && ! _is_placeholder "$_hsn"; then
            HMC_CARD_SN="$_hsn"
            [ -n "${_hmn:-}" ] && [ "$_hmn" != "-" ] && HMC_CARD_MODEL="$_hmn"
            [ -n "${_hpn:-}" ] && [ "$_hpn" != "-" ] && HMC_CARD_PN="$_hpn"
            HMC_CARD_SRC="Redfish Chassis (${_hid})"
        fi
    fi
fi
done
# v1.54.30：BMC 管理地址来源（DHCP / 静态）——交接单登记管理口时，静态还是动态会影响
#   后续换网/换机是否要改回固定 IP，客户常问，故与地址一起标注。
BMC_IP_SRC=""
if [ "${BMC_IP:-0.0.0.0}" != "0.0.0.0" ]; then
    for _sf in "${ipmi_lan_all}" "${ipmi_lan1}" "${ipmi_lan2}"; do
        [ -f "$_sf" ] || continue
        # 取 IP 所在通道段内的 Source。
        #   注意两点（都曾踩过）：① 排除 `^#` 命令头行——头行里就含 `IP Address Source` 字样，
        #   不排除会把自己的命令行当成解析结果；② ipmitool 输出里 Source 在 IP **之前**，
        #   所以要边扫边记住本段的 Source，等遇到目标 IP 再吐出（不能"先见 IP 后找 Source"）。
        _src=$(awk -v ip="$BMC_IP" '
            /^[[:space:]]*#/ { next }
            /=== Channel/ { if (hit) exit; src=""; next }
            /^[[:space:]]*IP Address Source/ { s=$0; sub(/.*: */, "", s); src=s; next }
            /^[[:space:]]*IP Address[[:space:]]*:/ {
                if (!hit && index($0, ip) > 0) { print src; hit=1; exit }
            }' "$_sf" 2>/dev/null)
        [ -z "$_src" ] && _src=$(grep -m1 -E "^[[:space:]]*IP Address Source" "$_sf" 2>/dev/null | sed 's/.*: *//')
        [ -n "$_src" ] && { case "$_src" in DHCP*) BMC_IP_SRC="DHCP 获取" ;; Static*) BMC_IP_SRC="静态设置" ;; Unspecified*|"") BMC_IP_SRC="" ;; *) BMC_IP_SRC="$_src" ;; esac; break; }
    done
fi

# ─── v1.54.35：模块信息（线缆）采集失败提示 —— 只认「mlxlink 真失败」────────────
#   用户口径：出厂/验收测试**通常不插光模块与线缆**，没模块是常态，不是缺陷；
#   只有少数场景才接线验互通。所以「读不到模块」绝不该告警（v1.54.33 修过头，实测
#   4 台机器每台都冒一条 ⚠️，而它们的 8 个口是明确的 Cable is unplugged）。
#   现在只统计**命令本身失败**的设备（日志里有 `-E-` 报错行或 exit code ≠ 0），
#   那才意味着"本来能读到却读不到"，且文案为中性提示、不用告警色。
CABLE_MODULE_NOTE=""; CABLE_MODULE_FAIL=0; CABLE_MODULE_SEEN=0; CABLE_MODULE_BAD_DEV=""
if [ -d "${NET_DIR}" ]; then
    for _mf in "${NET_DIR}"/mlxlink_mlx5_*_module.log; do
        [ -f "$_mf" ] || continue
        CABLE_MODULE_SEEN=$((CABLE_MODULE_SEEN + 1))
        _fail=0
        grep -qE '^-E-|^[[:space:]]*-E-' "$_mf" 2>/dev/null && _fail=1
        _rc=$(grep -m1 -oE 'exit code: *[0-9]+' "$_mf" 2>/dev/null | grep -oE '[0-9]+$')
        [ -n "${_rc:-}" ] && [ "$_rc" != "0" ] && _fail=1
        if [ "$_fail" = "1" ]; then
            CABLE_MODULE_FAIL=$((CABLE_MODULE_FAIL + 1))
            _dv=$(basename "$_mf" | sed 's/^mlxlink_//; s/_module\.log$//')
            CABLE_MODULE_BAD_DEV="${CABLE_MODULE_BAD_DEV}${CABLE_MODULE_BAD_DEV:+, }${_dv}"
        fi
    done
fi
# 说明：这三项只进 JSON（cable_module 段），**不进报告正文**——
#   实测 B200 / B300 / Dell H200 三台不同厂商机器的失败设备恒为 mlx5_5、mlx5_6，
#   说明是 mlxlink 对这类设备的固定失败（采集侧问题），不是某台机缺模块；
#   而"未插模块/未接线"在验收环境是常态，写进交付报告只会被当成告警。

# SEL 数据有效性（采集失败时统计全为 0，验收不能判 PASS，须区分"无数据"）
SEL_DATA_VALID=0
if [ -f "${ipmi_sel_elist}" ]; then
    # v1.49.17 修复：BMC 的 SEL 常有空洞（个别条目读不到），此时 ipmitool 会打印
    #   "Get SEL Entry N command failed: ... not found"，但**其余条目是好的**。
    #   旧逻辑「出现错误行即判整体不可用」把这类机器报成"采集失败"——漏报数据（比误报更危险）。
    #   实测 B300 样本：真实 SEL 1 条 + 2 行 command failed → 被误判为不可用。
    #   新判据：先看有没有**真实数据行**（"  N | 日期 | ..."），有即有效。
    _sel_rows=$(grep -cE "^ *[0-9]+ \|" "${ipmi_sel_elist}" 2>/dev/null)
    if [ "${_sel_rows:-0}" -gt 0 ]; then
        SEL_DATA_VALID=1
    else
        _sel_err=$(grep -iE "Could not open|Unable|No such file|command failed|device at /dev" "${ipmi_sel_elist}" 2>/dev/null | head -1)
        [ -z "$_sel_err" ] && SEL_DATA_VALID=1
    fi
fi
SEL_TOTAL=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" | wc -l)

# ─── BMC 平台可用性（v1.40.7）───
# 非所有机器都有 BMC（传统服务器/虚拟机/部分平台）。依赖 IPMI 传感器的验收项
# （电源冗余/整机温度/风扇冗余）在"平台无 BMC"时应判 N/A 且不计入数据不足，
# 与 GPU 项对无 GPU 机头同语义。判定（对齐 OS-BMC 项）：
#   有 ipmi_*.log 且非全错误 → BMC 存在（BMC_PRESENT=1）
#   有 ipmi_*.log 但全错误   → 平台无 BMC（固有形态，不计数）
#   无任何 ipmi_*.log        → ipmitool 未装/模块关（如实计数）
BMC_LOG_EXISTS=0; BMC_PRESENT=0
if ls "${BMC_DIR}"/ipmi_*.log >/dev/null 2>&1; then
    BMC_LOG_EXISTS=1
    if ! grep -qiE "Could not open|Unable|No such file|command failed|device at /dev" "${BMC_DIR}"/ipmi_*.log 2>/dev/null; then
        BMC_PRESENT=1
    fi
fi
# v1.57.3：**先剔除 `Non-critical` 再数 critical**——IPMI 事件描述里
#   `Transition to Non-critical from OK`（从 OK 降到"非严重"）本身含 "critical" 字样，
#   原实现直接 grep -ciE "critical|fatal" 会把它当作 Critical 告警：
#   实测两台 P9000G7 的 SEL 全是 `Transition to Non-critical`（BMC 时间同步失败 / 插槽链路降级），
#   却被判「2 条 / 1 条 Critical 未解除」→ 整机判不合格。
SEL_CRIT=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" \
    | sed -E 's/[Nn]on-[Cc]ritical//g; s/[Nn]on [Cc]ritical//g' | grep -ciE "critical|fatal")
SEL_PCIE_ERR=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" | grep -viE "Version Change|Hardware change detected" \
        | grep -icE "pcie|aer|uncorrectable")

# v1.53.37：SEL 的 PCIe 记录再分**严重级别**——`Uncorrectable/Uncorrected/Fatal` 才是真损坏，
#   `PCI PERR`（奇偶错，链路可纠正）属「持续纠错但不破坏数据」。报告/验收据此分级：
#   不可纠正 → FAIL；仅可纠正 → WARN（与「PCIe AER 错误」项口径一致，避免同一链路被双重判死）。
SEL_PCIE_ERR_UNCORR=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
    | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" \
    | grep -viE "Version Change|Hardware change detected" \
    | grep -icE "uncorrectable|uncorrected|fatal" 2>/dev/null || true)
SEL_PCIE_ERR_UNCORR=${SEL_PCIE_ERR_UNCORR:-0}
SEL_PCIE_ERR_HISTORY=0

# ─── v1.53.36：SEL 里的 PCIe 记录要区分「历史 / 当前」───
# 背景（实测 8×MI300X G7768 M6）：SEL 有 251 条 `PCI PERR`，时间全在 2020-01/02，
#   而同一份 SEL 的最新事件已是 2026-01 —— 说明记录当时 BMC 时钟未校准（出厂前/产线烧机）。
#   直接渲染「251 条 PCIe 错误」会让客户当成当前链路故障（该机 OS 侧 AER 为 0、125 条链路全满速）。
# 判据：PCIe 记录的最新一天比 SEL 最新事件早 90 天以上 → 标「历史记录」，否则给时间跨度。
SEL_PCIE_ERR_NOTE=""; SEL_PCIE_ERR_SPAN=""
if [ "${SEL_PCIE_ERR:-0}" -gt 0 ] 2>/dev/null; then
    _sel_plain=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
        | grep -vE "Could not open|Unable|No such file|command failed|device at /dev")
    _pcie_es=$(printf '%s\n' "$_sel_plain" | grep -viE "Version Change|Hardware change detected" \
        | grep -iE "pcie|aer|uncorrectable" | grep -oE "[0-9]{2}/[0-9]{2}/[0-9]{4}" \
        | while read -r _d; do LC_ALL=C date -d "$_d" +%s 2>/dev/null; done | sort -n)
    _all_es=$(printf '%s\n' "$_sel_plain" | grep -oE "[0-9]{2}/[0-9]{2}/[0-9]{4}" \
        | while read -r _d; do LC_ALL=C date -d "$_d" +%s 2>/dev/null; done | sort -n)
    if [ -n "$_pcie_es" ]; then
        _p_first=$(printf '%s\n' "$_pcie_es" | head -1)
        _p_last=$(printf '%s\n' "$_pcie_es" | tail -1)
        _a_last=$(printf '%s\n' "$_all_es" | tail -1)
        SEL_PCIE_ERR_SPAN="$(LC_ALL=C date -d "@$_p_first" +%Y-%m-%d) ~ $(LC_ALL=C date -d "@$_p_last" +%Y-%m-%d)"
        if [ -n "$_a_last" ] && [ "$(( (_a_last - _p_last) / 86400 ))" -ge 90 ] 2>/dev/null; then
            SEL_PCIE_ERR_HISTORY=1
            SEL_PCIE_ERR_NOTE="，**全部为历史记录**（${SEL_PCIE_ERR_SPAN}，比 SEL 最新事件早 $(( (_a_last - _p_last) / 86400 )) 天，当时 BMC 时钟未校准）——非当前链路故障"
        else
            SEL_PCIE_ERR_NOTE="（时间跨度 ${SEL_PCIE_ERR_SPAN}）"
        fi
    fi
fi

# ─── v1.48.86：SEL 告警终态（未解除 / 已自愈）───
# SEL 的 Asserted/Deasserted 是**同一事件的进入/解除两态**：同「传感器 + 事件类型」出现
# Deasserted 即表示该项已恢复正常。旧实现只用 `grep -ciE "critical|fatal"` 数行，
# 会把 Deasserted 行（其事件描述里同样含 "Critical" 字样）也算作告警 ——
# 实测 A100 机 2022 年风扇瞬停事件 4 条（2 Asserted + 2 Deasserted，19 秒后自愈）
# 被报成"2 条 Critical"→ FAIL，判定与事实相反。
# 规则：Critical 级 Asserted 事件，若存在同键 Deasserted → 已自愈（SEL_CRIT_RECOVERED），
#       否则视为当前仍未解除（SEL_CRIT_UNRESOLVED，才是真故障）。
# 累积型事件（Uncorrectable ECC 等）天然没有 Deassert 配对，会自动落到 UNRESOLVED，规则自洽。
# v1.57.3：两类**常见非严重** SEL 事件单独识别并如实说明（不参与 Critical 判定）：
#   - BMCTimeSychFail：BMC 未与外部时间源同步（内网通常无 NTP）→ SEL 时间戳可能偏差
#   - Slot/Connector Link/Health 的 "Transition to Non-critical/OK"：插槽/连接器链路状态变化
# v1.58.0：**FRU 读取完整性**——BMC 自身会用 `Management Subsys Health / FRU failure`
#   点亮前面板故障灯（实测一台 P9000G7 137 条 SEL 里只有 2 条 warning，全是 FRU failure，
#   其余全 ok，但机器亮红灯）。采集端 `ipmitool fru print` 遇到读不出的 FRU 会打印
#   `Unknown FRU header version 0x00`，而该 FRU 的块内没有任何 Board/Product/Chassis 字段。
#   判据：**块内无任何 SN/PN 字段且未标 `Device not present`** → 该 FRU 读不出；
#   `Device not present` 是"槽位没装设备"（如未装网卡），不算故障。
FRU_DATA_OK=0
FRU_POP_N=0
FRU_BAD_N=0
FRU_BAD_LIST=""
FRU_FAIL_REASON=""
_fru_log="${BMC_DIR}/ipmi_fru.log"
_fru_has_content "$_fru_log" || _fru_log="${BMC_DIR}/ipmi_fru_all.log"
# v1.62.23：同上——两块全量都空时退回摘要，至少能取整机/主板/机箱字段
if ! _fru_has_content "$_fru_log" || ! grep -q "FRU Device Description" "$_fru_log" 2>/dev/null; then
    _fru_sum2="${BMC_DIR}/ipmi_fru_summary.log"
    if [ -s "$_fru_sum2" ] && grep -qE "^[[:space:]]*(Product|Board|Chassis)" "$_fru_sum2" 2>/dev/null; then
        _fru_log="$_fru_sum2"
        FRU_SUMMARY_ONLY=1   # 只有摘要（无逐设备块）→ 字段可用，但 FRU 设备清单与逐块完整性不可判
    fi
fi
# v1.62.1：FRU 取不到时**给出原因**——旧实现只写「未取到 FRU 数据」，运维无法判断是
#   超时（BMC 慢）、权限、还是 ipmitool 缺失。实测一台机器 ipmi_fru.log 里
#   `# --- exit code: 124, [ 30.01s ] ---`（超时），报告却是干巴巴一句「未取到」。
if [ ! -s "$_fru_log" ]; then
    FRU_FAIL_REASON="无 FRU 日志（ipmitool 未安装 / BMC 模块未启用）"
else
    _fru_rc=$(grep -oE 'exit code: [0-9]+' "$_fru_log" 2>/dev/null | tail -1 | grep -oE '[0-9]+')
    case "${_fru_rc:-}" in
        124) FRU_FAIL_REASON="采集超时（ipmitool fru print 超时未返回，BMC 响应慢；可调大 IPMI_TIMEOUT 后复采）" ;;
        0|"") ;;
        *)   FRU_FAIL_REASON="ipmitool 退出码 ${_fru_rc}（权限不足或 BMC 拒绝）" ;;
    esac
    if [ -z "$FRU_FAIL_REASON" ] && ! grep -q 'FRU Device Description' "$_fru_log" 2>/dev/null; then
        FRU_FAIL_REASON="BMC 返回内容为空（FRU 未填充或读取被拒）"
    fi
fi
if [ -s "$_fru_log" ] && grep -q 'FRU Device Description' "$_fru_log" 2>/dev/null; then
    FRU_DATA_OK=1
    _fru_stat=$(LC_ALL=C awk '
        function flush() {
            if (name == "") return
            if (np)      { print "SKIP|" name; np=0 }
            else if (rd) { print "OK|" name;   rd=0 }
            else         { print "BAD|" name }
            name=""
        }
        /^#/ { next }
        /FRU Device Description/ {
            flush()
            name=$0
            sub(/.*FRU Device Description[ ]*:[ ]*/, "", name)
            sub(/[ ]*\(ID [0-9]+\)$/, "", name)
            rd=0; np=0; bad=0
            next
        }
        {
            # 「Device not present」= 槽位没装设备（如未装网卡），不算故障；
            # 其余出现 **任意 "字段: 值" 行** 即视为该 FRU 内容可读——不枚举具体字段名，
            # 免得 Board Extra / Asset Tag / Custom Field 这类少见字段被漏判成"读不出"。
            if ($0 ~ /Device not present/) np=1
            else if ($0 ~ /^[ ]*[A-Za-z][A-Za-z0-9 .\/_-]*[ ]*:/) {
                # v1.67.3：字段存在 ≠ 内容有效 —— 未编程 EEPROM 实测是 0xFF 填充（GC 到报告里
                #   会写出非法 UTF-8 字节）。值里出现高位字节即判不可读，与 fru_devices.awk 同一口径。
                v = $0
                sub(/^[^:]*:[ ]*/, "", v)
                if (index(v, "\377") > 0 || index(v, "\376") > 0) bad = 1
                else if (v !~ /^[ ]*$/)  rd = 1
            }
        }
        END { flush() }' "$_fru_log" 2>/dev/null)
    if [ -n "$_fru_stat" ]; then
        FRU_POP_N=$(printf '%s\n' "$_fru_stat" | grep -c '^OK|' || true)
        FRU_BAD_N=$(printf '%s\n' "$_fru_stat" | grep -c '^BAD|' || true)
        # 部件短名映射 + 用 bash 拼接（**不用 `paste -d'、'`**：paste 的 -d 只取单字节，
        #   多字节分隔符会往文件里写坏字节，实测让生成的 md 被 grep 判成 binary）
        FRU_BAD_LIST=""
        while IFS= read -r _fn; do
            [ -z "$_fn" ] && continue
            case "$_fn" in
                "Builtin FRU Device") _fl="主板 FRU" ;;
                FCB_FRU)              _fl="FCB 风扇控制板" ;;
                M2_BP_FRU)            _fl="M.2 背板" ;;
                U2_BP0_FRU)           _fl="U.2 背板0" ;;
                U2_BP1_FRU)           _fl="U.2 背板1" ;;
                PCIE_RISER0_FRU)      _fl="后置 riser" ;;
                SW89048CPU0_FRU)      _fl="PCIe 交换板0" ;;
                SW89048CPU1_FRU)      _fl="PCIe 交换板1" ;;
                *)                    _fl="$_fn" ;;
            esac
            FRU_BAD_LIST="${FRU_BAD_LIST}${FRU_BAD_LIST:+、}${_fl}"
        done < <(printf '%s\n' "$_fru_stat" | grep '^BAD|' | sed 's/^BAD|//')
        FRU_POP_N=${FRU_POP_N:-0}; FRU_BAD_N=${FRU_BAD_N:-0}
    fi
    # v1.67.3：**口径统一**——以 FRU_DEVICES（判据=SN/部件号是否可读）为准。
    #   上面那段内联 awk 只要段内有「字段: 值」就算可读，而实测 GPU_MB_FRU(193) 的
    #   Chassis Type 是正常 ASCII、SN/部件号却是 0xFF 填充，于是「FRU 完整性」说全可读、
    #   紧接着「FRU 设备」又列出 1 个异常 —— 同一台机两行结论矛盾。
    if [ -n "${FRU_DEVICES:-}" ]; then
        _pop=$(printf '%s
' "$FRU_DEVICES" | grep -vc '|设备未装$' || true)
        _bad=$(printf '%s
' "$FRU_DEVICES" | grep -v '|可读$' | grep -vc '|设备未装$' || true)
        FRU_POP_N=${_pop:-0}
        FRU_BAD_N=${_bad:-0}
        if [ "${FRU_BAD_N:-0}" -gt 0 ]; then
            FRU_BAD_LIST=$(printf '%s
' "$FRU_DEVICES" | grep -v '|可读$' | grep -v '|设备未装$'                 | awk -F'|' '{printf "%s(ID %s)、", $2, $1}' | sed 's/、$//')
        else
            FRU_BAD_LIST=""
        fi
    fi
fi
# SEL 侧的 `FRU failure`（BMC 自判，未解除才算当前故障）
SEL_FRU_FAIL=0
if [ -s "${ipmi_sel_elist}" ] 2>/dev/null; then
    SEL_FRU_FAIL=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
        | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" \
        | grep -i "FRU failure" | grep -ci "asserted" || true)
    SEL_FRU_FAIL=${SEL_FRU_FAIL:-0}
fi

SEL_NONCRIT_NOTES=""
_sel_noncrit=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
    | grep -vE "Could not open|Unable|No such file|command failed|device at /dev" \
    | grep -iE "non-critical" || true)
if [ -n "$_sel_noncrit" ]; then
    _n_ts=$(printf '%s\n' "$_sel_noncrit" | grep -ciE "TimeSychFail" || true)
    _n_lk=$(printf '%s\n' "$_sel_noncrit" | grep -ciE "Link_Status|Health_Status" || true)
    _n_ts=${_n_ts:-0}; _n_lk=${_n_lk:-0}
    [ "$_n_ts" -gt 0 ] 2>/dev/null && SEL_NONCRIT_NOTES="BMC 时间同步失败 ${_n_ts} 次（BMC 未接外部时间源，内网无 NTP 时属常态；SEL 时间戳可能偏差，不影响硬件判定）"
    [ "$_n_lk" -gt 0 ] 2>/dev/null && SEL_NONCRIT_NOTES="${SEL_NONCRIT_NOTES}${SEL_NONCRIT_NOTES:+<br>}插槽/连接器链路状态降级 ${_n_lk} 次（Transition to Non-critical，非 Critical；当前传感器状态见 SDR）"
fi

# v1.59.0：**掉电/重启频次统计**——SEL 里 AC lost / Power off / warm reset 的数量能一眼看出
#   这台机是否被反复断电（验收现场常见，非硬件故障但影响判断与交付记录）；旧报告只有 SEL 总数，
#   215 条里 31 条 AC lost + 39 条 Power off 这种信息被埋没在事件列表里。
SEL_AC_LOST=0; SEL_PWR_OFF=0; SEL_WARM_RESET=0; SEL_HW_CHANGE=0
if [ -s "${ipmi_sel_elist}" ] 2>/dev/null; then
    _sel_cnt=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
        | grep -vE "Could not open|Unable|No such file|command failed|device at /dev")
    SEL_AC_LOST=$(printf '%s\n' "$_sel_cnt" | grep -ciE 'power supply ac lost|ac lost' || true)
    SEL_PWR_OFF=$(printf '%s\n' "$_sel_cnt" | grep -ciE 'power off/down|power unit.*power off' || true)
    SEL_WARM_RESET=$(printf '%s\n' "$_sel_cnt" | grep -ciE 'warm reset|system reset|os initiated.*reset' || true)
    SEL_HW_CHANGE=$(printf '%s\n' "$_sel_cnt" | grep -ciE 'hardware change detected' || true)
    for _v in SEL_AC_LOST SEL_PWR_OFF SEL_WARM_RESET SEL_HW_CHANGE; do
        eval "_n=\${$_v:-0}"; case "$_n" in ''|*[!0-9]*) eval "$_v=0" ;; esac
    done
fi

SEL_CRIT_UNRESOLVED=0
SEL_CRIT_RECOVERED=0
if [ -f "${ipmi_sel_elist}" ]; then
    _sel_stat=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
        | grep -vE "Could not open|Unable|No such file|command failed|device at /dev|^$" \
        | awk -F'|' '
            # v1.52.16：改为**按时序记录每个键的最后状态**。旧实现只看「该键是否出现过
            #   Deasserted」（rel[k]=1），A→D→A→D→A 这类反复告警只要曾经解除过一次就被
            #   当成「已自愈」，末次仍为 Asserted 的被漏判。实测一台 B300 机报告 2 条未解除，
            #   按时序口径实为 8 条（风扇 Lower Critical 反复触发、末次未恢复）。
            #   前提：ipmitool sel elist 输出按时间升序（SEL 即按时间追加），后行覆盖前行。
            # v1.52.20：同时收集「断电类事件」的时间戳，供下方判定未解除告警是否由掉电导致。
            NF>=6 {
                d=$2; t=$3; s=$4; e=$5; st=$6
                gsub(/^ +| +$/,"",d); gsub(/^ +| +$/,"",t)
                gsub(/^ +| +$/,"",s); gsub(/^ +| +$/,"",e); gsub(/^ +| +$/,"",st)
                ts = d " " t
                # 断电特征：Power Supply/Power Unit 的 AC lost / Power off/down。
                #   这些时刻的传感器告警（风扇转速 0、温度骤降）是掉电导致，不是硬件故障——
                #   实测一台 B300 机 8 条未解除的风扇 Lower Critical 全部落在同一秒，
                #   且该秒同时有 Power Supply AC lost（`Reading 0 < Threshold 609 RPM` 印证）。
                if (tolower(s) ~ /power supply|power unit/ && tolower(e) ~ /ac lost|power off|power down/) pwr[ts]=1
                # v1.57.3：剔除 "Non-critical"（"Transition to Non-critical from OK" 属降级到非严重，
                #   不是 Critical 告警）；non-recoverable 仍保留为严重级。
                ee = tolower(e)
                gsub(/non-critical|non critical/, "", ee)
                if (ee !~ /critical|fatal|non-recoverable|nonrecoverable/) next
                k=s"|"e
                if (!(k in seen)) { seen[k]=1; order[++n]=k }
                last[k]=st; lastts[k]=ts
            }
            END {
                u=0; r=0; p=0
                for (i=1;i<=n;i++) {
                    k=order[i]
                    if (last[k]=="Asserted") { u++; if (lastts[k] in pwr) p++ } else r++
                }
                printf "%d %d %d", u, r, p
            }')
    SEL_CRIT_UNRESOLVED="${_sel_stat%% *}"
    _sel_rest="${_sel_stat#* }"
    SEL_CRIT_RECOVERED="${_sel_rest%% *}"
    SEL_CRIT_POWER_CAUSED="${_sel_rest##* }"
    : "${SEL_CRIT_UNRESOLVED:=0}"; : "${SEL_CRIT_RECOVERED:=0}"; : "${SEL_CRIT_POWER_CAUSED:=0}"
fi
# 已解除事件的日期（供报告文案标注"何时自愈"）
SEL_RECOVERED_WHEN=""
if [ "${SEL_CRIT_RECOVERED:-0}" -gt 0 ] 2>/dev/null; then
    SEL_RECOVERED_WHEN=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
        | grep -vE "Could not open|Unable|No such file|command failed|device at /dev|^$" \
        | awk -F'|' '{st=$6; gsub(/^ +| +$/,"",st); if(st=="Deasserted"){d=$2; gsub(/^ +| +$/,"",d); print d}}' \
        | sort -u | head -1)
fi

# 自愈告警的事件描述（v1.68.17：验收文案直接点出是什么告警，如 Temperature HGX RTMER Temp）
#   v1.68.20：只列 Critical 事件（与 SEL_CRIT_* 同口径：剔除非 Critical 的 Non-critical，实测把
#   「Upper Non-critical going high」也列进「N 条 Critical（…）」里），且全部列出（原先 head -3
#   会把第 4 个 GPU 截掉）；分隔用 join_lines（paste 多字节分隔符会产生非法 UTF-8）
SEL_RECOVERED_DESC=""
if [ "${SEL_CRIT_RECOVERED:-0}" -gt 0 ] 2>/dev/null; then
    SEL_RECOVERED_DESC=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null \
        | grep -vE "Could not open|Unable|No such file|command failed|device at /dev|^$" \
        | awk -F'|' '{st=$6; gsub(/^ +| +$/,"",st);
              if (st=="Deasserted") { s=$4; e=$5; gsub(/^ +| +$/,"",s); gsub(/^ +| +$/,"",e);
                  ee=tolower(e); gsub(/non-critical|non critical/,"",ee);
                  if (ee ~ /critical|fatal|non-recoverable|nonrecoverable/) print s " " e }}' \
        | sort -u | join_lines '、')
fi

# SEL 告警级事件明细（只列 Critical/Error/PCIe/告警类，过滤 Boot/Timestamp 等常规噪声事件）
SEL_DETAILS=""
if [ -f "${ipmi_sel_elist}" ]; then
    SEL_DETAILS=$(grep -v "^#" "${ipmi_sel_elist}" 2>/dev/null | grep -vE "Could not open|Unable|No such file|command failed|device at /dev|^$" | grep -iE "critical|fatal|warning|error|fail|pcie|aer|uncorrectable|uncorrected|thermal|voltage|power fault" | tail -20 | awk -F'|' '{
        gsub(/^ +| +$/,"",$2); gsub(/^ +| +$/,"",$3)
        gsub(/^ +| +$/,"",$4); gsub(/^ +| +$/,"",$5); gsub(/^ +| +$/,"",$6)
        # v1.68.17：描述后附状态（Asserted/Deasserted）——旧输出把成对的两行显示得一模一样，
        #   看不出哪条已自愈（实测 B200 机 Temperature 告警 Asserted+Deasserted 两条并列）。
        desc=$5
        if($6!="") desc=desc "（" $6 "）"
        if($2!="") printf "%d|%s|%s|%s|%s\n", NR, $2, $3, $4, desc
    }')
fi

# ─── 线缆配对检测（同一根线两端 EEPROM serial 相同） ───
#   判据演进（三次实测迭代）：
#   ① v1.48.x 首见即记 → 同一 SN 多口时输出一堆假配对（mlx5_0↔mlx5_1、mlx5_0↔mlx5_18…）；
#   ② v1.67.37 改为「恰好 2 口共享」→ 在**双 PF 卡**上又过度保守：同一物理口的 PF0/PF1
#      会读到同一个模块 SN，导致一根线被算成 4 个"口"（实测 B300：4 个 SN × 4 口），
#      于是把真实配对判成"批次号"而不敢配；
#   ③ v1.67.39（本版）：先用 ibdev2netdev / mst status 建 CA→BDF 映射，**按 BDF 去 function
#      折叠成物理卡**，再按"恰好 2 张卡共享同一 SN"配对；≥3 张卡才判批次号。
#      实测校验：B300 机折叠后得到 4 对，与断口联动法（ib_pair_finder 扰动）结果 4/4 一致。
declare -A CA2BDF
for _mf in "${NET_DIR}/ibdev2netdev_v.log" "${NET_DIR}/ibdev2netdev.log" "${NET_DIR}/mst_status.log"; do
    [ -f "$_mf" ] || continue
    while read -r _bdf _ca _rest; do
        case "$_bdf" in [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F].[0-9]) : ;; *) continue ;; esac
        case "$_ca" in mlx5_*) CA2BDF[$_ca]="$_bdf" ;; esac
    done < <(grep -av '^#' "$_mf" 2>/dev/null)
    [ "${#CA2BDF[@]}" -gt 0 ] && break
done
CABLE_PAIRS=""; CABLE_AMBIG=""
declare -A CABLE_SER_CARDS
for f in "${NET_DIR}"/mlxlink_mlx5_*_module.log; do
    [ -f "$f" ] || continue
    dev=$(basename "$f" | sed 's/mlxlink_\(.*\)_module.log/\1/')
    [ -z "$dev" ] && continue
    serial=$(grep -iE "Serial Number|serial number" "$f" | head -1 | cut -d':' -f2- | tr -d ' \t\r')
    { [ -z "$serial" ] || [ "$serial" = "N/A" ]; } && continue
    _bdf="${CA2BDF[$dev]:-}"
    # 折叠键：BDF 去掉 function（00.0/00.1 同属一张卡的同一物理端口组）→ 用 bus:dev
    _card=$(printf '%s' "${_bdf:-$dev}" | sed 's/\.[0-9]*$//')
    case " ${CABLE_SER_CARDS[$serial]:-} " in
        *" $_card "*) : ;;                                     # 同一张卡重复上报，忽略
        *) CABLE_SER_CARDS[$serial]="${CABLE_SER_CARDS[$serial]:-}${CABLE_SER_CARDS[$serial]:+ }${_card}" ;;
    esac
done
for _ser in "${!CABLE_SER_CARDS[@]}"; do
    read -r -a _cl <<< "${CABLE_SER_CARDS[$_ser]}"
    case "${#_cl[@]}" in
        2) CABLE_PAIRS="${CABLE_PAIRS}$(printf '%s' "${_cl[0]}" | sed 's/^[0-9a-fA-F]*://')↔$(printf '%s' "${_cl[1]}" | sed 's/^[0-9a-fA-F]*://')," ;;
        *) [ "${#_cl[@]}" -ge 3 ] && CABLE_AMBIG="${CABLE_AMBIG}${_ser}×${#_cl[@]}," ;;
    esac
done
CABLE_PAIRS=$(printf '%s' "$CABLE_PAIRS" | sed 's/,$//')
CABLE_AMBIG=$(printf '%s' "$CABLE_AMBIG" | sed 's/,$//')

# ─── v1.54.26：网卡协议模式（IB/ETH）与 SR-IOV（数据早有，报告此前不展示）──────────
#   实测差异真实存在：DGX A100 的 SWB 口 P1 全 IB，但双口卡的 P2 有 8 口跑 ETH；
#   SRIOV_EN 也因交付配置不同（DGX 12 张卡全 False/VF=0，B200 全 True/VF=16）。
#   这些是「客户配了 IB 却跑 ETH」「SR-IOV 没开」这类核对项的直接证据。
NIC_LT_IB=0; NIC_LT_ETH=0; NIC_LT_OTHER=0
NIC_SRIOV_ON=0; NIC_SRIOV_OFF=0; NIC_SRIOV_VF=0
if [ -d "${NET_DIR}" ]; then
    for _mf in "${NET_DIR}"/mlxconfig_mlx5_*.log; do
        [ -f "$_mf" ] || continue
        case "$_mf" in *_linktype.log) continue ;; esac   # 跳过派生的精简日志，避免重复计数
        while IFS= read -r _lt; do
            case "$_lt" in
                IB*)  NIC_LT_IB=$((NIC_LT_IB+1)) ;;
                ETH*) NIC_LT_ETH=$((NIC_LT_ETH+1)) ;;
                "")   : ;;
                *)    NIC_LT_OTHER=$((NIC_LT_OTHER+1)) ;;
            esac
        done < <(grep -hoE "LINK_TYPE_P[0-9]+[ ]+[A-Za-z()0-9]+" "$_mf" 2>/dev/null | awk '{print $2}')
        _sr=$(grep -m1 -oE "SRIOV_EN[ ]+[A-Za-z()0-9]+" "$_mf" 2>/dev/null | awk '{print $2}')
        case "$_sr" in
            True*) NIC_SRIOV_ON=$((NIC_SRIOV_ON+1)) ;;
            False*) NIC_SRIOV_OFF=$((NIC_SRIOV_OFF+1)) ;;
        esac
        _vf=$(grep -m1 -oE "NUM_OF_VFS[ ]+[0-9]+" "$_mf" 2>/dev/null | awk '{print $2}')
        [ -n "${_vf:-}" ] && [ "$_vf" -gt "${NIC_SRIOV_VF:-0}" ] 2>/dev/null && NIC_SRIOV_VF="$_vf"
    done
fi
NIC_LINKTYPE_SUMMARY=""
if [ $((NIC_LT_IB+NIC_LT_ETH+NIC_LT_OTHER)) -gt 0 ]; then
    NIC_LINKTYPE_SUMMARY="${NIC_LT_IB} 口 IB"
    [ "$NIC_LT_ETH" -gt 0 ] && NIC_LINKTYPE_SUMMARY="${NIC_LINKTYPE_SUMMARY} · ${NIC_LT_ETH} 口 ETH"
    [ "$NIC_LT_OTHER" -gt 0 ] && NIC_LINKTYPE_SUMMARY="${NIC_LINKTYPE_SUMMARY} · ${NIC_LT_OTHER} 口其他"
fi
NIC_SRIOV_SUMMARY=""
if [ $((NIC_SRIOV_ON+NIC_SRIOV_OFF)) -gt 0 ]; then
    if [ "$NIC_SRIOV_ON" -gt 0 ] && [ "$NIC_SRIOV_OFF" -gt 0 ]; then
        NIC_SRIOV_SUMMARY="部分启用（Mellanox 卡：${NIC_SRIOV_ON} 张启用 / ${NIC_SRIOV_OFF} 张关闭，最大 VF=${NIC_SRIOV_VF}）"
    elif [ "$NIC_SRIOV_ON" -gt 0 ]; then
        NIC_SRIOV_SUMMARY="启用（${NIC_SRIOV_ON} 张 Mellanox 卡，最大 VF=${NIC_SRIOV_VF}；非 Mellanox 网卡不适用）"
    else
        NIC_SRIOV_SUMMARY="关闭（${NIC_SRIOV_OFF} 张 Mellanox 卡，VF=0；非 Mellanox 网卡不适用）"
    fi
fi

# ── v1.67.41：HMC 三态/固件版本判定放在**文件末尾**（所有来源都已解析完）──
#   此前放在 FRU 之后，而 Chassis 集合成员的 HMC SN 解析在其后 → 明明有 SN 却判成「未发现」。
HMC_FW_VER=""
if [ -f "${redfish_chassis:-}" ]; then
    HMC_FW_VER=$(grep -a 'hmc-probe: HMC 固件版本' "${redfish_chassis}" 2>/dev/null | head -1 \
                 | sed 's/.*HMC 固件版本 *//' | tr -d '\r' | sed 's/^ *//; s/ *$//')
fi
# v1.68.25：AMI BMC Web API 的 HGX 固件清单也有 HGX_FW_BMC_0（HMC 本体固件版本）
_ami_hmc_fw=""
if [ -f "${AMI_FW_LOG:-${BMC_DIR}/ami_fw_versions.log}" ]; then
    _ami_hmc_fw=$(grep -a '^HGX_FW_BMC_0=' "${AMI_FW_LOG:-${BMC_DIR}/ami_fw_versions.log}" 2>/dev/null | head -1 \
                  | cut -d= -f2- | tr -d '\r' | sed 's/^ *//; s/ *$//')
    [ -z "${HMC_FW_VER:-}" ] && HMC_FW_VER="${_ami_hmc_fw:-}"
fi
_hmc_on_board=0
if [ -f "${redfish_chassis:-}" ] && grep -qa 'hmc-probe:.*HGX_FW_BMC_0.*在位' "${redfish_chassis}" 2>/dev/null; then
    _hmc_on_board=1
fi
if [ -n "${_ami_hmc_fw:-}" ]; then
    _hmc_on_board=1
fi
if [ "${REDFISH_OK:-0}" -ne 1 ] && [ -z "$HMC_CARD_SN" ]; then
    HMC_STATE=""          # v1.67.44：没采带外就不判"未发现"——没试过 ≠ 不存在
elif [ -n "$HMC_CARD_SN" ]; then
    HMC_STATE="sn"
elif [ "${_hmc_on_board:-0}" = "1" ]; then
    HMC_STATE="present_no_sn"
elif [ -f "${redfish_chassis:-}" ] && grep -qa 'hmc-probe:' "${redfish_chassis}" 2>/dev/null; then
    HMC_STATE="absent"
fi
