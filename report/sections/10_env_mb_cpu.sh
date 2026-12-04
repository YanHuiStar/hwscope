#!/bin/bash
# =============================================================================
# HwScope - 变量解析：环境/OS + 主板 + CPU + 内存
# report/sections/10_env_mb_cpu.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
# ─── 环境（OS/内核/驱动/CUDA） ───
OS_DIR="${OUT}/os"
load_manifest "${OS_DIR}" os_release "os-release.log"
load_manifest "${OS_DIR}" os_uname "uname.log"
OS_NAME=$(grep -m1 "PRETTY_NAME" "${os_release}" 2>/dev/null | cut -d'"' -f2)
KERNEL=$(grep -m1 -v "^#" "${os_uname}" 2>/dev/null | awk '{print $3}')
GPU_DIR="${OUT}/gpu"
load_manifest "${GPU_DIR}" gpu_full "gpu_full.log"
# PCIe 拓扑（lspci 直读型号用，走 manifest 解耦）
PCIE_DIR="${OUT}/pcie"
load_manifest "${PCIE_DIR}" lspci_all "lspci_all.log"
# PCIe Fabric Switch（PEX89xxx/PEX97xxx/Switchtec）：提取无条件（JSON 字段需要原始检测值）；
# MD/TXT 展示仅在无 GPU 时（有 GPU 的一体化/SXM 主机主板也带 PEX89，单独展示会误导为"机头"）
FABRIC_SW=""
if [ -f "${lspci_all}" ]; then
    FABRIC_SW=$(grep -v "^#" "${lspci_all}" 2>/dev/null | grep -oiE "PEX89[0-9xX]*|PEX97[0-9xX]*|Switchtec [A-Za-z0-9]+" | sort -u | tr '\n' ',' | sed 's/,$//')
fi

# ─── PCIe 拓扑与链路（v1.41.0：交付验收看 PEX 枚举 + 关键链路满速/降速）───
load_manifest "${PCIE_DIR}" pcie_full "pcie_full.log"
load_manifest "${PCIE_DIR}" pcie_speed_width "pcie_speed_width.log"
# PEX Fabric Switch 汇总（型号 × 数量——lspci 每个 switch 端口都是独立 bridge 设备，
# 明细行会爆炸；交付核对看"有哪些 switch、共多少端口"）
PCIE_PEX_DETAILS=""
if [ -f "${lspci_all}" ]; then
    PCIE_PEX_DETAILS=$(grep -v "^#" "${lspci_all}" 2>/dev/null | grep -oiE "PEX89[0-9xX]*|PEX97[0-9xX]*|Switchtec [A-Za-z0-9]+" | sort | uniq -c | awk '{printf "%s ×%d; ", $2, $1}' | sed 's/; $//')
fi
# 降速/降宽检测（pcie_full.log 按设备块解析 LnkCap vs LnkSta；排除空闲 Gen1 x16——PEX 下行未接模组/板卡的特征）
# v1.44.0 表格化：全量有效链路三态判定（降速/管理芯片/满速）；排序 = 管理芯片排后（非 0 列升序） + BDF 升序
PCIE_SLOW_LINKS=""
PCIE_LINKS_TOTAL=0
PCIE_LINK_TABLE=""       # 全量链路行：BDF|设备|LnkCap|LnkSta|判定（排序 = 管理芯片排后 + BDF 升序）
PCIE_SLOW_COUNT=0
PCIE_MGMT_COUNT=0
  PCIE_ONBOARD_LOW_COUNT=0
PCIE_PERIPH_COUNT=0      # v1.53.20：外设固有（USB 主控等）行数，从满速单列出来
PCIE_BRIDGE_NEG_COUNT=0  # bridge 下游协商行数（v1.44.3：附录标注"协商（下游能力）"，从"满速"统计中分离）
# v1.51.8：上游父桥端口能力表（child_bus → 该父桥 LnkCap 原文）
#   判据依据：Root Port / Switch 端口的 Link Capabilities 描述「它到下游设备这条链路」的能力上限。
#   为什么需要：端点自己报的 LnkCap 是芯片能力（实测 Mellanox CX-7 报 Gen4 x2，而它所在
#   root port 只支持 Gen3 x2）——拿芯片能力当基准会把「已跑满端口天花板」误判成降速。
PCIE_UP_CAP=""
# v1.56.0：SMBIOS Type 9 槽位表里的 bus 集合——有槽位声明 = 插槽卡（降级要报），
#   无声明 = 板载设备（BOSS/内置 NVMe、板载 LOM、板载控制器），其宽度由主板走线决定。
#   实测 7 台 Dell XE9680 全部因 01:00.0(Marvell 88NR2241 BOSS) x8→x4、
#   02:00.x(BCM5720 千兆 LOM) x2→x1、81:00.1(PMC 板载控制器) x16→x2 报 WARN，
#   而这些 bus 在 SMBIOS 里均无槽位声明。
PCIE_SLOT_BUSES=""
if [ -f "${OUT}/motherboard/dmidecode_slot.log" ]; then
_mb_dir="${OUT}/motherboard"   # MB_DIR 在本文件靠后才赋值，此处不能用
    PCIE_SLOT_BUSES=$(grep -iE "Bus Address:" "${_mb_dir}/dmidecode_slot.log" 2>/dev/null \
        | sed "s/.*Bus Address:[[:space:]]*//" \
        | awk -F: '{ bus = (NF >= 3) ? $2 : $1; sub(/^0+/, "", bus); if (bus == "") bus = "0"; print bus }' \
        | sort -u | tr '\n' ',' | sed 's/,$//')
fi
# v1.56.6（代码审查中-2）：Type 9 槽位表**不完整**时不能据此判"板载"——白牌机常常只声明部分槽位，
#   真插槽卡会因"无声明"被归进板载、从降速统计里剔除（漏报方向，最危险）。
#   判据：声明的槽位少于 2 条 → 视为不可靠，清空集合 → awk 侧回退为「按插槽卡从严判定」。
PCIE_SLOT_TRUST=0
if [ -n "${PCIE_SLOT_BUSES:-}" ]; then
    _slot_n=$(grep -ciE 'Bus Address:' "${_mb_dir}/dmidecode_slot.log" 2>/dev/null || echo 0)
    if [ "${_slot_n:-0}" -ge 2 ] 2>/dev/null; then
        PCIE_SLOT_TRUST=1
    else
        PCIE_SLOT_BUSES=""      # 不可靠 → 不启用板载判定，宁可多报也不漏
    fi
