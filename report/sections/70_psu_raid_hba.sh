#!/bin/bash
# =============================================================================
# HwScope - 变量解析：PSU + RAID + HBA
# report/sections/70_psu_raid_hba.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
# ─── PSU 清单（ipmi_psu_fru.log：FRU 描述/型号/PN/SN） ───
# 状态机：desc 行出现时输出上一个 FRU（PN/SN 在 Name 之后，须延迟一行）；
# 只保留 PSU 行（PSU1_FRU/PSU4_FRU/Power Supply），过滤风扇/背板/PDB 等其他 FRU
# v1.56.11：PSU FRU 占位词判定收敛为**文件级单一定义**——原先在「Handle 分支」与
#   「文件尾最后一条记录」两处各写一份（v1.52.17 有意为之，避免上游未执行时函数缺失），
#   但两份拷贝一旦不同步就会出现「同一台机 PSU1 已友好渲染、PSU2 仍堆叠占位词」的割裂。
#   现定义在段首，两处分支共用。
# v1.56.11：PSU FRU 占位词判定收敛为**文件级单一定义**——原先在「Handle 分支」与
#   「文件尾最后一条记录」两处各写一份（v1.52.17 为免上游未执行时函数缺失），
#   两份拷贝一旦不同步就会出现「同台机 PSU1 已友好渲染、PSU2 仍堆叠占位词」的割裂。
_dph() { case "$1" in ""|"Not Specified"|"To Be Filled By O.E.M."|"To be filled by O.E.M."|"To Be Filled by O.E.M."|"Default string"|"System Product Name"|"UNKNOWN"|"Unknown"|"N/A") return 0 ;; *) return 1 ;; esac; }
PSU_DIR="${OUT}/psu"
load_manifest "${PSU_DIR}" ipmi_psu_fru "ipmi_psu_fru.log"
load_manifest "${BMC_DIR}" ipmi_fru_all "ipmi_fru_all.log"
# 采集端 head -80 可能截断 FRU 列表（B300 23+ FRU，PSU9 排末尾被切）：
# psu 目录日志 PSU 数 < BMC 完整日志时，fallback 用 bmc/ipmi_fru_all.log（无截断）
_fru_src="${ipmi_psu_fru}"
if [ -f "$_fru_src" ] && [ -f "${ipmi_fru_all}" ]; then
    _n_psu=$(grep -c "FRU Device Description : PSU" "$_fru_src" 2>/dev/null)
    _n_full=$(grep -c "FRU Device Description : PSU" "${ipmi_fru_all}" 2>/dev/null)
    # v1.49.17：除条数外**字段完整性**也要判——实测 psu/ipmi_psu_fru.log 的输出不含
    #   "Product Manufacturer"（bmc/ipmi_fru_all.log 才有），两者条数相同时旧逻辑总选前者
    #   → 厂商信息永远取不到（AMD 机 12 颗厂商列全空即此）。同条数下优先字段更全的一份。
    _m_psu=$(grep -c "Product Manufacturer" "$_fru_src" 2>/dev/null)
    _m_full=$(grep -c "Product Manufacturer" "${ipmi_fru_all}" 2>/dev/null)
    if [ "${_n_full:-0}" -gt "${_n_psu:-0}" ] || { [ "${_n_full:-0}" -ge "${_n_psu:-0}" ] && [ "${_m_full:-0}" -gt "${_m_psu:-0}" ]; }; then
        _fru_src="${ipmi_fru_all}"
    fi
fi
PSU_DETAILS=""
PSU_PLATFORM_NOTE=""
# 电源冗余状态（PS_Redundant：0x01/ok=冗余满足，0x00=冗余失效；无数据=N/A）
PSU_REDUNDANT="N/A"
load_manifest "${BMC_DIR}" ipmi_sdr "ipmi_sdr.log"
if [ -f "${ipmi_sdr}" ]; then
    _red_line=$(grep -iE "^PS_Redundant|PSU.*Redundant" "${ipmi_sdr}" 2>/dev/null | head -1)
    if [ -n "$_red_line" ]; then
        # v1.49.18：改为**只判数值列**。原 `*ok*` 通配会把 `PS_Redundant | 0x00 | ok`
        #   （0x00=冗余失效）也判成「冗余满足」——第三列 ok 只是"读取成功"，不是冗余状态。
        #   这正是 v1.49.0 为 FAN_Redundancy 修掉的 `*ok*` 同类 bug（见 gen_acceptance.sh 注释），
        #   PSU 侧当时漏修。实测该行格式：`PS_Redundant     | 0x01              | ok`。
        #   数值列（0xNN）→ 按值判；非数值（旧格式/纯文本）→ 退回文本判定。
        _red_val=$(printf '%s\n' "$_red_line" | awk -F'|' '{v=$2; gsub(/^[ \t]+|[ \t]+$/,"",v); print v}')
        case "$_red_val" in
            0[xX]1|0[xX]01) PSU_REDUNDANT="冗余满足（N+N）" ;;
            0[xX]0|0[xX]00) PSU_REDUNDANT="⚠️ 冗余失效" ;;
            *) case "$_red_line" in
                   *ok*|*OK*|*Ok*) PSU_REDUNDANT="冗余满足（N+N）" ;;
                   *) PSU_REDUNDANT="⚠️ 冗余失效" ;;
               esac ;;
        esac
    fi
fi
# 平台无 PSU 冗余传感器判定（v1.43.9）：SDR 有 PSU 供电传感器但无冗余等级 → 平台固有不计数（验收用）
PSU_SENSOR_PRESENT=0
if [ -f "${ipmi_sdr}" ] && grep -qiE "PSU|Power|Pwr" "${ipmi_sdr}" 2>/dev/null; then
    PSU_SENSOR_PRESENT=1
