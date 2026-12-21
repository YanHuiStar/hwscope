#!/bin/bash
# =============================================================================
# HwScope - 变量解析：GPU 主区（规格库调用/明细/魔改/ECC/序列号）
# report/sections/20_gpu.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
# ─── GPU（解析 inventory.csv；列: 1=idx 2=name 3=serial 4=bdf 5=uuid 6=mem.total 7=mem.used 8=power.limit 9=power.draw 10=temp 11=util 12-13=clocks 14=ecc.mode 15=gen.cur 16=width.cur 17=gen.max 18=width.max） ───
load_manifest "${GPU_DIR}" gpu_inventory "gpu_inventory.csv"
load_manifest "${GPU_DIR}" gpu_ecc_inventory "gpu_ecc_inventory.csv"
load_manifest "${GPU_DIR}" gpu_amd_ras "gpu_amd_ras.log"
# ─── v1.68.15：ROCm 10+（新版 amd-smi）报告端兜底 ───────────────────────────
#   旧采集（采集端 < v1.68.0 时）在只剩新版 amd-smi 的机器上只留了 gpu_amd_new_schema.log
#   （static/metric 原始 JSON），没有平铺 JSON → 报告 GPU 段全 N/A（实测 8 台 MI355X 里
#   ROCm 10.1.0 两台）。这里现场转成平铺到临时目录（**不改采集目录**），后续解析照常走。
# v1.68.26：只要采集里有新版 amd-smi 的 static/metric 原始 JSON 就现场转换（不改采集目录）：
#   · 仅新版 amd-smi（ROCm 10，无 rocm-smi）→ 作为主数据源（同 v1.68.15）；
#   · ROCm 7（rocm-smi + 新版 amd-smi）→ 保留 rocm-smi 为主，转换结果作为兜底：
#     rocm-smi 对 MI355 报 Card Series/Device Name=N/A、--showrasinfo 为空，用 amd-smi 的
#     型号/VBIOS/最大功耗/RAS 补齐，两代工具报告口径一致。
_amd_ns_inv=""; _amd_ns_full=""; _amd_ns_ras=""
if [ -f "${GPU_DIR}/gpu_amd_new_schema.log" ] && command -v amd_new_schema_flat >/dev/null 2>&1; then
    _amd_ns_tmp=$(mktemp -d "${TMPDIR:-/tmp}/hwscope_amdns.XXXXXX" 2>/dev/null) || _amd_ns_tmp=""
    if [ -n "$_amd_ns_tmp" ] && amd_new_schema_flat "${GPU_DIR}/gpu_amd_new_schema.log"             "${_amd_ns_tmp}/gpu_amd_inventory.json" "${_amd_ns_tmp}/gpu_amd_full.log" "${_amd_ns_tmp}/gpu_amd_ras.log"; then
        _amd_ns_inv="${_amd_ns_tmp}/gpu_amd_inventory.json"
        _amd_ns_full="${_amd_ns_tmp}/gpu_amd_full.log"
        _amd_ns_ras="${_amd_ns_tmp}/gpu_amd_ras.log"
        if [ ! -s "${gpu_amd_ras:-}" ]; then
            gpu_amd_inventory="${_amd_ns_inv}"
            gpu_amd_full="${_amd_ns_full}"
            gpu_amd_ras="${_amd_ns_ras}"
        fi
    fi
fi
GPU_CSV="${gpu_inventory}"
# v1.56.12：CSV **数据行**统一过滤——只认以「序号,」开头的行。
#   背景：run_and_log 是 `bash -c "$cmd" >> log 2>&1`（stderr 一并落盘，便于排障），
#   而 nvidia-smi 在某张卡不可用时会把 "Unable to determine the device handle for GPU2: ..."
#   写到 stderr → 这行落在 CSV 第一行、表头被挤到第二行 → 原 `tail -n +2` 把**表头当成数据行**：
#   实测该机（A100，1 张卡掉总线）报告出现 数量 8（实为 7）、型号 "NVIDIA A100-SXM4-80GB,name"、
#   温度 N/A 等一连串错位。改为按数据行特征过滤，历史数据同样受益。
_gpu_csv_body() { grep -v '^#' "$1" 2>/dev/null | grep -E '^[0-9]+,' ; }
GPU_ECC_CSV="${gpu_ecc_inventory}"
GPU_COUNT=0; GPU_NAMES=""; GPU_MEM=""; GPU_POWER=""; GPU_TEMP=""; GPU_ECC=""; GPU_DETAILS=""; GPU_DEGRADED=""; GPU_AMD_SUSPECT=""; GPU_RAS=""; GPU_ECC_AMD_RAS=0
# v1.48.36/37: AMD RAS 解析（ECC 对应物——NVIDIA 的 ECC/退役行语义在 AMD 由 amd-smi ras/metric 承载；
# v1.48.37 适配多格式：amd-smi metric 表格（SINGLE_ECC/DOUBLE_ECC/PCIE_REPLAY）、rocm-smi --query-ecc、
# 老式 --showrasinfo JSON——有实际错误计数则摘要，空/无接口如实标注）
# v1.68.26：AMD RAS 计数解析重写 —— 兼容 ROCm 7 / ROCm 10 两代输出格式：
#   · amd-smi metric -e -P（ROCm 7 fallback 用的表格）：
#       ECC:  TOTAL_CORRECTABLE_COUNT: N / TOTAL_UNCORRECTABLE_COUNT: N；PCIE: REPLAY_COUNT: N
#   · 新 schema 转换（ROCm 10）：card0: SINGLE_ECC 0 DOUBLE_ECC 0 ...
#   旧实现 grep 区分大小写（表格大写匹配不到）且 awk sum 恒输出 "0"（无匹配也当 0）
#   → ROCm 7 表格格式下 CE/UE 永远显示"0"（假零，无法证明 ECC 正常）。现按优先级匹配并统计
#   命中数：一个计数都没解析到 → 只写「已采集（N 行内容）」，不冒充 0。
_amd_ras_counts() {   # $1=文件 → "ce ce_hit ue ue_hit rp rp_hit"
    local f="$1" m n s
    [ -f "$f" ] || { echo "0 0 0 0 0 0"; return; }
    _one() {   # $1=ERE → "sum hit"
        m=$(grep -oiE "$1" "$f" 2>/dev/null || true)
        n=$(printf '%s\n' "$m" | grep -c '[0-9]' 2>/dev/null || true)
        [ -n "${n:-}" ] || n=0
        s=$(printf '%s\n' "$m" | grep -oE '[0-9]+$' 2>/dev/null | awk '{t+=$1} END{printf "%d", t+0}')
        echo "${s:-0} ${n:-0}"
    }
    local ce ceh ue ueh rp rph
    read -r ce ceh < <(_one 'total_correctable_count[[:space:]]*[:=][[:space:]]*[0-9]+')
    [ "${ceh:-0}" -eq 0 ] && read -r ce ceh < <(_one 'single_ecc[[:space:]]+[0-9]+')
    [ "${ceh:-0}" -eq 0 ] && read -r ce ceh < <(_one '[^a-z]correctable[^0-9]*[0-9]+')
    read -r ue ueh < <(_one 'total_uncorrectable_count[[:space:]]*[:=][[:space:]]*[0-9]+')
    [ "${ueh:-0}" -eq 0 ] && read -r ue ueh < <(_one 'double_ecc[[:space:]]+[0-9]+')
    [ "${ueh:-0}" -eq 0 ] && read -r ue ueh < <(_one 'uncorrectable[^0-9]*[0-9]+')
    read -r rp rph < <(_one '[[:space:]]replay_count[[:space:]]*[:=][[:space:]]*[0-9]+')
    [ "${rph:-0}" -eq 0 ] && read -r rp rph < <(_one 'pcie_replay[[:space:]]+[0-9]+')
    echo "${ce:-0} ${ceh:-0} ${ue:-0} ${ueh:-0} ${rp:-0} ${rph:-0}"
}
if [ -n "${gpu_amd_ras:-}" ] && [ -f "$gpu_amd_ras" ]; then
    read -r _ras_single _ras_single_hit _ras_double _ras_double_hit _ras_replay _ras_replay_hit < <(_amd_ras_counts "$gpu_amd_ras")
    # 主文件无任何可解析计数 → 退回新版 amd-smi 转换出的 RAS（ROCm 7 的 rocm-smi --showrasinfo 常为空）
    if [ "${_ras_single_hit:-0}" -eq 0 ] && [ "${_ras_double_hit:-0}" -eq 0 ] && [ "${_ras_replay_hit:-0}" -eq 0 ]         && [ -n "${_amd_ns_ras:-}" ] && [ -f "${_amd_ns_ras}" ] && [ "${_amd_ns_ras}" != "$gpu_amd_ras" ]; then
        read -r _ras_single _ras_single_hit _ras_double _ras_double_hit _ras_replay _ras_replay_hit < <(_amd_ras_counts "$_amd_ns_ras")
    fi
    if [ "${_ras_single_hit:-0}" -eq 0 ] && [ "${_ras_double_hit:-0}" -eq 0 ]         && grep -qiE "No JSON data to report|unable to|not supported|not found" "$gpu_amd_ras" 2>/dev/null; then
        GPU_RAS="无返回数据（驱动/工具未暴露 RAS——详见 gpu_amd_ras.log）"
    elif [ "${_ras_single_hit:-0}" -gt 0 ] || [ "${_ras_double_hit:-0}" -gt 0 ]; then
        GPU_RAS="单比特(CE): ${_ras_single:-0} · 双比特(UE): ${_ras_double:-0} · PCIe 重放: ${_ras_replay:-0}"
        # v1.52.15：AMD 的 RAS 数据**接入验收侧 ECC 判定**。
        #   AMD 无 volatile/aggregate 之分（RAS 计数为本次驱动加载以来），统一映射到 volatile 位。
        GPU_ECC_MODE="Enabled(AMD RAS)"
        GPU_ECC_CORR_VOL="${_ras_single:-0}"
        GPU_ECC_UNCORR_VOL="${_ras_double:-0}"
        GPU_ECC_CORR_AGG=0
        GPU_ECC_UNCORR_AGG=0
        GPU_ECC_BADCARDS=""
        GPU_ECC_AMD_RAS=1
        if   [ "${_ras_double:-0}" -gt 0 ] 2>/dev/null; then GPU_ECC_VERDICT="FAIL"
        elif [ "${_ras_single:-0}" -gt 0 ] 2>/dev/null; then GPU_ECC_VERDICT="WARN"
        else GPU_ECC_VERDICT="PASS"; fi
        GPU_ECC="${GPU_ECC_MODE} · 单比特(CE) ${GPU_ECC_CORR_VOL} / 双比特(UE) ${GPU_ECC_UNCORR_VOL} · PCIe 重放 ${_ras_replay:-0}"
    else
        GPU_RAS="已采集（$(grep -vcE '^#|^$' "$gpu_amd_ras" 2>/dev/null) 行内容，详见 gpu_amd_ras.log）"
    fi
fi
if [ -f "$GPU_CSV" ]; then
    # 有效性守卫：nvidia-smi 失败时 csv 只有报错行（如 "NVIDIA-SMI has failed..."），不算 GPU 数据
    if grep -v "^#" "$GPU_CSV" | grep -qiE "NVIDIA-SMI has failed|couldn't communicate|No devices were found"; then
        GPU_CSV=""
    fi
fi
# ─── lspci 型号文本规范化（v1.48.15）───
# `Advanced Micro Devices ... [Instinct MI300X]` → `Instinct MI300X`（NVIDIA `[A100 PCIe 40GB]` 同理）；
# 无 [] 保留原文。仅显示层用——规格库匹配/魔改检测仍走原始 GPU_MODEL_LINE（信息完整防误配）
gpu_model_short() {
    local _m="$1" _s
    _s=$(printf '%s\n' "$_m" | sed -n 's/.*\[\([^]]*\)\].*/\1/p' | head -1)
    [ -n "$_s" ] && echo "$_s" || echo "$_m"
}