fi
if [ -f "${pcie_full}" ]; then
    # ─── v1.62.1：VPD（lspci -vv 的 Vital Product Data）逐设备提取 ───────────────
    # 为什么：网卡「部件号」原先只能显示型号串——Mellanox 恰好型号即 P/N，Broadcom 等
    #   板载控制器只有芯片名（BCM95720），对不上采购单；而 VPD 里 IEEE 标准字段
    #   `[PN] Part number` / `[SN] Serial number` / `[EC] Engineering changes` 才是
    #   厂商声明的部件号与序列号（实测 CX-7 HHHL：PN=MCX75310AAS-NEAT、SN=MT2503J02GMZ、EC=AB）。
    # 输出：每行 "bdf|PN|SN|EC"（无 VPD 的设备不出现）
    PCIE_VPD_MAP=$(awk '
        BEGIN { inb = 0 }
        /^([0-9a-f]+:)?[0-9a-f]{2}:[0-9a-f]{2}\.[0-9]/ { bdf = $1; inb = 0; pn = ""; sn = ""; ec = "" }
        /Vital Product Data/ { inb = 1; next }
        inb && /\[PN\] Part number:/ { pn = $0; sub(/.*Part number:[ \t]*/, "", pn); next }
        inb && /\[SN\] Serial number:/ { sn = $0; sub(/.*Serial number:[ \t]*/, "", sn); next }
        inb && /\[EC\] Engineering changes:/ { ec = $0; sub(/.*changes:[ \t]*/, "", ec); next }
        inb && /^[ \t]*End[ \t]*$/ {
            gsub(/[ \t]+$/, "", pn); gsub(/[ \t]+$/, "", sn); gsub(/[ \t]+$/, "", ec)
            if (bdf != "" && (pn != "" || sn != "")) printf "%s|%s|%s|%s\n", bdf, pn, sn, ec
            inb = 0
        }
    ' "${pcie_full}" 2>/dev/null)
fi

if [ -f "${pcie_full}" ]; then
    PCIE_UP_CAP=$(awk '
        /^([0-9a-f]+:)?[0-9a-f]{2}:[0-9a-f]{2}\.[0-9]/ {
            if (sec != "" && cap != "") { s2=sec; sub(/^0+/,"",s2); if (s2=="") s2="0"; print s2"|"cap }
            sec=""; cap=""
            isbr = ($0 ~ /PCI bridge|PCIe bridge|Host bridge/) ? 1 : 0
            next
        }
        isbr && /LnkCap:/ { cap = $0 }
        isbr && /Bus: primary/ { if (match($0, /secondary=[0-9a-f]+/)) sec = substr($0, RSTART+10, RLENGTH-10) }
        END { if (sec != "" && cap != "") { s2=sec; sub(/^0+/,"",s2); if (s2=="") s2="0"; print s2"|"cap } }
    ' "${pcie_full}" 2>/dev/null | sort -u)
fi

if [ -f "${pcie_full}" ]; then
    PCIE_LINK_TABLE=$(awk -v upmap="${PCIE_UP_CAP}" -v slotbuses="${PCIE_SLOT_BUSES}" '
        # v1.51.5：BDF 块头兼容两位域（00:00.0）与四位域（0000:00:00.0）——lspci 在**多 PCI 域平台**
        #   默认输出带域名，旧写法 [0-9a-f]{2}: 只认两位 → 块头永不匹配 → check() 从不被调用
        #   → 链路表恒空 → 报告误写「旧采集无 pcie_full」（实测该机 pcie_full.log 有 16203 行/179 条 LnkCap）
        BEGIN { nu = split(upmap, _L, "\n"); for (_i = 1; _i <= nu; _i++) { if (_L[_i] == "") continue; split(_L[_i], _kv, "|"); if (_kv[1] != "") UPM[_kv[1]] = _kv[2] }; ns = split(slotbuses, _S, ","); for (_j = 1; _j <= ns; _j++) if (_S[_j] != "") SBS[_S[_j]] = 1 }
        /^([0-9a-f]+:)?[0-9a-f]{2}:[0-9a-f]{2}\.[0-9]/ { if (b != "") check(); b=$1; d=substr($0,index($0,$2)); c=""; s="" }
        /LnkCap:/ { c=$0 }
        /LnkSta:/ { s=$0 }
        END { if (b != "") check() }
        function spd(x,   t) { t=x; sub(/.*Speed /,"",t); sub(/GT\/s.*/,"",t); gsub(/ /,"",t); return t+0 }
        function wdt(x,   t) { t=x; sub(/.*Width /,"",t); sub(/,.*/,"",t); gsub(/[^0-9]/,"",t); return t+0 }
        function gname(x) { if (x >= 31.9) return "Gen5"; if (x >= 15.9) return "Gen4"; if (x >= 7.9) return "Gen3"; if (x >= 4.9) return "Gen2"; return "Gen1" }
        function fmt(w, s) { return "x" w " " gname(s) }
        function mn(a, b) { return (a < b) ? a : b }
        function check(   csp,cwd,ssp,swd,mgmt,periph,verdict,isbridge,devbus,uc,bases,basew) {
            if (c == "" || s == "") return
            csp=spd(c); cwd=wdt(c); ssp=spd(s); swd=wdt(s)
            if (swd == 0) return            # x0 = 端口未连接（PEX 下行空置）
            # v1.51.8：本链路可达上限 = min(设备芯片能力, 上游父桥端口能力)。
            #   找不到父桥映射时退回设备自身能力（保持旧行为，不劣化）。
            # v1.56.0：原实现 sub(/^[0-9a-f]+:/,"") 无条件剥第一段——对 2 段式 BDF "01:00.0"
            #   会把 bus 本身删掉（只剩 ".0"），上游能力表与槽位表因此全部查不到；
            #   3 段(0000:01:00.0) 取第 2 段、2 段(01:00.0) 取第 1 段。
            nb = split(b, _bp, ":"); devbus = (nb >= 3) ? _bp[2] : _bp[1]
            sub(/^0+/, "", devbus); if (devbus == "") devbus = "0"
            bases = csp; basew = cwd
            if (devbus in UPM) { uc = UPM[devbus]; bases = mn(csp, spd(uc)); basew = mn(cwd, wdt(uc)); }
            isbridge = (d ~ /PCI bridge|PCIe bridge|Host bridge/) ? 1 : 0
            if (isbridge && ssp <= 5 && swd == 16) return  # bridge 端口空闲（Gen1/2 全宽未训练 = 下行未接）
            total++
            mgmt = (d ~ /ASPEED|AST[0-9]+|Matrox|VGA compatible|Display controller/) ? 1 : 0
            # v1.53.20：非关键通路外设——USB 主控 / 串行总线 / 音频 / 信号处理等。
            #   这类设备的链路宽度是**主板设计取舍**，不是数据通路故障：实测华硕 B300 上
            #   ASMedia ASM3042 USB 3.2 Gen1 xHCI 报 LnkCap Gen3 x2 / LnkSta Gen3 x1
            #   （速度满、仅宽度 x1），而 USB 3.2 Gen1（5Gbps）跑 Gen3 x1 绰绰有余。
            #   旧实现只排除 ASPEED/Matrox/VGA，USB 控制器被判「降宽」并拉低验收结论
            #   （实测该机因此由 2 项 WARN 变 3 项 WARN）。改判「外设固有」，不计异常。
            periph = (d ~ /USB controller|USB [0-9.]+ |xHCI|Serial bus controller|SMBus|Audio device|Multimedia audio|Signal processing controller/) ? 1 : 0
            if (mgmt) {
                verdict = "管理芯片固有"
            } else if (periph) {
                verdict = "外设固有"
            # bridge 端口（switch 下行/PCIe 根端口）：LnkSta 反映下游设备能力——x16 口接 x8 卡、
            # Gen4 口接 Gen3 卡均属正常协商（超微 AS-4124GO-NART 实证：PEX880xx 下行挂 Gen3 设备，
            # v1.44.2）。真问题（线缆/接触/插槽）会体现在下游端点自身 LnkCap vs LnkSta——端点判定已覆盖。
            # 故 bridge 一律不判异常（仅附录展示）；端点设备（NIC/GPU/RAID 卡）速率+宽度降均判异常
            } else if (!isbridge && (ssp < bases || swd < basew)) {
                # v1.56.0：无 SMBIOS 槽位声明 = 板载设备，宽度由主板走线决定 → 单列「板载低速位」，不计异常
                # v1.56.14：板载豁免**不适用于加速卡**——SXM/OAM 模组的 GPU 挂在 PCIe switch 下，
                #   其 bus 天然不在 SMBIOS Type 9 槽位表（那是 CPU 直连槽位），于是掉到 Gen1 的 GPU
                #   曾被归为「板载低速位」而免于告警（实测 A100 掉卡机 46:00.0 Gen4→Gen1）。
                isaccel = (d ~ /3D controller|Processing accelerators|VGA compatible controller/) ? 1 : 0
                if (slotbuses != "" && !(devbus in SBS) && !isaccel) {
                    verdict = "板载低速位"
                } else {
                    verdict = (swd < basew && ssp < bases) ? "⚠️ 降宽+降速" : ((swd < basew) ? "⚠️ 降宽" : "⚠️ 降速")
                }
            # v1.44.3：bridge 降速标注"协商（下游能力）"——附录显示不再误写"✓ 满速"（判定仍不计异常）
            } else if (ssp < csp || swd < cwd) {
                verdict = "协商（下游能力）"
            } else {
                verdict = "✓ 满速"
            }
            printf "%d|%s|%s|%s|%s|%s\n", mgmt, b, substr(d,1,58), fmt(cwd,csp), fmt(swd,ssp), verdict
        }
    ' "${pcie_full}" 2>/dev/null | sort -t'|' -k1,1n -k2,2 | cut -d'|' -f2-)
    if [ -n "$PCIE_LINK_TABLE" ]; then
        PCIE_LINKS_TOTAL=$(printf '%s\n' "$PCIE_LINK_TABLE" | grep -c '|')
        PCIE_SLOW_COUNT=$(printf '%s\n' "$PCIE_LINK_TABLE" | grep -c '⚠️')
        PCIE_MGMT_COUNT=$(printf '%s\n' "$PCIE_LINK_TABLE" | grep -c '管理芯片')
        PCIE_PERIPH_COUNT=$(printf '%s\n' "$PCIE_LINK_TABLE" | grep -c '外设固有')
        PCIE_BRIDGE_NEG_COUNT=$(printf '%s\n' "$PCIE_LINK_TABLE" | grep -c '协商（下游能力）')
        PCIE_ONBOARD_LOW_COUNT=$(printf '%s\n' "$PCIE_LINK_TABLE" | grep -c '板载低速位')
        PCIE_SLOW_LINKS=$(printf '%s\n' "$PCIE_LINK_TABLE" | awk -F'|' '$5 ~ /⚠️/ {print $1" "$2" | cap "$3", sta "$4}')
    fi
# 旧采集无 pcie_full：pcie_speed_width.log 是 grep 行流（缺 LnkCap 的设备导致 cap/sta 错配，
# 未连接端口 x0），配对不可靠——不判降速，验收项判 N/A 不计数（v1.41.0 实测教训）
else
    PCIE_LINK_TABLE=""
    PCIE_LINKS_TOTAL=0
fi
# v1.49.19：只有真解析到链路时才给「通过」值——原实现无条件置 1，导致无 PCIe 数据的机器
#   JSON 出现 links_total=0 / links_ok=1 的自相矛盾（MD/TXT/验收对同一情形都判 N/A）。
if [ "${PCIE_LINKS_TOTAL:-0}" -gt 0 ] 2>/dev/null; then
    if [ -n "$PCIE_SLOW_LINKS" ]; then PCIE_LINKS_OK=0; else PCIE_LINKS_OK=1; fi
else
    PCIE_LINKS_OK=0
fi
GPU_DRIVER=$(grep -m1 "Driver Version" "${gpu_full}" 2>/dev/null | cut -d':' -f2- | awk '{print $1}')
GPU_CUDA=$(grep -m1 "CUDA Version" "${gpu_full}" 2>/dev/null | cut -d':' -f2- | awk '{print $1}')

# ─── 主板 ───
MB_DIR="${OUT}/motherboard"
load_manifest "${MB_DIR}" dmidecode_system "dmidecode_system.log"
load_manifest "${MB_DIR}" dmidecode_bios "dmidecode_bios.log"
load_manifest "${MB_DIR}" dmidecode_chassis "dmidecode_chassis.log"
load_manifest "${MB_DIR}" baseboard_summary "baseboard_summary.log"
load_manifest "${MB_DIR}" dmidecode_tpm "dmidecode_tpm.log"
MB_MANUFACTURER=$(extract "Manufacturer" "${dmidecode_system}")
MB_PRODUCT=$(extract "Product Name" "${dmidecode_system}" | sed 's/[[:space:]]*-/-/g; s/^[[:space:]]*//; s/[[:space:]]*$//')
# v1.54.47：SMBIOS 原值可能带多余空格（实测 Supermicro 写成 "AS -4124GO-NART"），
#   展示层规范化为 "AS-4124GO-NART"；JSON 仍写入此规范化值（原值无独立字段，属厂商笔误）
MB_SN=$(extract "Serial Number" "${dmidecode_system}")
# 主板独立 SN（Base Board 与整机 System SN 是不同物理组件序列号，华硕 B300 实测三者各异）
MB_BOARD_SN=$(extract "Serial Number" "${baseboard_summary}")
# v1.62.6：主板**型号**（dmidecode baseboard 的 Product Name，如「P9000G7 MLB」）——
#   报告端用它去 FRU 里挑出真正的「主板」块：英业达/华硕的 FRU Board 段只列子板
#   （4Nvme BP / Rear Riser / SW Board），没有主板记录，按"第一块"取会拿到背板。
MB_BOARD_PRODUCT=$(extract "Product Name" "${baseboard_summary}")
BIOS_VERSION=$(extract "Version" "${dmidecode_bios}" | head -c 80)
CHASSIS_SN=$(extract "Serial Number" "${dmidecode_chassis}")
# ─── v1.62.29：补齐「已采集但报告未用」的主板关键字段 ───────────────────────
#   动机：报告里的「型号」其实是 SMBIOS Type 1 的 System Product Name（整机产品名），
#   真正的主板型号（Baseboard Product Name，如 Z14PN-D32/N Series）从未展示；BIOS 也只有
#   版本号，缺发布日期——而判「BIOS 新旧/是否含某修复」主要靠日期。
MB_BOARD_MODEL="${MB_BOARD_PRODUCT}"                      # 主板型号（Baseboard Product Name）
BIOS_RELEASE_DATE=$(extract "Release Date" "${dmidecode_bios}")
BIOS_VENDOR=$(extract "Vendor" "${dmidecode_bios}")
BIOS_REVISION=$(extract "BIOS Revision" "${dmidecode_bios}")
# SMBIOS 版本决定哪些字段读得到（3.x 才有 TPM/Slot 的完整字段），取 dmidecode 头部那行
SMBIOS_VERSION=$(grep -m1 -oE 'SMBIOS [0-9]+\.[0-9]+(\.[0-9]+)?' "${dmidecode_bios}" 2>/dev/null | awk '{print $2}')
SYSTEM_UUID=$(extract "UUID" "${dmidecode_system}")
SYSTEM_FAMILY=$(extract "Family" "${dmidecode_system}")
MB_ASSET_TAG=$(extract "Asset Tag" "${baseboard_summary}")
# 机箱：dmidecode 的 Type 作为 BMC 未提供时的兜底（BMC 侧更权威，优先）
# 注意：不能只写 "Type" —— extract 是 grep -iE 且不带行锚，会先命中 dmidecode 的
#   头部行 `Handle 0x0300, DMI type 3, 22 bytes`（该行无冒号，cut 退回整行），
#   实测 Dell 机的「机箱类型」因此被渲染成那串 Handle 文本。必须锚定到字段行。
DMI_CHASSIS_TYPE=$(extract "^[[:space:]]*Type:" "${dmidecode_chassis}")
case "${DMI_CHASSIS_TYPE:-}" in
    *Handle*|*DMI\ type*) DMI_CHASSIS_TYPE="" ;;   # 双保险：任何非字段行都不当值用
esac
# TPM：平台不暴露时 dmidecode -t tpm 只有头部两行（Getting SMBIOS data / SMBIOS x.y present）
TPM_INFO=""
if [ -s "${dmidecode_tpm}" ] && grep -qiE 'Specification Version|TPM Device' "${dmidecode_tpm}" 2>/dev/null; then
    _tpm_spec=$(extract "Specification Version" "${dmidecode_tpm}")
    TPM_INFO="${_tpm_spec:-已安装}"
fi

# ─── CPU ───
CPU_DIR="${OUT}/cpu"
load_manifest "${CPU_DIR}" cpu_summary "cpu_summary.log"
load_manifest "${CPU_DIR}" proc_cpuinfo_full "proc_cpuinfo_full.log"
load_manifest "${CPU_DIR}" cpu_stepping "cpu_stepping.log"
load_manifest "${CPU_DIR}" lscpu "lscpu.log"
load_manifest "${CPU_DIR}" dmidecode_processor "dmidecode_processor.log"
CPU_MODEL=$(grep -m1 -iE "^model name" "${cpu_summary}" 2>/dev/null | cut -d':' -f2- | tr -d '\t' | sed 's/^ *//' | head -c 100)
CPU_CORES=$(grep -m1 -iE "^cpu cores|^Core Count" "${cpu_summary}" 2>/dev/null | cut -d':' -f2- | tr -d ' \t')
CPU_SOCKETS=$(grep "physical id" "${proc_cpuinfo_full}" 2>/dev/null | cut -d':' -f2- | sort -u | wc -l)
# 总核心数 = 每颗核心数 × 路数（如 48×2=96），与"每颗核心数"区分展示
CPU_TOTAL_CORES=""
if [ -n "$CPU_CORES" ] && [ "${CPU_SOCKETS:-0}" -gt 0 ] 2>/dev/null; then
    CPU_TOTAL_CORES=$((CPU_CORES * CPU_SOCKETS))
fi
CPU_STEPPING=$(grep -m1 "^Stepping" "${cpu_stepping}" 2>/dev/null | awk '{print $2}')
[ -z "$CPU_STEPPING" ] && CPU_STEPPING=$(grep -m1 "Stepping:" "${lscpu}" 2>/dev/null | awk '{print $2}')
CPU_MAX_SPEED=$(grep -m1 "Max Speed" "${dmidecode_processor}" 2>/dev/null | awk '{print $(NF-1)}')
# v1.60.7：DMI 的 Max Speed 可能是 BIOS 乱填（实测 Xeon 6776P 报 25500 MHz ≈ 25.5GHz），
#   明显不合理的值不能直接进配置单——超 10 GHz 或低于 400 MHz 一律改用 OS 侧 lscpu 的 CPU max MHz。
case "${CPU_MAX_SPEED:-}" in
    ''|*[!0-9]*) : ;;
    *) if [ "$CPU_MAX_SPEED" -gt 10000 ] || [ "$CPU_MAX_SPEED" -lt 400 ]; then
           _os_max=$(grep -m1 "CPU max MHz" "${lscpu}" 2>/dev/null | awk '{print $NF}' | cut -d. -f1)
           case "${_os_max:-}" in ''|*[!0-9]*) : ;; *) CPU_MAX_SPEED="$_os_max" ;; esac
       fi ;;
