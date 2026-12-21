#!/bin/bash
# =============================================================================
# HwScope - 硬件信息清单生成器 gen_hwinfo（v1.63.0）
# report/gen/gen_hwinfo.sh
#
# 定位：交付件「硬件信息清单」——面向复制（进配置单 / 资产台账 / 验收单）的**纯数据**版本。
#   与验收清单里的「硬件概览」刻意区分：
#     验收清单概览 = 带口径解释（额定/实际、合计容量、来源说明）＋ 判定线索，供核对与判定；
#     本清单预览   = 只写「型号 + 数量」，不加括号解释，避免复制时把解释文字一并带进台账。
#   零新采集：全部复用 report/sections/*.sh 已解析变量（MB_*/MEM_DIMMS/GPU_DETAILS/
#   NIC_DETAILS/DISK_DETAILS/PSU_DETAILS/FAN_DETAILS）。
# 产出：hwscope_hwinfo.md / .html / .csv（CSV = UTF-8 BOM + CRLF，Excel 双击不乱码）
# =============================================================================

# 去掉「括号解释」，但保留功率这类真数据：`（3000W）` → ` 3000W`，其余 `（…）` 整个删除
hw_clean_spec() {
    printf '%s' "$1" \
        | sed -e 's/（\([0-9][0-9.,]*W\)）/ \1/g' \
              -e 's/（[^）]*）//g' \
              -e 's/[[:space:]]\{1,\}/ /g' \
              -e 's/^ //; s/ $//'
}

# 空值统一为 —
hw_v() {
    case "${1:-}" in ""|N/A|n/a|NONE|None|"Not Specified") printf '—' ;; *) printf '%s' "$1" ;; esac
}

# 型号简称：ConnectX-N 写作 CX-N（现场通用叫法），BlueField 保留原名
hw_short() {
    printf '%s' "$1" \
        | sed -e 's/\[ConnectX-\([0-9]\) Dx\]/(CX-\1 Dx)/g' \
              -e 's/\[ConnectX-\([0-9]\)\]/(CX-\1)/g' \
              -e 's/\[BlueField-\([0-9]\)\]/(BlueField-\1)/g'
}

# Markdown 竖线转义（型号里偶见 `|`）
hw_md() { printf '%s' "$1" | sed 's/|/\\|/g'; }