# GPU 硬件存在性（lspci 3D controller，v1.46.2 起调 detect_gpu_vendors 单一实现——报告端传 lspci_all 日志）
# 输出：GPU_PCI_PRESENT / GPU_PCI_VENDORS（厂商分组）/ GPU_PCI_VENDOR / GPU_PLATFORM（nvidia/amd/mixed/...）
if command -v detect_gpu_vendors >/dev/null 2>&1; then
    detect_gpu_vendors "${lspci_all}"
else
    # 兜底（函数缺失时）：仅基础存在性
    GPU_PCI_PRESENT=$(grep -cE "3D controller|Processing accelerators" "${lspci_all}" 2>/dev/null)
    GPU_PCI_VENDOR=""; GPU_PCI_VENDORS=""; GPU_PLATFORM="none"
fi
# v1.53.34 报告端一致性兜底：老采集（platform.sh 未修版）会把「装了 N 卡工具但 0 张 N 卡」的
#   AMD/昇腾整机写成 x86_64_head；此处在 lspci 明确有加速卡时纠正回 GPU 形态，
#   避免旧数据继续渲染「HGX 机头」文案 / DCGM「机头无 GPU」/ GPU 固有条目按机头折叠。
if [ "${HEAD_NODE:-0}" -eq 1 ] && [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
    if [ "${GPU_OAM:-0}" -eq 1 ] 2>/dev/null; then
        PLATFORM="${PLATFORM%_head}_OAM"
    else
        PLATFORM="${PLATFORM%_head}_PCIe"
    fi
    HEAD_NODE=0
    case "$PLATFORM" in
        x86_64_*)  _pfx2="x86_64_";  _sfx2="${PLATFORM#x86_64_}" ; ;;
        aarch64_*) _pfx2="aarch64_"; _sfx2="${PLATFORM#aarch64_}" ; ;;
        *)         _pfx2="";         _sfx2="$PLATFORM" ; ;;
    esac
    PLATFORM_DISPLAY="${_pfx2}${_sfx2}"
    case "$_sfx2" in
        OAM)  PLATFORM_LABEL="${PLATFORM_DISPLAY}（AMD OAM 模组：xGMI/Infinity Fabric 互联，v1.48.0）" ;;
        *)    PLATFORM_LABEL="$PLATFORM_DISPLAY" ;;
    esac
    echo -e "${YELLOW}[WARN] 采集端平台标识为机头（_head），但 lspci 实有 ${GPU_PCI_PRESENT} 张加速卡 → 按 ${PLATFORM} 出报告（旧采集兜底，建议重采）${NC}" >&2