esac
# "Max Speed: Unknown" 会取到 "Speed:"——非数字置空走 lscpu 回退
echo "$CPU_MAX_SPEED" | grep -qE "^[0-9]+$" || CPU_MAX_SPEED=""
[ -z "$CPU_MAX_SPEED" ] && CPU_MAX_SPEED=$(grep -m1 "CPU max MHz" "${lscpu}" 2>/dev/null | awk '{print $NF}')
CPU_CUR_SPEED=$(grep -m1 "Current Speed" "${dmidecode_processor}" 2>/dev/null | awk '{print $(NF-1)}')
echo "$CPU_CUR_SPEED" | grep -qE "^[0-9]+$" || CPU_CUR_SPEED=""
[ -z "$CPU_CUR_SPEED" ] && CPU_CUR_SPEED=$(grep -m1 "CPU MHz" "${lscpu}" 2>/dev/null | awk '{print $NF}')

# ─── v1.54.26：CPU 频率策略（是否被限频）────────────────────────────────────
#   **只做同源对比**：cpufreq 的 policy 上限（scaling_max_freq） vs 硬件上限（cpuinfo_max_freq）。
#   严禁拿规格书最大频率比 —— EPYC 7742 规格 3.4GHz 而 cpufreq 报 2250（基频）是正常的，
#   那样比会 100% 误报。
load_manifest "${CPU_DIR}" cpufreq_policy "cpufreq_policy.log"
CPU_FREQ_POLICY=""
if [ -f "${cpufreq_policy}" ]; then
    _cfdrv=$(grep -m1 '^scaling_driver:' "${cpufreq_policy}" | awk -F': *' '{print $2}')
    _cfgov=$(grep -m1 '^scaling_governor:' "${cpufreq_policy}" | awk -F': *' '{print $2}')
    _cfsmax=$(grep -m1 '^scaling_max_freq:' "${cpufreq_policy}" | awk -F': *' '{print $2}')
    _cfcmax=$(grep -m1 '^cpuinfo_max_freq:' "${cpufreq_policy}" | awk -F': *' '{print $2}')
    _cfboost=$(grep -m1 -i "Frequency boost" "${lscpu}" 2>/dev/null | awk '{print $NF}')
    # v1.56.1：优先级 = 采集端直接读的 boost/cpb_boost/no_turbo（一手），退而用 lscpu 的 Frequency boost
    #   AMD 的 acpi-cpufreq 把 scaling_max_freq 设成 _PSS 最高档（=基频），睿频在 P-state 之外，
    #   所以「scaling_max < cpuinfo_max」不等于被限频——实测 EPYC 7763（2450 vs 3530）与
    #   EPYC 9575F（3300 vs 3300）同驱动同 governor，一台被报一台不被报，判据本身不稳。
    _cfboostfile=$(grep -m1 '^boost:' "${cpufreq_policy}" 2>/dev/null | awk -F': *' '{print $2}')
    _cfcpb=$(grep -m1 '^cpb_boost:' "${cpufreq_policy}" 2>/dev/null | awk -F': *' '{print $2}')
    _cfnoturbo=$(grep -m1 '^no_turbo:' "${cpufreq_policy}" 2>/dev/null | awk -F': *' '{print $2}')
    _cfboost_txt=""
    case "$_cfboost" in
        enabled)  _cfboost_txt="boost 启用" ;;
        disabled) _cfboost_txt="⚠️ boost 关闭" ;;
    esac
    # boost 三态：on / off / unknown（一手文件优先）
    _boost_state="unknown"
    if [ "${_cfboostfile:-}" = "1" ] || [ "${_cfcpb:-}" = "1" ]; then
        _boost_state="on"
    elif [ "${_cfboostfile:-}" = "0" ] || [ "${_cfcpb:-}" = "0" ] || [ "${_cfnoturbo:-}" = "1" ]; then
        _boost_state="off"
    else
        case "$_cfboost" in
            enabled)  _boost_state="on" ;;
            disabled) _boost_state="off" ;;
        esac
    fi
    [ "$_boost_state" = "on" ]  && _cfboost_txt="boost 启用"
    [ "$_boost_state" = "off" ] && _cfboost_txt="⚠️ boost 关闭"
    if echo "$_cfsmax" | grep -qE '^[0-9]+$' && echo "$_cfcmax" | grep -qE '^[0-9]+$'; then
        _smax_mhz=$((_cfsmax / 1000)); _cmax_mhz=$((_cfcmax / 1000))
        if [ "$_smax_mhz" -lt "$_cmax_mhz" ]; then
            if [ "$_boost_state" = "off" ]; then
                # boost 关掉 = 真限制：硬件睿频被禁，实际最高只能到 policy 上限
                CPU_FREQ_POLICY="⚠️ **被限制**：当前上限 ${_smax_mhz} MHz < 硬件上限 ${_cmax_mhz} MHz，且 **boost 已关闭**（驱动 ${_cfdrv:-?}，governor ${_cfgov:-?}）——压测性能偏低时先查 cpupower / BIOS 节能设置"
            elif [ "$_cfdrv" = "acpi-cpufreq" ]; then
                # AMD/ACPI 路径：policy 上限即 _PSS 最高档（多为基频），睿频在 P-state 之外，不判限制
                CPU_FREQ_POLICY="上限 ${_smax_mhz} MHz（= _PSS 最高档，多为基频）· 硬件睿频 ${_cmax_mhz} MHz · ${_cfboost_txt:-boost 未知} ｜ 驱动 ${_cfdrv} · governor ${_cfgov:-?}——acpi-cpufreq 的 policy 上限不含睿频档，不据此判限频；压测时用 turbostat/cpupower monitor 看实测频率"
            else
                CPU_FREQ_POLICY="⚠️ **被限制**：当前上限 ${_smax_mhz} MHz < 硬件上限 ${_cmax_mhz} MHz（驱动 ${_cfdrv:-?}，governor ${_cfgov:-?}${_cfboost_txt:+，${_cfboost_txt}}）——压测性能偏低时先查 cpupower / BIOS 节能设置"
            fi
        else
            CPU_FREQ_POLICY="${_cfboost_txt:-boost 未知} ｜ 驱动 ${_cfdrv:-?} · governor ${_cfgov:-?} ｜ 上限 ${_smax_mhz} MHz = 硬件上限 ${_cmax_mhz} MHz（未被限制）"
        fi
    elif [ -n "$_cfboost_txt" ]; then
        CPU_FREQ_POLICY="boost 状态：${_cfboost_txt}（本机 cpufreq 未暴露上限值）"
    fi