gen_hwinfo() {
    local f="${OUT}/hwscope_hwinfo.md"
    # 调试用：HWINFO_DEBUG=1 时把入参明细落盘，便于核字段序（不影响正常产出）
    if [ "${HWINFO_DEBUG:-0}" = "1" ]; then
        printf '%s\n' "${DISK_DETAILS:-}" > "${OUT}/.hwinfo_debug_disk.txt"
        printf '%s\n' "${NIC_DETAILS:-}"  > "${OUT}/.hwinfo_debug_nic.txt"
        printf '%s\n' "${GPU_DETAILS:-}"  > "${OUT}/.hwinfo_debug_gpu.txt"
    fi

    # ── 本地派生（不跨函数依赖 gen_acceptance 的 ACC_* 变量）──
    local _ts _mem_mod _psu_n _psu_spec _dmi_cpu
    _ts=$(grep -m1 -i '^Timestamp' "${OUT}/summary.txt" 2>/dev/null | sed 's/^[^0-9]*//')
    [ -z "$_ts" ] && _ts=$(stat -c '%y' "${OUT}" 2>/dev/null | cut -c1-19)
    _mem_mod=$(printf '%s\n' "${MEM_DIMMS:-}" | awk -F'|' '$2 != "" && $2 != "EMPTY_SLOT" {print $2; exit}')
    _psu_n=$(printf '%s\n' "${PSU_DETAILS:-}" | grep -c .)
    _psu_spec=$(printf '%s\n' "${PSU_DETAILS:-}" | awk -F'|' '
        { m=$2; c=$5; gsub(/^[ \t]+|[ \t]+$/,"",m); gsub(/^[ \t]+|[ \t]+$/,"",c)
          # v1.68.2：型号空（平台无 PSU FRU，如华勤 MI355X 的 "PSU1 (L1)||||3210W|270W"）
          #   但额定容量有值 → 用容量单独成 key；两者都空才跳过。
          #   原实现在型号空时直接 next，整行被丢 → _psu_spec 空 → 预览显示「—」，
          #   而验收概览同一台机已写 3210W（来源不同，两边不一致）。
          if (c ~ /^N\/A/ || c ~ /^n\/a/ || c == "" || c == "—") c = ""
          if (m == "N/A" || m == "n/a") m = ""
          if (m != "") gsub(/[ \t]+N\/A$/, "", m)          # 型号尾巴上的 N/A（实测 AMD 平台「ACBEL R1CA2202E N/A」）
          if (m == "" && c == "") next
          k = (m == "" ? c : (c == "" ? m : m " " c)); n[k]++ }
        END { c2 = 0; for (k in n) c2++          # v1.68.2：单一型号不加 ×N（数量列已给，避免「3210W ×12」+「个 12」重复）
              i = 0; for (k in n) { printf "%s%s%s", (i++ ? " + " : ""), k, (c2 > 1 ? " ×" n[k] : "") } }')
    _dmi_cpu="${dmidecode_processor:-}"

    # ── 预览行数据 ──
    local p_sys p_cpu p_mem p_gpu p_nic_c p_nic_o p_disk p_psu p_fan
    p_sys="$(hw_v "${MB_MANUFACTURER}") $(hw_v "${MB_PRODUCT}")"
    p_cpu="$(hw_v "${CPU_MODEL}")"
    local _nom_c _mod_c
    _nom_c=$(printf '%s' "${MEM_NOM:-}" | sed 's/[[:space:]]*MT\/s//I; s/[[:space:]]\{1,\}//g; s/ $//')
    _mod_c=$(printf '%s' "${_mem_mod:-}" | sed 's/[[:space:]]\{1,\}//g')
    p_mem="${MEM_VENDORS:+${MEM_VENDORS} }$(hw_v "${MEM_TYPE}")-$(hw_v "$_nom_c") $(hw_v "$_mod_c") ECC RDIMM"
    p_mem=$(printf '%s' "$p_mem" | sed 's/-—/ /g; s/[[:space:]]\{1,\}/ /g; s/^ //; s/ $//')
    _hw_memtype=""
    if echo "${GPU_NAMES:-}" | grep -qiE "B200|B300|H100|H200|H800|A100|A800|A30|A16|V100|P100|GH200|MI[0-9]"; then _hw_memtype="HBM"
    elif echo "${GPU_NAMES:-}" | grep -qiE "GeForce|GTX|RTX|Quadro"; then _hw_memtype="GDDR"; fi
    p_gpu="$(hw_v "${GPU_NAMES}")"
    [ -n "${GPU_MEM_SPEC:-}" ] && p_gpu="${p_gpu}（${GPU_MEM_SPEC}${_hw_memtype:+ ${_hw_memtype}}）"   # v1.67.30：型号 + 官方额定显存
    # v1.67.30：显存类型（HBM/GDDR）与验收概览口径一致——判据同 gen_acceptance.sh
    p_nic_c="$(hw_clean_spec "$(hw_v "${ACC_NIC_IB}")")"
    p_nic_o="$(hw_clean_spec "$(hw_v "${ACC_NIC_ETH}")")"
    p_psu="$(hw_clean_spec "${_psu_spec:-—}")"

    # 硬盘：按 型号+容量 聚合（不复用验收版描述，那里含（共 x GiB）这类解释）
    p_disk=""
    if [ -n "${DISK_DETAILS:-}" ]; then
        p_disk=$(printf '%s\n' "$DISK_DETAILS" | awk -F'|' '
            { m=$4; t=$2; sz=$3
              gsub(/^[ \t]+|[ \t]+$/,"",m); gsub(/^[ \t]+|[ \t]+$/,"",t); gsub(/^[ \t]+|[ \t]+$/,"",sz)
              if (m == "" || m == "N/A") next
              # 精确容量：字段形如「额定7.68TB」——取其中数值部分（7T 是取整值，台账要精确值）
              for (i = 10; i <= NF; i++) {
                  v = $i; gsub(/^[ \t]+|[ \t]+$/,"",v)
                  if (match(v, /[0-9]+(\.[0-9]+)? ?(TB|GB)/)) { sz = substr(v, RSTART, RLENGTH); break }
              }
              k = m " " t " " sz; c[k]++ }
            END { n=0
                  for (k in c) { printf "%s%s ×%d", (n++ ? " + " : ""), k, c[k] } }')
    fi

    {
        echo "# 硬件信息清单"
        echo
        echo "| 项 | 值 |"
        echo "|----|----|"
        echo "| 机器 | $(hw_md "$p_sys") |"
        echo "| 整机 SN | $(hw_v "${MB_SN}") |"
        echo "| 采集时间 | $(hw_v "$_ts") |"
        echo "| 生成版本 | ${REPORT_VERSION:-unknown} |"
        echo
        echo "## 预览"
        echo
        echo "| 项目 | 型号/规格 | 单位 | 数量 |"
        echo "|------|-----------|------|------|"
        echo "| 准系统 | $(hw_md "$p_sys") | 台 | 1 |"
        echo "| CPU | $(hw_md "$p_cpu") | 颗 | ${CPU_SOCKETS:-0} |"
        echo "| 内存 | $(hw_md "$p_mem") | 条 | ${MEM_POPULATED:-0} |"
        if [ "${GPU_COUNT:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
            local _gn=${GPU_COUNT:-0}
            [ "${GPU_PCI_N:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null && _gn=${GPU_PCI_N}
            echo "| GPU | $(hw_md "$p_gpu") | 张 | ${_gn} |"
        fi
        # 概览里两行都写「网卡」，对应关系（v1.67.63）：
        #   第 1 行「网卡」= 计算网卡 → ACC_NIC_IB*（GPU 物理直连的 RDMA 网卡，按 nvidia-smi topo 的 PIX/PXB 判定）
        #   第 2 行「网卡」= 通用网卡 → ACC_NIC_ETH*（其余网卡：管理口 / 业务口 / 板载 LOM）
        # 顺序固定：计算网卡在前、通用网卡在后；某类计数为 0 时该行不出现，顺序不变。
        [ -n "${ACC_NIC_IB_COUNT:-}" ] && [ "${ACC_NIC_IB_COUNT:-0}" -gt 0 ] 2>/dev/null \
            && echo "| 网卡 | $(hw_md "$(hw_short "$p_nic_c")") | 张 | ${ACC_NIC_IB_COUNT} |"
        [ -n "${ACC_NIC_ETH_COUNT:-}" ] && [ "${ACC_NIC_ETH_COUNT:-0}" -gt 0 ] 2>/dev/null \
            && echo "| 网卡 | $(hw_md "$(hw_short "$p_nic_o")") | 张 | ${ACC_NIC_ETH_COUNT} |"
        [ "${RAID_HW_COUNT:-0}" -gt 0 ] 2>/dev/null \
            && echo "| RAID | $(hw_md "${RAID_HW_MODEL:-RAID 控制器}") | 张 | ${RAID_HW_COUNT} |"
        [ -n "${HBA_PCI_PRESENT:-}" ] 2>/dev/null \
            && echo "| HBA | $(hw_md "$(printf '%s' "${HBA_PCI_PRESENT}" | sed 's/^[^ ]* //; s/^[A-Za-z ]*\[[0-9a-f]*\]: //; s/\[[0-9a-f:]*\]//g')") | 张 | 1 |"
        echo "| 硬盘 | $(hw_md "${p_disk}") | 块 | ${STORAGE_COUNT:-0} |"   # 无盘时留空，不写「—」
        echo "| 电源 | $(hw_md "$p_psu") | 个 | ${_psu_n:-0} |"
        echo "| 风扇 | 风扇组 | 个 | ${FAN_COUNT:-0} |"   # 不写「系统风扇」——部分平台的计数含电源仓风扇
        echo
        echo "## 主板"
        echo
        echo "| 项 | 值 |"
        echo "|----|----|"
        echo "| 制造商 | $(hw_v "${MB_MANUFACTURER}") |"
        echo "| 整机型号 | $(hw_v "${MB_PRODUCT}") |"
        echo "| 整机 SN | $(hw_v "${MB_SN}") |"
        echo "| 整机 P/N | $(hw_v "${BMC_PRODUCT_PN}") |"
        echo "| 主机基板型号 | $(hw_v "${MB_BOARD_MODEL}") |"
        echo "| 主机基板 SN | $(hw_v "$(hw_board_sn_disp)") |"
        echo "| 主机基板 P/N | $(hw_v "${BMC_BOARD_PN}") |"
        echo "| 机箱类型 | $(hw_v "${BMC_CHASSIS_TYPE:-${DMI_CHASSIS_TYPE}}") |"
        echo "| 机箱 SN | $(hw_v "${CHASSIS_SN}") |"
        echo "| 机箱 P/N | $(hw_v "${BMC_CHASSIS_PN}") |"
        echo "| UUID | $(hw_v "${SYSTEM_UUID}") |"
        echo "| BIOS | $(hw_v "${BIOS_VERSION}") |"
        echo "| BMC IP | $(hw_v "${BMC_IP}") |"
        echo "| BMC MAC | $(hw_v "${BMC_MAC}") |"

        # v1.67.7：GPU 模组底板与 HMC 小卡**单独成段**——它们与 CPU 所在的主机基板是不同物理板卡
        if [ -n "${HGX_BOARD_MODEL:-}${HGX_BOARD_SN:-}${HMC_CARD_SN:-}" ]; then
            echo
            echo "## 模组"
            echo
            echo "| 项 | 值 |"
            echo "|----|----|"
            [ -n "${HGX_BOARD_MODEL:-}" ] && echo "| 底板型号 | $(hw_v "${HGX_BOARD_MODEL}") |"
            if [ -n "${HGX_BOARD_SN:-}" ]; then
                echo "| 底板 SN | $(hw_v "${HGX_BOARD_SN}") |"
                echo "| 底板 P/N | $(hw_v "${HGX_BOARD_PN}") |"
            else
                echo "| 底板 SN | BMC 未填充（需向厂商索取） |"
            fi
            # v1.67.29：清单不列「底板 SN 来源」——来源属采集过程信息，正文报告里已有
            if [ -n "${HMC_CARD_SN:-}" ]; then
                [ -n "${HMC_CARD_MODEL:-}" ] && echo "| HMC 型号 | $(hw_v "${HMC_CARD_MODEL}") |"
                echo "| HMC SN | $(hw_v "${HMC_CARD_SN}") |"
                # v1.67.29：清单不列「HMC SN 来源」（同理）
            fi
        elif [ "${GPU_PLATFORM:-}" = "amd" ] && [ -n "${AMD_UBB_MODEL:-}${AMD_UBB_SN:-}" ]; then
            # v1.68.33：AMD OAM 平台——底板=UBB（BMC Redfish Chassis/UBB）；平台无 HMC
            echo
            echo "## 模组"
            echo
            echo "| 项 | 值 |"
            echo "|----|----|"
            [ -n "${AMD_UBB_MODEL:-}" ] && echo "| 底板型号 | $(hw_v "${AMD_UBB_MODEL}") |"
            [ -n "${AMD_UBB_SN:-}" ] && echo "| 底板 SN | $(hw_v "${AMD_UBB_SN}") |"
            [ -n "${AMD_UBB_PN:-}" ] && echo "| 底板 P/N | $(hw_v "${AMD_UBB_PN}") |"
            echo "| HMC | 不适用（AMD OAM 平台无 HMC） |"
        fi

        # ── CPU ──
        if [ -n "$_dmi_cpu" ] && [ -f "$_dmi_cpu" ]; then
            echo
            echo "## CPU"
            echo
            echo "| 位置 | 型号 | 核数 | 颗序列号 |"
            echo "|------|------|------|----------|"
            grep -v '^#' "$_dmi_cpu" 2>/dev/null | awk -F'\t' '
                /Socket Designation:/ { gsub(/.*: /,""); sok=$0; next }
                /Version:/ { gsub(/.*: /,""); ver=$0; next }
                /Serial Number:/ { gsub(/.*: /,""); ser=$0; next }
                /Core Count:/ { gsub(/.*: /,""); cc=$0
                    gsub(/^ +| +$/,"",sok); gsub(/^ +| +$/,"",ver); gsub(/^ +| +$/,"",ser); gsub(/^ +| +$/,"",cc)
                    printf "| %s | %s | %s | %s |\n", sok, ver, cc, ser
                    sok=""; ver=""; ser=""; cc="" }'
        fi

        # ── 内存逐条 ──
        if [ -n "${MEM_DIMMS:-}" ]; then
            echo
            echo "## 内存"
            echo
            echo "| 序号 | 位置 | 容量 | 厂商 | 部件号 | 序列号 | 额定速率 | 当前速率 | Rank |"
            echo "|------|------|------|------|--------|--------|------|------|------|"
            printf '%s\n' "$MEM_DIMMS" | awk -F'|' '
                { if ($1 == "") next
                  if ($2 == "EMPTY_SLOT") next          # 空槽不进 SN 清单（没有件可对）
                  # v1.68.29：序号必须在跳过空槽之后自增——原实现先 n++ 再 next，空槽占号 →
                  #   24 条已插内存的序号断成 1,2,3,5,6…（缺 4/8/12…），看起来像漏了 8 条内存
                  n++
                  printf "| %d | %s | %s | %s | %s | %s | %s | %s | %s |\n", n, $1, $2, $3, $5, $4, $6, $7, $8 }'
        fi

        # ── GPU 逐卡 ──
        if [ -n "${GPU_DETAILS:-}" ]; then
            echo
            echo "## GPU"
            echo
            echo "| 序号 | 型号 | 序列号 | 板号 | PCI ID | BDF | 显存 | VBIOS |"
            echo "|------|------|--------|------|--------|-----|------|-------|"
            printf '%s\n' "$GPU_DETAILS" | awk -F'|' '
                { if ($1 == "") next
                  printf "| %s | %s | %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $14, $15, $4, $5, $13 }'
            # v1.63.0：PCI 枚举多于驱动可用的卡也要占一行（清单件数必须与物理插卡数一致）
            if [ "${GPU_PCI_N:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then
                local _k _b
                for _b in ${GPU_MISSING_BDFS:-}; do
                    _k=$(( ${_k:-0} + 1 ))
                    printf '| — | （PCI 枚举，驱动未接管） | — | — | — | %s | — | — |\n' "$_b"
                done
            fi
        fi

        # ── 网卡（端口级，一行一口）──
        if [ -n "${NIC_DETAILS:-}" ]; then
            echo
            echo "## 网卡"
            echo
            echo "| 序号 | 归类 | 接口 | BDF | 型号 | 芯片 | 序列号 | MAC | PSID | 固件 | 位置 |"
            echo "|------|------|------|-----|------|------|--------|-----|------|------|------|"
            # 归类判据与网络段一致（v1.48.85）：DPU 优先 → GPU 直连 + 卡型过滤 → 其它网卡
            printf '%s\n' "$NIC_DETAILS" | awk -F'|' '
                function cat(pn, gd) {
                    if (pn ~ /BlueField/) return "DPU"
                    # v1.67.64：归类值简化为 计算 / 通用 / DPU（原「计算网卡 / 其它网卡」太长，列宽占太多）
                    if (gd == "GPU直连" && pn ~ /ConnectX-[678]|MLX|MCX/) return "计算"
                    return "通用"
                }
                { if ($1 == "") next
                  m = $5; i = index(m, "（"); if (i > 0) m = substr(m, 1, i - 1)
                  sn = $4; if (sn ~ /\(MAC\)/) sn = "—"   # v1.67.29：MAC 派生值不冒充 SN（MAC 已单列）
                  printf "| %d | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |\n", NR, cat($5, $9), $1, $2, m, $10, sn, $3, $8, $6, $13 }'
            echo ""
            echo "> 注：本表逐网络端口一行（双口卡占两行），「张」数见上方硬件预览；归类和判据与报告正文网络段一致。"
        fi

        # ── 硬盘逐块 ──
        if [ -n "${DISK_DETAILS:-}" ]; then
            echo
            echo "## 硬盘"
            echo
            echo "| 序号 | 设备 | 型号 | 序列号 | 容量 | 类型 | BDF | 固件 |"
            echo "|------|------|------|--------|------|------|-----|------|"
            printf '%s\n' "$DISK_DETAILS" | awk -F'|' '
                { if ($1 == "") next
                  sz = $3
                  for (i = 10; i <= NF; i++) { v = $i; gsub(/^[ \t]+|[ \t]+$/,"",v)
                      if (match(v, /[0-9]+(\.[0-9]+)? ?(TB|GB)/)) { sz = substr(v, RSTART, RLENGTH); break } }
                  printf "| %d | %s | %s | %s | %s | %s | %s | %s |\n", NR, $1, $4, $5, sz, $2, $7, $6 }'
        fi

        # ── 电源逐颗 ──
        if [ -n "${PSU_DETAILS:-}" ]; then
            echo
            echo "## 电源"
            echo
            echo "| 序号 | 位置 | 型号 | 部件号 | 序列号 | 额定功率 |"
            echo "|------|------|------|--------|--------|----------|"
            printf '%s\n' "$PSU_DETAILS" | awk -F'|' '
                { if ($1 == "") next
                  cap = $5; if (cap == "" || cap == "N/A" || cap == "n/a") cap = "—"
                  printf "| %d | %s | %s | %s | %s | %s |\n", NR, $1, $2, $3, $4, cap }'
        fi

        # ── 风扇（名称/转速）──
        if [ -n "${FAN_DETAILS:-}" ]; then
            echo
            echo "## 风扇"
            echo
            echo "| # | 名称 | 转速(RPM) | 状态 |"
            echo "|---|------|-----------|------|"
            printf '%s\n' "$FAN_DETAILS" | awk -F'|' '{ if ($1 == "") next; printf "| %d | %s | %s | %s |\n", ++_n, $1, $2, ($3 == "" ? "—" : $3) }'
        fi
    } > "$f"

    awk -f "${SCRIPT_DIR}/report/lib/md2html.awk" "$f" > "${OUT}/hwscope_hwinfo.html" 2>/dev/null || true
    echo -e "${GREEN:-}[REPORT] 硬件信息清单: ${f}${NC:-}"
}

# CSV = 全机 SN 总表（一行一件，方便复制进 Excel / 台账）
gen_hwinfo_csv() {
    local f="${OUT}/hwscope_hwinfo.csv"
    local _dmi_cpu="${dmidecode_processor:-}"

    # CSV 字段加引号（内部引号双写），空值留空
    _csv_row() {
        local a b c d e
        a=$(printf '%s' "$1" | sed 's/"/""/g'); b=$(printf '%s' "$2" | sed 's/"/""/g')
        c=$(printf '%s' "$3" | sed 's/"/""/g'); d=$(printf '%s' "$4" | sed 's/"/""/g')
        e=$(printf '%s' "$5" | sed 's/"/""/g')
        printf '"%s","%s","%s","%s","%s"\r\n' "$a" "$b" "$c" "$d" "$e"
    }

    {
        printf '\xEF\xBB\xBF'
        _csv_row "类别" "位置/序号" "型号/名称" "SN" "补充信息"

        _csv_row "整机" "机箱" "$(hw_v "${MB_MANUFACTURER}") $(hw_v "${MB_PRODUCT}")" "$(hw_v "${MB_SN}")" "BIOS $(hw_v "${BIOS_VERSION}")；整机P/N $(hw_v "${BMC_PRODUCT_PN}")；UUID $(hw_v "${SYSTEM_UUID}")"
        _csv_row "主机基板" "主机基板" "$(hw_v "${MB_BOARD_MODEL}")" "$(hw_v "$(hw_board_sn_disp)")" "主板P/N $(hw_v "${BMC_BOARD_PN}")"
        if [ -n "${HGX_BOARD_SN:-}" ]; then
            _csv_row "模组底板" "HGX 底板" "$(hw_v "${HGX_BOARD_MODEL}")" "$(hw_v "${HGX_BOARD_SN}")" "部件号 $(hw_v "${HGX_BOARD_PN}")；来源 $(hw_v "${HGX_BOARD_SRC}")"
        elif [ "${GPU_PLATFORM:-}" = "amd" ] && [ -n "${AMD_UBB_SN:-}" ]; then
            _csv_row "模组底板" "UBB 底板" "$(hw_v "${AMD_UBB_MODEL}")" "$(hw_v "${AMD_UBB_SN}")" "部件号 $(hw_v "${AMD_UBB_PN}")；来源 $(hw_v "${AMD_UBB_SRC}")"
        fi
        if [ -n "${HMC_CARD_SN:-}" ]; then
            _csv_row "HMC" "HMC 小卡" "$(hw_v "${HMC_CARD_MODEL}")" "$(hw_v "${HMC_CARD_SN}")" "来源 $(hw_v "${HMC_CARD_SRC}")"
        fi
        _csv_row "机箱" "机箱" "$(hw_v "${BMC_CHASSIS_TYPE:-${DMI_CHASSIS_TYPE}}")" "$(hw_v "${CHASSIS_SN}")" "机箱P/N $(hw_v "${BMC_CHASSIS_PN}")"
        _csv_row "BMC" "$(hw_v "${BMC_IP}")" "BMC 管理口" "$(hw_v "${BMC_MAC}")" ""

        # v1.66.8：FRU 逐部件（HMC 卡 / PDB / FCB / IOEL / IOER / GPU_MB …）的 SN 也进总表
        if [ -n "${FRU_TABLE:-}" ]; then
            while IFS='|' read -r fid fname fprod fpn fsn; do
                [ -z "$fname" ] && continue
                _csv_row "FRU部件" "ID ${fid:-?}" "$(hw_v "$fname")" "$(hw_v "$fsn")" "型号 $(hw_v "$fprod")；部件号 $(hw_v "$fpn")"
            done < <(printf '%s\n' "$FRU_TABLE")
        fi

        # CPU
        if [ -n "$_dmi_cpu" ] && [ -f "$_dmi_cpu" ]; then
            while IFS='|' read -r sok ver ser; do
                [ -z "$sok" ] && continue
                _csv_row "CPU" "$sok" "$(hw_v "$ver")" "$(hw_v "$ser")" ""
            done < <(grep -v '^#' "$_dmi_cpu" 2>/dev/null | awk -F'\t' '
                /Socket Designation:/ { gsub(/.*: /,""); sok=$0; next }
                /Version:/ { gsub(/.*: /,""); ver=$0; next }
                /Serial Number:/ { gsub(/.*: /,""); ser=$0
                    gsub(/^ +| +$/,"",sok); gsub(/^ +| +$/,"",ver); gsub(/^ +| +$/,"",ser)
                    printf "%s|%s|%s\n", sok, ver, ser; sok=""; ver=""; ser="" }')
        fi

        # 内存
        if [ -n "${MEM_DIMMS:-}" ]; then
            while IFS='|' read -r slot size mfr sn pn nom cur rank rest; do
                [ -z "$slot" ] && continue
                [ "$size" = "EMPTY_SLOT" ] && continue
                _csv_row "内存" "$slot" "$(hw_v "$mfr") $(hw_v "$size") $(hw_v "$nom")" "$(hw_v "$sn")" "部件号 $(hw_v "$pn")；实际 $(hw_v "$cur")；Rank $(hw_v "$rank")"
            done < <(printf '%s\n' "$MEM_DIMMS")
        fi

        # GPU
        if [ -n "${GPU_DETAILS:-}" ]; then
            while IFS='|' read -r gidx gname gsn gbdf gmem gdraw gtemp gutil gpcie gmax gused glimit gvb gifo gdev; do
                [ -z "$gidx" ] && continue
                _csv_row "GPU" "GPU${gidx}" "$(hw_v "$gname")" "$(hw_v "$gsn")" "UUID $(hw_v "$gifo")；BDF $(hw_v "$gbdf")；显存 $(hw_v "$gmem")；VBIOS $(hw_v "$gvb")"
            done < <(printf '%s\n' "$GPU_DETAILS")
        fi

        # 网卡（逐口）
        if [ -n "${NIC_DETAILS:-}" ]; then
            while IFS='|' read -r iface bdf mac sn model fw fw2 psid p9 chip rest loc; do
                [ -z "$iface" ] && continue
                _csv_row "网卡" "$iface" "$(hw_v "$model")" "$(hw_v "$sn")" "MAC $(hw_v "$mac")；BDF $(hw_v "$bdf")；芯片 $(hw_v "$chip")；PSID $(hw_v "$psid")；固件 $(hw_v "$fw")；位置 $(hw_v "$loc")"
            done < <(printf '%s\n' "$NIC_DETAILS")
        fi

        # 硬盘
        if [ -n "${DISK_DETAILS:-}" ]; then
            while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec dhealth; do
                [ -z "$dname" ] && continue
                _csv_row "硬盘" "$(hw_v "$dname")" "$(hw_v "$dmodel")" "$(hw_v "$dsn")" "容量 $(hw_v "$dsize")；类型 $(hw_v "$dtype")；BDF $(hw_v "$dbdf")；固件 $(hw_v "$dfw")"
            done < <(printf '%s\n' "$DISK_DETAILS")
        fi

        # 电源
        if [ -n "${PSU_DETAILS:-}" ]; then
            while IFS='|' read -r pdesc pmodel ppn psn pcap ppower; do
                [ -z "$pdesc" ] && continue
                _csv_row "电源" "$pdesc" "$(hw_v "$pmodel")" "$(hw_v "$psn")" "部件号 $(hw_v "$ppn")；额定 $(hw_v "$pcap")"
            done < <(printf '%s\n' "$PSU_DETAILS")
        fi
    } > "$f"

    echo -e "${GREEN:-}[REPORT] 硬件信息 CSV: ${f}${NC:-}"
}