fi
# dmidecode PSU 数量 fallback（IPMI 无 PSU FRU 时，验收冗余判定兜底用）
PSU_COUNT_DMI=0
load_manifest "${PSU_DIR}" dmidecode_psu "dmidecode_psu.log"
if [ -f "${dmidecode_psu}" ]; then
    # v1.49.18：去掉 `|| echo 0`——`grep -c` 无匹配时**既打印 0 又退出 1**，
    #   原写法会把结果变成两行 "0\n0"（实测 len=3），渲染成断行文案，
    #   且 `[ "0\n0" -ge 2 ]` 报错被 2>/dev/null 吞掉 → 验收的 SMBIOS 数量分支被跳过。
    # v1.67.43：区分「有真实字段的记录」与「全占位记录」——全占位的很可能是空电源位。
    #   实测某 Supermicro HGX：Type 39 共 8 条，PSU6/PSU7 的 Name/SN/Cap 全是占位
    #   （To be filled by O.E.M. / Unknown），机器实际 6 颗；旧口径按"记录数"报 8 颗。
    PSU_COUNT_DMI_ALL=$(grep -ci "System Power Supply" "${dmidecode_psu}" 2>/dev/null)
    PSU_COUNT_DMI=$(grep -v "^#" "${dmidecode_psu}" 2>/dev/null | awk '
        function ph(v) { return (v ~ /^[[:space:]]*$/ || v ~ /To [Bb]e [Ff]illed/ || v ~ /Not Specified/ || v ~ /Default string/ || v ~ /^UNKNOWN$/ || v ~ /^Unknown$/ || v ~ /^N\/A$/) }
        function flush() { if (n != "" && real && !np) c++ ; n=""; real=0; np=0 }
        /System Power Supply/ { flush(); idx++; next }
        /Location:/ { loc=$NF; gsub(/^[A-Za-z][A-Za-z]*_/, "", loc); split(loc, a, "PSU"); n=(a[2]!=""?a[2]:idx) }
        # v1.68.18：SMBIOS 明写 Status: Not Present = 空槽，不算实装（即使 Name 不是占位词，
        #   如 75W "OEM Define 1" 这类虚记录也不能当成电源）。
        /^[[:space:]]*Status:/        { v=$0; sub(/.*: /,"",v); if (tolower(v) ~ /not present/) np=1 }
        /^[[:space:]]*Name:/          { v=$0; sub(/.*: /,"",v); if (!ph(v)) real=1 }
        /^[[:space:]]*Manufacturer:/  { v=$0; sub(/.*: /,"",v); if (!ph(v)) real=1 }
        /^[[:space:]]*Serial Number:/ { v=$0; sub(/.*: /,"",v); if (!ph(v)) real=1 }
        END { flush(); print c+0 }')
    [ -n "$PSU_COUNT_DMI" ] || PSU_COUNT_DMI=0
    [ -n "$PSU_COUNT_DMI_ALL" ] || PSU_COUNT_DMI_ALL=0
    PSU_COUNT_DMI_PH=$(( PSU_COUNT_DMI_ALL - PSU_COUNT_DMI ))
    # v1.68.18：其中 SMBIOS 明写 Status: Not Present 的条数（空电源位，不是 FRU 读不到）
    PSU_COUNT_DMI_NP=$(grep -v "^#" "${dmidecode_psu}" 2>/dev/null | grep -ciE '^[[:space:]]*Status:[[:space:]]*Not Present')
    [ -n "$PSU_COUNT_DMI_NP" ] || PSU_COUNT_DMI_NP=0
fi
# ─── 每颗电源状态传感器（PS*_Status / PS* Status，v1.49.18）───
# 为什么必须有：gen_acceptance.sh 的「电源状态」项（v1.49.17 取代「电源冗余（N+N）」）
#   读的是 PSU_STATUS_OK/BAD/BAD_D/TEMP/PWR，但**全项目从未有任何代码给它们赋值**
#   → FAIL 分支不可达（坏电源会被下面的 SMBIOS 在位数量分支判 PASS）、
#     「N 颗电源状态正常（IPMI PS*_Status=0x1…）」分支永不执行、文案可能失真。
#   本节是那五个变量的**唯一生产者**。
# 命名实测两种形式（必须都认）：
#   `PS1 Status | 0x01 | ok`                    （bmc/ipmi_sdr.log，空格式）
#   `PS6_Status | 0x01 | ok`                    （psu/ipmi_sdr_psu.log，下划线式）
#   `PS1 Status | 0x1 | discrete | 0x0100 | …`   （bmc/ipmi_sensors.log，sensor list）
# 判定：数值列（0xNN）存在即按值判（0x01/0x1=正常，其余=异常）；数值列缺失时才退回状态列文本。
#   注意**不能只匹配 ok**——`PS_Redundant | 0x00 | ok` 的教训（v1.49.18 同批修复）。
PSU_STATUS_OK=0
PSU_STATUS_BAD=0
PSU_STATUS_BAD_D=""
PSU_STATUS_UNK=0
PSU_STATUS_UNK_D=""
PSU_STATUS_TEMP=""
PSU_STATUS_PWR=""
_psu_st_src=""
for _cand in "${PSU_DIR}/ipmi_sdr_psu.log" "${BMC_DIR}/ipmi_sdr.log" "${BMC_DIR}/ipmi_sensors.log" "${PSU_DIR}/ipmi_psu_sensors.log"; do
    [ -f "$_cand" ] || continue
    if grep -qE '^PS[0-9]+[ _]?Status' "$_cand" 2>/dev/null; then _psu_st_src="$_cand"; break; fi
done
if [ -n "$_psu_st_src" ]; then
    _psu_st_out=$(grep -v "^#" "$_psu_st_src" 2>/dev/null | awk -F'|' '
        $1 ~ /^PS[0-9]+[ _]?Status/ {
            n=$1; gsub(/[^0-9]/, "", n); sub(/^0+([0-9])/, "\1", n)
            if (n == "") next
            v=$2; gsub(/^[ \t]+|[ \t]+$/, "", v); vv=tolower(v)
            s=$3; gsub(/^[ \t]+|[ \t]+$/, "", s); ss=tolower(s)
            # v1.67.60：离散状态量（$3 == discrete）按"事件位"解读——实测 Gigabyte B200 的
            #   `PS1_Status | 0x0 | discrete | 0x0180` 是**无告警事件**（同机 12 颗全 0x0、12 颗全在位、
            #   hotspots 全 ok），旧逻辑把 0x0 一律判成"非 0x1 = 异常" → 12 颗全报 FAIL（误报）。
            #   规则：discrete + 0x0 → 正常（无事件）；discrete + 其它值 → 无法判定（不判坏）；
            #   非离散（阈值型 0x1=正常）保持原判定。
            if (vv ~ /^0x[0-9a-f]+$/) {
                if (ss ~ /discrete/) ok = (vv == "0x0" || vv == "0x00") ? 1 : -1
                else if (ss ~ /ok/)  ok = (vv == "0x00" || vv == "0x0") ? 1 : ((vv == "0x1" || vv == "0x01") ? 1 : 0)
                else                 ok = (vv == "0x1" || vv == "0x01")
            }
            # v1.62.37：`na` / `Not Readable` / `ns`（No State）**不是故障**——实测 Supermicro 8U 机上
            #   空电源位的占位传感器就是 `Not Readable | ns`，被判成「2 颗电源异常」直接 FAIL（误报）。
            #   这类归为 -1（无法判定/未装），只有明确 0x0 / fail / error 才算 BAD。
            else if (vv == "" || vv ~ /^(na|n\/a|ns|no[ _]?state|not[ _]?readable|unknown|disabled)$/) {
                ok = (ss ~ /ok/) ? 1 : -1
            }
            else                      { ok = (vv ~ /^ok$/) ? 1 : 0 }
            # 同一颗电源在同一份日志里出现多行时（sdr list 与 sensor list 混排等）**坏值优先**：
            # 健康判定宁可报不可漏；ok=1 只在从未见过坏值时成立，ok=-1（无法判定）不覆盖已知结果。
            if (!(n in st) || ok == 0) st[n] = ok
            if (!(n in ord)) { ord[n] = ++c; seq[c] = n }
        }
        END {
            for (i = 1; i <= c; i++) {
                n = seq[i]; k = st[n]
                if (k == 1) o++
                else if (k == 0) { b++; bd = bd (bd ? " " : "") "PS" n }
                else { u++; ud = ud (ud ? " " : "") "PS" n }
            }
            printf "%d|%d|%s|%d|%s\n", o+0, b+0, bd, u+0, ud
        }
    ')
    PSU_STATUS_OK=$(printf '%s' "$_psu_st_out" | cut -d'|' -f1)
    PSU_STATUS_BAD=$(printf '%s' "$_psu_st_out" | cut -d'|' -f2)
    PSU_STATUS_BAD_D=$(printf '%s' "$_psu_st_out" | cut -d'|' -f3)
    PSU_STATUS_UNK=$(printf '%s' "$_psu_st_out" | cut -d'|' -f4)
    PSU_STATUS_UNK_D=$(printf '%s' "$_psu_st_out" | cut -d'|' -f5)
    [ -n "$PSU_STATUS_UNK" ] || PSU_STATUS_UNK=0
    [ -n "$PSU_STATUS_OK" ] || PSU_STATUS_OK=0
    [ -n "$PSU_STATUS_BAD" ] || PSU_STATUS_BAD=0
    # v1.67.60：记录该平台的状态量语义，供报告/验收如实表述（不要一律写「PS*_Status=0x1」）
    PSU_STATUS_SEM_NOTE="PS*_Status=0x1"
    if grep -aqE '^PS[0-9]+[ _]?Status[^|]*\|[^|]*\|[[:space:]]*discrete' "$_psu_st_src" 2>/dev/null; then
        PSU_STATUS_SEM_NOTE="PS*_Status 离散状态量无告警事件，该平台以 0x0 表示正常"
    elif grep -aqE '^PS[0-9]+[ _]?Status[^|]*\|[[:space:]]*0x0+[[:space:]]*\|' "$_psu_st_src" 2>/dev/null; then
        # v1.67.61：sdr list 形态 `PS1_Status | 0x00 | ok`——该平台 0x00 表示正常，不能写「=0x1」
        PSU_STATUS_SEM_NOTE="PS*_Status=0x00，该平台以 0 表示正常"
    fi
    # 温度佐证（PS*_Temp 最高值）；功耗佐证（PSU* Power In / PS*_Pin / PWR_PSU* 合计）
    _psu_temp_max=$(grep -vh "^#" "${PSU_DIR}/ipmi_psu_sensors.log" "${BMC_DIR}/ipmi_sensors_temp.log" 2>/dev/null \
        | awk -F'|' 'tolower($1) ~ /^psu?[0-9]+[ _]?temp/ { v=$2; gsub(/ /,"",v); if (v ~ /^[0-9]+(\.[0-9]+)?$/) { if (v+0 > m) m = v+0 } } END { if (m > 0) printf "%.0f", m }')
    [ -n "$_psu_temp_max" ] && PSU_STATUS_TEMP="最高 ${_psu_temp_max}°C"
    _psu_pwr_sum=$(grep -vh "^#" "${PSU_DIR}/ipmi_psu_sensors.log" "${BMC_DIR}/ipmi_sensors_power.log" 2>/dev/null \
        | awk -F'|' 'tolower($1) ~ /^psu?[0-9]+[ _]?pin$|^psu[0-9]+ power in|^pwr_psu[0-9]+[ _]?in/ { v=$2; gsub(/ /,"",v); if (v ~ /^[0-9]+(\.[0-9]+)?$/) { s += v+0; c++ } } END { if (c > 0 && s > 0) printf "%.0f", s }')
    [ -n "$_psu_pwr_sum" ] && PSU_STATUS_PWR="输入合计 ${_psu_pwr_sum}W"
fi
# 「在位但无明细」的真实化（v1.49.18，v1.48.88「0 条 ≠ 没有」同源）：
#   实测 B200 机头（B200-sample-c）：psu/ 无 PSU FRU、无 dmidecode Type 39 → PSU_DETAILS 为空，
#   生成器原来写「无 PSU 数据…可能采集时 BMC 传感器不可读」，但 bmc/ipmi_sdr.log 明明有
#   PS1..PS6 Status=0x01 → 6 颗电源在位且正常。把「没采到明细」说成「可能没数据」会让客户
#   以为平台无电源或采集坏了。这里给出在位颗数，供生成器在无明细时改用如实文案。
PSU_SENSOR_SEEN=$(( ${PSU_STATUS_OK:-0} + ${PSU_STATUS_BAD:-0} ))
# v1.62.37 / v1.62.43：**0 W 记录**中性化——SMBIOS Type 39 里有的记录 `Max Power Capacity = 0 W`。
#   实测 Supermicro 8U 报了 8 条：PSU1-5/PSU8 是 3000 W 电源，PSU6/PSU7 是 `PWS-DF009-2F`（0 W）。
#   **口径依据（厂商手册 SYS-821GE 系列）**：p87「默认 6 个电源模块，可再加 2 个」、p70 更换步骤
#   「拔下该模块的 AC 线 / 插回该模块的 AC 线」→ 一个模块一根 AC 线，即**几个 AC 接口就是几个电源**；
#   Redfish `PowerCapacityWatts` 也只算 6 × 3000 W。故 0 W 记录**不对应独立电源接口**，不计入电源数量。
#   **措辞纪律**：报告不替客户定性这 2 条是"风扇模块"还是"空槽"（软件验证不了，且厂商物料名不足以定性），
#   只陈述「SMBIOS 0 W 记录、无额定容量、不对应独立 AC 接口」。
#   踩过的坑：v1.62.40 曾把它判成"电源仓风扇模块"，被现场指出「电源带风扇，不是说它是风扇」。
PSU_PH_N=0; PSU_PH_LIST=""
if [ -f "${dmidecode_psu:-/nonexistent}" ]; then
    # 只取「Location + Name」，不再分类（v1.62.43）
    _ph=$(grep -v '^#' "${dmidecode_psu}" 2>/dev/null | awk '
        /System Power Supply/ { loc=""; cap=""; nm="" }
        /Location:/ { loc=$NF; gsub(/^[A-Za-z]+_/, "", loc) }
        /Name:/ { nm=$2 }
        /Max Power Capacity:/ { cap=$0; sub(/.*:[ \t]*/, "", cap); gsub(/[^0-9]/, "", cap) }
        /^$/ {
            if (loc != "" && cap == "0") print loc "|" nm
            loc=""; cap=""; nm=""
        }
        END { if (loc != "" && cap == "0") print loc "|" nm }')
    PSU_PH_N=$(printf '%s\n' "$_ph" | grep -c .)
    PSU_PH_LIST=$(printf '%s\n' "$_ph" | awk -F'|' '{printf "%s（%s）、", $1, $2}' | sed 's/、$//')
fi
if [ -z "$PSU_DETAILS" ] && [ "${PSU_SENSOR_SEEN:-0}" -gt 0 ] 2>/dev/null; then
    PSU_PLATFORM_NOTE="未取到单电源 FRU 与 SMBIOS Type 39 明细（型号/SN/额定容量缺），但 IPMI 电源状态传感器可见 ${PSU_SENSOR_SEEN} 颗在位${PSU_STATUS_BAD:+（其中 ${PSU_STATUS_BAD} 颗异常）}"
fi
# v1.62.20：**编号基底探测**——SMBIOS Type 39 的 Location 常是 0 基（PSU0..PSU9），
#   而 BMC 的 FRU 设备名是 1 基（PSU1_FRU..PSU10_FRU）。不归一就会多出一行、且字段错位一位
#   （实测某 10 电源整机因此变成 11 行）。判据：dmidecode 里出现 Location 以 PSU0 结尾。
_dmi_zero_base=0
if [ -f "${dmidecode_psu:-/nonexistent}" ] && grep -v "^#" "${dmidecode_psu}" 2>/dev/null \
   | grep -qE "Location:.*PSU0([^0-9]|$)"; then
    _dmi_zero_base=1
fi
if [ -f "$_fru_src" ]; then
    pdesc=""; pmfr=""; pmodel=""; ppn=""; psn=""; pending=""
    while IFS= read -r pline; do
        case "$pline" in
            *"FRU Device Description"*)
                [ -n "$pending" ] && PSU_DETAILS="${PSU_DETAILS}${pending}${ppn:-N/A}|${psn:-N/A}"$'\n'
                pdesc=$(echo "$pline" | cut -d: -f2- | xargs)
                # v1.48.24：PSU_FRU_N (ID x) → PSU N 行首规范化（显示与 pin 功耗映射对齐）
                # v1.48.97：实测 B300（B300-sample-a）FRU 描述为 "PSU6_FRU (ID 1)"（下划线在 N 前、
                #   且带 "(ID n)" 后缀），原 `^PSU_FRU_[0-9]+` 规则不匹配 → 该行 $1 保留为
                #   "PSU6_FRU (ID 1)"，而下方按 dmidecode 补字段时要求 $1 精确等于 "PSU6"，
                #   导致 FRU 行永远拿不到 SMBIOS 的容量/型号补齐。改为把两种写法统一归一到 PSU<N>。
                if echo "$pdesc" | grep -qE "^PSU_FRU_[0-9]+|^PSU[0-9]+_FRU"; then
                    pdesc=$(echo "$pdesc" | sed -E 's/^PSU_FRU_([0-9]+).*/PSU\1/; s/^PSU([0-9]+)_FRU.*/PSU\1/')
                fi
                    # v1.62.20：dmidecode 为 0 基时，把 FRU 的 1 基编号下移一位（PSU1_FRU → PSU0）——
                    #   否则同一颗电源在表里出现两次（dmidecode 的 PSU0 与 FRU 的 PSU1），
                    #   且型号/SN 与 SMBIOS 记录错位一位。
                    if [ "${_dmi_zero_base:-0}" = "1" ]; then
                        # 用参数展开取数字（不要用 sed/awk 里的 \1 —— 反斜杠要经过 ini/python/heredoc 多层，
                        #   实测写成 \\1 后 sed 不替换，编号永远平移不了，PSU10 会多出一行）。
                        _pnum_raw=${pdesc#PSU}
                        case "$_pnum_raw" in
                            ''|*[!0-9]*) ;;
                            *) [ "$_pnum_raw" -ge 1 ] 2>/dev/null && pdesc="PSU$(( _pnum_raw - 1 ))" ;;
                        esac
                    fi
                pmfr=""; pmodel=""; ppn=""; psn=""; pending="" ;;
            *"Product Name"*)          pmodel=$(echo "$pline" | cut -d: -f2- | xargs); [ -n "$pdesc" ] && pending="${pdesc}|${pmfr:+${pmfr} }${pmodel}|" ;;
            # v1.49.17：厂商一直都在 FRU 里（Product Manufacturer: APLUSPOWER），旧解析只取
            #   Product Name → 型号列看不出厂商（实测 AMD 机 12 颗）。此处并入型号列而非新增字段
            #   （加字段会牵动 10+ 处硬编码字段位，漏一处即全表错位）。
            *"Product Manufacturer"*)  pmfr=$(echo "$pline" | cut -d: -f2- | xargs) ;;
            *"Product Part Number"*)   ppn=$(echo "$pline" | cut -d: -f2- | xargs) ;;
            *"Product Serial"*)        psn=$(echo "$pline" | cut -d: -f2- | xargs) ;;
        esac
        # v1.53.37：ACBEL PSU 的 FRU 把**部件号重复拼进序列号**——实测
        #   Product Serial = `<真SN>FLAGB<部件号>`（实测某颗 PSU 的 SN 尾部被拼上了 `FLAGB`+PN），
        #   直接上报告会让客户以为 SN 不对。判据**精确匹配**：仅当 SN 以 `FLAGB<PN>` 结尾才剥离，
        #   其余情况原样保留（不做模糊截断——错切 SN 比留脏更糟）。
        if [ -n "${psn:-}" ] && [ -n "${ppn:-}" ]; then
            case "$psn" in
                *"FLAGB${ppn}") psn="${psn%FLAGB${ppn}}" ;;
            esac
        fi
    done < <(grep -v "^#" "$_fru_src" 2>/dev/null)
    [ -n "$pending" ] && PSU_DETAILS="${PSU_DETAILS}${pending}${ppn:-N/A}|${psn:-N/A}"$'\n'
    # 只保留 PSU 行（PSU 描述含 PSU 编号或 Power Supply）
    # v1.48.24：加 PSU_FRU[0-9] 匹配——"PSU_FRU_1"（下划线）此前被 PSU[0-9] 滤掉 → 8 电源显示 0（真机 G7768 M6 实测）
    PSU_DETAILS=$(echo "$PSU_DETAILS" | grep -iE "PSU[0-9]|PSU_FRU[0-9]|Power Supply")
    # v1.48.97：记录 PSU 明细来源（供「平台限制标注」按实际来源出文案）——fru / fru+dmi / dmi / sensor。
    #   此处 FRU 解析已完成（含 pending 收尾与 PSU 行过滤），有内容即来自 IPMI FRU。
    [ -n "$PSU_DETAILS" ] && _psu_src="fru"
    # v1.48.30：FRU 有 PSU 条目时功耗列也补全（原功耗补全仅在 76 行 FRU 空占位路径跑——
    # FRU 路径（PSU_FRU_1 描述）功耗恒 N/A；数据源同为 ipmi_psu_sensors.log 的 PSU_PIN_0N/PS*_Pin）
    psu_power_csv="${PSU_DIR}/ipmi_psu_sensors.log"
    psu_power_csv2="${BMC_DIR}/ipmi_sensors_power.log"
    load_manifest "${PSU_DIR}" ipmi_psu_sensors "ipmi_psu_sensors.log"
    load_manifest "${BMC_DIR}" ipmi_sensors_power "ipmi_sensors_power.log"
    [ -f "${ipmi_psu_sensors}" ] && psu_power_csv="${ipmi_psu_sensors}"
    [ -f "${ipmi_sensors_power}" ] && psu_power_csv2="${ipmi_sensors_power}"
    _pin_src=""
    # v1.49.8：加 DGX 平台的 `PWR_PSU<N>` 命名（实测 DGX A100：PWR_PSU0~5，值列 273.000 W）。
    #   注意 awk 正则默认大小写敏感，PWR_ 是全大写，必须单独列一条。
    [ -f "$psu_power_csv" ] && grep -qiE "ps[0-9]+_pin|psu[0-9]+_pin|psu[0-9]+ power in|psu_pin_[0-9]+|pwr_psu[0-9]+" "$psu_power_csv" 2>/dev/null && _pin_src="$psu_power_csv"
    [ -z "$_pin_src" ] && [ -f "$psu_power_csv2" ] && grep -qiE "ps[0-9]+_pin|psu[0-9]+_pin|psu_pin_[0-9]+|pwr_psu[0-9]+" "$psu_power_csv2" 2>/dev/null && _pin_src="$psu_power_csv2"
    if [ -n "$_pin_src" ] && [ -n "$PSU_DETAILS" ]; then
        _pin_map=$(grep -v "^#" "$_pin_src" 2>/dev/null | awk -F'|' '$1 ~ /^PS[0-9]+_Pin|^PSU[0-9]+_Pin|^PSU[0-9]+ Power In|^PSU_PIN_[0-9]+|^PWR_PSU[0-9]+[ \t]*$/ { n=$1; sub(/^[ \t]+/, "", n); sub(/[ \t]+$/, "", n); gsub(/[^0-9]/, "", n); sub(/^0+/, "", n); v=$2; gsub(/ /, "", v); if (v ~ /\./) sub(/\.?0+$/, "", v); printf "%s:%sW ", n, v }')
        if [ -n "$_pin_map" ]; then
            PSU_DETAILS=$(while IFS= read -r _pline; do
                [ -z "$_pline" ] && continue
                # 编号：PSU_FRU_1 / PSU1 / PSU01 → 1（grep -oE 提取 + 去前导零）
                _pnum=$(echo "$_pline" | cut -d'|' -f1 | grep -oE '[0-9]+' | head -1 | sed 's/^0*//')
                _pval=$(echo "$_pin_map" | tr ' ' '\n' | grep -E "^${_pnum}:" | cut -d: -f2)
                if [ -n "$_pval" ]; then
                    echo "$_pline" | awk -v val="$_pval" -F'|' 'BEGIN{OFS="|"} { if (NF < 6) $5="N/A"; $6=val; print }'
                else
                    echo "$_pline"
                fi
            done < <(printf '%s\n' "$PSU_DETAILS"))
        fi
    fi
    # 辅助日志走 manifest 解耦（模块 10 已声明 ipmi_psu_sensors/dmidecode_psu；BMC 模块声明 ipmi_sensors_power）
    psu_power_csv="${PSU_DIR}/ipmi_psu_sensors.log"
    psu_power_csv2="${BMC_DIR}/ipmi_sensors_power.log"   # 含 PS*_Pin（Inventec 等平台，psu 日志可能只有 Temp）
    load_manifest "${PSU_DIR}" ipmi_psu_sensors "ipmi_psu_sensors.log"
    load_manifest "${PSU_DIR}" dmidecode_psu "dmidecode_psu.log"
    load_manifest "${BMC_DIR}" ipmi_sensors_power "ipmi_sensors_power.log"
    [ -f "${ipmi_psu_sensors}" ] && psu_power_csv="${ipmi_psu_sensors}"
    [ -f "${ipmi_sensors_power}" ] && psu_power_csv2="${ipmi_sensors_power}"
    # 回退：部分平台（如 Inventec）FRU 不暴露 PSU 条目，但传感器有 PSU*_Temp / PS*_Pin / PSU* Power In —— 用传感器生成占位行
    # v1.49.8：**DGX 平台**两头都没有——FRU 只有 Builtin/MID/IOEL/IOER/PDB/GB/M.2/SW 八个（无 PSU），
    #   dmidecode 无 Type 39；但 ipmi_sensors_power.log 有 PWR_PSU0~5（各 234~286W）。
    #   不补这一步，整块电源显示「N/A（无 PSU 数据）」而电源实际在位并有功耗读数——
    #   属「有数据却说没有」，与「0 条 ≠ 没有」同源。故用传感器编号生成占位行。
    if [ -z "$PSU_DETAILS" ] && [ -f "$psu_power_csv2" ] && grep -qE '^PWR_PSU[0-9]+' "$psu_power_csv2" 2>/dev/null; then
        PSU_DETAILS=$(grep -E '^PWR_PSU[0-9]+' "$psu_power_csv2" 2>/dev/null | awk -F'|' '{
            k=$1; sub(/^[ \t]+/,"",k); sub(/[ \t]+$/,"",k)
            n=k; sub(/^PWR_PSU/, "", n)
            v=$2; gsub(/ /,"",v); if (v ~ /\./) sub(/\.?0+$/,"",v)
            # 额定容量取第 8 列（该平台传感器格式：Name|Reading|Unit|Status|LNC|LNC|LNC|UNC|UNC|...）
            c=$8; gsub(/ /,"",c); if (c ~ /\./) sub(/\.?0+$/,"",c)
            if (c ~ /^[0-9]+$/) c=c"W"; else c="N/A"
            printf "PSU%s||||%s|%sW\n", n, c, v
                }')
    fi
    # v1.68.1：华勤 MI355X 等平台的 PSU 传感器命名 —— PWR_PSU_<L|R><n>_POUT / _PIN
    #   （左 6 路 L1~L6 + 右 6 路 R1~R6 = 12 路；无 PS*_Status、无 PSU FRU、无 SMBIOS Type 39）
    #   与 DGX 的 PWR_PSU<N> 区别：编号前多一段 L/R，且有 PIN/POUT 两个读数（各占一行）。
    #   取 POUT（电源输出，供负载）作「当前功耗」；额定容量取第 8 列（口径同上）。
    #   实测 8 台 MI355X 因此前只认 ^PWR_PSU[0-9]+ → 整块电源 N/A、电源数量 0，
    #   而同一份传感器日志里 24 行 PWR_PSU_* 明明在读（风扇侧也已认出 12 个 FAN_PSU_*）。
    if [ -z "$PSU_DETAILS" ] && [ -f "$psu_power_csv" ] \
       && grep -qE '^PWR_PSU_[LR][0-9]+_POUT' "$psu_power_csv" 2>/dev/null; then
        PSU_DETAILS=$(grep -E '^PWR_PSU_[LR][0-9]+_POUT' "$psu_power_csv" 2>/dev/null | awk -F'|' '
            BEGIN { i = 0 }
            {
                k=$1; gsub(/[ \t]/,"",k)
                n=k; sub(/^PWR_PSU_/,"",n); sub(/_POUT$/,"",n)
                i++
                v=$2; gsub(/ /,"",v); if (v ~ /\./) sub(/\.?0+$/,"",v)
                c=$8; gsub(/ /,"",c); if (c ~ /\./) sub(/\.?0+$/,"",c)
                if (c ~ /^[0-9]+$/) c=c"W"; else c="N/A"
                # 行首必须是 PSU<数字>（下游按 sub(/^PSU/,"",$1) 取序排序，PSU_L1 会排成 0）
                printf "PSU%d (%s)||||%s|%sW\n", i, n, c, v
            }')
        # 来源标记走 sensor* 说明（「未暴露单电源 FRU（传感器确认存在与功耗）」）——
        #   若留空会落到 *) 分支，那里会写「无任何 PSU 功率传感器…当前功耗整列为空」（与有读数的现状矛盾）
        _psu_src="sensor_pwr"
    fi

    # dmidecode Type 39 补充源（v1.44.0 立，v1.48.97 由「兜底」改为「补充」）
    #   v1.44.0 原逻辑 `-z "$PSU_DETAILS"`（只在 FRU **完全没有** PSU 条目时才用 dmidecode），
    #   对「FRU 只暴露部分电源」的平台会**漏报**。实测 B300（B300-sample-a）：
    #     IPMI FRU 只枚举出 PSU6_FRU / PSU7_FRU 两个（ID 1/2），而 SMBIOS Type 39 有完整 8 条
    #     （A_PSU0/1/2 与 B_PSU3/4/5 各为 CR68-3300TO5R2I 3300W、PSU6/7 为 CRPS2000D2W 2000W）
    #     → 报告只显示 2 颗，客户看到的电源数量是错的（该机实为 6×3300W + 2×2000W 混插）。
    #   改为：dmidecode 里**FRU 未覆盖的编号**追加为占位行，交由下方字段补全逻辑填型号/SN/容量。
    #   FRU 已覆盖的编号保持不动（FRU 是带内更权威的来源）。编号取 Location 去掉 A_/B_ 槽位前缀。
    if [ -f "${dmidecode_psu}" ] && grep -q "System Power Supply" "${dmidecode_psu}" 2>/dev/null; then
        # v1.67.43：区分「有真实字段的记录」与「全占位记录」——后者很可能是空电源位，
        #   不能当成实装 PSU（实测某 Supermicro HGX：PSU6/PSU7 全为 To be filled，
        #   IPMI PS6/PS7 亦 Not Readable，机器实际 6 颗电源）。
        _dmi_scan=$(grep -v "^#" "${dmidecode_psu}" 2>/dev/null | awk '
            function ph(v) { return (v ~ /^[[:space:]]*$/ || v ~ /To [Bb]e [Ff]illed/ || v ~ /Not Specified/ || v ~ /Default string/ || v ~ /^UNKNOWN$/ || v ~ /^Unknown$/ || v ~ /^N\/A$/) }
            function emit() {
                if (n == "") return
                # v1.68.18：SMBIOS 明写 Status: Not Present = 空电源槽（占位字段别处也用 To Be Filled），
                #   不能当「FRU 读不到但可能在位」——实测 Supermicro 8 电源位只装 6 颗（PSU1/4..8），
                #   PSU2/PSU3 就是空槽（Status: Not Present + 占位字段），旧逻辑把它俩当在位 → 报告
                #   明细多 2 行「FRU 未读到」、hwinfo 预览「未知 ×2 + 电源 ×6 共 8 个」。
                if (np) printf "N:%s\n", n
                else if (real) printf "R:%s\n", n
                else printf "P:%s\n", n
            }
            /System Power Supply/ { emit(); idx++; n=""; real=0; np=0; loc=""; next }
            /Location:/ { loc=$NF; gsub(/^[A-Za-z][A-Za-z]*_/, "", loc); split(loc, a, "PSU"); n = (a[2] != "" ? a[2] : idx) }
            /^[[:space:]]*Status:/          { v=$0; sub(/.*: /,"",v); if (tolower(v) ~ /not present/) np=1 }
            /^[[:space:]]*Name:/            { v=$0; sub(/.*: /,"",v); if (!ph(v)) real=1 }
            /^[[:space:]]*Manufacturer:/    { v=$0; sub(/.*: /,"",v); if (!ph(v)) real=1 }
            /^[[:space:]]*Serial Number:/   { v=$0; sub(/.*: /,"",v); if (!ph(v)) real=1 }
            END { emit() }')
        _dmi_nums=$(printf '%s\n' "$_dmi_scan" | sed -n 's/^R://p')
        _dmi_ph_nums=$(printf '%s\n' "$_dmi_scan" | sed -n 's/^P://p')
        _dmi_np_nums=$(printf '%s\n' "$_dmi_scan" | sed -n 's/^N://p')
        # 占位记录里，只有 IPMI 明确报 ok 的才认为是"FRU 读不到但电源在位"
        #   v1.68.18 注意：IPMI 的 PS<n>_Status 编号是**按在位顺序 1..N**，不等于 SMBIOS 槽位号
        #   （实测 6 个传感器 PS1..PS6 对 8 个槽位 PSU1/4/5/6/7/8）→ 只对「非 Not Present」的占位
        #   记录用它对（空槽已在上面 N: 分走，不会再被 IPMI 传感器"误救"）。
        _psu_ipmi_ok() {   # $1 = 编号
            local f="${BMC_DIR}/ipmi_sensors.log" v=""
            [ -f "$f" ] || return 1
            v=$(grep -aE "^(PS|PSU)$1[_ ]?(Status|status)" "$f" 2>/dev/null | head -1 | awk -F'|' '{gsub(/^ +| +$/,"",$2); print $2}')
            case "$v" in ok|OK|0x1|1) return 0 ;; esac
            return 1
        }
        _have_nums=$(printf '%s\n' "$PSU_DETAILS" | grep -oE "^PSU[0-9]+" | sed 's/^PSU//')
        # v1.48.97：上游（FRU 解析 → 功耗补全）用 $( ) 接管道，末尾换行会被剥掉；
        #   若不补回来，本循环第一次追加的 "PSU0|..." 会拼到上一行 SN 之后
        #   （实测出现 "2Q040329508PSU0"）。这里统一保证以换行结尾。
        case "$PSU_DETAILS" in
            *$'\n') ;;
            *) PSU_DETAILS="${PSU_DETAILS}"$'\n' ;;
        esac
        _dmi_added=0
        _dmi_add_list="$_dmi_nums"
        for _pn in $_dmi_ph_nums; do
            _psu_ipmi_ok "$_pn" && _dmi_add_list="$_dmi_add_list $_pn"
        done
        PSU_PH_SKIPPED=$(printf '%s\n' "$_dmi_ph_nums" | grep -c . 2>/dev/null)
        for _dn in $_dmi_add_list; do
            printf '%s\n' "$_have_nums" | grep -qx "$_dn" && continue
            _dmi_added=$(( _dmi_added + 1 ))
            PSU_DETAILS="${PSU_DETAILS}PSU${_dn}|N/A|N/A|N/A|N/A|N/A"$'\n'
        done
        # 按编号排序（dmidecode 用的是物理槽位序，FRU 追加顺序可能与之交错）
        # 用 awk 抽出编号作排序键，避免 `sort -t'U'` 被后面的 `|` 干扰
        if [ -n "$PSU_DETAILS" ]; then
            PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | grep -v '^$' \
                | awk -F'|' '{n=$1; sub(/^PSU/,"",n); if(n=="")n=9999; printf "%06d\t%s\n", n, $0}' \
                | sort -k1,1n | cut -f2-)$'\n'
        fi
    fi
    # v1.48.97：dmidecode 参与后升级来源标记（供「平台限制标注」区分文案）
    if [ -f "${dmidecode_psu}" ] && grep -q "System Power Supply" "${dmidecode_psu}" 2>/dev/null; then
        if [ -n "${_psu_src:-}" ]; then _psu_src="fru+dmi"; else _psu_src="dmi"; fi
        [ "${_dmi_added:-0}" -gt 0 ] 2>/dev/null && _psu_dmi_added="${_dmi_added}"
    fi
    # dmidecode type39 补型号/SN/PN/容量（按 Location 匹配槽位；无 FRU 平台用 SMBIOS 补齐）
    if [ -n "$PSU_DETAILS" ] && [ -f "${dmidecode_psu}" ]; then
        # 构建 "Location→型号|厂商|SN|PN|容量|Revision" 映射（dmidecode type39 每个 PSU 一段）
        while IFS= read -r _dl; do
            case "$_dl" in
                *"System Power Supply"*) _didx=$(( ${_didx:-0} + 1 )) ;;
                *Location:*) _dloc=$(echo "$_dl" | cut -d: -f2- | xargs) ;;
                *Name:*)     _dname=$(echo "$_dl" | cut -d: -f2- | xargs) ;;
                *Manufacturer:*) _dmfr=$(echo "$_dl" | cut -d: -f2- | xargs) ;;
                *"Serial Number:"*) _dsn=$(echo "$_dl" | cut -d: -f2- | xargs) ;;
                *"Model Part Number:"*) _dpn=$(echo "$_dl" | cut -d: -f2- | xargs) ;;
                *"Max Power Capacity:"*) _dcap=$(echo "$_dl" | cut -d: -f2- | xargs | tr -d ' ') ;;
                *Revision:*) _drev=$(echo "$_dl" | cut -d: -f2- | xargs) ;;
                *Handle*)
                    # 段落结束（下一个 Handle 行）——此时 Location/Name/PN/容量/Revision 已读全
                    if [ -n "$_dloc" ] && [ -n "$_dname" ]; then
                        # v1.48.54：Location 含 PSU<num> 用其编号；"Not Specified" 等新平台回退段序号
                        # v1.48.97：原 `PSU*` 匹配不到带槽位前缀的 Location（实测 B300 为
                        #   "A_PSU0".."B_PSU5"），全部落到 *) 分支取段序号 → 编号整体错位
                        #   （A_PSU0 被当成 PSU1，且真正的 PSU0 占位行补不上字段）。
                        #   改为取最后一个 "PSU" 之后的数字；前导零只在前方还有数字时剥离
                        #   （否则 "PSU0" 会被 sed 's/^0*//' 变成空串）。
                        case "$_dloc" in
                            *PSU*) _dnum=$(echo "$_dloc" | sed -E 's/.*PSU//; s/^0+([0-9])/\1/') ;;
                            *)     _dnum="${_didx:-1}" ;;
                        esac
                        # v1.48.94：识别「BIOS 未填充 FRU」的记录——Name/厂商/SN/PN 全为
                        #   "Not Specified" 时，说明 BIOS 这次没读到该颗 PSU 的 FRU。
                        #   实证：Gigabyte B200 NVL8（B200-sample-a）12 条 Type 39 中恰有 1 条字段全空，
                        #   而同机 IPMI 侧 PS1..PS12_Status 全为 ok，且其余 4 台同 BIOS/BMC 版本的机器无此空记录
                        #   → 属该颗 PSU 的 FRU 读取失败（BIOS 经 PMBus 读，BMC 另走一路）。
                        #   原实现直接按「厂商+Name+Rev+Revision」拼接，会渲染成
                        #   "Not Specified Not Specified Rev Not Specified"，看着像采集坏了。
                        #   注意容量不改：Max Power Capacity 是真实字段（该空记录也带 3000 W），不能丢。
                        # v1.52.17：占位词扩展 —— 除 "Not Specified" 外，BIOS 未填 FRU 时各厂还有别的写法：
                        #   ASUS `To Be Filled By O.E.M.`、AMI `Default string`、`System Product Name`、
                        #   `UNKNOWN`。实测一台 ASUS B300 整机 10 颗 PSU 全部渲染成
                        #   「To Be Filled By O.E.M. To Be Filled By O.E.M. Rev To Be Filled By O.E.M.」，
                        #   看着像采集坏了（而同机 IPMI 侧电源状态正常、容量 368W 是真实数据，故容量保留）。
                        #   判据不变：**三关键字段（Name/厂商/SN）全为占位或空** 才判「FRU 未读到」。
                        _dempty=0
                        if _dph "$_dname" && _dph "$_dmfr" && _dph "$_dsn"; then _dempty=1; fi
                        if [ "$_dempty" -eq 1 ]; then
                            _dfull="（FRU 未读到——BIOS 未填充该条记录，供电状态见下方 IPMI 传感器）"
                            _dpn="—"; _dsn="—"
                        else
                            # 型号列合并厂商+Revision（如 "DELTA DPS-3000AB-25 C Rev 01F"），PN/SN/容量独立列
                            _dfull="${_dmfr:+${_dmfr} }${_dname}${_drev:+ Rev ${_drev}}"
                        fi
                        PSU_DETAILS=$(echo "$PSU_DETAILS" | awk -v num="$_dnum" -v name="$_dfull" -v pn="${_dpn:-N/A}" -v sn="${_dsn:-N/A}" -v cap="${_dcap:-N/A}" -F'|' 'BEGIN{OFS="|"} $1=="PSU"num {$2=name; $3=pn; $4=sn; $5=cap} {print}')
                        [ "$_dempty" -eq 1 ] && PSU_EMPTY_FRU=$(( ${PSU_EMPTY_FRU:-0} + 1 ))
                    fi
                    _dloc=""; _dname=""; _dmfr=""; _dsn=""; _dpn=""; _dcap=""; _drev=""
                    ;;
            esac
        done < <(grep -v "^#" "${dmidecode_psu}" 2>/dev/null)
        # 最后一段（文件尾无空行）
        if [ -n "$_dloc" ] && [ -n "$_dname" ]; then
            case "$_dloc" in
                *PSU*) _dnum=$(echo "$_dloc" | sed -E 's/.*PSU//; s/^0+([0-9])/\1/') ;;
                *)     _dnum="${_didx:-1}" ;;
            esac
            # v1.48.94：与 Handle 分支同一判据（见上）——最后一条记录若也是空字段，同样友好渲染
            # v1.56.11：`_dph` 已在段首统一定义（原先此处与 Handle 分支各写一份，
            #   两份拷贝不同步就会出现割裂：实测同一台机 PSU1 已友好渲染、PSU2 仍在堆叠占位词）。
            _dempty=0
            if _dph "$_dname" && _dph "$_dmfr" && _dph "$_dsn"; then _dempty=1; fi
            if [ "$_dempty" -eq 1 ]; then
                _dfull="（FRU 未读到——BIOS 未填充该条记录，供电状态见下方 IPMI 传感器）"
                _dpn="—"; _dsn="—"
            else
                _dfull="${_dmfr:+${_dmfr} }${_dname}${_drev:+ Rev ${_drev}}"
            fi
            PSU_DETAILS=$(echo "$PSU_DETAILS" | awk -v num="$_dnum" -v name="$_dfull" -v pn="${_dpn:-N/A}" -v sn="${_dsn:-N/A}" -v cap="${_dcap:-N/A}" -F'|' 'BEGIN{OFS="|"} $1=="PSU"num {$2=name; $3=pn; $4=sn; $5=cap} {print}')
            [ "$_dempty" -eq 1 ] && PSU_EMPTY_FRU=$(( ${PSU_EMPTY_FRU:-0} + 1 ))
        fi
    fi
    if [ -z "$PSU_DETAILS" ]; then
        # 编号识别源：psu sensors 的 PSU*_Temp（优先）→ PSU* Power In → bmc power 的 PS*_Pin
        _temp_src=""
        [ -f "$psu_power_csv" ] && grep -qiE "psu[0-9]+_temp" "$psu_power_csv" 2>/dev/null && _temp_src="$psu_power_csv"
        [ -z "$_temp_src" ] && [ -f "$psu_power_csv" ] && grep -qiE "psu[0-9]+ power in|psu_pin_[0-9]+" "$psu_power_csv" 2>/dev/null && _temp_src="$psu_power_csv"
        [ -z "$_temp_src" ] && [ -f "$psu_power_csv2" ] && grep -qiE "ps[0-9]+_pin|psu_pin_[0-9]+" "$psu_power_csv2" 2>/dev/null && _temp_src="$psu_power_csv2"
        # 功耗补全源：psu sensors 的 PS*_Pin / PSU* Power In → bmc power 的 PS*_Pin（v1.48.24 加 PSU_PIN_0N 下划线式）
        _pin_src=""
        [ -f "$psu_power_csv" ] && grep -qiE "ps[0-9]+_pin|psu[0-9]+_pin|psu[0-9]+ power in|psu_pin_[0-9]+" "$psu_power_csv" 2>/dev/null && _pin_src="$psu_power_csv"
        [ -z "$_pin_src" ] && [ -f "$psu_power_csv2" ] && grep -qiE "ps[0-9]+_pin|psu[0-9]+_pin|psu_pin_[0-9]+" "$psu_power_csv2" 2>/dev/null && _pin_src="$psu_power_csv2"
        if [ -n "$_temp_src" ]; then
            _psu_src="sensor"
            # v1.50.8：本段是**整体重建** PSU_DETAILS（`PSU%s|N/A|...`），会把此前（:209 传感器
            #   占位行）已从传感器第 8 列取到的额定容量抹成 N/A——实测 DGX A100：源数据
            #   PWR_PSU0~5 第 8 列 = 3315.000，报告却渲染成「—」。故先抽出现有「编号→容量」，
            #   重建时按编号回填；无既有值仍为 N/A。
            _prev_cap=$(printf '%s\n' "${PSU_DETAILS:-}" | awk -F'|' '
                $1 ~ /^PSU[0-9]+$/ {
                    n=$1; sub(/^PSU/,"",n)
                    c=$5; gsub(/^[ \t]+|[ \t]+$/,"",c)
                    if (c != "" && c != "N/A") printf "%s:%s ", n, c
                }')
            PSU_DETAILS=$(grep -v "^#" "$_temp_src" 2>/dev/null | awk -F'|' -v prev="$_prev_cap" '
                BEGIN {
                    nf = split(prev, _a, " ")
                    for (i = 1; i <= nf; i++) { m = split(_a[i], _b, ":"); if (m >= 2 && _b[1] != "") P[_b[1]] = _b[2] }
                }
                tolower($1) ~ /psu[0-9]+_temp|psu_pin_[0-9]+|ps[0-9]+_pin|psu[0-9]+ power in/ {
                    num=$1; gsub(/[^0-9]/, "", num); sub(/^0+/, "", num)
                    if(num!="" && !seen[num]++) {
                        c = (num in P) ? P[num] : "N/A"
                        printf "PSU%s|N/A|N/A|N/A|%s|N/A\n", num, c
                    }
                }' )
            # 功耗补全（PS*_Pin / PSU* Power In → PSU 行当前功耗）：先收集 pin 映射，再逐行追加
            if [ -n "$_pin_src" ] && [ -n "$PSU_DETAILS" ]; then
                # 构建 "编号:功耗" 列表（如 "6:427W 7:448W"）
                _pin_map=$(grep -v "^#" "$_pin_src" 2>/dev/null | awk -F'|' '
                    $1 ~ /^PS[0-9]+_Pin|^PSU[0-9]+ Power In|^PSU_PIN_[0-9]+|^PWR_PSU[0-9]+[ \t]*$/ { n=$1; sub(/^[ \t]+/, "", n); sub(/[ \t]+$/, "", n); gsub(/[^0-9]/, "", n); sub(/^0+/, "", n); v=$2; gsub(/ /, "", v); if (v ~ /\./) sub(/\.?0+$/, "", v); printf "%s:%sW ", n, v }')
                # 占位行逐行替换功耗（PSU6 → 6 → 查 _pin_map）
                if [ -n "$_pin_map" ]; then
                    PSU_DETAILS=$(while IFS= read -r _pline; do
                        [ -z "$_pline" ] && continue
                        _pnum=$(echo "$_pline" | cut -d'|' -f1 | sed 's/^PSU//; s/^0*//')
                        _pval=$(echo "$_pin_map" | tr ' ' '\n' | grep -E "^${_pnum}:" | cut -d: -f2)
                        if [ -n "$_pval" ]; then
                            echo "$_pline" | awk -v val="$_pval" -F'|' 'BEGIN{OFS="|"} {$6=val; print}'
                        else
                            echo "$_pline"
                        fi
                    done < <(printf '%s\n' "$PSU_DETAILS"))
                fi
            fi
        fi
        # v1.48.97：来源标记（提示块已移出本分支，见下方「平台限制标注」）
    fi

    # ─── v1.62.20：逐颗输入功率统一对齐（0 基行 ↔ 1 基传感器）────────────────────────
    #   实测华硕/AMI 平台：SMBIOS Type 39 Designation 为 PSU0..PSU9（0 基），BMC 传感器为
    #   Pwr_PSU1_In..Pwr_PSU10_In（1 基）→ 严格按编号匹配导致 PSU0 恒显示「—」、PSU10 的读数丢失，
    #   读者会误判「有颗电源读不到功耗」。对齐判定与实现见 report/lib/psu_power_align.awk
    #   （只在「行最小号=0、传感器最小号=1、两边数量相同」时才移位，其余情况原样输出）。
    if [ -n "${PSU_DETAILS:-}" ]; then
        # v1.62.20：逐颗输入功率统一对齐（0 基明细行 ↔ 1 基传感器，见 lib/psu_power_align.awk）。
        #   数据源按优先级尝试三处（各平台落点不同）：psu 传感器 → bmc 功率传感器 → power 模块；
        #   解析逻辑独立成 lib/psu_sensor_map.awk，不再内联（内联 awk 经多层转义后易被改写而静默失效）。
        _libdir=$(dirname "${BASH_SOURCE[0]}")/../lib
        _sens_map=""
        for _pwr_f in "${psu_power_csv:-}" "${psu_power_csv2:-}" "${OUT}/power/sensors_power.log"; do
            [ -n "$_pwr_f" ] && [ -f "$_pwr_f" ] || continue
            # 必须带 -F'|'：这些日志是竖线分隔，用默认空白分隔时 $2 会变成 "|"（实测映射值全成 "|"）
            _sens_map=$(grep -v "^#" "$_pwr_f" 2>/dev/null | awk -F'|' -f "${_libdir}/psu_sensor_map.awk")
            [ -n "$_sens_map" ] && break
        done
        if [ -n "$_sens_map" ]; then
            PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | awk -f "${_libdir}/psu_power_align.awk" -v sens="$_sens_map")
        fi
    fi

    # v1.62.43：0 W 记录**不进电源明细表**——口径是「一个 AC 接口 = 一个电源」，这些记录无额定容量、
    #   不对应独立接口，已由表下「平台限制」注说明（列出来会让客户数出 8 个电源，与 6 根 AC 线矛盾）。
    if [ "${PSU_PH_N:-0}" -gt 0 ] 2>/dev/null && [ -n "${PSU_DETAILS:-}" ]; then
        PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' 'BEGIN{OFS="|"} {
            c=$5; gsub(/[ \t]/,"",c)
            if (c == "0W" || c == "0" || c == "") next
            print }')
    fi

    # 平台限制标注：说明 PSU 明细的实际来源，避免客户误以为漏采（v1.44.0 立；v1.48.97 按 _psu_src 分类）
    #   v1.48.97：本块原先嵌在 `if [ -z "$PSU_DETAILS" ]` 内；dmidecode 补充块移出该分支后，
    #   「FRU 非空但只列部分电源」的机器不再进入该分支，提示整条丢失
    #   （回归实测 B200 B200-sample-b html −197B 即此）。故移出并按来源出文案。
    if [ -n "$PSU_DETAILS" ]; then
        case "${_psu_src:-}" in
            fru) ;;    # 全部来自 IPMI FRU，无需平台限制说明
            fru+dmi)
                # v1.49.18：原 `${_ps_ok:+；PS 状态传感器均 ok}` 是**恒真**的——
                #   `_ps_ok` 由 awk `END{print n+0}` 产出，无匹配时是字符串 "0"（非空），
                #   而 `:+` 判"非空"不判"非零"，于是没有状态传感器的机器也照写"均 ok"。
                #   现改用上面真正统计出的 PSU_STATUS_OK（>0 才写），数值来源于同一份日志。
                [ "${PSU_STATUS_OK:-0}" -gt 0 ] 2>/dev/null && _ps_st_note="；PS 状态传感器 ${PSU_STATUS_OK} 颗均 ok" || _ps_st_note=""
                if [ "${_psu_dmi_added:-0}" -gt 0 ] 2>/dev/null; then
                PSU_PLATFORM_NOTE="部分 PSU 未暴露单电源 FRU（SMBIOS Type 39 共 ${PSU_COUNT_DMI} 条记录，实际在位 $(( ${PSU_COUNT_DMI} - ${PSU_PH_N:-0} )) 颗$([ "${PSU_PH_N:-0}" -gt 0 ] 2>/dev/null && echo "（其中 ${PSU_PH_LIST} 为 0 W 记录，非电源）")，其中 ${_psu_dmi_added:-?} 颗的型号/SN/额定容量取自 dmidecode${_ps_st_note}）"
            else
                # v1.62.20：FRU 已覆盖全部电源（编号归一后不再缺号）——此时 dmidecode 只用于
                #   补额定容量等字段，「部分 PSU 未暴露单电源 FRU」这句话就不成立了（实测 10 颗全在 FRU 里）。
                PSU_PLATFORM_NOTE="型号/SN 取自 IPMI FRU，额定容量取自 SMBIOS Type 39（FRU 不含容量字段）${_ps_st_note:-}"
                PSU_PLATFORM_NOTE_LEVEL="info"   # 只是说明来源，不是告警
            fi
                ;;
            sensor*)
                PSU_PLATFORM_NOTE="平台未暴露单电源 FRU（传感器+SMBIOS 确认存在与功耗）"
                ;;
            *)
                [ "${PSU_STATUS_OK:-0}" -gt 0 ] 2>/dev/null && _ps_st_note="，PS 状态传感器 ${PSU_STATUS_OK} 颗均 ok" || _ps_st_note=""
                # v1.62.43：平台限制（非故障）→ 用 ℹ️ 档；措辞按「AC 接口 = 电源」口径，不猜 0 W 记录的类型
                PSU_PLATFORM_NOTE_LEVEL=info
                _ps_ph_note2=""
                [ "${PSU_PH_N:-0}" -gt 0 ] 2>/dev/null && _ps_ph_note2=" 另有 ${PSU_PH_N} 条 0 W 记录（${PSU_PH_LIST}，SMBIOS 未填额定容量），不对应独立 AC 接口，不计入在位颗数"
                # v1.67.30：FRU 里已有型号/SN 时不得声称「未暴露单电源 FRU」——按取证结果分流
                _psu_fru_ok=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' 'NF>=5 && $5!="" && $5!="N/A" && $5!="—"{c++} END{print c+0}')
                if [ "${_psu_fru_ok:-0}" -gt 0 ] 2>/dev/null; then
                    PSU_PLATFORM_NOTE="该平台无任何 PSU 功率传感器（无逐颗 _Pin/_Pout、也无 Total_Power），故「当前功耗」整列为空——属平台限制，非采集失败。在位电源三口径一致：带内（SMBIOS/FRU）${_psu_fru_ok} 颗有型号与 SN、IPMI 状态传感器 ${PSU_STATUS_OK:-0} 颗均 ok、SMBIOS Type 39 有效记录 ${PSU_COUNT_DMI} 条"
                else
                    # v1.67.30：FRU 里已有型号/SN 时不得声称「未暴露单电源 FRU」——按取证结果分流
                _psu_fru_ok=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' 'NF>=5 && $5!="" && $5!="N/A" && $5!="—"{c++} END{print c+0}')
                if [ "${_psu_fru_ok:-0}" -gt 0 ] 2>/dev/null; then
                    PSU_PLATFORM_NOTE="该平台无任何 PSU 功率传感器（无逐颗 _Pin/_Pout、也无 Total_Power），故「当前功耗」整列为空——属平台限制，非采集失败。在位电源三口径一致：IPMI FRU ${_psu_fru_ok} 条、PS 状态传感器 ${PSU_STATUS_OK:-0} 颗均 ok、SMBIOS Type 39 记 ${PSU_COUNT_DMI} 条"
                else
                    PSU_PLATFORM_NOTE="平台限制：未暴露单电源 FRU 与单 PSU 功率传感器。SMBIOS Type 39 共 ${PSU_COUNT_DMI} 条记录，按 AC 接口（每模块一根 AC 线）计在位 $(( ${PSU_COUNT_DMI} - ${PSU_PH_N:-0} )) 颗${_ps_st_note}。${_ps_ph_note2}"
                fi
                fi
                ;;
        esac
    # v1.67.43：SMBIOS 里未填充的电源记录（多半是空电源位）单独说明，避免与明细颗数"对不上"
    if [ "${PSU_COUNT_DMI_PH:-0}" -gt 0 ] 2>/dev/null; then
        if [ "${PSU_COUNT_DMI_NP:-0}" -gt 0 ] 2>/dev/null; then
            PSU_PH_NOTE="SMBIOS 另有 ${PSU_COUNT_DMI_PH} 条电源记录为 Status=Not Present（空电源位/未装），未计入颗数"
        else
            PSU_PH_NOTE="SMBIOS 另有 ${PSU_COUNT_DMI_PH} 条电源记录未填充（多为空电源位/未装），未计入颗数"
        fi
        PSU_PLATFORM_NOTE="${PSU_PLATFORM_NOTE:+${PSU_PLATFORM_NOTE%；}；}${PSU_PH_NOTE}"
        PSU_PLATFORM_NOTE_LEVEL="${PSU_PLATFORM_NOTE_LEVEL:-info}"
    fi
        # v1.49.0：PSU「当前功耗」列的 N/A 说明（区别于「平台无该传感器」）。
        #   实测 B300（B300-sample-a，22.224）8 颗电源中仅 PSU6/7 有带内输入功率读数（_Pin），
        #   其余由 SMBIOS/dmidecode 枚举；BMC 另有一组 B_PSU0~B_PSU5_Pout（输出功率）采用
        #   不同编号体系，与 SMBIOS 槽位编号无法一一对应，故不做映射、只在表下如实说明，
        #   避免客户对着 6 个裸 N/A 猜「是不是电源坏了」。
        # ── v1.67.41：编号完整性兜底 ────────────────────────────────────────────
        #   实测 Supermicro HGX H200：dmidecode Type 39 有 PSU1..PSU8 八条（PSU6/PSU7 两条 FRU 未填充），
        #   最终明细却只剩 7 行（PSU7 整行消失），与「电源配置 8 颗」自相矛盾。
        #   这里按 dmidecode 的 Location 编号对账，缺哪个补哪个（占位行，供电状态由下方传感器说明）。
        if [ -f "${dmidecode_psu:-}" ] && grep -q "System Power Supply" "${dmidecode_psu}" 2>/dev/null; then
            _dmi_all="$_dmi_nums"
            for _pn in ${_dmi_ph_nums:-}; do _psu_ipmi_ok "$_pn" && _dmi_all="$_dmi_all $_pn"; done
            # v1.67.42：$( ) 会剥掉末尾换行，直接追加会让新行粘到上一行尾（实测把 PSU6 粘成上一行
            #   功耗列的 "N/APSU6"，PSU6 整行消失）。追加前先把尾换行补回来。
            case "${PSU_DETAILS:-}" in
                ""|*$'