fi


# CPU 每颗明细（从 dmidecode_processor.log 按 Processor Information 块解析）
# 标识（DMI）列：取自 SMBIOS Type 4 Serial Number（BIOS 提供）。该值跟随物理 CPU 本身——
#   换到别的机器仍不变，可用于配件流转核对；但非厂商印字序列号，勿与原厂 SN 对账。
#   Not Specified/UNKNOWN/空 → 置空，报告端不展示该列
CPU_DETAILS=""
if [ -f "${dmidecode_processor}" ]; then
    CPU_DETAILS=$(awk -v platmax="${CPU_MAX_SPEED:-}" '/^Processor Information/{
        socket=""; model=""; cores=""; threads=""; maxspd=""; curspd=""; step=""; sn=""
        while((getline line) > 0) {
            if(line ~ /^$/) break
            if(line ~ /Handle 0x/) break
            if(line ~ /Socket Designation:/) {sub(/.*: /,"",line); socket=line}
            if(line ~ /Version:/) {sub(/.*: /,"",line); model=line}
            if(line ~ /Core Count:/) {sub(/.*: /,"",line); cores=line}
            if(line ~ /Thread Count:/) {sub(/.*: /,"",line); threads=line}
            # v1.60.7：单颗明细同样要挡 DMI 乱填值（实测 Xeon 6776P 报 25500 MHz）——
            #   与上面 CPU_MAX_SPEED 的合理性判据保持一致：>10GHz 或 <400MHz 视为不可用，留空。
            if(line ~ /Max Speed:/) {
                sub(/.*: /,"",line)
                v = line + 0
                if (v >= 400 && v <= 10000) maxspd = line
                else if (platmax != "") maxspd = platmax "*"   # 回落：lscpu CPU max MHz（内核视角上限），* 见表下说明
                else maxspd = "—"        # 两者都不可用 → 占位，不把 25.5GHz 这类 BIOS 乱填值印进表
            }
            if(line ~ /Current Speed:/) {sub(/.*: /,"",line); curspd=line}
            if(line ~ /Stepping:/) {sub(/.*: /,"",line); step=line}
            if(line ~ /Serial Number:/) {sub(/.*: /,"",line); sn=line}
            # 有的平台 Stepping 在 Signature 行内（如 "Signature: Type 0, Family 6, Model 173, Stepping 1"）
            if(line ~ /Signature:.*Stepping/) {match(line, /Stepping [0-9]+/); step=substr(line, RSTART+9, RLENGTH-9)}
        }
        # Not Specified/UNKNOWN/空 → 置空（报告端不显示该列）；仅保留实际读到的标识
        if(sn ~ /Not Specified|UNKNOWN|Unknown/) sn=""
        if(socket!="") print socket"|"model"|"cores"|"threads"|"maxspd"|"curspd"|"step"|"sn
    }' "${dmidecode_processor}" 2>/dev/null)