fi
if [ -n "$GPU_CSV" ] && [ -f "$GPU_CSV" ]; then
    GPU_COUNT=$(_gpu_csv_body "$GPU_CSV" | wc -l)
    GPU_NAMES=$(_gpu_csv_body "$GPU_CSV" | awk -F',' '{n=$2; gsub(/^ +| +$/, "", n); last=""; while (match(n, /\[[^]]*\]/)) { last=substr(n, RSTART+1, RLENGTH-2); n=substr(n, RSTART+RLENGTH) }; if (last!="") print last; else print n}' | sort -u | tr '\n' ',' | sed 's/,$//')
    # 显存总量 / 功耗上限 / 温度
    # 显存总量（nvidia-smi memory.total，MiB→GiB 二进制换算，为可见值含 ECC 预留）
    # 动态匹配列名，避免硬编码位置
    mem_col=$(get_csv_col_index "$GPU_CSV" "memory.total [MiB]")
    power_col=$(get_csv_col_index "$GPU_CSV" "power.limit [W]")
    temp_col=$(get_csv_col_index "$GPU_CSV" "temperature.gpu")

    GPU_MEM=$(_gpu_csv_body "$GPU_CSV" | awk -v col="${mem_col:-6}" -F',' '{
        v = $col; gsub(/ MiB/, "", v); gsub(/^ +| +$/, "", v)
        if (v ~ /^[0-9]+$/) sum += v; else na++
    } END{if (sum > 0) printf "%.0f GiB", sum/1024; else print "N/A"}')
    # ─── GPU 额定显存规格库 + 检测值交叉验证 ───
    # 检测值（memory.total MiB）永远来自硬件；额定值（厂商规格）来自此规格库。
    # 匹配算法：型号模式 → 候选额定值列表 → 与检测值交叉验证（GB 十进制/GiB 双口径，取近者）：
    #   差值 < 3% → 匹配成功（额定 = 厂商值，如 H200 检测 143771MiB≈141GiB）
    #   全部不匹配 → ⚠️ 疑似魔改/伪装（如 RTX 2080Ti 魔改 22GB、低端卡刷 BIOS 伪装）
    # 多版本型号（A100 40/80GB、V100 16/32GB、RTX 3080 10/12GB）给候选列表，检测值自动选近者
    GPU_MODEL_LINE=$(_gpu_csv_body "$GPU_CSV" | head -1 | cut -d',' -f2)
    GPU_MEM_DET_MIB=$(_gpu_csv_body "$GPU_CSV" | head -1 | cut -d',' -f6 | grep -oE "[0-9]+" | head -1)
    GPU_MEM_SPEC=""
    GPU_MEM_SPEC_NOTE=""
    if [ -n "$GPU_MODEL_LINE" ] && [ -n "$GPU_MEM_DET_MIB" ] && command -v verify_gpu_mem >/dev/null 2>&1; then
        # 统一魔改检测（v1.46.2）：verify_gpu_mem 双口径多候选最近匹配（原逻辑泛化，NVIDIA/AMD 共用）
        verify_gpu_mem "$GPU_MODEL_LINE" "$GPU_MEM_DET_MIB"
        if [ -n "$VERIFY_MEM_SPEC" ]; then
            if [ -z "$VERIFY_MEM_NOTE" ]; then
                GPU_MEM_SPEC="${VERIFY_MEM_SPEC}GB/卡"
            else
                GPU_MEM_MISMATCH=$(awk -v d="$GPU_MEM_DET_MIB" 'BEGIN{printf "%.0f", d/1024}' < /dev/null)
                GPU_MEM_SPEC="${VERIFY_MEM_SPEC}GB"
                GPU_MEM_SPEC_NOTE="⚠️ ${VERIFY_MEM_NOTE}（疑似显存魔改或伪装，需核实）"
            fi
        fi
    fi
    # 功耗/温度数值守卫：非数值（[N/A]/空）不参与统计，防全部 N/A 输出 "0 W"/"0°C" 或均值被稀释
    # 注意：CSV 值带前导空格（" 700.00 W"），须先 trim 再校验（v1.33.4 修正）
    GPU_POWER=$(_gpu_csv_body "$GPU_CSV" | awk -v col="${power_col:-8}" -F',' '{
        v = $col; gsub(/^ +| +$/, "", v); gsub(/ W/, "", v)
        if(v ~ /^[0-9.]+$/) { if(v+0 > max+0) max = v; n++ }
    } END{if(n>0) printf "%.0f W", max; else print "N/A"}')
    GPU_TEMP=$(_gpu_csv_body "$GPU_CSV" | awk -v col="${temp_col:-9}" -F',' '{
        t = $col; gsub(/^ +| +$/, "", t)
        if(t ~ /^[0-9.]+$/) { sum += t; if(t+0 > tmax+0) tmax = t; n++ }
    } END{if(n>0) printf "%.0f°C (max %.0f)", sum/n, tmax; else print "N/A"}')
    # 额定总量（单卡额定 × 卡数，如 288GB×8=2304GB）；与可用总量(GPU_MEM)并列显示
    GPU_MEM_SPEC_TOTAL=""
    if [ -n "$GPU_MEM_SPEC" ]; then
        GPU_MEM_SPEC_NUM=$(echo "$GPU_MEM_SPEC" | grep -oE "[0-9]+" | head -1)
        [ -n "$GPU_MEM_SPEC_NUM" ] && GPU_MEM_SPEC_TOTAL=$(awk "BEGIN{printf \"%.0fGB\", ${GPU_MEM_SPEC_NUM}*${GPU_COUNT}}" < /dev/null)
    fi
    # v1.48.15：generic 降级兜底（无工具 → 检测显存 N/A、魔改验证未触发）但型号已知 →
    # 规格库给额定（单卡 × 卡数），报告显示"检测 N/A/额定 1504GB"而非全空
    if [ -z "$GPU_MEM_SPEC_TOTAL" ] && [ -n "$GPU_MODEL_LINE" ] && command -v gpu_mem_candidates >/dev/null 2>&1; then
        _spec_nom=$(gpu_mem_candidates "$GPU_MODEL_LINE" 2>/dev/null | grep -oE "[0-9]+" | head -1)
        if [ -n "$_spec_nom" ]; then
            GPU_MEM_SPEC_TOTAL=$(awk -v n="$_spec_nom" -v cnt="$GPU_COUNT" 'BEGIN{printf "%.0fGB", n*cnt}' < /dev/null)
            GPU_MEM_SPEC="${_spec_nom}GB/卡"
        fi
    fi
    # 每卡明细行（兼容新旧 CSV：新 18 列含 PCIe/利用率，旧 12 列降级为 N/A）
    while IFS=',' read -r gidx gname gsn gbdf guuid gmem gused glimit gdraw gtemp gutil gclk gcclk gecc ggen gwidth ggenmax gwidthmax; do
        # 注意：此处禁止 echo|sed/tr 管道——循环 stdin 是 here-string，子进程会抢占 fd 导致 read 错位
        shopt -s extglob
        gname=${gname##*( )}; gname=${gname%%*( )}
        # v1.48.15：明细型号规范化（lspci [xxx] → 营销名）
        gname_short=$(gpu_model_short "$gname")
        [ -n "$gname_short" ] && gname="$gname_short"
        gsn=${gsn##*( )}; gsn=${gsn%%*( )}
        # v1.52.9：BDF 规范化 —— 去空格 + 域截为 4 位
        #   NVIDIA CSV 写 00000000:xx:00.0，lspci/dmesg 写 0000:xx:00.0，统一后者便于与报错对号
        #   纯参数扩展实现（见上条约束：此处禁止子进程管道，否则 read 错位）
        gbdf=${gbdf// /}
        _gdom=${gbdf%%:*}
        if [ "${#_gdom}" -gt 4 ]; then
            gbdf="${gbdf:$(( ${#_gdom} - 4 ))}"
        fi
        gmem_f=${gmem// /}
        # 显存单位统一：MiB → GiB（275040MiB → 268.6 GiB）；纯参数运算无子进程
        if [[ "$gmem_f" == *MiB ]] && [[ "${gmem_f%MiB}" =~ ^[0-9]+$ ]]; then
            gmem_f=$(awk "BEGIN{printf \"%.1f GiB\", ${gmem_f%MiB}/1024}" < /dev/null)
        fi
        gused_f=${gused// /}
        # 已用显存单位统一：MiB → GiB
        if [[ "$gused_f" == *MiB ]] && [[ "${gused_f%MiB}" =~ ^[0-9]+$ ]]; then
            gused_f=$(awk "BEGIN{printf \"%.1f GiB\", ${gused_f%MiB}/1024}" < /dev/null)
        fi
        gdraw_f=${gdraw// /}
        glimit_f=${glimit// /}
        gtemp_f=${gtemp// /}
        gutil_f=${gutil// /}
        gwidth=${gwidth// /}
        gwidthmax=${gwidthmax// /}
        ggen=${ggen// /}
        ggenmax=${ggenmax// /}
        # 旧 12 列 CSV 无 PCIe/利用率字段 → 识别并置 N/A（旧列: $9=temp $10=clk $11=clk $12=ecc）
        if [ -z "$ggen" ] && [ -z "$gwidth" ]; then
            gtemp_f="$gdraw"    # 旧布局 $9 是温度（被 gdraw 变量接住）
            ggen="N/A"; gwidth="N/A"; ggenmax="N/A"; gwidthmax="N/A"
            gutil_f="N/A"; gdraw_f="N/A"
        fi
        # 功耗回退：旧 CSV 无 power.draw 列 → 从每卡 detail 日志补（Instantaneous/Average Power Draw）
        if [ "$gdraw_f" = "N/A" ] || [ -z "$gdraw_f" ]; then
            _gdraw_detail=$(grep -m1 "Instantaneous Power Draw" "${GPU_DIR}/gpu_${gidx}_detail.log" 2>/dev/null | grep -oE "[0-9.]+ W" | head -1)
            [ -z "$_gdraw_detail" ] && _gdraw_detail=$(grep -m1 "Average Power Draw" "${GPU_DIR}/gpu_${gidx}_detail.log" 2>/dev/null | grep -oE "[0-9.]+ W" | head -1)
            [ -n "$_gdraw_detail" ] && gdraw_f="$_gdraw_detail"
        fi
        [ -n "$gtemp_f" ] && [ "$gtemp_f" != "N/A" ] && [ "$gtemp_f" != "[N/A]" ] && gtemp_f="${gtemp_f}°C"
        # PCIe 显示：两侧都 N/A 时合并为单个 N/A（避免 N/A/N/A/N/A/N/A）
        gpcie_cur="N/A"; gpcie_max="N/A"
        [ "$ggen" != "N/A" ] && [ -n "$ggen" ] && gpcie_cur="${ggen}x${gwidth}"
        [ "$ggenmax" != "N/A" ] && [ -n "$ggenmax" ] && gpcie_max="${ggenmax}x${gwidthmax}"
        [ "$gpcie_cur" = "N/A" ] && [ "$gpcie_max" != "N/A" ] && gpcie_cur="?"
        # v1.52.9：明细行加入 PCI 总线地址（BDF），使 GPU 明细与 XID/dmesg 的 PCI:xxxx:xx:xx 报错可直接对上号
        GPU_DETAILS="${GPU_DETAILS}${gidx}|${gname}|${gsn}|${gbdf:-N/A}|${gmem_f}|${gdraw_f}|${gtemp_f}|${gutil_f}|${gpcie_cur}|${gpcie_max}|${gused_f}|${glimit_f}"$'\n'
        # 魔改/伪装逐卡检测（混插识别：每卡用自身型号匹配规格库，检测显存与额定交叉验证 >3% 即标记）
        _gdet=${gmem// /}; _gdet=${_gdet%MiB}
        if [[ "$_gdet" =~ ^[0-9]+$ ]]; then
            _gcands=$(gpu_mem_candidates "$gname")
            if [ -n "$_gcands" ]; then
                _gbc="" _gbd=""
                for _c in ${_gcands//|/ }; do
                    for _mib in $(awk -v c="$_c" 'BEGIN{printf "%.0f %.0f", c*1000000000/1048576, c*1024}' < /dev/null); do
                        _d=$(awk -v d="$_gdet" -v m="$_mib" 'BEGIN{printf "%.4f", (d>m?d-m:m-d)/d}' < /dev/null)
                        if [ -z "$_gbd" ] || awk -v a="$_d" -v b="$_gbd" 'BEGIN{exit !(a<b)}'; then _gbd="$_d"; _gbc="$_c"; fi
                    done
                done
                if ! awk -v d="$_gbd" 'BEGIN{exit !(d<0.03)}'; then
                    GPU_MEM_MISMATCH_CARDS="${GPU_MEM_MISMATCH_CARDS}GPU${gidx}($(awk -v d="$_gdet" 'BEGIN{printf "%.0f", d/1024}' < /dev/null)GB vs 额定${_gbc}GB),"
                fi
            fi
        fi
        # PCIe 宽度降级检测（宽度空闲不变，是最可靠信号；gen 低可能是省电不算）
        if [ -n "$gwidth" ] && [ -n "$gwidthmax" ] && [ "$gwidth" != "[N/A]" ] && [ "$gwidthmax" != "[N/A]" ] && [ "$gwidth" -lt "$gwidthmax" ] 2>/dev/null; then
            GPU_DEGRADED="${GPU_DEGRADED}GPU${gidx}: PCIe ${ggen}x${gwidth} (期望 ${ggenmax}x${gwidthmax}),"
        fi
    done < <(_gpu_csv_body "$GPU_CSV")
    # 逐卡魔改检测结果（覆盖仅第一卡的汇总警告：混插/伪装时列出具体卡）
    if [ -n "${GPU_MEM_MISMATCH_CARDS:-}" ]; then
        GPU_MEM_SPEC_NOTE="⚠️ ${GPU_MEM_MISMATCH_CARDS%,} 检测显存与额定不符（疑似显存魔改或伪装，需核实）"
    fi
    GPU_DETAILS=$(printf '%b' "$GPU_DETAILS")
fi
# v1.52.9：每卡 PCI ID（Vendor:Device，如 10de:2901）—— 对应 BMC GPU 清单的 Vendor/Device ID 字段。
#   带内来源 lspci_all.log（lspci -nn 风格，含 [10de:2901]）；键同时收录 "18:00.0"（lspci 写法）
#   与 "0000:18:00.0"（报表统一写法）两种形式，便于按明细行 BDF 直接查表。
#   实现注意：用**单次 awk 全文件扫描**，不可逐行 fork grep（大 lspci_all.log 会拖到分钟级）。
declare -A GPU_DEVID_MAP
if [ -n "${PCIE_DIR:-}" ] && [ -f "${PCIE_DIR}/lspci_all.log" ]; then
    while IFS=$'\t' read -r _lb _lid; do
        [ -n "$_lb" ] && [ -n "$_lid" ] || continue
        _lb="${_lb,,}"   # 统一小写：lspci 输出小写、nvidia-smi 的 BDF 可能是大写（3E:00.0）
        GPU_DEVID_MAP["$_lb"]="$_lid"
        GPU_DEVID_MAP["0000:$_lb"]="$_lid"
    done < <(awk 'match($0, /^([0-9a-fA-F]{4}:)?[0-9a-fA-F]+:[0-9a-fA-F]+\.[0-9]/) {
                      # v1.68.14：BDF 允许带 4 位 domain 前缀（0000:46:00.0）——部分机 lspci 输出带
                      #   域前缀（同机其余卡不带），旧正则只认 bus:dev.fn，导致这些机器 GPU 设备 ID 全 N/A
                      b = substr($0, 1, RLENGTH)
                      if (match($0, /\[[0-9a-fA-F]{4}:[0-9a-fA-F]{4}\]/)) {
                          id = substr($0, RSTART+1, RLENGTH-2)
                          print b "\t" id
                      }
                  }' "${PCIE_DIR}/lspci_all.log" 2>/dev/null)
fi
# 每卡 VBIOS 固件版本（gpu_N_detail.log 的 VBIOS Version；交付核对固件用，明细表展示）
declare -A GPU_VBIOS_MAP
# v1.52.9：同一来源取 Inforom Image Version（GPU 固件核对用，与 VBIOS 并列展示；缺则 N/A）
declare -A GPU_INFOROM_MAP
if [ -n "$GPU_DETAILS" ]; then
    for gf in "${GPU_DIR}"/gpu_*_detail.log; do
        [ -f "$gf" ] || continue
        gvb_idx=$(basename "$gf" | sed 's/^gpu_//; s/_detail\.log$//')
        gvb_ver=$(grep -m1 -E "VBIOS Version|Firmware Version" "$gf" 2>/dev/null | awk -F': ' '{print $2}' | tr -d ' ')
        [ -n "$gvb_ver" ] && GPU_VBIOS_MAP["$gvb_idx"]="$gvb_ver"
        _ifo_ver=$(awk '/Inforom Version/{f=1} f && /Image Version/{sub(/.*:[[:space:]]*/, ""); gsub(/[[:space:]]/, ""); print; exit}' "$gf" 2>/dev/null)
        [ -n "$_ifo_ver" ] && GPU_INFOROM_MAP["$gvb_idx"]="$_ifo_ver"
    done
    # 明细行追加 VBIOS / Inforom / PCI ID 列（映射不到置 N/A）。
    # v1.52.9：新增列一律追加在**行尾**，不在中间插入——中间插入会让下方按字段位置取值的
    #   awk（温度 $7 / 功耗 $6）整体错位；行尾追加零位移。显示顺序由各生成器自行摆放。
    GPU_DETAILS=$(while IFS='|' read -r gidx gname gsn gbdf gmem gdraw gtemp gutil gpcie gmax gused glimit; do
        [ -z "$gidx" ] && continue
        echo "${gidx}|${gname}|${gsn}|${gbdf}|${gmem}|${gdraw}|${gtemp}|${gutil}|${gpcie}|${gmax}|${gused}|${glimit}|${GPU_VBIOS_MAP[$gidx]:-N/A}|${GPU_INFOROM_MAP[$gidx]:-N/A}|${GPU_DEVID_MAP[${gbdf,,}]:-N/A}"
    done < <(printf '%s\n' "$GPU_DETAILS"))
fi
# ECC 分类统计（列: 3=mode, 4=corrected.volatile, 5=uncorrected.volatile, 6=corrected.aggregate, 7=uncorrected.aggregate）
# v1.52.13：原实现把四类直接相加（$4+$5+$6+$7 → "errors: 48"），后果是**分不清性质与时机**：
#   可纠正(HBM 常态自愈，不卡交付) vs 不可纠正(数据损坏，必须卡)；
#   volatile(本次驱动加载以来，真问题) vs aggregate(终身累计，保修/RMA 依据，含出厂测试)。
#   实测三台 B200 汇总数分别为 48 / 0 / 849，而真实情况是「volatile 全为 0，不可纠正分别 46/0/696」——
#   849 那台按旧口径像要坏了，实际当前无任何正在发生的错误。分类后按下列口径判定：
#     volatile uncorrected > 0        → FAIL（当前存在不可纠正错误）
#     volatile corrected   > 0        → WARN（本次有可纠正错误，需观察是否持续增长）
#     aggregate uncorrected > 0 (vol=0) → WARN（历史记录，建议压测复测确认 volatile 不增长）
#     全 0                             → PASS
if [ -f "$GPU_ECC_CSV" ]; then
    _ecc_stat=$(_gpu_csv_body "$GPU_ECC_CSV" | awk -F',' '
        { for(i=1;i<=NF;i++){v=$i; gsub(/^ +| +$/,"",v); $i=v}
          mode=$3
          cv+=$4+0; uv+=$5+0; ca+=$6+0; ua+=$7+0
          if (($7+0)>0 || ($5+0)>0) bad[++nb]=$1
          # v1.62.0：累计可纠正错误（aggregate CE）**按卡**取最大值——原判决完全不看这一列，
          #   一台 volatile 全 0、退役行全 0、但某张卡累计 CE 上亿的机器会被判 PASS（漏报）。
          if (($6+0) > cemax) { cemax=$6+0; cecard=$1 }
        }
        END{ printf "%s|%d|%d|%d|%d|%d|%s", (mode==""?"N/A":mode), cv, uv, ca, ua, nb, "";
             for(i=1;i<=nb;i++) printf "%s%s", bad[i], (i<nb?",":"");
             printf "|%d|%s", cemax, cecard; }')
    GPU_ECC_MODE="${_ecc_stat%%|*}";      _r="${_ecc_stat#*|}"
    GPU_ECC_CORR_VOL="${_r%%|*}";         _r="${_r#*|}"
    GPU_ECC_UNCORR_VOL="${_r%%|*}";       _r="${_r#*|}"
    GPU_ECC_CORR_AGG="${_r%%|*}";         _r="${_r#*|}"
    GPU_ECC_UNCORR_AGG="${_r%%|*}";       _r="${_r#*|}"
    _ecc_nbad="${_r%%|*}";                _r="${_r#*|}"
    GPU_ECC_BADCARDS="${_r%%|*}";         _r="${_r#*|}"
    GPU_ECC_CE_MAX="${_r%%|*}";           GPU_ECC_CE_CARD="${_r#*|}"
    GPU_ECC_BADCARDS=${GPU_ECC_BADCARDS%|}
    # 汇总串（兼容旧字段 GPU_ECC，供 JSON/其他消费点使用；语义已变为分类口径）
    # v1.54.29：去掉 volatile/aggregate 英文与重复的「可纠正/不可纠正」，改用 CE/UE 短标签
    #   （术语表已收录 CE/UE），单行长度从 ~90 字降到 ~45 字
    # v1.56.8：ECC 关闭时计数恒为 0，不能与「已开启且无错误」同形展示
    case "$(printf '%s' "$GPU_ECC_MODE" | tr 'A-Z' 'a-z')" in
        *disabled*|*disable*|*"off"*)
            GPU_ECC="${GPU_ECC_MODE} · ⚠️ 计数恒为 0，不反映显存健康（数据中心卡应开启 ECC）" ;;
        *)
            GPU_ECC="${GPU_ECC_MODE} · 本次 CE ${GPU_ECC_CORR_VOL}/UE ${GPU_ECC_UNCORR_VOL} · 累计 CE ${GPU_ECC_CORR_AGG}/UE ${GPU_ECC_UNCORR_AGG}" ;;
    esac
    [ "${_ecc_nbad:-0}" -gt 0 ] 2>/dev/null && GPU_ECC="${GPU_ECC} · ❌ UE 集中在 GPU${GPU_ECC_BADCARDS//,/,GPU}"
    # v1.62.35：**累计可纠正错误（aggregate CE）按 10 次分档**（用户口径）——
    #   ≥10 次 → ⚠️ WARN（标黄，进「有条件通过」）；1~9 次 → ℹ️ 提示（标蓝，不影响结论）；
    #   0 → 不出现该表。
    #   背景：v1.62.0 曾用 10 万作报警线，依据是「正常机 0~122、异常机 1681 万~1.9 亿」的样本断档；
    #   但该阈值是经验值、非厂商标准（NVIDIA 只看 volatile 增长与退役行/UE），
    #   现场口径改为**宁多报不漏报**：只要累计 CE ≥10 就提示人工确认。
    GPU_ECC_CE_LEVEL="ok"; GPU_ECC_CE_DRIVEN=0
    if [ "${GPU_ECC_CE_MAX:-0}" -ge 10 ] 2>/dev/null; then
        GPU_ECC_CE_LEVEL="high"
    elif [ "${GPU_ECC_CE_MAX:-0}" -gt 0 ] 2>/dev/null; then
        GPU_ECC_CE_LEVEL="low"
    fi
    [ "$GPU_ECC_CE_LEVEL" != "ok" ] && \
        GPU_ECC="${GPU_ECC} · 累计 CE 最高 GPU${GPU_ECC_CE_CARD:-?} ${GPU_ECC_CE_MAX}"
    # v1.62.33：**可纠正错误也要在报告里凸显**（原先只在验收项文字里出现，正文看不到）。
    #   做法：① ECC 环境行按级别加图标（high=⚠️ / mid=ℹ️），HTML 侧引用块与单元格会随之着色；
    #        ② 生成「逐卡 ECC 明细」小表，只列有计数的卡，交付时一眼看出是哪张卡。
    # v1.62.36：不可纠正（本次或历史）→ ❌；CE ≥10 → ⚠️；CE 1~9 → ℹ️
    if [ "${GPU_ECC_UNCORR_VOL:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_ECC_UNCORR_AGG:-0}" -gt 0 ] 2>/dev/null; then
        GPU_ECC="❌ ${GPU_ECC}"
    else
        case "${GPU_ECC_CE_LEVEL}" in
            high) GPU_ECC="⚠️ ${GPU_ECC}" ;;
            low)  GPU_ECC="ℹ️ ${GPU_ECC}" ;;
        esac
    fi
    # v1.62.34：**只要有 CE 就标出来**（不再按数量分档决定"标不标"）——
    #   用户口径：可纠正错误即便少量也要在验收里可见；数量大小只决定级别（提示/警告）。
    GPU_ECC_CE_ANY=0
    GPU_ECC_CE_LIST=""
    GPU_ECC_CARDS_MD=""
    _ecc_inv="${GPU_DIR}/gpu_ecc_inventory.csv"
    [ -f "$_ecc_inv" ] || _ecc_inv="$(ls "${GPU_DIR}"/gpu_ecc_inventory*.csv 2>/dev/null | head -1)"
    if [ -n "${_ecc_inv:-}" ] && [ -f "$_ecc_inv" ]; then
        GPU_ECC_CARDS_MD=$(grep -v '^#' "$_ecc_inv" 2>/dev/null | awk -F', *' '
            NR==1 { next }                        # 表头
            {
                idx=$1; ce=$6+0; ue=$7+0
                if (ce == 0 && ue == 0) next
                why = ""
                if (ue > 0)                     why = "存在**不可纠正错误（UE，历史累计）**，数据完整性受影响，需报修"
                else if (ce >= 10)               why = "累计可纠正错误 ≥10 次，建议压测复测确认是否增长"
                else                             why = "累计可纠正错误少于 10 次，观察即可"
                # v1.62.34：**只要有 CE 就打标**——≥10 万或 UE>0 用 ⚠️（橙），其余用 ℹ️（蓝）
                # v1.62.36：CE 列按量级标（≥10 ⚠️ / 其余 ℹ️）；UE 列单独标 ❌（不可纠正）
                ce_mark = (ce >= 10) ? "⚠️ " : "ℹ️ "
                ue_mark = (ue > 0) ? "❌ " : ""
                printf "| GPU%s | %s%s | %s%s | %s |\n", idx, ce_mark, ce, ue_mark, ue, why
            }')
    fi

    if [ -n "${GPU_ECC_CARDS_MD:-}" ]; then
        GPU_ECC_CE_ANY=1
        GPU_ECC_CE_LIST=$(printf '%s\n' "$GPU_ECC_CARDS_MD" | awk -F'|' '
            $2 ~ /GPU/ {
                card=$2; ce=$3; sub(/^[ \t]+/, "", ce); sub(/[ \t]+$/, "", ce)
                gsub(/⚠️|ℹ️/, "", ce); gsub(/[ \t]/, "", ce)
                if (ce != "" && ce != "0") printf "%s CE %s、", card, ce
            }' | sed 's/、$//')
    fi
    # 判定（供验收清单消费）
    if   [ "${GPU_ECC_UNCORR_VOL:-0}" -gt 0 ] 2>/dev/null; then GPU_ECC_VERDICT="FAIL"
    elif [ "${GPU_ECC_CORR_VOL:-0}" -gt 0 ] 2>/dev/null; then GPU_ECC_VERDICT="WARN"
    elif [ "${GPU_ECC_UNCORR_AGG:-0}" -gt 0 ] 2>/dev/null; then GPU_ECC_VERDICT="FAIL"   # v1.62.36：历史不可纠正也判 FAIL
    elif [ "$GPU_ECC_CE_LEVEL" = "high" ]; then GPU_ECC_VERDICT="WARN"; GPU_ECC_CE_DRIVEN=1
    else GPU_ECC_VERDICT="PASS"; fi
fi
# ─── v1.62.38：PCI 枚举 vs 驱动接管（分清「掉卡」与「平台无卡」）───────────────
#   为什么要分两层：`lspci` 看到的是**物理在不在 PCI 总线上**，`nvidia-smi` 看到的是**驱动有没有接管**。
#   实测一台 H100 SXM5 8 卡机：PCI 枚举 8 张、nvidia-smi 只认 7 张（缺 9a:00.0），
#   dmesg 里 `nvidia 0000:9a:00.0: enabling device` 之后 `Failed to allocate NvKmsKapiDevice`——
#   属"卡在、驱动起不来"；而 PCI 也看不到则是"物理不在/没插好/没上电"，两者处置完全不同。
GPU_PCI_N=${GPU_PCI_PRESENT:-0}
GPU_NVML_N=${GPU_COUNT:-0}
GPU_MISSING_BDFS=""
GPU_MISSING_CAUSE=""
if [ "${GPU_PCI_N:-0}" -gt 0 ] 2>/dev/null && [ -f "${lspci_all:-/nonexistent}" ]; then
    # 归一化：`00000000:18:00.0` / `0000:18:00.0` → `18:00.0`；本身就是 `18:00.0` 时**不能**再剥
    #   （旧写法 sed '^[0-9a-f]+:' 会把 `18:` 当 domain 剥掉，剩 `00.0` → 全部误判为"缺卡"）
    _norm_bdf() {
        printf '%s' "$1" | tr 'A-F' 'a-f' | awk -F: '{ if (NF >= 3) print $(NF-1)":"$NF; else print $0 }'
    }
    _pci_bdfs=$(grep -iE '3D controller|Processing accelerators' "${lspci_all}" 2>/dev/null \
                | awk '{print $1}' | while read -r b; do _norm_bdf "$b"; done | sort -u)
    _nvml_bdfs=""
    if [ -n "${GPU_CSV:-}" ] && [ -f "${GPU_CSV}" ]; then
        _nvml_bdfs=$(grep -v '^#' "${GPU_CSV}" 2>/dev/null | awk -F', *' 'NR>1 {print $4}' \
                     | while read -r b; do _norm_bdf "$b"; done | sort -u)
    fi
    if [ -n "$_pci_bdfs" ] && [ -n "$_nvml_bdfs" ]; then
        GPU_MISSING_BDFS=$(comm -23 <(printf '%s\n' "$_pci_bdfs") <(printf '%s\n' "$_nvml_bdfs") | tr '\n' ' ' | sed 's/ $//')
    fi
    # 为缺失的卡抓一条 dmesg 线索（优先 ERROR/failed/Xid 行）
    if [ -n "${GPU_MISSING_BDFS:-}" ]; then
        _dl=""
        for _f in "${OS_DIR:-/nonexistent}/dmesg_nvidia.log" "${OS_DIR:-/nonexistent}/dmesg_full.log"; do
            [ -f "$_f" ] && [ -z "$_dl" ] && {
                for _b in $GPU_MISSING_BDFS; do
                    # dmesg 里的写法是 0000:9a:00.0
                    _hit=$(grep -iE "0000:${_b}([^0-9a-f]|$)|${_b}" "$_f" 2>/dev/null \
                           | grep -iE 'ERROR|fail|Xid|timeout|abort' | head -1 \
                           | sed -E 's/^\[[^]]*\][[:space:]]*//' | cut -c1-110)
                    [ -n "$_hit" ] && { _dl="$_hit"; break; }
                done
            }
        done
        GPU_MISSING_CAUSE="$_dl"
    fi
fi

# GPU 序列号列表（资产追踪；消费卡 serial=0 时忽略）
GPU_SERIALS=$(_gpu_csv_body "$GPU_CSV" | awk -F',' '{gsub(/^ +/,"",$3); gsub(/ +$/,"",$3); if($3!="" && $3!="0" && $3!="[N/A]") print $3}' | tr '\n' ',' | sed 's/,$//')

# ─── v1.48.24：从 pcie_full.log（lspci -vvv 全量）按 BDF 提取 GPU 卡 PCIe 协商链路 ───
# 输出 "gen_cur|width_cur|gen_max|width_max"（N/A 缺省；2.5/5/8/16/32/64GT/s → Gen1-6）
# 报告端只读日志（零新采集）；AMD/昇腾/国产等非 NVIDIA CSV 路径的 per-card PCIe 补填用
_gpu_pcie_from_full() {
    local b="$1" blk cap sta
    [ -z "$b" ] || [ ! -f "${pcie_full:-}" ] && { echo "N/A|N/A|N/A|N/A"; return; }
    b=$(echo "$b" | tr 'A-F' 'a-f')   # gpu_amd_full.log 的 PCI Bus 大写（C6:00.0），pcie_full 小写 → 统一小写匹配
    blk=$(awk -v b="$b" 'BEGIN{RS="\n\n"} index($0, b " ") || index($0, b "\t") {print; exit}' "${pcie_full}" 2>/dev/null)
    [ -z "$blk" ] && { echo "N/A|N/A|N/A|N/A"; return; }
    cap=$(echo "$blk" | grep -m1 "LnkCap:")
    sta=$(echo "$blk" | grep -m1 "LnkSta:")
    local gc gw sc sw g1 w1 g2 w2 devsta fe
    # v1.68.26：AMD 验收指南要求 GPU 的 DevSta 无 FatalErr+（PCIe 链路完整判定并入）
    devsta=$(echo "$blk" | grep -m1 "DevSta:")
    fe=""
    case "$devsta" in *FatalErr+*) fe="FatalErr+" ;; esac
    gc=$(echo "$cap" | grep -oE "[0-9.]+GT/s" | head -1)
    gw=$(echo "$cap" | grep -oE "x[0-9]+" | head -1 | tr -d 'x')
    sc=$(echo "$sta" | grep -oE "[0-9.]+GT/s" | head -1)
    sw=$(echo "$sta" | grep -oE "x[0-9]+" | head -1 | tr -d 'x')
    g1="N/A"; g2="N/A"; w1="N/A"; w2="N/A"
    case "$gc" in 2.5GT/s) g2=1;; 5GT/s) g2=2;; 8GT/s) g2=3;; 16GT/s) g2=4;; 32GT/s) g2=5;; 64GT/s) g2=6;; esac
    case "$sc" in 2.5GT/s) g1=1;; 5GT/s) g1=2;; 8GT/s) g1=3;; 16GT/s) g1=4;; 32GT/s) g1=5;; 64GT/s) g1=6;; esac
    [ -n "$gw" ] && w2="$gw"; [ -n "$sw" ] && w1="$sw"
    echo "${g1}|${w1}|${g2}|${w2}|${fe}"
}

# ─── AMD GPU 解析（v1.46.1，ROCm）：nvidia GPU_CSV 无数据但 gpu_amd_inventory.json 存在时 ───
[ -n "${gpu_amd_inventory:-}" ] && [ -f "${gpu_amd_inventory:-}" ] || load_manifest "${GPU_DIR}" gpu_amd_inventory "gpu_amd_inventory.json"
# v1.68.0：条件放宽——采集端走了 PCI 兜底时会先建一份 lspci 明细（GPU_DETAILS 非空），
#   原条件要求 GPU_DETAILS 为空 → AMD 数据（含新版 amd-smi 转换后的）永远进不来。
#   判据改为「AMD 记录存在，且要么没有明细、要么该明细来自 PCI 兜底（gpu_pci_only.log）」。
if [ -f "${gpu_amd_inventory}" ] 2>/dev/null \
        && { [ -z "$GPU_DETAILS" ] || [ -f "${GPU_DIR}/gpu_pci_only.log" ]; }; then
    AMD_JSON="${gpu_amd_inventory}"
    _amd_cards=$(grep -oE '"card[0-9]+"' "${AMD_JSON}" 2>/dev/null | sort -u)
    if [ -n "$_amd_cards" ]; then
        # v1.48.23：awk while 循环逐卡提取（match/RLENGTH 定位每张卡，本卡字段=到下一 card 前文本）——
        # 不依赖 sed 换行分隔（sed 替换 \n 在部分 sed 环境不可靠，单行全卡时只解析出最后一张卡），
        # rocm-smi 单行全卡 / amd-smi pretty 多行两种格式都兼容
        _amd_inv_rows() {   # v1.68.26：抽成函数（主 inventory 与新版 amd-smi 转换结果共用）
            awk '
            {
                line = $0
                while (match(line, /"card[0-9]+"/)) {
                    cardtok = substr(line, RSTART, RLENGTH)
                    tail = substr(line, RSTART + RLENGTH)
                    n = match(tail, /"card[0-9]+"/)
                    if (n > 0) { fields = substr(tail, 1, n - 1); line = tail }
                    else       { fields = tail; line = "" }
                    cn = cardtok; gsub(/"/, "", cn)
                    an = fields; sub(/.*"(Product Name|Card Series)":[[:space:]]*"/,"",an); sub(/".*/,"",an)
                    uid = fields; sub(/.*"Unique ID":[[:space:]]*"/,"",uid); sub(/".*/,"",uid)
                    mem = fields; sub(/.*"VRAM Total Memory \(B\)":[[:space:]]*"/,"",mem); sub(/".*/,"",mem)
                    # v1.68.26：温度按优先级取热点（junction/edge/hotspot）→ 最后才用 memory；
                    #   旧写法贪心 .* 匹配到**最后一个**温度键 → 恒取显存温度（28°C 而非热点 42°C），
                    #   且 ROCm 7(rocm-smi)/ROCm 10(转换) 的键序不同会拿到不同字段。
                    tmp = ""
                    if (match(fields, /"Temperature \(Sensor junction\) \(C\)"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                        tmp = substr(fields, RSTART, RLENGTH); sub(/.*:[[:space:]]*"/, "", tmp); sub(/"$/, "", tmp)
                    }
                    if (tmp == "" || tmp == "N/A") {
                        if (match(fields, /"Temperature \(Sensor edge\) \(C\)"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                            tmp = substr(fields, RSTART, RLENGTH); sub(/.*:[[:space:]]*"/, "", tmp); sub(/"$/, "", tmp)
                        }
                    }
                    if (tmp == "" || tmp == "N/A") {
                        if (match(fields, /"Temperature \(Sensor memory\) \(C\)"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                            tmp = substr(fields, RSTART, RLENGTH); sub(/.*:[[:space:]]*"/, "", tmp); sub(/"$/, "", tmp)
                        }
                    }
                    pwr = fields; sub(/.*"(Average Graphics Package Power Consumption|Current Socket Graphics Package Power) \(W\)":[[:space:]]*"/,"",pwr); sub(/".*/,"",pwr)
                    utl = fields; sub(/.*"GPU use \(%\)":[[:space:]]*"/,"",utl); sub(/".*/,"",utl)
                    # v1.68.26：统一数值格式（rocm-smi 常见 "257.0" → "257"，与 amd-smi 一致）
                    if (tmp ~ /^[0-9]+\.[0]+$/) sub(/\.[0]+$/, "", tmp)
                    if (pwr ~ /^[0-9]+\.[0]+$/) sub(/\.[0]+$/, "", pwr)
                    if (utl ~ /^[0-9]+\.[0]+$/) sub(/\.[0]+$/, "", utl)
                    printf "%s|%s|%s|%s|%s|%s|%s\n", cn, an, uid, mem, tmp, pwr, utl
                }
            }
            ' "$1"
        }
        _amd_rows=$(_amd_inv_rows "${AMD_JSON}")
        _amd_ns_rows=""
        if [ -n "${_amd_ns_inv:-}" ] && [ -f "${_amd_ns_inv}" ] && [ "${_amd_ns_inv}" != "${AMD_JSON}" ]; then
            _amd_ns_rows=$(_amd_inv_rows "${_amd_ns_inv}")
        fi
        GPU_COUNT=$(printf '%s\n' "$_amd_rows" | grep -c '|')
        GPU_NAMES=$(grep -oE '"(Product Name|Card Series)": "[^"]*"' "${AMD_JSON}" | sort -u | head -3 | cut -d'"' -f4 | tr '\n' ',' | sed 's/,$//')
        GPU_MEM=$(grep -oE '"VRAM Total Memory \(B\)": "[0-9]+"' "${AMD_JSON}" | grep -oE '[0-9]+' | awk '{s+=$1} END{printf "%.0f GiB", s/1024/1024/1024}')
        GPU_DETAILS=""
        # v1.48.24：数据源 gpu_amd_full.log（--showallinfo）——每卡 BDF/VBIOS/Max Power + system 驱动版本
        [ -n "${gpu_amd_full:-}" ] && [ -f "${gpu_amd_full:-}" ] || load_manifest "${GPU_DIR}" gpu_amd_full "gpu_amd_full.log"
        _amd_bdfs=""; _amd_vbios=""
        if [ -f "${gpu_amd_full}" ] 2>/dev/null; then
            _amd_bdfs=$(grep -oE '"PCI Bus": "[0-9a-fA-F:.]+"' "${gpu_amd_full}" | grep -oE '[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-9a-fA-F]' | tr 'A-F' 'a-f')
            _amd_vbios=$(grep -oE '"VBIOS version": "[^"]*"' "${gpu_amd_full}" | cut -d'"' -f4)
            # v1.68.26：主 full 没有 VBIOS 时用新版 amd-smi 转换结果兜底（ROCm 7/10 口径对齐）
            if [ -z "$_amd_vbios" ] && [ -n "${_amd_ns_full:-}" ] && [ -f "${_amd_ns_full}" ]; then
                _amd_vbios=$(grep -oE '"VBIOS version": "[^"]*"' "${_amd_ns_full}" | cut -d'"' -f4)
            fi
            # v1.48.33：真实 SN（--showallinfo 的 Serial Number 字段——rocm-smi 每卡唯一资产号；
            # Unique ID 仅板级标识非 SN——此前明细 SN 列误显示 UID）
            _amd_sns=$(grep -oE '"Serial Number": "[^"]*"' "${gpu_amd_full}" | cut -d'"' -f4)
            # 单行 JSON：必须按 key 锚定取值（整行 grep -oE 会取到首卡 SMC 固件 00.85.117 而非驱动版本——v1.48.24 实测）
            GPU_DRIVER=$(grep -oE '"Driver version": "[0-9.]+"' "${gpu_amd_full}" 2>/dev/null | head -1 | cut -d'"' -f4)
        fi
        _ai=0
        while IFS='|' read -r _cardn _an _auid _amem _atmp _apwr _autl; do
            [ -z "$_cardn" ] && continue
            [ -z "$_amem" ] && _amem="0"
            # v1.48.24：per-card PCIe（pcie_full.log 按 BDF）+ 每卡 VBIOS（gpu_amd_full.log，真实 VBIOS 非 SMC）
            #   v1.68.0：提到 verify_gpu_mem 之前——型号回填要用 BDF，且回填必须早于规格库匹配
            _gbdf=$(echo "$_amd_bdfs" | sed -n "$((_ai + 1))p")
            _gvb=$(echo "$_amd_vbios" | sed -n "$((_ai + 1))p")
            # v1.68.26：主 inventory（rocm-smi）报 N/A 的型号 / 显存，从新版 amd-smi 转换结果兜底
            _an_ns=""; _amem_ns=""
            if [ -n "${_amd_ns_rows:-}" ]; then
                IFS='|' read -r _x _an_ns _x _amem_ns _x _x _x < <(printf '%s\n' "$_amd_ns_rows" | grep "^${_cardn}|" | head -1)
            fi
            if [ -z "${_an:-}" ] || [ "${_an}" = "N/A" ]; then
                [ -n "${_an_ns:-}" ] && [ "${_an_ns}" != "N/A" ] && _an="${_an_ns}"
            fi
            if [ "${_amem:-0}" = "0" ] || [ -z "${_amem:-}" ]; then
                [ -n "${_amem_ns:-}" ] && [ "${_amem_ns}" != "N/A" ] && _amem="${_amem_ns}"
            fi
            # ─── v1.68.0：型号回填 ────────────────────────────────────────────────
            #   rocm-smi 的 `Card Series` 对 MI355X 报「AMD Radeon Graphics」（ROCm 未识别该型号），
            #   报告若照抄则整机 GPU 型号变成显卡泛称。用 device id（lspci_all.log 的 [1002:xxxx]）
            #   查表回填真实型号；查不到保持原样（不猜）。
            #   顺序敏感：必须早于下面 verify_gpu_mem，否则规格库匹配拿到的还是泛称
            #   （→ GPU_MEM_SPEC 为空 → 验收概览显示「N/A HBM」）。
            if [ -n "$_gbdf" ]; then
                case "${GPU_DEVID_MAP[${_gbdf,,}]:-}" in
                    1002:75a3) _an="AMD Instinct MI355X" ;;
                esac
            fi
            # 魔改/伪装检测（v1.46.2）：统一 verify_gpu_mem（B→MiB 后双口径匹配）
            _aspec=""
            if [ -n "$_amem" ] && command -v verify_gpu_mem >/dev/null 2>&1; then
                _amem_mib=$(awk -v b="$_amem" 'BEGIN{printf "%.0f", b/1048576}')
                if verify_gpu_mem "$_an" "$_amem_mib"; then
                    _aspec="$VERIFY_MEM_SPEC"
                else
                    [ -n "$VERIFY_MEM_NOTE" ] && GPU_AMD_SUSPECT="${GPU_AMD_SUSPECT}卡${_cardn}(${_an} ${VERIFY_MEM_NOTE}); "
                fi
            fi
            # v1.48.24：汇总额定显存取首卡规格（188GB → GPU_MEM_SPEC，配置单不再 "N/A HBM"）
            [ -z "$GPU_MEM_SPEC" ] && [ -n "$_aspec" ] && GPU_MEM_SPEC="${_aspec}GB/卡"
            _amem_gb=$(awk -v b="$_amem" 'BEGIN{printf "%.0f", b/1024/1024/1024}')
            _gsn=$(echo "$_amd_sns" | sed -n "$((_ai + 1))p")
            _gpcie="N/A"; _gpciemax="N/A"
            if [ -n "$_gbdf" ]; then
                IFS='|' read -r _gp _gw _gmx _gwm _gfe < <(_gpu_pcie_from_full "$_gbdf")
                if [ "$_gp" != "N/A" ] && [ "$_gw" != "N/A" ]; then _gpcie="${_gp}x${_gw}"; fi
                if [ "$_gmx" != "N/A" ] && [ "$_gwm" != "N/A" ]; then _gpciemax="${_gmx}x${_gwm}"; fi
                # 降宽/降速检测（对齐 NVIDIA 分支：宽度降即标记 → 验收 GPU PCIe 项可判）
                if [ "$_gw" != "N/A" ] && [ "$_gwm" != "N/A" ] && [ "$_gw" -lt "$_gwm" ] 2>/dev/null; then
                    GPU_DEGRADED="${GPU_DEGRADED}GPU${_ai}: PCIe ${_gpcie} (期望 ${_gpciemax}),"
                fi
                # v1.68.26：DevSta FatalErr+（AMD 验收指南：立即停并联系厂商）
                if [ "${_gfe:-}" = "FatalErr+" ]; then
                    GPU_DEGRADED="${GPU_DEGRADED}GPU${_ai}: DevSta FatalErr+,"
                fi
            fi
            GPU_DETAILS="${GPU_DETAILS}${_ai}|${_an:-N/A}|${_gsn:-N/A}|${_gbdf:-N/A}|${_amem_gb}GB|${_apwr:-N/A} W|${_atmp:-N/A}|${_autl:-N/A}|${_gpcie}|${_gpciemax}|N/A|N/A|${_gvb:-N/A}|N/A|${GPU_DEVID_MAP[${_gbdf,,}]:-N/A}"$'\n'
            _ai=$((_ai + 1))
        done < <(printf '%s\n' "$_amd_rows")
        GPU_DETAILS=$(printf '%s' "$GPU_DETAILS" | sed '/^$/d')
        # v1.68.0：GPU_NAMES 改从明细汇总（原 grep JSON 的 Card Series 取到的是
        #   rocm-smi 的泛称「AMD Radeon Graphics」，回填后的真实型号在明细第 2 列）
        GPU_NAMES=$(printf '%s\n' "$GPU_DETAILS" | awk -F'|' '{print $2}' | sort -u | head -3 | tr '\n' ',' | sed 's/,$//')
        # 汇总：温度/功耗从明细聚合（v1.52.9 起 BDF 占第 4 列 → 字段 6=功耗 7=温度）
        GPU_TEMP=$(printf '%s
' "$GPU_DETAILS" | awk -F'|' '{gsub(/[^0-9.]/,"",$7); if($7+0>mx)mx=$7+0} END{if(mx>0) printf "%d°C", mx; else print "N/A"}')
        GPU_POWER=$(printf '%s
' "$GPU_DETAILS" | awk -F'|' '{gsub(/[^0-9.]/,"",$6); s+=$6} END{if(s>0) printf "%d W", s; else print "N/A"}')
        # v1.48.24：额定功耗改 Max Graphics Package Power（750W/卡取最大）——原实现把当前功耗求和当"额定"（误导）
        _pmax=""
        for _pf in "${gpu_amd_full:-}" "${_amd_ns_full:-}"; do
            [ -n "$_pmax" ] && break
            [ -n "$_pf" ] && [ -f "$_pf" ] || continue
            _pmax=$(grep -oE '"Max Graphics Package Power \(W\)": "[0-9.]+"' "$_pf" | grep -oE '[0-9.]+' | awk 'BEGIN{m=0}{if($1+0>m+0)m=$1}END{if(m>0)printf "%.0f W", m}')
        done
        [ -n "$_pmax" ] && GPU_POWER="$_pmax"
        # v1.48.24：额定显存总量（188×8=1504GB）
        if [ -n "$GPU_MEM_SPEC" ]; then
            _spec_num=$(echo "$GPU_MEM_SPEC" | grep -oE "[0-9]+" | head -1)
            [ -n "$_spec_num" ] && GPU_MEM_SPEC_TOTAL=$(awk "BEGIN{printf \"%.0fGB\", ${_spec_num}*${GPU_COUNT}}" < /dev/null)
        fi
        # v1.48.24：VBIOS 用真实 VBIOS version（113-M3000100-103）；SMC 固件仅作旧采集兜底
        if [ -n "$_amd_vbios" ]; then
            _vb_n=$(printf '%s\n' "$_amd_vbios" | sed '/^$/d' | sort -u | wc -l)
            if [ "$_vb_n" -eq 1 ]; then
                GPU_VBIOS=$(printf '%s\n' "$_amd_vbios" | sort -u | head -1)
            elif [ "$_vb_n" -gt 1 ]; then
                GPU_VBIOS="⚠️ 不一致（${_vb_n} 种 VBIOS 版本）"
            fi
        fi
        GPU_PLATFORM="amd"
        # v1.48.23：AMD VBIOS/固件一致性（gpu_amd_fw.log --showfwinfo；8 卡 SMC 等固件版本一致 → PASS）
        # 用 load_manifest 定位（GPU_DIR 可能为空——load_manifest 有 fallback 推导）
        # v1.48.24：仅当上面真实 VBIOS 未取到时兜底（旧采集无 gpu_amd_full.log）
        load_manifest "${GPU_DIR}" gpu_amd_fw "gpu_amd_fw.log"
        if [ -z "$GPU_VBIOS" ] && [ -n "$gpu_amd_fw" ] && [ -f "$gpu_amd_fw" ] 2>/dev/null; then
            _fw_vers=$(grep -oE '"SMC firmware version": "[^"]*"' "$gpu_amd_fw" | sort -u)
            _fw_n=$(printf '%s\n' "$_fw_vers" | sed '/^$/d' | wc -l)
            if [ "$_fw_n" -eq 1 ]; then
                GPU_VBIOS=$(printf '%s\n' "$_fw_vers" | head -1 | cut -d'"' -f4)
            elif [ "$_fw_n" -gt 1 ]; then
                GPU_VBIOS="⚠️ 不一致（${_fw_n} 种 SMC 固件版本）"
            fi
        fi
        GPU_PCI_VENDOR="AMD"
    fi
fi

# ─── v1.68.0：AMD 路径的驱动接管数要重算 ───────────────────────────────────────
#   GPU_NVML_N 在 401 行赋值（= 当时的 GPU_COUNT），而 AMD 分支的 GPU_COUNT 要到
#   464+ 行才算出（rocm-smi 解析）→ AMD 机器上 GPU_NVML_N 恒为 0，
#   gen_acceptance「GPU 数量完整」据此判「PCI 枚举 8 张，驱动仅接管 0 张」= 误判掉卡。
#   实测 8×MI355X 六台集体误判「不合格」，而同一份报告的 GPU 段写着「驱动可用 8 / PCI 枚举 8」。
#   所有 GPU 分支结束后用最终 GPU_COUNT 重算一次即可（NVIDIA 路径值不变）。
GPU_NVML_N=${GPU_COUNT:-0}

# ─── 昇腾 Atlas 附注（v1.47.0）：npu-smi 全量日志（info/board/HCCS topo/health）已落盘 ───
# HCCS 互联与健康判定解析【待真机校准】；当前统一 CSV 为 lspci 层（名称/BDF/PCIe 链路可判）
GPU_ASCEND_NOTE=""
if [ -f "${GPU_DIR}/gpu_ascend_hccs_topo.log" ] || [ -f "${GPU_DIR}/gpu_ascend_health.log" ]; then
    GPU_ASCEND_NOTE="昇腾 Atlas 采集（npu-smi info/board/HCCS 拓扑/health 全量日志已落盘；HCCS 互联与健康判定解析待真机校准）"
fi

# ─── AMD xGMI/Infinity Fabric 互联健康（v1.68.31：从「待真机校准」升级为真实判定）───
#   两种拓扑日志格式都支持（实测两台 MI355X，8 卡全互联）：
#   · ROCm 10 `amd-smi topology --json`：每个 GPU 有 8 个 links（SELF + 7 条 XGMI），
#       link_type / link_status(ENABLED) / num_hops / bandwidth(76000-76000)
#   · ROCm 7 `rocm-smi --showtopo --json`：system 段
#       "(Topology) Link type between DRM devices i and j": "XGMI"（C(n,2)=28 对）+"Hops"=1
#   判定：有向 XGMI 链路数应 = N×(N−1)（双向）、全部 ENABLED；或无向对数 = C(N,2) 且全 XGMI、hops=1。
#   不满足 → WARN 摘要（验收侧据此出「AMD xGMI 互联」WARN），不再输出「待真机校准」占位话术。
GPU_XGMI_SUMMARY=""; GPU_XGMI_HEALTH=""
_topo_amd="${GPU_DIR}/gpu_amd_topo.log"
if [ -f "${_topo_amd}" ]; then
    _ngpu=${GPU_COUNT:-0}
    if grep -q '"link_type"' "${_topo_amd}" 2>/dev/null; then
        # amd-smi topology --json（每个 link 对象内 link_status 在 link_type 之前）
        _xstat=$(awk '
            /"link_status"/ { st=$0 }
            /"link_type"/   { if ($0 ~ /"XGMI"/) { tot++; if (st ~ /ENABLED/) en++ } }
            END { printf "%d %d", tot+0, en+0 }' "${_topo_amd}" 2>/dev/null)
        _xtot=$(printf '%s' "$_xstat" | awk '{print $1+0}')
        _xen=$(printf '%s' "$_xstat" | awk '{print $2+0}')
        _nexp=$(( _ngpu * (_ngpu - 1) ))
        if [ "${_xtot:-0}" -gt 0 ] 2>/dev/null; then
            if [ "${_xtot}" -eq "${_nexp}" ] && [ "${_xen}" -eq "${_nexp}" ] && [ "$_ngpu" -ge 2 ] 2>/dev/null; then
                GPU_XGMI_SUMMARY="xGMI/Infinity Fabric 全互联正常（${_ngpu} 卡，XGMI 链路 ${_xen}/${_xtot} 全部 ENABLED）"
                GPU_XGMI_HEALTH="ok"
            else
                GPU_XGMI_SUMMARY="⚠️ xGMI 链路异常：XGMI ${_xen}/${_xtot} ENABLED（${_ngpu} 卡期望 ${_nexp} 条双向链路）——见 gpu_amd_topo.log"
                GPU_XGMI_HEALTH="warn"
            fi
        fi
    elif grep -q 'Link type between DRM devices' "${_topo_amd}" 2>/dev/null; then
        # rocm-smi --showtopo --json（无向对）
        _xtot=$(grep -oE '"\(Topology\) Link type between DRM devices [0-9]+ and [0-9]+"' "${_topo_amd}" 2>/dev/null | wc -l | tr -d ' ')
        _xxgm=$(grep -oE '"\(Topology\) Link type between DRM devices [0-9]+ and [0-9]+"[[:space:]]*:[[:space:]]*"XGMI"' "${_topo_amd}" 2>/dev/null | wc -l | tr -d ' ')
        _nhops=$(grep -oE '"\(Topology\) Hops between DRM devices [0-9]+ and [0-9]+"' "${_topo_amd}" 2>/dev/null | wc -l | tr -d ' ')
        _xhop1=$(grep -oE '"\(Topology\) Hops between DRM devices [0-9]+ and [0-9]+"[[:space:]]*:[[:space:]]*"1"' "${_topo_amd}" 2>/dev/null | wc -l | tr -d ' ')
        _nexp=$(( _ngpu * (_ngpu - 1) / 2 ))
        if [ "${_xtot:-0}" -gt 0 ] 2>/dev/null; then
            if [ "${_xxgm}" -eq "${_xtot}" ] && [ "${_xtot}" -ge "${_nexp}" ] && [ "${_xhop1}" -eq "${_nhops}" ] && [ "$_ngpu" -ge 2 ] 2>/dev/null; then
                GPU_XGMI_SUMMARY="xGMI/Infinity Fabric 全互联正常（${_ngpu} 卡，${_xxgm}/${_xtot} 对 XGMI、hops=1）"
                GPU_XGMI_HEALTH="ok"
            else
                GPU_XGMI_SUMMARY="⚠️ xGMI 链路异常：XGMI ${_xxgm}/${_xtot} 对、hops=1 的 ${_xhop1}/${_nhops}（${_ngpu} 卡期望 ${_nexp} 对）——见 gpu_amd_topo.log"
                GPU_XGMI_HEALTH="warn"
            fi
        fi
    fi
    if [ -z "${GPU_XGMI_SUMMARY:-}" ]; then
        GPU_XGMI_SUMMARY="xGMI 拓扑日志已采集（未解析到 xGMI 互联字段，见 gpu_amd_topo.log）"
        GPU_XGMI_HEALTH="unknown"
    fi
fi

# ─── v1.68.31：AMD 显存坏页（bad-pages，语义对应 NVIDIA 的退役行，不是 RAS 计数）───
#   amd-smi bad-pages：retired（已退役）/ pending（待退役）/ un_res（不可回收）三态，正常 = "No bad pages found."
#   只读原始 JSON（gpu_amd_badpages.log）；有非空项 → WARN（与 NVIDIA 退役行同属"曾发生并已遮蔽/待处理"类）
GPU_BADPAGES_SUMMARY=""; GPU_BADPAGES_HEALTH=""
_bp_amd="${GPU_DIR}/gpu_amd_badpages.log"
if [ -f "${_bp_amd}" ]; then
    if grep -q '"retired"' "${_bp_amd}" 2>/dev/null; then
        _bp_tot=$(grep -oE '"(retired|pending|un_res)"[[:space:]]*:' "${_bp_amd}" 2>/dev/null | wc -l | tr -d ' ')
        _bp_ok=$(grep -oE '"(retired|pending|un_res)"[[:space:]]*:[[:space:]]*"No bad pages found\."' "${_bp_amd}" 2>/dev/null | wc -l | tr -d ' ')
        if [ "${_bp_tot:-0}" -gt 0 ] 2>/dev/null; then
            if [ "${_bp_ok}" -eq "${_bp_tot}" ]; then
                GPU_BADPAGES_SUMMARY="0（retired / pending / un-res 均无）"
                GPU_BADPAGES_HEALTH="ok"
            else
                GPU_BADPAGES_SUMMARY="⚠️ 检出坏页（retired/pending/un-res 非空，共 ${_bp_tot} 项中 ${_bp_ok} 项为空）——见 gpu_amd_badpages.log"
                GPU_BADPAGES_HEALTH="warn"
            fi
        fi
    elif grep -qiE 'No bad pages found|RETIRED:|PENDING:|UN_RES:' "${_bp_amd}" 2>/dev/null; then
        _bp_tot=$(grep -ciE '^(RETIRED|PENDING|UN_RES):' "${_bp_amd}" 2>/dev/null || true)
        _bp_ok=$(grep -ciE '^(RETIRED|PENDING|UN_RES):[[:space:]]*No bad pages found' "${_bp_amd}" 2>/dev/null || true)
        if [ "${_bp_tot:-0}" -gt 0 ] 2>/dev/null; then
            if [ "${_bp_ok}" -eq "${_bp_tot}" ]; then
                GPU_BADPAGES_SUMMARY="0（retired / pending / un-res 均无）"
                GPU_BADPAGES_HEALTH="ok"
            else
                GPU_BADPAGES_SUMMARY="⚠️ 检出坏页（retired/pending/un-res 非空）——见 gpu_amd_badpages.log"
                GPU_BADPAGES_HEALTH="warn"
            fi
        fi
    else
        GPU_BADPAGES_SUMMARY="坏页日志已采集（未解析到 retired/pending/un-res 字段）"
        GPU_BADPAGES_HEALTH="unknown"
    fi
fi
# 坏页会让 AMD 的 GPU ECC 判定至少 WARN（PASS 时升级；FAIL 保持不变）
if [ "${GPU_BADPAGES_HEALTH:-}" = "warn" ] && [ "${GPU_ECC_AMD_RAS:-0}" = "1" ] && [ "${GPU_ECC_VERDICT:-}" = "PASS" ]; then
    GPU_ECC_VERDICT="WARN"
fi

# ─── v1.68.32：AMD GPU 模组（OAM 卡）板级 FRU —— amd-smi static board 段 ───
#   board.product_serial = 该 OAM 卡序列号（= GPU 明细的 SN）；
#   board.model_number / fru_id / product_name 是板号与 FRU 标识（如板号 102-G3623xx-0C）。
#   说明：AMD OAM 平台**没有 HMC**（HMC 是 NVIDIA HGX 的管理控制器）；GPU 底板（UBB）FRU
#   在 ASRockRack 8U8M-TURIN2 等平台带内未暴露（IPMI FRU 只有 Builtin ID 0，amd-smi 无此项）；
#   v1.68.33 起由 BMC Redfish `Chassis/UBB` 读取（报告端 AMD 模组段给出 UBB 型号/SN/PN）。
AMD_BOARD_ROWS=""
_amd_ns_log="${GPU_DIR}/gpu_amd_new_schema.log"
if [ "${GPU_PLATFORM:-}" = "amd" ] && [ -f "${_amd_ns_log}" ]; then
    AMD_BOARD_ROWS=$(awk '
        /^# --- amd-smi metric/ { exit }
        /"gpu"[ 	]*:[ 	]*[0-9]+/ {
            v=$0; sub(/.*"gpu"[ 	]*:[ 	]*/, "", v); sub(/[^0-9].*/, "", v); g=v+0
            if (g > mx) mx = g
        }
        /"board"[ 	]*:[ 	]*\{/ { inb=1; next }
        inb && /^[ 	]*\},?[ 	]*$/ { inb=0 }
        inb {
            k=$0; sub(/^[ 	]*"/, "", k); sub(/".*/, "", k)
            if (k == "product_name" || k == "model_number" || k == "fru_id" || k == "product_serial") {
                v=$0; sub(/^[ 	]*"[^"]*"[ 	]*:[ 	]*"/, "", v); sub(/".*/, "", v)
                if (k == "product_name")   pn[g] = v
                if (k == "model_number")   mn[g] = v
                if (k == "fru_id")         fi[g] = v
                if (k == "product_serial") sn[g] = v
            }
        }
        END {
            if (mx < 0) exit 1
            for (i = 0; i <= mx; i++)
                if ((i in sn) || (i in mn) || (i in fi))
                    printf "%d|%s|%s|%s|%s\n", i, pn[i], mn[i], fi[i], sn[i]
        }' "${_amd_ns_log}" 2>/dev/null)
fi

# ─── v1.68.26：AMD Instinct 验收指南基础健康检查（Kernel Boot Arguments / Driver Errors）───
#   来源：AMD Instinct Customer Acceptance Guide — Basic system health checks
#     · 内核启动参数要求 pci=realloc=off pci=bfsort iommu=pt numa_balancing=disable
#       modprobe.blacklist=amdgpu（Intel 主机另加 intel_iommu=on）
#     · dmesg/journalctl -p err 不得有 amdgpu 驱动错误
#   已知良性：ROCm 10 驱动启动打印 `amdgpu ... RAS early init service failure! ret:-95`
#     （ret:-95 = EOPNOTSUPP，平台未提供该 RAS 服务；实测同一批 ROCm 10 8 卡全有、ROCm 7 无，
#      amd-smi RAS 计数正常 → 不计错误）
AMD_BOOT_CHK=0; AMD_BOOT_MISSING=""; AMD_BOOT_OPT_MISSING=""
AMD_DRV_ERR=0; AMD_DRV_ERR_BENIGN=0; AMD_DRV_ERR_SRC=0; AMD_DRV_ERR_FIRST=""
AMD_DRV_ERR_BENIGN_RAS=0; AMD_DRV_ERR_BENIGN_THROTTLE=0
_osd_amd="${OS_DIR:-${OUT}/os}"
if [ "${GPU_PLATFORM:-}" = "amd" ]; then
    if [ -f "${_osd_amd}/cmdline.log" ]; then
        _amd_cmd=$(grep -v '^#' "${_osd_amd}/cmdline.log" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
        if [ -n "${_amd_cmd:-}" ]; then
            AMD_BOOT_CHK=1
            # AMD Instinct 验收指南（Kernel Parameters）分两级：
            #   必需：pci=realloc=off / pci=bfsort / iommu=pt（Intel 主机另加 intel_iommu=on）
            #   可选：numa_balancing=disable / modprobe.blacklist=amdgpu（后者需开机后手动 modprobe amdgpu）
            _reqs="pci=realloc=off pci=bfsort iommu=pt"
            case "${CPU_MODEL:-}" in *Intel*) _reqs="${_reqs} intel_iommu=on" ;; esac
            for _rq in ${_reqs}; do
                case " ${_amd_cmd} " in *" ${_rq} "*) : ;; *) AMD_BOOT_MISSING="${AMD_BOOT_MISSING}${AMD_BOOT_MISSING:+ / }${_rq}" ;; esac
            done
            for _rq in numa_balancing=disable modprobe.blacklist=amdgpu; do
                case " ${_amd_cmd} " in *" ${_rq} "*) : ;; *) AMD_BOOT_OPT_MISSING="${AMD_BOOT_OPT_MISSING}${AMD_BOOT_OPT_MISSING:+ / }${_rq}" ;; esac
            done
        fi
    fi
    for _ef in "${_osd_amd}/dmesg_amd.log" "${_osd_amd}/journal_amd_err.log"; do
        [ -f "$_ef" ] || continue
        AMD_DRV_ERR_SRC=1
        _ef_body=$(grep -vE '^#|^$' "$_ef" 2>/dev/null)
        [ -z "${_ef_body:-}" ] && continue
        # v1.68.40：`amdgpu: WARN: GPU is throttled, expect performance decrease. SOC.`
        #   是负载/功耗管理下的性能降频提示，不是驱动故障（实测 8×MI355X 跑 rvs 时
        #   load 19+、功耗 ~1kW/卡、温度 49~64°C 出现 4 条；空载机器 0 条，ECC/坏页全 0）。
        #   旧实现把它算「amdgpu 驱动错误」→ 验收 WARN + 建议重装驱动，属误判。按良性提示单独计数。
        _ef_ras=$(printf '%s\n' "$_ef_body" | grep -ciE 'RAS early init service failure!.*ret:-95' 2>/dev/null || true)
        _ef_thr=$(printf '%s\n' "$_ef_body" | grep -ciE 'WARN: GPU is throttled' 2>/dev/null || true)
        AMD_DRV_ERR_BENIGN_RAS=$(( ${AMD_DRV_ERR_BENIGN_RAS:-0} + ${_ef_ras:-0} ))
        AMD_DRV_ERR_BENIGN_THROTTLE=$(( ${AMD_DRV_ERR_BENIGN_THROTTLE:-0} + ${_ef_thr:-0} ))
        AMD_DRV_ERR_BENIGN=$(( ${AMD_DRV_ERR_BENIGN:-0} + ${_ef_ras:-0} + ${_ef_thr:-0} ))
        _ef_err=$(printf '%s\n' "$_ef_body" | grep -viE 'RAS early init service failure!.*ret:-95|WARN: GPU is throttled' | grep -c . 2>/dev/null || true)
        if [ "${_ef_err:-0}" -gt 0 ] 2>/dev/null; then
            AMD_DRV_ERR=$(( ${AMD_DRV_ERR:-0} + _ef_err ))
            [ -z "${AMD_DRV_ERR_FIRST:-}" ] && AMD_DRV_ERR_FIRST=$(printf '%s\n' "$_ef_body" | grep -viE 'RAS early init service failure!.*ret:-95|WARN: GPU is throttled' | head -1 | tr '|' '/' | head -c 140)
        fi
    done
fi

# ─── GPU XID 错误历史（v1.48.90）───
# XID 是 NVIDIA 官方 GPU 故障码，是「这块卡曾经出过事」最直接的证据：
#   79 = GPU 从总线上掉下去（掉卡）、48 = ECC 双 bit 不可纠正、13/31 = 显存/指令异常、
#   62 = 显存页退役、74 = NVLink 错误。这类结论**无法**从 SMART/ECC 当前计数推断出来。
# 来源优先级：journal_xid.log（持久化，跨重启）→ journal_kernel_hw.log → dmesg（仅本次开机）。
#   重启会清空 dmesg，若只依赖 dmesg，则「机器曾经掉过卡」在重启后彻底查不到——
#   这正是本次补 journalctl 采集的原因。
GPU_XID=""; GPU_XID_COUNT=0; GPU_XID_SRC=""
# v1.54.40：拆出三个口径——「XID 码种类 / 涉及卡数 / 记录条数」。
#   原实现只有一个 GPU_XID_COUNT（= 去重后的**行数**），文案却写「检出 N 类 XID 错误」：
#   实测一台 B200（8 卡）报 152 条、全部是 XID 149、只因每卡 payload 不同被去重成 8 行，
#   于是被渲染成「8 类错误」——读者会以为有 8 种不同故障码，判断方向完全走偏。
GPU_XID_CODES=""; GPU_XID_DEVS=0; GPU_XID_TOTAL=0
_os_dir="${OS_DIR:-${OUT}/os}"
for _cand in "${_os_dir}/journal_xid.log" "${_os_dir}/journal_kernel_hw.log" \
             "${_os_dir}/dmesg_nvidia.log" "${_os_dir}/dmesg_hardware.log"; do
    [ -f "$_cand" ] && [ -s "$_cand" ] || continue
    # v1.48.95：**必须排除 `^#` 开头的日志头行**。HwScope 每个日志文件头部写入
    #   `# Command : ... | grep -iE 'Xid|NVRM' | tail -200` —— 这行**本身就含 "Xid" 字样**，
    #   不排除就会匹配到自己的采集命令行，凭空报出「检出 GPU XID 错误」。
    #   实测 B300（B300-sample-a）：journal_xid.log 仅 1 条内容（驱动加载 `NVRM: loading ...`），
    #   却因命令头自匹配被判 WARN，客户看到误以为显卡有故障历史。
    #   同理排除后仍要收紧模式：只认真正的 XID 记录格式（`Xid (PCI:` / `NVRM: Xid`）。
    _hit=$(grep -vE "^#" "$_cand" 2>/dev/null | grep -icE "Xid *\(PCI|NVRM: *Xid")
    if [ "${_hit:-0}" -gt 0 ]; then
        GPU_XID_SRC="$(basename "$_cand")"
        _xid_raw=$(grep -vE "^#" "$_cand" 2>/dev/null | grep -iE "Xid *\(PCI|NVRM: *Xid")
        GPU_XID_TOTAL=$(printf '%s\n' "$_xid_raw" | grep -c .)
        # XID 码种类（形如 `Xid (PCI:0000:17:00): 149,` 取 149；兼容无 PCI 的旧格式取首个数字段）
        GPU_XID_CODES=$(printf '%s\n' "$_xid_raw" \
            | grep -oE 'Xid *\(PCI:[0-9a-fA-F:.]+ *\) *: *[0-9]+' \
            | grep -oE '[0-9]+$' | sort -n -u | paste -sd ',' -)
        [ -z "$GPU_XID_CODES" ] && GPU_XID_CODES=$(printf '%s\n' "$_xid_raw" | grep -oE 'Xid[^0-9]*[0-9]+' | grep -oE '[0-9]+' | sort -n -u | paste -sd ',' -)
        # 涉及卡数（按 BDF 去重；无 BDF 的记录按 1 计）
        GPU_XID_DEVS=$(printf '%s\n' "$_xid_raw" | grep -oE 'PCI:[0-9a-fA-F:.]+' | sort -u | grep -c .)
        [ "${GPU_XID_DEVS:-0}" -eq 0 ] && [ "${GPU_XID_TOTAL:-0}" -gt 0 ] && GPU_XID_DEVS=1
        GPU_XID=$(printf '%s\n' "$_xid_raw" \
            | sed -E 's/^\[[^]]*\] +//; s/^.*(NVRM: *Xid)/\1/' \
            | sed 's/[[:space:]]\+$//' | sort -u | head -12)
        GPU_XID_COUNT=$(printf '%s\n' "$GPU_XID" | grep -c .)
        break
    fi
done

# ─── v1.53.41：GPU **模组在场状态**（present / absent / unknown）───
# v1.54.45：采集端（04_gpu.sh）在跳过 GPU 模块时会写 gpu_module_state.txt（state/reason），
#   报告端优先采用它——采集端掌握 PLATFORM 与 PCI 枚举的一手判据，比报告端从日志反推更准；
#   文件缺失（旧采集）时才走下面的日志推断，保持向后兼容。
_statef="${GPU_DIR}/gpu_module_state.txt"
_STATE_FROM_FILE=""; _REASON_FROM_FILE=""
if [ -f "$_statef" ]; then
    _cs=$(grep -m1 '^state=' "$_statef" 2>/dev/null | cut -d= -f2-)
    _cr=$(grep -m1 '^reason=' "$_statef" 2>/dev/null | cut -d= -f2-)
    case "$_cs" in
        present|absent|unknown) _STATE_FROM_FILE="$_cs" ;;
    esac
    [ -n "$_cr" ] && _REASON_FROM_FILE="$_cr"
fi
# 起因（实测）：一台 8×MI300X 底座在**开机 13 秒**被采集——amdgpu 未加载、lspci 无加速卡，
#   GPU 模块 SKIP；旧逻辑直接断言「无本地 GPU（机头形态）」，验收把 4 个 GPU 项按
#   「平台固有 N/A」折叠（不计数据不足），于是报告看起来像「这台本来就没装模组」。
#   但 OS 侧「没读到 GPU」**不能**证明「没装模组」——可能未上电、未枚举、驱动未加载、采集过早。
# 判据（宁可判未知，不可替客户下结论）：
#   present : 读到 GPU
#   unknown : PCI 有加速卡但管理工具无数据（驱动异常/工具缺失）
#   absent  : 其余（PCI 无加速卡）——按机头形态处理
# v1.58.1：**不再用 uptime 判"采集过早"**——PCI 枚举在 BIOS POST 阶段已完成，
#   系统已跑到 2 分钟时 PCI 上有什么就是有什么；实测三台同型号 AMD 机头
#   state 全是 absent，只有开机 2 分钟那台因 uptime 阈值多出一项 WARN，
#   同批报告平白产生差异（用户口径：没必要）。
GPU_MODULE_STATE="present"; GPU_MODULE_REASON=""
if [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
    if [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
        GPU_MODULE_STATE="unknown"
        GPU_MODULE_REASON="PCI 上存在 ${GPU_PCI_PRESENT} 张加速卡（${GPU_PCI_VENDOR:-未知厂商}），但管理工具无数据（驱动未安装或异常）"
    else
        GPU_MODULE_STATE="absent"
        GPU_MODULE_REASON="开机正常且 PCI 未枚举到加速卡"
    fi
fi
# 采集端落盘的判定优先（04_gpu.sh v1.54.45 起写 gpu_module_state.txt，掌握 PLATFORM 一手判据）
if [ -n "${_STATE_FROM_FILE:-}" ]; then
    GPU_MODULE_STATE="$_STATE_FROM_FILE"
    [ -n "${_REASON_FROM_FILE:-}" ] && GPU_MODULE_REASON="$_REASON_FROM_FILE"
fi
# ─── v1.54.25：GPU 功耗上限被改检测（Current ≠ Default）────────────────────
#   实测 B200 交付批次两台：8 张卡里 3 张被设成 800W，默认/最大都是 1000W，而报告只写
#   「功耗(检测/额定) 248W/1000W」——表面完全看不出上限被改过，客户会当成正常，满载才发现
#   这 3 张只有 80% 功耗预算（掉频、8 卡算力不均）。
#   解析要点：nvidia-smi -q 的取值行是「字段名 : 值 单位」，$NF 是单位 "W"，必须按冒号右取。
load_manifest "${GPU_DIR}" gpu_full "gpu_full.log"
GPU_PL_MISMATCH=""; GPU_PL_DEFAULT=""
if [ -f "${gpu_full}" ]; then
    GPU_PL_MISMATCH=$(awk '
        function val(   s) { s=$0; sub(/.*:[ \t]*/, "", s); sub(/[ \t]+$/, "", s); return s }
        /^GPU [0-9A-Fa-f]+:/   { gi++ ; cur="" ; def="" ; next }
        /^[ ]+Serial Number/  { sn=val() }
        /Current Power Limit/ { cur=val()+0 }
        /Default Power Limit/ {
            def=val()+0
            if (cur > 0 && def > 0 && cur != def) {
                # v1.54.28：不再逐卡带 SN（8 张卡被改时串成 180+ 字，把表格撑爆）；
                #   按限值归组 -> 「GPU0/1/4 -> 800W（默认 1000W）」，SN 在 GPU 明细表里查
                k = sprintf("%.0f", cur)
                if (!(k in seen)) { seen[k]=1; order[++nk]=k }
                cards[k] = (cards[k] == "" ? gi-1 : cards[k] "/" gi-1)
                defs[k] = def
            }
        }
        END {
            for (i = 1; i <= nk; i++) {
                k = order[i]
                printf "%sGPU%s → %sW（默认 %.0fW）", (out ? "；" : ""), cards[k], k, defs[k]
                out = 1
            }
        }' "${gpu_full}")
    GPU_PL_DEFAULT=$(awk '
        function val(   s) { s=$0; sub(/.*:[ \t]*/, "", s); sub(/[ \t]+$/, "", s); return s }
        /Default Power Limit/ { d=val()+0; if (d>0) { printf "%.0f", d; exit } }' "${gpu_full}")
fi

# ─── v1.54.37：旧采集的平台标识纠偏（GPU 机头被写成 none / PCIe）──────────────
#   场景（实测样本：旧版本 v1.26.53 采集，summary 写 x86_64_none）：机器有 PEX890xx ×68 的
#   Fabric 底座、本地 GPU 为 0，而报告端 classify_machine 按日志判成「GPU 机头」——同一份
#   报告里「平台: x86_64_None」与「验收口径: GPU 机头」自相矛盾。
#   以日志证据为准纠偏：GPU 数为 0 且 lspci 出现 PEX89/PEX97/Switchtec → 判为 head。
#   仅 GPU_COUNT=0 时生效，SXM 一体化主机（主板也带 PEX89 但有 GPU）不受影响。
if [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
    case "${PLATFORM:-}" in
        *_none|*_PCIe)
            if [ -f "${OUT}/pcie/lspci_all.log" ] && \
               grep -qiE 'PEX89|PEX97|Switchtec' "${OUT}/pcie/lspci_all.log" 2>/dev/null; then
                PLATFORM="${PLATFORM%_*}_head"
                PLATFORM_CORRECTED="采集版本较早，平台标识按 PCIe 日志（Fabric 交换机）判定"
                if command -v platform_refresh_labels >/dev/null 2>&1; then
                    platform_refresh_labels
                fi
            fi
            ;;
    esac
fi