') ;;
                *) PSU_DETAILS="${PSU_DETAILS}"$'
' ;;
            esac
            _have_all=$(printf '%s\n' "${PSU_DETAILS:-}" | grep -oE "^PSU[0-9]+" | sed 's/^PSU//')
            for _dn in $_dmi_all; do
                printf '%s\n' "$_have_all" | grep -qx "$_dn" && continue
                PSU_DETAILS="${PSU_DETAILS}PSU${_dn}|（FRU 未读到——BIOS 未填充该条记录，供电状态见下方 IPMI 传感器）|—|—|Unknown|N/A"$'\n'
            done
            if [ -n "$PSU_DETAILS" ]; then
                PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | grep -v '^$' \
                    | awk -F'|' '{n=$1; sub(/^PSU/,"",n); if(n=="")n=9999; printf "%06d\t%s\n", n, $0}' \
                    | sort -k1,1n | cut -f2-)$'\n'
            fi
        fi
        _psu_nopwr=0; _psu_has_pout=0
        if [ -n "${PSU_DETAILS:-}" ]; then
            _psu_nopwr=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' 'NF>=6 && ($6=="" || $6=="N/A"){c++} END{print c+0}')
            _psu_has_pout=$(grep -v "^#" "${BMC_DIR}/ipmi_sensors_power.log" 2>/dev/null \
                | awk -F'|' 'tolower($1) ~ /_pout/ {n++} END{print n+0}')
        fi
        if [ "${_psu_nopwr:-0}" -gt 0 ] 2>/dev/null; then
            _ppn="当前功耗列有 ${_psu_nopwr} 颗显示 N/A：带内（IPMI）仅部分电源提供输入功率读数（_Pin），其余由 SMBIOS(dmidecode) 枚举、无带内功率读数"
            [ "${_psu_has_pout:-0}" -gt 0 ] 2>/dev/null && _ppn="${_ppn}；BMC 另提供一组 _Pout（输出功率）以不同编号体系命名，与 SMBIOS 槽位编号无法一一对应，故未做映射"
            # v1.67.29：拼接前先去掉前一句的句末标点——原实现直接加「；」，
            #   实测渲染成「…12 颗均 ok。；当前功耗列有 12 颗显示 N/A」，句号后接分号是病句
            _prev="${PSU_PLATFORM_NOTE%[。．.;；]}"
            PSU_PLATFORM_NOTE="${_prev}${_prev:+；}${_ppn}"
        fi
        # v1.54.11：**完全没有任何 PSU 功率传感器**（既无逐颗 _Pin 也无 Total_Power/_Pout）时明确说明，
        #   否则明细整列空白会被当成采集失败（实测 B200 NVL8：sensors 里只有 PS*_Status 离散状态）。
        _any_pwr_sens=$(grep -v "^#" "${PSU_DIR}/ipmi_psu_power.log" "${BMC_DIR}/ipmi_sensors_power.log" 2>/dev/null \
            | grep -icE "_pin|_pout|total_power")
        if [ "$_any_pwr_sens" = "0" ] && [ "${_psu_nopwr:-0}" -gt 0 ] 2>/dev/null \
           && [ "${_psu_fru_ok:-0}" = "0" ]; then   # v1.67.30：首句已覆盖时不再重复追加
            # v1.67.29：这一条与原「当前功耗列 N 颗 N/A」是两件事，换行分两条呈现（原实现挤成一句）
            PSU_PLATFORM_NOTE="${PSU_PLATFORM_NOTE:+${PSU_PLATFORM_NOTE}$'