fi

# ─── 内存 ───
MEM_DIR="${OUT}/memory"
load_manifest "${MEM_DIR}" proc_meminfo "proc_meminfo.log"
load_manifest "${MEM_DIR}" dmidecode_memory_full "dmidecode_memory_full.log"
MEM_TOTAL=$(grep -m1 "MemTotal" "${proc_meminfo}" 2>/dev/null | awk '{printf "%.1f GiB", $2/1024/1024}')
# 速率：优先取实际运行速率（Configured Memory Speed），fallback 额定 Speed
# v1.56.10：**只取在位内存条的值**——原实现 `extract` 抓文件里第一条匹配，
#   而 dmidecode 会为每个空槽也输出一段（Speed / Configured Memory Speed 均为 `Unknown`），
#   空槽在前时就把 "Unknown" 当成了现速 → 与额定 3200 不相等 → 误报「降速，建议核查 BIOS」。
#   实测 DGX A100（16/32 槽在位）：16 条全部 3200/3200（额定即现速），却因空槽报 WARN。
MEM_SPEED=$(awk '
    /^Memory Device/ {in_d=1; next}
    in_d && /^\S/ && !/^[[:space:]]/ {in_d=0}
    in_d && /^[[:space:]]*Size:/ { sz=$0; sub(/^[[:space:]]*Size:[[:space:]]*/,"",sz); inst=(sz ~ /No Module|Not Installed|Unknown/) ? 0 : 1; next }
    in_d && inst && /^[[:space:]]*Configured Memory Speed:/ { v=$0; sub(/.*Configured Memory Speed:[[:space:]]*/,"",v); if (v !~ /Unknown|N\/A/ && v != "") { print v; exit } }
' "${dmidecode_memory_full}" 2>/dev/null)
[ -z "$MEM_SPEED" ] && MEM_SPEED=$(extract "Configured Memory Speed" "${dmidecode_memory_full}")
[ -z "$MEM_SPEED" ] && MEM_SPEED=$(extract "^[[:space:]]*Speed:" "${dmidecode_memory_full}")
case "$MEM_SPEED" in Unknown*|"") MEM_SPEED="" ;; esac   # 兜底结果仍无效则留空，交由后续分支判 N/A
MEM_SPEED_NOTE=""
# 降速检测：额定 Speed 与运行速率不一致时提示（如 6400 额定 / 5200 实际）
# v1.48.69 判据修正（用户口径）：降速是否正常取决于 DPC（每通道 DIMM 数），不是"是否插满"——
#   超过 1DPC（已插 > 槽位/2，即至少部分通道插 2 条）时内存控制器必须降频，属平台规范；
#   典型如 24 根插 32 槽（8 通道 2DPC + 8 通道 1DPC）降速完全正常，不该报警；
#   只有 ≤1DPC（每通道仅 1 条）仍降速才需核查（BIOS 设置 / 混插兼容性）。
# v1.51.9：额定取「整机最低额定」而非第一条——混插时控制器只能按最慢的条子训练，
#   拿第一条的额定当整机额定会得出「额定 6400 却跑 4800」的假降速（实测 3 种型号混插：
#   4800×7 + 6400×9，实际 4800 = 最低额定，本就没有更高可能）。
MEM_NOM=$(awk '
    /^Memory Device/ {in_d=1; next}
    in_d && /^\S/ && !/^[[:space:]]/ {in_d=0}
    in_d && /^[[:space:]]*Size:/ { sz=$0; sub(/^[[:space:]]*Size:[[:space:]]*/,"",sz); inst = (sz ~ /No Module|Not Installed/) ? 0 : 1; next }
    in_d && inst && /^[[:space:]]*Speed:/ { v=$0; sub(/^[[:space:]]*Speed:[[:space:]]*/,"",v); n=v+0; if (n>0 && (min==0 || n<min)) min=n }
    END { if (min>0) print min " MT/s" }
' "${dmidecode_memory_full}" 2>/dev/null)
[ -z "$MEM_NOM" ] && MEM_NOM=$(extract "^[[:space:]]*Speed:" "${dmidecode_memory_full}")
# 混插检测（v1.51.9）：在位条子的部件号 / 额定速率 / Rank 各有几种——>1 即混插
MEM_MIXED=0
MEM_PN_KINDS=0
MEM_NOM_KINDS=0
MEM_RANK_KINDS=0
if [ -f "${dmidecode_memory_full}" ]; then
    read -r MEM_PN_KINDS MEM_NOM_KINDS MEM_RANK_KINDS <<EOF
$(awk '
    /^Memory Device/ {in_d=1; next}
    in_d && /^\S/ && !/^[[:space:]]/ {in_d=0}
    in_d && /^[[:space:]]*Size:/ { sz=$0; sub(/^[[:space:]]*Size:[[:space:]]*/,"",sz); inst = (sz ~ /No Module|Not Installed/) ? 0 : 1; next }
    in_d && inst && /^[[:space:]]*Part Number:/ { v=$0; sub(/^[[:space:]]*Part Number:[[:space:]]*/,"",v); gsub(/[[:space:]]+$/,"",v); if (v != "") pn[v]=1; next }
    in_d && inst && /^[[:space:]]*Speed:/ && !/Configured/ { v=$0; sub(/^[[:space:]]*Speed:[[:space:]]*/,"",v); if (v != "") nom[v]=1; next }
    in_d && inst && /^[[:space:]]*Rank:/ { v=$0; sub(/^[[:space:]]*Rank:[[:space:]]*/,"",v); if (v != "") rk[v]=1 }
    END { printf "%d %d %d\n", length(pn), length(nom), length(rk) }
' "${dmidecode_memory_full}" 2>/dev/null)
EOF
    [ "${MEM_PN_KINDS:-0}" -gt 1 ] 2>/dev/null && MEM_MIXED=1
    # v1.51.10：把「混插」分两档（用户口径）——
    #   MEM_MIXED_SPEC=1：额定速率或 Rank 不同 = **真混插**，控制器只能按最低档训练，兼容性风险实质存在
    #   MEM_MIXED_PN=1  ：仅部件号不同、额定与 Rank 一致 = **同规格不同料号**，能用，最多兼容性
    #                    （JEDEC SPD 有 Module Revision Code 可区分修订批次，但 dmidecode 不输出，
    #                     故只能表述为「不同料号」，不臆断为"仅修订版本差异"）
    MEM_MIXED_SPEC=0
    MEM_MIXED_PN=0
    [ "${MEM_NOM_KINDS:-0}" -gt 1 ] 2>/dev/null && MEM_MIXED_SPEC=1
    [ "${MEM_RANK_KINDS:-0}" -gt 1 ] 2>/dev/null && MEM_MIXED_SPEC=1
    if [ "$MEM_MIXED_SPEC" -eq 0 ] && [ "${MEM_PN_KINDS:-0}" -gt 1 ] 2>/dev/null; then MEM_MIXED_PN=1; fi
fi
# 插槽数：锚定 "Memory Device" 段头（子串匹配会命中 type20 "Memory Device Mapped Address"，插槽数恒为总槽+已插 → MEM_FULL 恒 0 误判 WARN）
MEM_SLOTS=$(grep -cE "^[[:space:]]*Memory Device$" "${dmidecode_memory_full}" 2>/dev/null)
MEM_POPULATED=$(grep -cE "^[[:space:]]*Size: [0-9]" "${dmidecode_memory_full}" 2>/dev/null)
# 插满状态标记
MEM_FULL=0
[ "${MEM_POPULATED:-0}" -ge "${MEM_SLOTS:-0}" ] 2>/dev/null && [ "${MEM_SLOTS:-0}" -gt 0 ] && MEM_FULL=1
# 超过 1DPC 标记：已插槽位 > 槽位总数的一半 → 存在 2DPC 通道（验收清单据此判降速是否正常）
MEM_OVER_1DPC=0
if [ "${MEM_SLOTS:-0}" -gt 0 ]; then
    [ "$(( ${MEM_POPULATED:-0} * 2 ))" -gt "${MEM_SLOTS:-0}" ] 2>/dev/null && MEM_OVER_1DPC=1
fi
# v1.51.9：三分文案——① 混插（型号/速率/Rank 不统一，控制器按最低档跑，属配置问题而非故障）
#   ② 非混插且 ≤1DPC 仍降速（真问题，建议核查 BIOS）③ >1DPC 降速（平台规范）
# v1.51.10 文案分档（用户口径）：
#   真混插（额定/Rank 不同）→ ⚠️ 必须提示     同规格不同料号 → 普通括注，不加 ⚠️
#   降速本身：>1DPC 属平台规范 → 不加 ⚠️；≤1DPC 降速才是真问题 → ⚠️
# v1.56.0：CPU 内存控制器上限——DIMM 额定高于 CPU 上限时，"降速"是正常的
#   （实测 Xeon Platinum 8580 官方 DDR5-5600，插 6400 条只能跑 5600）
MEM_CPU_LIMIT=""; MEM_AT_CPU_LIMIT=0
command -v cpu_mem_limit >/dev/null 2>&1 && MEM_CPU_LIMIT=$(cpu_mem_limit "${CPU_MODEL:-}")
if [ -n "$MEM_CPU_LIMIT" ] && [ -n "$MEM_SPEED" ]; then
    _nom_n=$(printf '%s' "$MEM_NOM" | grep -oE '^[0-9]+' | head -1)
    _cur_n=$(printf '%s' "$MEM_SPEED" | grep -oE '^[0-9]+' | head -1)
    if [ -n "$_nom_n" ] && [ -n "$_cur_n" ] \
       && [ "${_nom_n:-0}" -gt "$MEM_CPU_LIMIT" ] 2>/dev/null \
       && [ "${_cur_n:-0}" -le "$MEM_CPU_LIMIT" ] 2>/dev/null; then
        MEM_AT_CPU_LIMIT=1
    fi
fi
if [ -n "$MEM_SPEED" ]; then
    _down=""
    [ -n "$MEM_NOM" ] && [ "$MEM_SPEED" != "$MEM_NOM" ] 2>/dev/null && _down=1
    if [ "${MEM_AT_CPU_LIMIT:-0}" -eq 1 ] && [ "$MEM_MIXED_SPEC" -eq 0 ]; then
        # 运行在 CPU 上限：DIMM 额定更高是白买带宽，不是故障 → 不加 ⚠️
        MEM_SPEED_NOTE="（DIMM 额定 ${MEM_NOM}，运行在 CPU 内存控制器上限 ${MEM_CPU_LIMIT} MT/s，属正常）"
        _down=""
    elif [ "$MEM_MIXED_SPEC" -eq 1 ]; then
        MEM_SPEED_NOTE="⚠️ 内存规格混插（${MEM_NOM_KINDS} 档额定速率 / ${MEM_RANK_KINDS} 种 Rank / ${MEM_PN_KINDS} 种部件号），控制器按最低额定 ${MEM_NOM} 训练"
    elif [ -n "$_down" ] && [ "$MEM_OVER_1DPC" -eq 1 ]; then
        MEM_SPEED_NOTE="（降速运行：额定 ${MEM_NOM}，已插 ${MEM_POPULATED}/${MEM_SLOTS} 槽属 >1DPC 配置，为平台规范正常现象）"
    elif [ -n "$_down" ]; then
        MEM_SPEED_NOTE="⚠️ 降速运行（额定 ${MEM_NOM}；仅 ${MEM_POPULATED:-0}/${MEM_SLOTS:-N/A} 槽 ≤1DPC 仍降速，建议核查 BIOS 设置）"
    fi
    # 注：料号差异（规格一致）不做提示——市场上完全统一批次不现实，能前段一致已属良好；
    #     仅「规格混插」（额定速率或 Rank 不同）作为例外标出。
fi
# 每槽 DIMM 明细（插槽|容量|厂商|SN|部件号|原速率|现速率|Rank）
# v1.50.2：空槽也输出一行（容量列「（未插）」）——只报汇总数看不出哪几个槽空着
# 行模式状态机：从 "Memory Device" 段头开始，空行结束（Size 行在 Locator 之前）
# 速率语义：Speed=模块额定（原速率），Configured Memory Speed=当前实际运行（现速率）
MEM_DIMMS=""
if [ -f "${dmidecode_memory_full}" ]; then
    MEM_DIMMS=$(awk '
        /^Memory Device/ { in_dimm=1; slot=""; size=""; mfr=""; sn=""; pn=""; nom=""; cur=""; rank=""; next }
        in_dimm && /^[[:space:]]*Locator:/ && !/Bank Locator/ {slot=$0;  sub(/^[[:space:]]*Locator:[[:space:]]*/,"",slot); next}
        in_dimm && /^[[:space:]]*Size:/              {size=$0; sub(/^[[:space:]]*Size:[[:space:]]*/,"",size); if (size ~ /No Module|Not Installed/) size=""; next}
        in_dimm && /^[[:space:]]*Manufacturer:/      {mfr=$0;  sub(/^[[:space:]]*Manufacturer:[[:space:]]*/,"",mfr); next}
        in_dimm && /^[[:space:]]*Serial Number:/     {sn=$0;   sub(/^[[:space:]]*Serial Number:[[:space:]]*/,"",sn); next}
        in_dimm && /^[[:space:]]*Part Number:/       {pn=$0;   sub(/^[[:space:]]*Part Number:[[:space:]]*/,"",pn); sub(/[[:space:]]+$/,"",pn); next}
        in_dimm && /^[[:space:]]*Speed:/             {nom=$0;  sub(/^[[:space:]]*Speed:[[:space:]]*/,"",nom); next}
        in_dimm && /^[[:space:]]*Configured Memory Speed:/ {cur=$0; sub(/^[[:space:]]*Configured Memory Speed:[[:space:]]*/,"",cur); next}
        in_dimm && /^[[:space:]]*Rank:/              {rank=$0; sub(/^[[:space:]]*Rank:[[:space:]]*/,"",rank); next}
        in_dimm && /^[[:space:]]*$/ {
            if (size != "") {
                printf "%s|%s|%s|%s|%s|%s|%s|%s\n", slot, size, mfr, sn, pn, nom, cur, rank
            } else if (slot != "") {
                # v1.50.2：空槽也列一行——只报「已插 N/总 M」看不出哪几个槽位空着（用户反馈不直观）
                # 用 ASCII 内部标记：统计端据此排除（中文/全角在表格与容量统计里都会出问题）
                printf "%s|EMPTY_SLOT|—|—|—|—|—|—\n", slot
            }
            in_dimm=0
        }
    ' "${dmidecode_memory_full}" 2>/dev/null)
fi
# v1.62.39：内存厂商（配置单要显示，实测客户会问"这 32 条是谁家的"）
#   取已插 DIMM 的 Manufacturer，按出现次数聚合为「Samsung×32」/「Samsung×16 / SK hynix×16」。
MEM_VENDORS=""
if [ -n "${MEM_DIMMS:-}" ]; then
    MEM_VENDORS=$(printf '%s\n' "$MEM_DIMMS" | awk -F'|' '
        $2 != "EMPTY_SLOT" && $3 != "" && $3 != "—" && $3 != "N/A" { c[$3]++ }
        END {
            n = 0
            for (k in c) { printf "%s%s×%d", (n++ ? " / " : ""), k, c[k] }
        }')
fi

# v1.62.39：内存厂商（配置单要显示，实测客户会问"这 32 条是谁家的"）
#   取已插 DIMM 的 Manufacturer，按出现次数聚合为「Samsung×32」/「Samsung×16 / SK hynix×16」。
MEM_VENDORS=""
if [ -n "${MEM_DIMMS:-}" ]; then
    MEM_VENDORS=$(printf '%s\n' "$MEM_DIMMS" | awk -F'|' '
        $2 != "EMPTY_SLOT" && $3 != "" && $3 != "—" && $3 != "N/A" { c[$3]++ }
        END {
            n = 0
            for (k in c) { printf "%s%s×%d", (n++ ? " / " : ""), k, c[k] }
        }')
fi

# v1.62.39：内存厂商（配置单要显示，实测客户会问"这 32 条是谁家的"）
#   取已插 DIMM 的 Manufacturer，按出现次数聚合为「Samsung×32」/「Samsung×16 / SK hynix×16」。
MEM_VENDORS=""
if [ -n "${MEM_DIMMS:-}" ]; then
    MEM_VENDORS=$(printf '%s\n' "$MEM_DIMMS" | awk -F'|' '
        $2 != "EMPTY_SLOT" && $3 != "" && $3 != "—" && $3 != "N/A" { c[$3]++ }
        END {
            n = 0
            for (k in c) { printf "%s%s×%d", (n++ ? " / " : ""), k, c[k] }
        }')
fi

# 部件号 → 芯片位宽推断（v1.45.13：x4/x8；未知=空——报告整列全空时动态隐藏该列）
# 仅可靠模式（行业确认）；Samsung DDR5 M321R 编码存疑、Hynix x4 模式不确定 → 不推断宁缺
mem_dimm_width() {
    local pn="$1"
    case "$pn" in
        MTA36ASF4G72*) echo "x4" ;;
        MTA36ASF8G72*) echo "x8" ;;
        M393A*K40*)    echo "x4" ;;
        M393A*K43*)    echo "x8" ;;
        M393A*G40*)    echo "x4" ;;
        M393A*G43*)    echo "x8" ;;
        HMCG88A*)      echo "x8" ;;
    esac
}
if [ -n "$MEM_DIMMS" ]; then
    MEM_DIMMS=$(printf '%s\n' "$MEM_DIMMS" | while IFS='|' read -r dslot dsize dmfr dsn dpn dnom dcur drank; do
        [ -z "$dslot" ] && continue
        printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$dslot" "$dsize" "$dmfr" "$dsn" "$dpn" "$dnom" "$dcur" "$drank" "$(mem_dimm_width "$dpn")"
    done)
fi
# 物理额定总量（每槽 Size 求和，64GB×32=2048GB）——与系统可见(MEM_TOTAL)区分，需在 MEM_DIMMS 之后计算
MEM_TOTAL_PHYS=""
if [ -n "$MEM_DIMMS" ]; then
    MEM_TOTAL_PHYS=$(echo "$MEM_DIMMS" | awk -F'|' '{gsub(/[^0-9.]/,"",$2); if($2+0>0) sum+=$2} END{if(sum>0) printf "%.0fGB", sum; else print ""}')
fi
# 内存类型（DDR4/DDR5）与 ECC 类型（Single-bit ECC 等；供日志展示，报告不输出 ECC）
MEM_TYPE=$(grep -m1 "^[[:space:]]*Type: DDR" "${dmidecode_memory_full}" 2>/dev/null | awk '{print $2}')
MEM_ECC_TYPE=$(grep -m1 "Error Correction Type" "${dmidecode_memory_full}" 2>/dev/null | cut -d: -f2- | xargs)
# EDAC 错误计数（日志展示用；报告不输出）
MEM_EDAC="N/A"
load_manifest "${MEM_DIR}" edac_errors "edac_errors.log"
if [ -f "${edac_errors}" ]; then
    MEM_EDAC=$(grep -E "CE_count|UE_count" "${edac_errors}" 2>/dev/null | grep -vE "N/A|^#" | awk -F': ' '{sum[$1]+=$2} END{if(NR>0) printf "CE:%d UE:%d", sum["CE_count"], sum["UE_count"]; else print "0/0"}')