'> }该平台 BMC 未暴露任何 PSU 功率传感器（既无逐颗 _Pin/_Pout 也无 Total_Power），「当前功耗」整列为空属平台限制，非采集失败"
        fi
    fi    # 整机功耗（Total_Power 行首精确匹配，避免误取 CPU_Total_Power/MEM_Total_Power 等分段功耗）
    # 独立展示（不放 PSU 表内：语义是整机级而非单电源，且避免 N/A 占位列突兀）
    PSU_EXTRA=""
    total_pwr=$(grep -v "^#" "${PSU_DIR}/ipmi_psu_power.log" 2>/dev/null | awk -F'|' 'tolower($1) ~ /^total_power/{gsub(/ /,"",$2); if ($2 ~ /\./) sub(/\.?0+$/,"",$2); print $2"W"; exit}')
    # v1.48.98：兜底 bmc/ipmi_sensors_power.log 的 H_Total_Power——实测 B300（B300-sample-a，22.224）
    #   该机 psu/ipmi_psu_power.log 为空（命令超时），而 bmc/ipmi_sensors_power.log 有
    #   `H_Total_Power | 750.000 | Watts | ok`（整机功耗）。原实现只读前者 → 报告整机功耗空白。
    #   H_ 前缀是该平台（Inventec）的命名习惯，与 psu 日志的 Total_Power 同义（同处 PSU 输入口径）。
    if [ -z "$total_pwr" ]; then
        total_pwr=$(grep -v "^#" "${BMC_DIR}/ipmi_sensors_power.log" 2>/dev/null \
            | awk -F'|' 'tolower($1) ~ /^h_total_power|^total_power/{gsub(/ /,"",$2); if ($2 ~ /\./) sub(/\.?0+$/,"",$2); print $2"W"; exit}')
    fi
    # v1.48.24：分口径标注——TOTAL_POWER=PSU 输入总功率（含 GPU），DCMI=主板侧（不含 GPU）；此前都叫"整机功耗"易误读
    # v1.54.11：**标出来源**——Total_Power 是 BMC 的**单点总功率传感器**，不是"各 PSU 相加"。
    #   原实现无论来源一律标"各 PSU 输入功率合计"（实测 Supermicro 只有 Total_Power 一个传感器，
    #   客户拿 PSU 逐颗读数相加会对不上，属口径造假）。
    PSU_TOTAL_SRC=""
    if [ -n "$total_pwr" ]; then
        if grep -qv "^#" "${PSU_DIR}/ipmi_psu_power.log" 2>/dev/null &&            grep -v "^#" "${PSU_DIR}/ipmi_psu_power.log" 2>/dev/null | awk -F'|' 'tolower($1) ~ /^total_power/{f=1} END{exit !f}'; then
            PSU_TOTAL_SRC="BMC 总功率传感器 Total_Power"
        else
            PSU_TOTAL_SRC="BMC 总功率传感器 H_Total_Power"
        fi
        PSU_EXTRA="整机功耗（BMC 总功率传感器）: ${total_pwr}"
    fi
    # v1.54.11：PSU 逐颗输入功率合计（明细里有读数的相加）——与 Total_Power / DCMI 互为校验
    PSU_PIN_SUM=""; PSU_PIN_N=0
    if [ -n "${PSU_DETAILS:-}" ]; then
        _psum=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' '
            { v=$6; gsub(/[ \t]/,"",v); sub(/W$/,"",v)
              if (v != "" && v != "N/A" && v ~ /^[0-9]+(\.[0-9]+)?$/) { s+=v; n++ } }
            END { printf "%d %d", s+0, n+0 }')
        PSU_PIN_SUM=${_psum% *}; PSU_PIN_N=${_psum#* }
        [ -n "${HWSCOPE_DEBUG_PSU:-}" ] && printf '%s
' "$PSU_DETAILS" > /tmp/psu_dbg.txt
    fi
    # DCMI 功耗统计（dcmi power reading：Instantaneous/Minimum/Maximum/Average，标准 IPMI 功耗统计）
    # v1.48.88：去掉「主板侧，不含 GPU」这个未经证实的口径标注——
    #   DCMI 规范的 power reading 定义是**平台总功耗**，但各厂 BMC 实现不一（有的只上报主板域）。
    #   报告不该替客户断言口径，如实写「DCMI 平台功耗读数」并给出读数字段来源即可。
    PSU_DCMI=""
    if [ -f "${PSU_DIR}/ipmi_dcmi_power.log" ]; then
        dcmi_cur=$(grep -iE "Instantaneous power reading|Current Power|Current Reading" "${PSU_DIR}/ipmi_dcmi_power.log" 2>/dev/null | head -1 | grep -oE "[0-9.]+" | head -1)
        dcmi_min=$(grep -iE "Minimum" "${PSU_DIR}/ipmi_dcmi_power.log" 2>/dev/null | head -1 | grep -oE "[0-9.]+" | head -1)
        dcmi_max=$(grep -iE "Maximum" "${PSU_DIR}/ipmi_dcmi_power.log" 2>/dev/null | head -1 | grep -oE "[0-9.]+" | head -1)
        dcmi_avg=$(grep -iE "Average power reading" "${PSU_DIR}/ipmi_dcmi_power.log" 2>/dev/null | head -1 | grep -oE "[0-9.]+" | head -1)
        # v1.67.57：四个读数全 0 = BMC 未实现该命令（实测 B300 NVL8 托盘 dcmi 全返回 0，
        #   而同机 BMC 总功率传感器报 3000W、逐颗 PIn 合计 3220W）——显示 0W 会与整机读数矛盾。
        case "${dcmi_cur}${dcmi_min}${dcmi_max}${dcmi_avg}" in
            *[1-9]*) : ;;
            *) PSU_DCMI_ZERO=1; dcmi_cur="" ;;
        esac
        if [ -n "$dcmi_cur" ]; then
            # v1.48.97：原文案把「瞬时」与「窗口统计」并排成「当前 X · 最小 Y · 最大 Z」，
            #   实测该机 min=max=750 而瞬时=770 → 读起来像「电源最高只有 750W 却跑了 770W」，
            #   是展示误导。根因：DCMI 的 Min/Max/Average 是 **BMC 内部采样窗口内** 的统计，
            #   与 Instantaneous（此刻）不同步，且窗口长度仅数秒（该机 "Sampling period: 5 Seconds"）。
            #   故解析窗口长度并在文案中点明口径，再把瞬时与窗口统计分段，避免误读。
            dcmi_win=$(grep -iE "Sampling period" "${PSU_DIR}/ipmi_dcmi_power.log" 2>/dev/null \
                       | grep -oE "Sampling period:[[:space:]]*[0-9]+" | grep -oE "[0-9]+" \
                       | head -1 | awk '{print $1+0}')      # 去掉 BMC 补的前导零（00000005 → 5）
            _win_txt=""; [ -n "$dcmi_win" ] && _win_txt="（BMC 内部 ${dcmi_win}s 采样窗口）"
            _win_stat=""
            [ -n "$dcmi_min" ] && _win_stat="窗口内 最小 ${dcmi_min}W"
            [ -n "$dcmi_max" ] && _win_stat="${_win_stat}${_win_stat:+ / }最大 ${dcmi_max}W"
            [ -n "$dcmi_avg" ] && _win_stat="${_win_stat}${_win_stat:+ / }平均 ${dcmi_avg}W"
            PSU_DCMI="DCMI 平台功耗读数（ipmitool dcmi power reading）: 瞬时 ${dcmi_cur}W"

    # v1.54.11：逐颗合计与 DCMI 瞬时偏差过大 → 提示「PSU 传感器疑似未实测」。
    #   实测 8×MI300X（混装 ACBEL + APLUSPOWER）：APLUSPOWER 六颗恒报 900/930W，
    #   逐颗合计 6270W，而 DCMI 整机只有 780W（ACBEL 两颗 840W ≈ 整机输入）→ 前者是占位值。
    PSU_PIN_WARN=""
    if [ "${PSU_PIN_N:-0}" -ge 2 ] 2>/dev/null && [ -n "${dcmi_cur:-}" ]; then
        _ratio=$(awk -v a="${PSU_PIN_SUM:-0}" -v b="${dcmi_cur:-0}" 'BEGIN{ if (b+0 <= 0) { print 0; exit } printf "%.1f", a/b }')
        if [ "${_ratio:-0}" != "0" ] && awk -v r="${_ratio:-0}" 'BEGIN{exit !(r > 3)}'; then
            PSU_PIN_WARN="逐颗「当前功耗」相加 ${PSU_PIN_SUM}W（${PSU_PIN_N} 颗有读数），而 DCMI 整机瞬时仅 ${dcmi_cur}W（约 ${_ratio} 倍）——**PSU 功率读数疑似恒定占位值（未实测）**，请以 DCMI 读数为准"
        fi
    fi
    # v1.54.11：BMC 的 Total_Power 单点读数同样可能是占位值（实测 MI300X 报 5900W，DCMI 仅 780W）
    if [ -n "${total_pwr:-}" ] && [ -n "${dcmi_cur:-}" ]; then
        _tp=${total_pwr%W}
        _ratio2=$(awk -v a="$_tp" -v b="$dcmi_cur" 'BEGIN{ if (b+0 <= 0) { print 0; exit } printf "%.1f", a/b }')
        if [ "${_ratio2:-0}" != "0" ] && awk -v r="${_ratio2:-0}" 'BEGIN{exit !(r > 3)}'; then
            PSU_PIN_WARN="${PSU_PIN_WARN:+${PSU_PIN_WARN}；}BMC Total_Power 读数 ${total_pwr} 亦约为 DCMI 的 ${_ratio2} 倍，同样疑似未实测"
        fi
    fi
            [ -n "$_win_stat" ] && PSU_DCMI="${PSU_DCMI} ｜ ${_win_stat}${_win_txt}"
        fi
    fi
    # ─── CPU 功耗（RAPL 两次采样，v1.48.88）——独立信源，可与 DCMI 交叉验证 ───
    # 为什么值得单列：DCMI 给的是平台总功耗读数，厂际口径不一（有的只报主板域）；
    #   RAPL 是 CPU 自己的能量计数器，两个数对不上时就说明 DCMI 口径有问题——
    #   这正是我们之前**不该**替客户断言「DCMI 含/不含 GPU」的原因。
    PSU_CPU_RAPL=""
    if [ -f "${PSU_DIR}/rapl_power.log" ]; then
        _rapl_out=$(grep -vE "^#|^[[:space:]]*$" "${PSU_DIR}/rapl_power.log" 2>/dev/null | grep -E "W[[:space:]]*\(" | sed 's/^[[:space:]]*//' | head -8)
        # v1.48.97：括号里的 "E1=… uJ, E2=… uJ, 间隔 3.0 s" 是采集端为算功率取的两个能量计读数，
        #   属中间量，客户不需要（原始值在 rapl_power.log 里可追溯）——报告只留功率。
        _rapl_out_s=$(printf '%s\n' "$_rapl_out" | sed -E 's/[[:space:]]*\([^)]*\)[[:space:]]*$//')
        # v1.48.97：`paste -d' · '` 是**多字符**分隔符，paste 会按字符轮转使用（第1个分隔用空格、
        #   第2个用 ·），导致两个 package 之间只出现空格。改用单字符分隔后再替换，保证分隔一致。
        _rapl_pkg=$(printf '%s\n' "$_rapl_out_s" | grep -iE "^package" | paste -sd'|' - | sed 's/|/ · /g')
        # v1.48.97：非 package 域按 CPU 各有一个（该机两个 dram 域），原实现直接取域名拼 "/" 会出现
        #   "dram/dram"。改为域名去重后列出功率值（同域多值以 / 分隔），信息不丢也不重复。
        _rapl_other=$(printf '%s\n' "$_rapl_out_s" | grep -viE "^package" | awk -F: '
            { v=$2; gsub(/^[[:space:]]+|[[:space:]]+$/,"",v); sub(/[[:space:]]*W.*/,"",v);
              n=$1; gsub(/^[[:space:]]+|[[:space:]]+$/,"",n);
              if(n=="")next; if(!(n in seen)){seen[n]=v; ord[++c]=n} else {seen[n]=seen[n]"/"v} }
            END{ for(i=1;i<=c;i++) printf "%s %sW%s", ord[i], seen[ord[i]], (i<c?" / ":"") }')
        if [ -n "$_rapl_pkg" ]; then
            PSU_CPU_RAPL="CPU 功耗（RAPL）: ${_rapl_pkg}"
            [ -n "$_rapl_other" ] && PSU_CPU_RAPL="${PSU_CPU_RAPL}（另有 ${_rapl_other}）"
        else
            PSU_CPU_RAPL="CPU 功耗（RAPL）: $(printf '%s\n' "$_rapl_out_s" | join_lines ' · ')"
        fi
    fi
    # PSU 尾注文本（变量拼接，避免 $( ) 命令替换剥离尾换行导致排版空行堆积）
    PSU_NOTE_TXT=""
    [ "$PSU_REDUNDANT" != "N/A" ] && PSU_NOTE_TXT="${PSU_NOTE_TXT}  电源冗余: ${PSU_REDUNDANT}"$'\n'
    [ -n "$PSU_EXTRA" ] && PSU_NOTE_TXT="${PSU_NOTE_TXT}  ${PSU_EXTRA}"$'\n'
    [ -n "$PSU_DCMI" ] && PSU_NOTE_TXT="${PSU_NOTE_TXT}  ${PSU_DCMI}"$'\n'
    [ -n "$PSU_CPU_RAPL" ] && PSU_NOTE_TXT="${PSU_NOTE_TXT}  ${PSU_CPU_RAPL}"$'\n'
    if [ -n "$PSU_PLATFORM_NOTE" ]; then
        if [ "${PSU_PLATFORM_NOTE_LEVEL:-}" = "info" ]; then
            PSU_NOTE_TXT="${PSU_NOTE_TXT}  注：${PSU_PLATFORM_NOTE}"$'\n'
        else
            PSU_NOTE_TXT="${PSU_NOTE_TXT}  ⚠️ ${PSU_PLATFORM_NOTE}"$'\n'
        fi
    fi
    # 每只 PSU 当前输入功率（Pwr_PSU<N>_In / PS<N>_Pin / PWR_PSU<N> / PSU<N> Power In，| W |），按编号匹配追加
    # v1.49.18：补 `PSU<N> Power In` 命名——实测 HGX 机头（headless-sample-a，AMAX 机箱，
    #   6×DELTA 3000W）的
    #   psu/ipmi_psu_sensors.log 只有 `PSU1 Power In | 144.000 | Watts | ok` 这一种写法，
    #   原守卫（大小写敏感且无该分支）整体跳过 → **整列功耗丢失显示 —**，
    #   而同一文件 96/99 与 273/277/282 行的另一份同名逻辑是认这个命名的（同源实现漂移）。
    #   归档报告（v1.33.4）同输入显示 144/160/256/176/160/176 W，即回归点。
fi

# ─── RAID 控制器（storcli_controllers.log：有卡才显示，无卡段隐藏） ───
RAID_DIR="${OUT}/raid"
RAID_DETAILS=""
load_manifest "${RAID_DIR}" storcli_controllers "storcli_controllers.log"
if [ -f "${storcli_controllers}" ] && grep -q "Controller = " "${storcli_controllers}" 2>/dev/null; then
    # 每个控制器：从 ctrl<N>_summary.log 提取 Model/SN/Firmware；虚拟盘数从 ctrl<N>_info.log 统计
    raidx=0
    while [ -f "${RAID_DIR}/ctrl${raidx}_summary.log" ]; do
        rmodel=$(grep -m1 -iE "^Model|Product Name" "${RAID_DIR}/ctrl${raidx}_summary.log" 2>/dev/null | awk -F'= ' '{print $2}' | xargs)
        rsn=$(grep -m1 -iE "Serial Number" "${RAID_DIR}/ctrl${raidx}_summary.log" 2>/dev/null | awk -F'= ' '{print $2}' | xargs)
        rfw=$(grep -m1 -iE "Firmware" "${RAID_DIR}/ctrl${raidx}_summary.log" 2>/dev/null | awk -F'= ' '{print $2}' | xargs)
        rvd=$(grep -cE "Virtual Drive: [0-9]+" "${RAID_DIR}/ctrl${raidx}_vd_all.log" 2>/dev/null)
        [ -z "$rvd" ] && rvd=0
        # 虚拟盘明细（编号/RAID级别/容量/状态）——数据安全核心，客户必看
        rvd_list=""
        if [ -f "${RAID_DIR}/ctrl${raidx}_vd_all.log" ]; then
            rvd_list=$(awk '
                /Virtual Drive: [0-9]+/ {
                    vd=$3; sub(/\(.*/, "", vd)
                    level=""; size=""; state=""
                    getline
                    while ($0 !~ /Virtual Drive:/ && $0 != "") {
                        if ($1=="RAID" && $2=="Level") { level=$4; sub(/,.*/, "", level); sub(/^Primary-/, "RAID", level) }
                        if ($1=="Size") size=$3" "$4
                        if ($1=="State") state=$3
                        if (!getline) break
                    }
                    printf "VD%s:%s/%s/%s;", vd, level, size, state
                }
            ' "${RAID_DIR}/ctrl${raidx}_vd_all.log" 2>/dev/null)
        fi
        RAID_DETAILS="${RAID_DETAILS}c${raidx}|${rmodel:-N/A}|${rsn:-N/A}|${rfw:-N/A}|${rvd}|${rvd_list}"$'\n'
        raidx=$((raidx + 1))
    done
fi

# ─── RAID 缓存电池（BBU/超级电容）与写缓存策略（v1.48.90）───
# 为什么必需：RAID 卡在掉电时能否保住缓存数据全靠 BBU/超级电容。**「Write Back 写缓存 +
#   电池失效」是真实的数据丢失风险**——卡会继续宣称缓存开启，但掉电时数据直接丢。
#   验收时这一对必须一起看：只报 WriteBack 不报电池状态，等于漏掉了风险。
# 数据来源：storcli /cN/bbu show all（电池详情）+ /cN/cv show all（虚盘缓存策略）。
RAID_BBU_SUMMARY=""; RAID_BBU_WARN=0
_bbu_parts=""
for _bf in "${RAID_DIR}"/storcli_c*_bbu.log; do
    [ -f "$_bf" ] || continue
    _bci=$(basename "$_bf" | sed -E 's/^storcli_c([0-9]+)_bbu\.log$/\1/')
    # 电池状态字段名随 storcli 版本/型号变化：State / Battery State / Health
    _bstate=$(grep -iE "^[[:space:]]*(State|Battery State|Health)[[:space:]]*[:=]" "$_bf" 2>/dev/null \
        | head -1 | sed -E 's/.*[:=][[:space:]]*//' | sed 's/[[:space:]]*$//')
    # 部分型号走表格输出（EID State ... / 0 Optimal ...）
    [ -z "$_bstate" ] && _bstate=$(awk '/^[[:space:]]*[0-9]+[[:space:]]+(Optimal|Good|Failed|Degraded|Charging|Missing)/ {print $2; exit}' "$_bf" 2>/dev/null)
    # 无 BBU 的卡：storcli 会回 "Controller has no BBU / not present"
    _nobbu=$(grep -ciE "no BBU|BBU.*not present|not equipped" "$_bf" 2>/dev/null)
    if [ "${_nobbu:-0}" -gt 0 ]; then
        _bbu_parts="${_bbu_parts}c${_bci}:无BBU "
    elif [ -n "$_bstate" ]; then
        _bbu_parts="${_bbu_parts}c${_bci}:${_bstate} "
        case "$_bstate" in
            *Optimal*|*optimal*|*Good*|*good*|*OK*|*ok*) ;;
            *) RAID_BBU_WARN=1 ;;
        esac
    fi
done
[ -n "$_bbu_parts" ] && RAID_BBU_SUMMARY="缓存电池: $(echo "$_bbu_parts" | sed 's/ *$//')"

# 虚盘写缓存策略（WriteBack 且电池异常 = 数据丢失风险）
RAID_CACHE_POLICY=""
for _cf in "${RAID_DIR}"/storcli_c*_cv.log; do
    [ -f "$_cf" ] || continue
    _cp=$(grep -iE "Current Cache Policy|Cache Policy" "$_cf" 2>/dev/null | head -2 \
        | sed -E 's/.*[:=][[:space:]]*//' | sed 's/[[:space:]]*$//' | join_lines ' / ')
    [ -n "$_cp" ] && RAID_CACHE_POLICY="${RAID_CACHE_POLICY}${_cp}; "
done
[ -n "$RAID_CACHE_POLICY" ] && RAID_CACHE_POLICY=$(echo "$RAID_CACHE_POLICY" | sed 's/; *$//')
# RAID 硬件存在性（lspci 仅匹配 RAID bus controller 类目——SAS controller/Serial Attached SCSI 是
# HBA 直通卡类目，归 HBA_PCI_PRESENT；排除 Intel VMD 虚拟 RAID 与 PCIe Switch 管理端点——
# PEX89/97 交换机管理端点被 lspci 分类为 Serial Attached SCSI controller，非 RAID/HBA 卡）

RAID_PCI_PRESENT=$(grep -iE "RAID bus controller" "${lspci_all}" 2>/dev/null | grep -viE "Intel.*VMD|Volume Management|PCIe Switch management endpoint|PEX89|PEX97" | head -1)
RAID_VMD_PRESENT=$(grep -icE "RAID bus controller.*Intel.*VMD|Volume Management Device NVMe RAID" "${lspci_all}" 2>/dev/null)

# ── v1.67.46：OS 侧 RAID 卡实体清单（无 storcli 也能列出"插着什么卡"）─────────
#   数据全部来自已有采集：lspci（型号/BDF/子系统）、dmesg（驱动加载/FW Ready/机框/盘）、
#   /sys/class/scsi_host（驱动绑定）。口径：系统侧为基，storcli 只补 VD/BBU/端口明细。
RAID_OS_ROWS=""
if [ -n "${RAID_PCI_PRESENT:-}" ]; then
    _dm="${OUT}/os/dmesg_full.log"
    while IFS= read -r _ln; do
        [ -z "$_ln" ] && continue
        _bdf=$(printf '%s' "$_ln" | awk '{print $1}')
        # 去掉 lspci 的类别前缀（"RAID bus controller [0104]: "），只留厂商+型号
        _desc=$(printf '%s' "$_ln" | sed 's/^[^ ]* //; s/^[A-Za-z ]*\[[0-9a-f]\{4\}\]: //')
        # 驱动与状态（dmesg 里同一 BDF 的加载记录）
        _drv=""; _state=""; _encl=""; _disks=0
        if [ -f "$_dm" ]; then
            _drv=$(grep -aoE "(megaraid_sas|mpt3sas|mpt2sas|smartpqi|hpsa|arcmsr|aacraid) (0000:)?${_bdf}:" "$_dm" 2>/dev/null | head -1 | awk '{print $1}')
            grep -aq "${_bdf}: FW now in Ready state" "$_dm" 2>/dev/null && _state="FW Ready"
            _encl=$(grep -a "Enclosure" "$_dm" 2>/dev/null | head -1 | grep -oE "BROADCOM [A-Za-z0-9_-]+|LSI [A-Za-z0-9_-]+" | head -1)
            # v1.67.47：只统计**真硬盘**——排除 USB 系统盘/读卡器等（实测本机唯一 Direct-Access 是
            #   Acer SSD RE100 的 USB 桥，误算成 RAID 卡下挂了 1 块盘）
            # v1.68.17：修 grep -c 后跟 || echo 0 的双零 bug——grep -c 无匹配时既打印 0
            #   又退出 1，于是 || echo 0 再补一个 0 → _disks 变成两行（0 换行 0）→ RAID_OS_ROWS
            #   被拆成两行 → 报告 RAID 表多出一行「BDF 0 / 型号空」的幽灵卡（实测 Supermicro B200）。
            _disks=$(grep -aE "scsi [0-9]+:[0-9]+:[0-9]+:[0-9]+: Direct-Access" "$_dm" 2>/dev/null                      | grep -viE "USB|RE100|Flash|Card ?Reader|Disk 8\.07" | grep -c . 2>/dev/null)
            # v1.68.17：RAID 透传盘（smartctl --scan 的 "-d megaraid,N"）OS 无块设备、dmesg 无
            #   Direct-Access，上面会判 0；从 storage/smart_scan.log 补计（取较大值，避免同一盘
            #   既在 dmesg 又在 scan 里时被算成 2 块）
            _mg_n=$(grep -cE -- "-d megaraid," "${OUT}/storage/smart_scan.log" 2>/dev/null)
            [ "${_mg_n:-0}" -gt "${_disks:-0}" ] 2>/dev/null && _disks="${_mg_n}"
        fi
        [ -z "$_drv" ] && [ -f "${OUT}/os/lsmod_all.log" ] && \
            _drv=$(grep -oE "^(megaraid_sas|mpt3sas|smartpqi|hpsa)" "${OUT}/os/lsmod_all.log" 2>/dev/null | head -1)
        RAID_OS_ROWS="${RAID_OS_ROWS}${_bdf}|${_desc}|${_drv:-—}|${_state:-—}|${_encl:-—}|${_disks:-0}"$'\n'
    done < <(printf '%s\n' "$RAID_PCI_PRESENT")
fi

# v1.67.51：硬件概览 / 清单预览要能列出「插着什么阵列卡」（原来只有 RAID 段里有）
RAID_HW_MODEL=""; RAID_HW_COUNT=0
if [ -n "${RAID_OS_ROWS:-}" ]; then
    RAID_HW_COUNT=$(printf '%s\n' "$RAID_OS_ROWS" | grep -c '|')
    RAID_HW_MODEL=$(printf '%s\n' "$RAID_OS_ROWS" | head -1 | awk -F'|' '{print $2}' \
        | sed 's/\[[0-9a-fA-F:]*\]//g; s#^Broadcom / LSI ##; s#^NVIDIA ##; s#^LSI ##; s/  */ /g; s/ *$//')
fi
# Linux 软件 RAID（mdadm /proc/mdstat：md 设备列表，如 "md0 : active raid1 sda1 sdb1"）
MD_RAID_LIST=""
# v1.52.12：软 RAID 明细 —— 原实现只 awk '{print $1}' 取设备名，把级别/成员盘/阵列健康
#   （[UU]/[U_]）/容量/条带全丢了，交付时看不出「几块盘、降级没有、丢一块会怎样」。
#   这些字段全在 mdstat.log 里，零新采集。格式（/proc/mdstat 内核接口，稳定）：
#     md126 : active (auto-read-only) raid1 nvme2n1p2[1] nvme1n1p2[0]
#           <N> blocks super 1.2 [2/2] [UU]
#           bitmap: 0/14 pages [0KB], <chunk> chunk
#   注：`auto-read-only` 是软 RAID 未发生首次写入前的正常状态，不是故障（实测 dmesg
#   同时报 "md/raid1:md126: active with 2 out of 2 mirrors"），故照实显示但不标警告。
MD_RAID_DETAILS=""
if [ -f "${RAID_DIR}/mdstat.log" ]; then
    MD_RAID_LIST=$(grep -E "^md[0-9]+ : active" "${RAID_DIR}/mdstat.log" 2>/dev/null | awk '{print $1}' | tr '\n' ',' | sed 's/,$//')
    # 单次 awk 全文件扫描（勿逐行 fork，mdstat 虽小但保持一致纪律）
    # 输出: 设备|级别|状态|成员盘（逗号分隔）|成员比|健康|容量(bytes)|条带
    MD_RAID_DETAILS=$(awk '
        /^md[0-9]+[[:space:]]*:/ {
            # 上一组收尾
            if (dev != "") printf "%s|%s|%s|%s|%s|%s|%s|%s\n", dev, lvl, st, mem, mratio, health, cap, chunk
            dev=$1; lvl=""; st=""; mem=""; mratio=""; health=""; cap=""; chunk=""
            line=$0
            st=$3                                  # active / inactive
            sub(/^[[:space:]]*/,"",line)
            if (line ~ /\(auto-read-only\)/ || line ~ /auto-read-only/) st=st" (auto-read-only)"
            if (match(line, /raid[0-9]+/)) lvl=substr(line, RSTART, RLENGTH)
            n=split(line, a, /[[:space:]]+/)
            for (i=1;i<=n;i++) if (a[i] ~ /\[[0-9]+\]$/ && a[i] !~ /^\[/) mem=(mem=="" ? a[i] : mem", "a[i])
            next
        }
        /blocks/ && dev != "" {
            if (cap=="") { cap=$1 }
            if (match($0, /\[[0-9]+\/[0-9]+\]/)) mratio=substr($0, RSTART, RLENGTH)
            if (match($0, /\[[U_]+\]/))         health=substr($0, RSTART, RLENGTH)
            next
        }
        /chunk/ && dev != "" {
            if (match($0, /[0-9]+K[B]?[[:space:]]*chunk/)) { chunk=substr($0, RSTART, RLENGTH); sub(/[[:space:]]*chunk/,"",chunk) }
            next
        }
        END { if (dev != "") printf "%s|%s|%s|%s|%s|%s|%s|%s\n", dev, lvl, st, mem, mratio, health, cap, chunk }
    ' "${RAID_DIR}/mdstat.log" 2>/dev/null)
fi

# ─── HBA 直通卡（sas3_hba*.log / sas2_hba*.log：有卡才显示，无卡段隐藏） ───
# sas3ircu display / sas2ircu display 输出含 Controller Type / Firmware / Status
HBA_DETAILS=""
for hf in "${RAID_DIR}"/sas3_hba*.log "${RAID_DIR}"/sas2_hba*.log; do
    [ -f "$hf" ] || continue
    hname=$(basename "$hf" .log)
    htype=$(grep -m1 -iE "Controller Type|SAS.*Adapter|Product Name" "$hf" 2>/dev/null | awk -F': ' '{print $2}' | xargs)
    hfw=$(grep -m1 -iE "Firmware Version|Firmware" "$hf" 2>/dev/null | awk -F': ' '{print $2}' | xargs)
    hsn=$(grep -m1 -iE "Serial Number|SAS Address" "$hf" 2>/dev/null | awk -F': ' '{print $2}' | xargs)
    hstat=$(grep -m1 -iE "^Status" "$hf" 2>/dev/null | awk -F': ' '{print $2}' | xargs)
    # SAS 地址（sas3ircu display 的 SAS Address，独立于 SN）+ 端口数（SAS Address 行数）
    hsas=$(grep -m1 -iE "SAS Address" "$hf" 2>/dev/null | awk -F': ' '{print $2}' | xargs)
    hports=$(grep -ciE "SAS Address" "$hf" 2>/dev/null)
    HBA_DETAILS="${HBA_DETAILS}${hname}|${htype:-N/A}|${hfw:-N/A}|${hsn:-N/A}|${hstat:-N/A}|${hsas:-N/A}|${hports:-0}"$'\n'
done
# HBA 硬件存在性（lspci SAS controller，排除 MegaRAID 已计入 RAID_PCI_PRESENT、Intel VMD 与 PCIe Switch 管理端点）
HBA_PCI_PRESENT=$(grep -iE "SAS controller|Serial Attached SCSI|SAS3008|SAS3108|SAS3508" "${lspci_all}" 2>/dev/null | grep -viE "MegaRAID|VMD|Volume Management|PCIe Switch management endpoint|PEX89|PEX97" | head -1)

# ─── v1.50.0：电源槽位总数（BMC SDR 里 PSn_Status 编号最大值）───
#   用途：交付验收时场地供电可能不满配（机柜单路供电等），报告如实标注「在位/槽位」，
#         由验收人对照采购配置单确认；不做"必须插满"硬判定——机型槽位数差异大（8/12 槽等），
#         硬判会把出厂即部分配置的机器误报为故障。
PSU_SLOT_TOTAL=""
for _psf in "${BMC_DIR}/ipmi_sensors.log" "${BMC_DIR}/ipmi_sensors_power.log" "${PSU_DIR}/ipmi_psu_sensors.log"; do
    [ -f "$_psf" ] || continue
    _slot=$(grep -oE "PS[0-9]+_Status" "$_psf" 2>/dev/null | grep -oE "[0-9]+" | sort -n | tail -1)
    [ -n "$_slot" ] && { PSU_SLOT_TOTAL="$_slot"; break; }
done

# ─── v1.52.24：PSU 容量缺失的成因注明 ───
# 报告里容量列此前原样渲染裸 `N/A`，读者无法判断是「没采到 / 该机没有 / 解析丢了」。
# 两种成因可精确区分（AGENTS v1.48.88 立规：「0 条」不等于「没有」——采集失败必须与
# 平台固有形态区分）：
#   ① `psu/dmidecode_psu.log` **文件不存在** → 该采集版本早于 v1.26.52（当时未采 SMBIOS Type 39）
#   ② 文件存在但全文无 `Max Power Capacity` → 该机 SMBIOS **没有** Type 39 记录，IPMI FRU 亦不含容量
# 统一在此处后处理，而非改 316/343 两条写入路径（容量是 PSU_DETAILS 的第 5 列）。
# **注意**：若主机有 Type 39 数据、仅个别电源缺容量，则保持 `N/A` 不臆断
#   （可能只是该颗 PSU 的 FRU 读取问题，与机级成因不同）。
if [ -n "${PSU_DETAILS:-}" ]; then
    _psu_cap_why=""
    if [ ! -f "${dmidecode_psu}" ]; then
        # v1.52.25：文件不存在**不等于**「版本早于 v1.26.52」—— 还可能是 psu 模块被
        #   `--modules` 跳过、dmidecode 未装/非 root 失败、单模块运行等。结合采集目录里
        #   记录的 HWSCOPE_VERSION 判断（summary.txt）：版本 ≥ v1.26.52 却无此文件 →
        #   属「未采集到」（模块跳过/命令失败），不能给出错误的版本归因。
        _cap_ver=$(grep -m1 '^Version' "${OUT}/summary.txt" 2>/dev/null | awk '{print $3}')
        if [ -n "$_cap_ver" ] && [ "$(printf '%s\n%s\n' "v1.26.52" "$_cap_ver" | sort -V | head -1)" = "v1.26.52" ]; then
            # sort -V 升序取最小：若最小者是 v1.26.52，说明 _cap_ver ≥ v1.26.52
            _psu_cap_why="N/A（未采集到 SMBIOS Type 39 日志——psu 模块被跳过或 dmidecode 未就绪）"
        else
            _psu_cap_why="N/A（该采集版本早于 v1.26.52，未采 SMBIOS Type 39）"
        fi
    elif ! grep -qi "Max Power Capacity" "${dmidecode_psu}" 2>/dev/null; then
        _psu_cap_why="N/A（该机 SMBIOS 无 Type 39 记录，FRU 不含容量）"
    fi
    if [ -n "$_psu_cap_why" ]; then
        PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' -v why="$_psu_cap_why" 'BEGIN{OFS="|"} {
            # v1.52.25：守卫放宽到 **NF>=4** —— FRU 路径产出的行只有 **4 列**
            #   （`PSU#|型号|PN|SN`，见 140/160 行：`$pending` 2 段 + `PN|SN` 2 段），
            #   只有后续 Pin 功耗传感器（189 行）或 Type 39 匹配（316/343 行）才把它 pad 到 5/6 列。
            #   而「无 Pin 传感器 + SMBIOS 无 Type 39」**恰是场景②最纯的形态**（ACBEL 类电源机），
            #   原 `NF>=5` 会让这批目标行**整批逃逸**（首版正是这么错的 —— 验证样本恰好带 Pin
            #   传感器、行被 pad 到 6 列，避开了该形态）。
            #   4 列行的 $5 恒为空 → 赋值即安全扩展成 5 列；报告端按竖线分隔读取，兼容。
            #   ⚠️ 本 awk 程序由单引号包裹 —— 注释里**不得出现单引号**（如 IFS 的引号写法），
            #      否则会提前闭合引号、后续文本被当 shell 代码执行（v1.52.25 首版即因此
            #      报 `line 769: read` 兼容。` 并把整个 PSU_DETAILS 赋成空 —— bash -n 查不出）。
            if (NF>=4 && ($5=="N/A" || $5=="" || $5=="—")) $5=why; print }')
    fi
fi

# ─── v1.61.1：PSU 明细按 SN 去重（同一颗被 FRU 与 SMBIOS 各列一次）───
#   实测一台 B300（B300-sample-f）：PSU FRU 给出 PSU0..PSU10 共 11 行，其中 PSU9 与 PSU10 的
#   SN **只差尾部两个 #**（同一颗被两条 FRU 记录各列一次）；而 SMBIOS Type 39 只记 10 条、
#   电源风扇也只有 10 组、机箱外部仅 10 个电源接口。不去重会让配置单报「电源 11」，
#   并与验收「SMBIOS 确认 10 颗」矛盾。
#   规则：SN 归一化（去尾部 #/*/空格、转大写）后相同即视为同一颗，保留信息更全的那行；
#         SN 为 N/A/空 的行不参与去重（无法判定，宁多保留）。
if [ -n "${PSU_DETAILS:-}" ]; then
    PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' 'BEGIN{OFS="|"}
        {
            sn = (NF >= 4 ? $4 : "")
            gsub(/[#*[:space:]]+$/, "", sn); sn = toupper(sn)
            # v1.67.41：占位/未知 SN 不参与去重——否则两颗都"FRU 未读到"的电源（SN 同为 —/Unknown）
            #   会被并成一行（实测 Supermicro HGX H200：PSU6、PSU7 都未填，最终只剩 PSU6，与"8 颗"矛盾）
            if (sn == "" || sn == "N/A" || sn == "—" || sn == "-" || sn == "UNKNOWN"                 || sn == "NOT SPECIFIED" || sn ~ /^TO BE FILLED/ || sn == "0") { print; next }
            if (sn in seen) {
                # 已见过：若本行信息更多（非 N/A 字段数），替换已输出的那行
                n = 0; for (i = 1; i <= NF; i++) if ($i != "N/A" && $i != "") n++
                if (n > cnt[sn]) { line[sn] = $0; cnt[sn] = n }
                next
            }
            seen[sn] = 1; cnt[sn] = 0
            for (i = 1; i <= NF; i++) if ($i != "N/A" && $i != "") cnt[sn]++
            order[++no] = sn; line[sn] = $0
        }
        END {
            for (i = 1; i <= no; i++) print line[order[i]]
        }')
fi

# ─── v1.67.55：按「电源名称」去重 + 剔除装配件串位 + 接入逐颗输入功率 ───────────
#   实测 5 台 B300 NVL8 托盘（HX248）：SMBIOS Type 39 给出 10 条干净记录
#   （Location=PSU0_12V/PSU1_12V/PSU0..PSU7_54V，Name+SN+Max Power 齐全），IPMI FRU 也给出同名 10 条。
#   两条来源并存时旧逻辑按"编号"合并 → 每颗出现 2~3 行（一行有 FRU、一两行「FRU 未读到」），
#   还混进一条底板装配件记录（NVIDIA HGX B300 NVL8 / 935-26287-0070-000）占掉了 PSU6_54V。
#   规则：① 同一「名称」只留信息最全的一行（占位行在真实行存在时丢弃）；
#         ② 型号/部件号看着像底板装配件（含 HGX / 935- 部件号）的行不当作电源，整行弃用；
#         ③ 该名称被全部弃用时输出「（FRU 未读到）」占位，颗数仍对得上；
#         ④ 有逐颗输入功率传感器（PSU0_54V_PIn / PS1_PIn …）就把读数填进"当前功耗"列。
if [ -n "${PSU_DETAILS:-}" ]; then
    _psu_pin_map="/tmp/_psu_pin_$$.map"; : > "$_psu_pin_map"
    for _pf in "${PSU_DIR}/ipmi_psu_sensors.log" "${PSU_DIR}/ipmi_psu_power.log" \
               "${BMC_DIR:-${OUT}/bmc}/ipmi_sensors.log" "${BMC_DIR:-${OUT}/bmc}/ipmi_sensors_power.log"; do
        [ -f "$_pf" ] || continue
        grep -aE '^(PSU[0-9]+[A-Za-z0-9_]*_PIn|PS[0-9]+_PIn)' "$_pf" 2>/dev/null \
            | awk -F'|' '{n=$1; v=$2; gsub(/[[:space:]]+$/,"",n); gsub(/^[[:space:]]+|[[:space:]]+$/,"",v); sub(/_PIn$/,"",n); if (v != "") print n"\t"v}' >> "$_psu_pin_map"
    done
    PSU_DETAILS=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' -v MAP="$_psu_pin_map" '
        BEGIN{ OFS="|"
            while ((getline _l < MAP) > 0) { split(_l, _a, "\t"); if (_a[2] != "") PWR[_a[1]] = _a[2] }
            PH = "（FRU 未读到——BIOS 未填充该条记录，供电状态见下方 IPMI 传感器）"
        }
        function watts(nm) {
            if (nm in PWR) return PWR[nm]
            t = nm; sub(/^PSU/, "PS", t);                       if (t in PWR) return PWR[t]
            t = nm; sub(/_(12V|54V)$/, "", t);                  if (t in PWR) return PWR[t]
            t = nm; sub(/_(12V|54V)$/, "", t); sub(/^PSU/, "PS", t); if (t in PWR) return PWR[t]
            return ""
        }
        {
            name = $1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
            if (name == "") next
            model = (NF >= 2 ? $2 : ""); pn = (NF >= 3 ? $3 : "")
            if (model ~ /HGX|Baseboard|Assembly|装配件|底板/ || pn ~ /^935-/) next
            n = 0
            for (i = 2; i <= NF; i++) if ($i != "N/A" && $i != "—" && $i != "-" && $i != "Unknown" && $i != "") n++
            if (!(name in seen)) { seen[name] = 1; order[++no] = name; line[name] = $0; score[name] = n }
            else if (n > score[name]) { line[name] = $0; score[name] = n }
        }
        END {
            for (i = 1; i <= no; i++) {
                nm = order[i]
                row = (nm in line) ? line[nm] : (nm "|" PH "|—|—|Unknown|—")
                split(row, f, "|")
                w = watts(nm)
                if (w != "") {
                    while (length(f) < 6) f[length(f)+1] = "—"
                    f[6] = (w ~ /^[0-9.]+$/ ? sprintf("%.0fW", w) : w)
                    row = f[1] "|" f[2] "|" f[3] "|" f[4] "|" f[5] "|" f[6]
                }
                print row
            }
        }')
    rm -f "$_psu_pin_map"
fi

# ─── v1.67.56：IPMI FRU 为准重建 PSU 清单（Type 39 只供"额度容量"）────────────────
#   理由见上：BIOS 的 Type 39 可能写脏（底板装配件串位 / Default string）且 SN 与位置错位，
#   而 IPMI FRU 每颗电源一条、型号与 SN 齐全。FRU 无 PSU 条目的平台保持原有清单不动。
_psu_fru_src=""
for _pf in "${PSU_DIR}/ipmi_psu_fru.log" "${ipmi_fru_all:-}"; do
    [ -n "$_pf" ] && [ -f "$_pf" ] || continue
    if grep -aqE 'FRU Device Description : .*PSU' "$_pf" 2>/dev/null; then _psu_fru_src="$_pf"; break; fi
done
if [ -n "$_psu_fru_src" ] && [ -f "${dmidecode_psu:-}" ]; then
    _cap_map="/tmp/_psu_cap_$$.map"; _pin_map2="/tmp/_psu_pin2_$$.map"
    : > "$_cap_map"; : > "$_pin_map2"
    # ① 电源轨容量：Location 尾部 => 轨名（12V/54V/无），取该轨 Max Power 的众数
    awk -F: '
        /Location:/ { loc=$2; gsub(/^[ \t]+|[ \t]+$/,"",loc); rail = (loc ~ /_12V$/) ? "12V" : ((loc ~ /_54V$/) ? "54V" : "OTHER") }
        /Max Power Capacity:/ { cap=$2; gsub(/[^0-9]/,"",cap); if (rail != "" && cap != "") cnt[rail SUBSEP cap]++; rail=""; }
        END { for (k in cnt) { split(k, a, SUBSEP); if (cnt[k] > best[a[1]]) { best[a[1]] = cnt[k]; top[a[1]] = a[2] } }
              for (r in top) print r"\t" top[r] }' "${dmidecode_psu}" > "$_cap_map" 2>/dev/null
    # ② 逐颗输入功率
    for _pf in "${PSU_DIR}/ipmi_psu_sensors.log" "${PSU_DIR}/ipmi_psu_power.log" \
               "${BMC_DIR:-${OUT}/bmc}/ipmi_sensors.log" "${BMC_DIR:-${OUT}/bmc}/ipmi_sensors_power.log"; do
        [ -f "$_pf" ] || continue
        grep -aE '^(PSU[0-9]+[A-Za-z0-9_]*_PIn|PS[0-9]+_PIn)' "$_pf" 2>/dev/null \
            | awk -F'|' '{n=$1; v=$2; gsub(/[[:space:]]+$/,"",n); gsub(/^[[:space:]]+|[[:space:]]+$/,"",v); sub(/_PIn$/,"",n); if (v != "") print n"\t"v}' >> "$_pin_map2"
    done
    # ③ 由 FRU 重建清单
    PSU_DETAILS_NEW=$(awk -v CAPF="$_cap_map" -v PINF="$_pin_map2" '
        BEGIN{
            while ((getline l < CAPF) > 0) { split(l, a, "\t"); CAP[a[1]] = a[2] }
            while ((getline l < PINF) > 0) { split(l, a, "\t"); PWR[a[1]] = a[2] }
        }
        function clean(v) { gsub(/^[ \t]+|[ \t]+$/,"",v); return v }
        /FRU Device Description :/ {
            name = $0; sub(/^.*FRU Device Description :[ \t]*/, "", name)
            sub(/[ \t]*\(ID [0-9]+\)[ \t]*$/, "", name)
            if (name !~ /PSU/) { skip = 1 } else { skip = 0; sub(/^FRU_/, "", name); cur = name; order[++no] = cur }
            next
        }
        skip { next }
        /Product Name/        { v = $0; sub(/^[^:]*:[ \t]*/, "", v); MDL[cur] = clean(v) }
        /Product Part Number/ { v = $0; sub(/^[^:]*:[ \t]*/, "", v); PN[cur]  = clean(v) }
        /Product Serial/      { v = $0; sub(/^[^:]*:[ \t]*/, "", v); SN[cur]  = clean(v) }
        END {
            for (i = 1; i <= no; i++) {
                nm = order[i]
                rail = (nm ~ /_12V$/) ? "12V" : ((nm ~ /_54V$/) ? "54V" : "OTHER")
                cap = (rail in CAP) ? CAP[rail] "W" : "N/A"
                w = ""
                if (nm in PWR) w = PWR[nm]
                else { t = nm; sub(/^PSU/, "PS", t); if (t in PWR) w = PWR[t] }
                pwr = (w == "") ? "—" : ((w ~ /^[0-9.]+$/) ? sprintf("%.0fW", w) : w)
                print nm "|" (MDL[nm] == "" ? "N/A" : MDL[nm]) "|" (PN[nm] == "" ? "N/A" : PN[nm]) \
                      "|" (SN[nm] == "" ? "N/A" : SN[nm]) "|" cap "|" pwr
            }
        }' "$_psu_fru_src")
    rm -f "$_cap_map" "$_pin_map2"
    if [ -n "$PSU_DETAILS_NEW" ]; then
        PSU_DETAILS="$PSU_DETAILS_NEW"
        PSU_COUNT_FINAL=$(printf '%s\n' "$PSU_DETAILS" | grep -c . )
        PSU_PLATFORM_NOTE="型号/序列号取自 IPMI FRU（SMBIOS Type 39 有少数记录未正确填充或与位置错位，仅用于额度容量按电源轨匹配）"
        # v1.67.58：明细重建后重算「逐颗输入功率合计」（原计算在重建之前，读到的是全 —）
        _psum2=$(printf '%s
' "$PSU_DETAILS" | awk -F'|' '{ v=$6; gsub(/[^0-9.]/,"",v); if (v != "") { s += v; n++ } } END { printf "%d %d", s, n }')
        PSU_PIN_N=${_psum2#* }; PSU_PIN_SUM=${_psum2% *}
    fi
fi

PSU_REDUNDANCY=""
# ─── v1.54.26：PSU 冗余状态（平台暴露则显示，不暴露则整行不出现）──────────────
#   覆盖率实测：DGX(REDUNDANCY_PSU)、Giga 系(Redundant_PSU/B_PSU_Redundant) 有；
#   B200 / MI300X / Supermicro / Dell 的 IPMI 不暴露——缺失时不写 N/A、不计数据不足。

if [ -f "${BMC_DIR}/ipmi_sdr.log" ] || ls "${PSU_DIR}"/*.log >/dev/null 2>&1; then
    _pr=$(grep -hiE "redundan.*(psu|ps[0-9]|power)|(psu|ps[0-9]|power).*redundan" \
        "${BMC_DIR}/ipmi_sdr.log" "${PSU_DIR}"/*.log 2>/dev/null | grep -viE "^#" | head -1)
    if [ -n "$_pr" ]; then
        _rn=$(printf '%s' "$_pr" | awk -F'|' '{gsub(/^ +| +$/,"",$1); print $1}')
        _rv=$(printf '%s' "$_pr" | awk -F'|' '{gsub(/^ +| +$/,"",$2); print $2}')
        _rs=$(printf '%s' "$_pr" | awk -F'|' '{gsub(/^ +| +$/,"",$3); print $3}')
        case "$_rs" in
            ok|Ok|OK) PSU_REDUNDANCY="✅ 正常（${_rn} ${_rv}）" ;;
            "")       PSU_REDUNDANCY="" ;;
            *)        PSU_REDUNDANCY="⚠️ 异常（${_rn} ${_rv} / ${_rs}）" ;;
        esac
    fi
fi