fi

# ─── CPU 机器检查异常（MCE，v1.48.90）───
# MCE = CPU 硬件级致命错误（缓存/内存控制器/系统总线），内核会打 "Machine Check" /
#   "Hardware Error" / "mce:" 记录。**一旦出现即视为 CPU 或内存子系统故障的直接证据**，
#   比 EDAC 的 CE/UE 计数更靠近硬件根因（EDAC 从内存控制器侧看，MCE 从 CPU 侧看）。
# 来源优先级：journal_mce.log（持久化，跨重启）→ journal_kernel_hw.log → dmesg（本次开机）。
MCE_HITS=""; MCE_COUNT=0; MCE_SRC=""
for _mce_c in "${OS_DIR}/journal_mce.log" "${OS_DIR}/journal_kernel_hw.log" "${OS_DIR}/dmesg_hardware.log"; do
    [ -f "$_mce_c" ] && [ -s "$_mce_c" ] || continue
    # v1.48.95：同样**必须排除 `^#` 日志头行**——该行形如
    #   `# Command : ... | grep -iE 'MCE|machine check|mcelog|Hardware Error|EDAC'`，
    #   自身就含 "mce"/"machine check" 字样，不排除必然自匹配出假阳性。
    #   实测 B300（B300-sample-a）：journal_mce.log 内容全是 EDAC 驱动初始化
    #   （`EDAC MC: Ver: 3.0.0` / `EDAC MC0: Giving out device ...`），却因命令头被判 WARN。
    # v1.49.7：裸 `mce:` 前缀过宽，会把内核启动信息当成故障，故收紧为真 MCE 标志。
    # v1.50.7：**收窄过头** —— 上一版把裸 `Hardware Error` 也当成了「真 MCE 标志」，
    #   但 `[Hardware Error]` 同样是 **PCIe AER / APEI-GHES** 记录的前缀。实测
    #   A100/AMD 样本（A100-sample 系列）的 `dmesg_hardware.log` 里 10 行
    #   `[Hardware Error]: ... section_type: PCIe error / fru_text: PcieError /
    #   event severity: corrected / It has been corrected by h/w and requires no further action`
    #   被整批判成「CPU MCE 检出 10 条机器检查异常」→ 整机降级为「有条件通过」。
    #   而该机 CPU 侧零 MCE（`journal_mce.log` 都不存在，dmesg 里只有 PCIe 正确性事件）。
    #   故：**去掉裸 `Hardware Error`**，只留 CPU MCE 专有标志——
    #   真 MCE 必含 `Machine Check` / `MCA: ` / `mce: [Hardware Error]`（后者是 mce 子系统
    #   自己的前缀，PCIe 记录不会以 `mce:` 开头）。PCIe 错误特征进排除表兜底。
    _mce_re="Machine Check|MCA: |mce: *\\[Hardware Error\\]"
    _mce_noise="In-kernel MCE decoding|mce: CPU supports|EDAC MC: Ver|EDAC MC[0-9]+: Giving out|Machine Check: Disabled|section_type: PCIe error|fru_text: *PcieError|APEI Generic Hardware Error"
    _mce_hit=$(grep -vE "^#" "$_mce_c" 2>/dev/null | grep -vE "$_mce_noise" | grep -icE "$_mce_re")
    if [ "${_mce_hit:-0}" -gt 0 ]; then
        MCE_SRC="$(basename "$_mce_c")"
        MCE_HITS=$(grep -vE "^#" "$_mce_c" 2>/dev/null \
            | grep -vE "$_mce_noise" \
            | grep -iE "$_mce_re" \
            | sed -E 's/^\[[^]]*\] +//' | sort -u | head -10)
        MCE_COUNT=$(printf '%s\n' "$MCE_HITS" | grep -c .)
        break
    fi
done

# ─── v1.53.40：采集时机（系统 uptime）───
# 实测事故：一台 8×MI300X 底座在**开机后 13 秒**被采集（uptime.log 写 `up 0 min`），
#   amdgpu 模块尚未加载、lspci 无加速卡 → GPU 模块 SKIP、平台落成 x86_64_head，
#   报告与验收按「GPU 机头」出一套文案，看起来像「机器没装 GPU」。
#   这里把 uptime 解析出来，供报告在「无 GPU + 开机过短」时明确提示复核，
#   避免把「采集过早」误读成「平台形态」。
COLLECT_UPTIME_SEC=""
if [ -f "${OS_DIR}/uptime.log" ]; then
    _up_line=$(grep -vE "^#" "${OS_DIR}/uptime.log" 2>/dev/null | head -1)
    _up_str=$(printf '%s' "$_up_line" | sed -n 's/.* up \(.*\)/\1/p' | cut -d, -f1 | sed 's/^ *//; s/ *$//')
    case "$_up_str" in
        *day*) _d=$(printf '%s' "$_up_str" | awk '{print $1}')
               _hm=$(printf '%s' "$_up_str" | grep -oE '[0-9]+:[0-9]+' | head -1)
               _h=${_hm%%:*}; _m=${_hm##*:}
               # P3-3：必须用 10# 强制十进制 —— uptime 的 08/09 会被 bash 当八进制解析报
               #   "value too great for base"（01~07 碰巧对，08/09 直接失败）
               COLLECT_UPTIME_SEC=$(( ${_d:-0}*86400 + 10#${_h:-0}*3600 + 10#${_m:-0}*60 )) ;;
        *min*) COLLECT_UPTIME_SEC=$(( $(printf '%s' "$_up_str" | grep -oE '^[0-9]+') * 60 )) ;;
        *sec*) COLLECT_UPTIME_SEC=$(printf '%s' "$_up_str" | grep -oE '^[0-9]+') ;;
        [0-9]*:[0-9]*) _h=${_up_str%%:*}; _m=${_up_str##*:}
               COLLECT_UPTIME_SEC=$(( 10#${_h:-0}*3600 + 10#${_m:-0}*60 )) ;;
    esac
    case "${COLLECT_UPTIME_SEC:-}" in
        ''|*[!0-9]*) COLLECT_UPTIME_SEC="" ;;
    esac
    # v1.58.1：uptime 只作事实展示，**不再据此推导"采集过早"结论**——
    #   PCI 枚举在 BIOS POST 阶段完成，开机 2 分钟时 PCI 上没有加速卡就是没有；
    #   用它判 GPU 结论无效会在同批机器间凭空造出差异。uptime 只作为事实展示。
fi
# 友好显示（uptime 常是 `up 0 min`，直接写「0 秒」会让人以为是解析失败）
COLLECT_UPTIME_DISP=""
case "${COLLECT_UPTIME_SEC:-}" in
    ''|*[!0-9]*) : ;;
    *)
        if [ "$COLLECT_UPTIME_SEC" -lt 60 ]; then COLLECT_UPTIME_DISP="<1 分钟"
        elif [ "$COLLECT_UPTIME_SEC" -lt 3600 ]; then COLLECT_UPTIME_DISP="$(( COLLECT_UPTIME_SEC / 60 )) 分钟"
        else COLLECT_UPTIME_DISP="$(( COLLECT_UPTIME_SEC / 3600 )) 小时 $(( (COLLECT_UPTIME_SEC % 3600) / 60 )) 分钟"
        fi ;;
esac

# ─── v1.53.37：PCIe AER 可纠正错误（按 BDF 统计）───
# 背景（实测 8×MI300X G7768 M6）：dmesg 里有 255 条
#   `pcieport 0000:32:01.0: AER: aer_status: 0x00000001` + 下一行 `[ 0] RxErr`
#   （bit0=Receiver Error，**可纠正**），全部集中在 `32:01.0`——PEX890xx 交换机的下游端口，
#   其下挂 `33:00.0` 的 ConnectX-7 网卡；时间从开机 14s 持续到 3437s，同期 SEL 记 6 条 `PCI PERR`。
#   **报告此前完全没体现**：健康检查只写「GPU PCIe 链路 ✓ 全部正常」、验收「PCIe 链路完整 PASS」——
#   那两项只看协商速率/宽度（LnkCap vs LnkSta），看不到 AER 计数，属**漏报**：
#   客户会以为链路完好，而实际上一条链路在持续重训/纠错（典型成因：线缆/riser/连接器/retimer）。
# 判据：`AER: aer_status:` 与 `AER: severity=Fatal|Uncorrected` 两类分别计数；
#   排除日志头（`^#`，命令头含关键词会自匹配——v1.48.95 教训）。
PCIE_AER_CORR=0; PCIE_AER_UNCORR=0; PCIE_AER_BDFS=""; PCIE_AER_SRC=""
for _aer_c in "${OS_DIR}/journal_kernel_hw.log" "${OS_DIR}/dmesg_hardware.log" "${OS_DIR}/dmesg_full.log"; do
    [ -f "$_aer_c" ] && [ -s "$_aer_c" ] || continue
    _aer_out=$(grep -vE "^#" "$_aer_c" 2>/dev/null | grep -E "AER: aer_status:|AER: severity=|Uncorrected error|Corrected error received")
    [ -n "$_aer_out" ] || continue
    # v1.53.37：三个来源各算一次，**取计数最大的那份**（dmesg 是本次开机全量，journal 可能被 rate-limit
    #   截断——实测同一台机 dmesg 85 条 / journal 84 条）。不累加，避免重复计同一事件。
    _c=$(printf '%s\n' "$_aer_out" | grep -cE "aer_status:|Corrected error received" || true); _c=${_c:-0}
    _u=$(printf '%s\n' "$_aer_out" | grep -cE "severity=(Fatal|Uncorrected)|Uncorrected error" || true); _u=${_u:-0}
    # P3-2：可纠正 / 不可纠正**两个维度独立取 max**。旧实现只按可纠正数选源，若 journal 记了
    #   不可纠正错误、而 dmesg 的可纠正更多，则不可纠正数会被那份源的 0 覆盖 —— 漏报真故障。
    [ "$_c" -gt "$PCIE_AER_CORR" ] 2>/dev/null && PCIE_AER_CORR="$_c"
    [ "$_u" -gt "$PCIE_AER_UNCORR" ] 2>/dev/null && PCIE_AER_UNCORR="$_u"
    # 来源与 BDF 明细取「不可纠正优先、其次可纠正最多」的那份源（不可纠正更能定位真故障）
    if [ "$_u" -gt "${_AER_U_MAX:-0}" ] 2>/dev/null \
       || { [ "$_u" -eq "${_AER_U_MAX:-0}" ] && [ "$_c" -gt "${_AER_C_MAX:-0}" ]; } 2>/dev/null \
       || { [ -z "$PCIE_AER_SRC" ] && { [ "$_c" -gt 0 ] || [ "$_u" -gt 0 ]; }; }; then
        _AER_U_MAX="$_u"; _AER_C_MAX="$_c"
        PCIE_AER_SRC="$(basename "$_aer_c")"
        PCIE_AER_BDFS=$(printf '%s\n' "$_aer_out" | grep -oE "[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]" \
            | sort | uniq -c | sort -rn | head -3 | awk '{printf "%s（%s 次）%s", $2, $1, (NR<3?"、":"")}' | sed 's/、$//')
    fi
done

# ─── v1.50.0：板载 / 外部物理接口（VGA、USB 控制器、板载网口）───
#   数据源：pcie/lspci_all.log（lspci 枚举，已全量落盘）+ os/lsusb.log（USB 设备）；
#   零新采集——旧采集目录同样生效。BMC 管理口行由报告端用 BMC_IP/BMC_MAC 补。
#   ⚠️ lspci_all.log 首部有 HwScope 命令头（# 开头），必须排除（v1.48.95 教训：
#      命令头含被搜索的关键词，直接 grep 会自匹配）
BOARD_IFACE=""
BOARD_USB_DEV=""
_lsp="${PCIE_DIR}/lspci_all.log"
if [ -f "$_lsp" ]; then
    # 显示输出（VGA/Display 控制器 = 机器对外 VGA 口）
    while IFS= read -r _ln; do
        [ -z "$_ln" ] && continue
        _bdf="${_ln%% *}"
        _dev=$(printf '%s' "$_ln" | cut -d' ' -f2- | sed 's/^.*: //; s/ \[[0-9a-f]\{4\}:[0-9a-f]\{4\}\].*$//; s/ (rev .*)$//')
        BOARD_IFACE="${BOARD_IFACE}显示输出|${_dev}|${_bdf}|板载显示控制器（VGA/D-sub 口，BMC 或独立显卡提供）"$'\n'
    done < <(grep -E "^([0-9a-f]{4}:)?[0-9a-f]+:[0-9a-f]+\.[0-9] .*(VGA compatible controller|Display controller)" "$_lsp" | grep -v "^#")
    # USB 控制器（每个控制器对应一组外置 USB 口）
    while IFS= read -r _ln; do
        [ -z "$_ln" ] && continue
        _bdf="${_ln%% *}"
        _dev=$(printf '%s' "$_ln" | cut -d' ' -f2- | sed 's/^.*: //; s/ \[[0-9a-f]\{4\}:[0-9a-f]\{4\}\].*$//; s/ (rev .*)$//')
        BOARD_IFACE="${BOARD_IFACE}USB 控制器|${_dev}|${_bdf}|外置 USB 口（具体口数见机箱面板/厂商规格）"$'\n'
    # v1.52.1 修复：BDF 正则补可选 PCI 域前缀（lspci -vvv 输出可带 0000: 域，原正则整段漏匹配——
    #   与 :49/:67 v1.51.5 修过的 pcie 块头同类问题；三处同改）
    done < <(grep -E "^([0-9a-f]{4}:)?[0-9a-f]+:[0-9a-f]+\.[0-9] .*USB controller" "$_lsp" | grep -v "^#")
    # 板载/其他网口（非 Mellanox 的以太网控制器；Mellanox 计算网卡已入网卡明细）
    while IFS= read -r _ln; do
        [ -z "$_ln" ] && continue
        case "$_ln" in *Mellanox*) continue ;; esac
        _bdf="${_ln%% *}"
        _dev=$(printf '%s' "$_ln" | cut -d' ' -f2- | sed 's/^.*: //; s/ \[[0-9a-f]\{4\}:[0-9a-f]\{4\}\].*$//; s/ (rev .*)$//')
        BOARD_IFACE="${BOARD_IFACE}板载/其他网口|${_dev}|${_bdf}|非 GPU 直连网卡（多为管理/业务口）"$'\n'
    done < <(grep -E "^([0-9a-f]{4}:)?[0-9a-f]+:[0-9a-f]+\.[0-9] .*Ethernet controller" "$_lsp" | grep -v "^#")
fi
# USB 已接设备（lsusb；排除命令头行）
_lsub="${OUT}/os/lsusb.log"
if [ -f "$_lsub" ]; then
    BOARD_USB_DEV=$(grep -vE "^#" "$_lsub" | sed -n 's/^Bus \([0-9]*\) Device \([0-9]*\): ID \([0-9a-f:]\+\) \(.*\)$/\1|\2|\3|\4/p')
fi
