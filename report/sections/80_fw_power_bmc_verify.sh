#!/bin/bash
# =============================================================================
# HwScope - 变量解析：固件合规 + 能耗 + BMC 存在性 + OS-BMC 一致性
# report/sections/80_fw_power_bmc_verify.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
# ─── 固件合规（15_firmware 模块输出；无数据段隐藏） ───
FW_DIR="${OUT}/firmware"
load_manifest "${FW_DIR}" fw_compliance "fw_compliance.csv"
FW_COMPLIANCE_DETAILS=""; FW_SUMMARY=""
if [ -f "${fw_compliance}" ]; then
    FW_COMPLIANCE_DETAILS=$(grep -v "^#" "${fw_compliance}" 2>/dev/null | grep -v "^$" | grep -v "^summary:" | awk -F'|' '{
        for(i=1;i<=6;i++){gsub(/^ +| +$/,"",$i)}
        if($1!="" && $1!="component") printf "%s|%s|%s|%s|%s|%s\n", $1,$2,$3,$4,$5,$6
    }')
    FW_SUMMARY=$(grep "^summary:" "${fw_compliance}" 2>/dev/null | sed 's/^summary:[[:space:]]*//')
fi
# v1.48.25：固件合规"功能启用"判定——fw_required.txt 有真实基线（判定含 合规/落后/较新）才有展示意义；
# 默认全注释基线 → 全"未知"行 → 报告固件合规段隐藏（避免每份报告带"无基线"噪音），录入基线后自动显示
# v1.53.39：**旧采集数据**的过滤（v1.53.38 及更早产出的 fw_compliance.csv 含误报行）
#   ① NVSWITCH 行在非 NVIDIA 平台一律丢弃——旧实现把 `nvswitch-audit --help` 的**工具版本**
#      记成 NVSwitch 固件，AMD 整机会凭空出现「NVSwitch 615.71.09」。
#   ② STORAGE 行若是 USB 盘（现场 U 盘，非交付数据盘）丢弃。
#   ③ NIC 行若是 USB 网卡（BDF 为接口路径）丢弃。
if [ -n "${FW_COMPLIANCE_DETAILS:-}" ]; then
    _fw_usb_devs=$(grep -vE "^#|^$" "${OUT}/storage/block_devices_all.log" 2>/dev/null \
        | awk '{u=0; for(i=2;i<=NF;i++) if($i=="usb") u=1; if(u) print $1}' | tr '\n' '|' | sed 's/|$//')
    FW_COMPLIANCE_DETAILS=$(printf '%s\n' "$FW_COMPLIANCE_DETAILS" | while IFS='|' read -r fc fd fcur fbase fst fnote; do
        [ -z "$fc" ] && continue
        # v1.54.14：**不要用「内层 case … esac ;;」写法**。
        #   实测 bash 5.1.16（Ubuntu 22.04 / DGX A100）在 `$( … | while … done )` 里遇到
        #   `case … in …) continue ;; esac ;;` 会报 `syntax error near unexpected token ';;'`，
        #   而 bash 5.2（本机 WSL）解析正常 —— 于是整份 80 段（固件合规/能耗台账/BMC 校验/压测归档）
        #   在这类机器上**静默全部缺失**，本地回归完全看不出来。改用 if/elif 后两版本一致。
        if [ "$fc" = "NVSWITCH" ]; then
            case "${GPU_PLATFORM:-none}" in nvidia|mixed) : ;; *) continue ;; esac
        elif [ "$fc" = "STORAGE" ]; then
            case "|${_fw_usb_devs}|" in *"|${fd}|"*) continue ;; esac
        elif [ "$fc" = "NIC" ]; then
            # 设备名里带接口路径（4-1.4:1.0 之类）的是 USB 网卡
            printf '%s' "$fd" | grep -qE '^[0-9]+-[0-9.]+:' && continue
        fi
        printf '%s|%s|%s|%s|%s|%s\n' "$fc" "$fd" "$fcur" "$fbase" "$fst" "$fnote"
    done)
    [ -z "$FW_COMPLIANCE_DETAILS" ] && FW_COMPLIANCE_DETAILS=""
fi

FW_COMPLIANCE_ACTIVE=0
if [ -n "$FW_COMPLIANCE_DETAILS" ]; then
    if printf '%s\n' "$FW_COMPLIANCE_DETAILS" | grep -qE "\|(合规|落后|较新)\|"; then
        FW_COMPLIANCE_ACTIVE=1
    fi
fi

# ─── v1.53.38：固件清单**报告端兜底**（旧采集 / 15_firmware 无产出时）───
# 背景：15_firmware 的清单与合规 csv 是**采集时**生成的；旧采集（或 v1.53.34~37 那版
#   续行符 bug 期间）firmware/ 里没有 fw_compliance.csv 行，报告固件段整段消失——
#   客户以为没采，其实 BIOS/GPU/网卡/硬盘固件数据都在别的日志里。
#   此处用**已有日志**汇总一份最小清单（BIOS / GPU VBIOS / 网卡 / 硬盘），全部标「未知（无基线）」，
#   并在说明里注明来源是报告端兜底，提示重采可拿到完整清单（含 BMC / NVSwitch / 微码）。
if [ -z "$FW_COMPLIANCE_DETAILS" ]; then
    _fw_fb=""
    # BIOS
    _fw_bios=$(grep -iE "^[[:space:]]*Version:" "${OUT}/motherboard/dmidecode_bios.log" 2>/dev/null | head -1 | cut -d: -f2- | xargs)
    [ -n "$_fw_bios" ] && _fw_fb="${_fw_fb}BIOS|主板 BIOS|${_fw_bios}|—|未知|无基线（报告端兜底汇总）"$'\n'
    # GPU VBIOS
    if [ -f "${OUT}/gpu/gpu_amd_full.log" ]; then
        for _fw_v in $(grep -oE '"VBIOS version":[[:space:]]*"[^"]*"' "${OUT}/gpu/gpu_amd_full.log" 2>/dev/null | cut -d'"' -f4 | sort -u); do
            _fw_fb="${_fw_fb}GPU_VBIOS|AMD GPU（rocm-smi）|${_fw_v}|—|未知|无基线（报告端兜底汇总）"$'\n'
        done
    fi
    # 网卡（nic_inventory.csv 固件列）
    if [ -f "${OUT}/network/nic_inventory.csv" ]; then
        _fw_nic=$(grep -v "^#" "${OUT}/network/nic_inventory.csv" 2>/dev/null | awk -F'|' '!seen[$5"|"$6]++' \
            | while IFS='|' read -r _d _b _m _s _pn _fw _r; do
                  _pn=$(printf '%s' "$_pn" | xargs); _fw=$(printf '%s' "$_fw" | xargs)
                  [ -z "$_fw" ] || [ "$_fw" = "N/A" ] && continue
                  # USB 网卡（BDF 是接口路径）不进固件表
                  printf '%s' "$_b" | grep -qE '^([0-9a-fA-F]{4}:)?[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-7]$' || continue
                  case "$_pn" in ""|"N/A") _pn="$_d" ;; esac
                  printf '%s|%s|%s|—|未知|无基线（报告端兜底汇总）\n' "NIC" "$_pn" "$_fw"
              done)
        [ -n "$_fw_nic" ] && _fw_fb="${_fw_fb}${_fw_nic}"$'\n'
    fi
    # 硬盘
    _fw_usb=$(grep -vE "^#|^$" "${OUT}/storage/block_devices_all.log" 2>/dev/null \
        | awk '{u=0; for(i=2;i<=NF;i++) if($i=="usb") u=1; if(u) print $1}' | tr '\n' ' ')
    for _fw_sf in "${OUT}/storage"/smart_*.log "${OUT}/storage"/nvme_*_health.log; do
        [ -f "$_fw_sf" ] || continue
        _fw_dev=$(basename "$_fw_sf" | sed 's/^smart_//; s/_health\.log$//; s/\.log$//')
        case " ${_fw_usb} " in *" ${_fw_dev} "*) continue ;; esac
        _fw_sv=$(grep -m1 -E "^Firmware Version|^Firmware Revision" "$_fw_sf" 2>/dev/null | cut -d: -f2- | xargs)
        [ -n "$_fw_sv" ] && _fw_fb="${_fw_fb}STORAGE|${_fw_dev}|${_fw_sv}|—|未知|无基线（报告端兜底汇总）"$'\n'
    done
    FW_COMPLIANCE_DETAILS=$(printf '%s' "$_fw_fb" | grep -v "^$")
    FW_SUMMARY="报告端兜底汇总（旧采集缺 firmware/fw_compliance.csv）：共 $(printf '%s\n' "$FW_COMPLIANCE_DETAILS" | grep -c .) 项，重建采集可获得 BMC/NVSwitch/GPU 微码等完整清单"
fi

# ─── 能耗台账（16_power 模块输出；无数据段隐藏） ───
PWR_DIR="${OUT}/power"
load_manifest "${PWR_DIR}" energy_inventory "energy_inventory.csv"
load_manifest "${PWR_DIR}" power_energy "power_energy.log"
PWR_CUR=""; PWR_MIN=""; PWR_MAX=""; PWR_AVG=""; PWR_ENERGY=""; PWR_ENERGY_SRC=""
if [ -f "${energy_inventory}" ]; then
    while IFS='|' read -r _pm _pv _pu _ps; do
        case "$_pm" in
            current_power)      PWR_CUR="${_pv} ${_pu}" ;;
            power_min)          PWR_MIN="${_pv} ${_pu}" ;;
            power_max)          PWR_MAX="${_pv} ${_pu}" ;;
            power_avg)          PWR_AVG="${_pv} ${_pu}" ;;
            cumulative_energy)  PWR_ENERGY="${_pv} ${_pu}"; PWR_ENERGY_SRC="$_ps" ;;
        esac
    done < <(grep -v "^#" "${energy_inventory}" 2>/dev/null | grep -v "^metric|")
fi
PWR_NOTE=""
[ -f "${power_energy}" ] && PWR_NOTE=$(grep -m1 -E "累计能耗 [0-9]|BMC 未暴露累计能耗|无能耗/功耗数据" "${power_energy}" 2>/dev/null | sed 's/^[[:space:]]*//')

# ─── BMC 存在性检测（无 BMC 平台处理：IPMI 日志全为错误输出 = 机器无 BMC，
#      交叉校验与验收按"平台固有形态"判 N/A 不计入数据不足，避免误判 WARN） ───
# v1.52.1 修复：原 `BMC_PRESENT=0` 无条件重置 40 段（40_network_bmc.sh :312-317）基于
#   ipmi_*.log 的判定——40 判 1（ipmi 日志有有效数据）而本段三条判据（fru_summary/mc/redfish）
#   恰好都不命中时会被覆盖回 0，验收项误判"无 BMC"。改为**只升不降**：
#   保留 40 的判定结果，本段三条判据作为补充证据源（redfish/mc 更丰富）仅做 0→1 升级。
BMC_PRESENT="${BMC_PRESENT:-0}"
if [ -f "${ipmi_fru_summary}" ] \
    && grep -qiE "Product (Name|Manufacturer|Serial)|Board Mfg|Chassis Serial" "${ipmi_fru_summary}" 2>/dev/null \
    && ! grep -qiE "Could not open|Unable to establish|No such (file|device)|Get Device ID command failed|command failed" "${ipmi_fru_summary}" 2>/dev/null; then
    BMC_PRESENT=1
fi
if [ "$BMC_PRESENT" -eq 0 ] && [ -f "${ipmi_mc}" ] && grep -qi "Firmware Revision" "${ipmi_mc}" 2>/dev/null; then
    BMC_PRESENT=1
fi
if [ "$BMC_PRESENT" -eq 0 ] && [ -f "${redfish_system}" ] && grep -qE '"BiosVersion"|"TotalSystemMemoryGiB"|"ProcessorSummary"' "${redfish_system}" 2>/dev/null; then
    BMC_PRESENT=1
fi

# ─── BMC 数据一致性校验（OS 层 vs BMC 层；零新采集，只读既有日志） ───
# 对比项：整机 SN（dmidecode vs IPMI FRU）、BIOS（dmidecode vs Redfish BiosVersion）、
# 内存容量（OS MemTotal vs Redfish TotalSystemMemoryGiB）、CPU 型号（lscpu vs Redfish ProcessorSummary）
# 判定：一致 ✓ / 不一致 ⚠️（潜在刷 SN/换件/固件不匹配风险）/ 单侧无数据（信息项，不判错）
# 注意：默认关闭（--bmc-verify 开启）——对比项与单侧数据判定仍在完善，避免旧采集数据带噪音 WARN
redfish_val() {   # Redfish JSON 字符串字段
    grep -m1 -oE "\"${1}\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "${redfish_system}" 2>/dev/null | head -1 | sed 's/.*:[[:space:]]*"\(.*\)"/\1/'
}
redfish_num() {   # Redfish JSON 数值字段
    grep -m1 -oE "\"${1}\"[[:space:]]*:[[:space:]]*[0-9.]+" "${redfish_system}" 2>/dev/null | head -1 | grep -oE "[0-9.]+" | head -1
}
BMC_CONSISTENCY=""
if [ "$BMC_VERIFY" -eq 1 ] && [ "$BMC_PRESENT" -eq 1 ]; then
    _os_v=""; _bmc_v=""; _res=""   # 主流程禁止 local（bash 报 local: can only be used in a function）
    consistency_verdict() {   # $1=OS侧 $2=BMC侧 $3=num(数值容差比较)
        local ov="$1" bv="$2" on bn
        if [ -z "$ov" ] || [ "$ov" = "N/A" ] || [ -z "$bv" ] || [ "$bv" = "N/A" ]; then
            if [ -z "$ov" ] || [ "$ov" = "N/A" ]; then echo "仅BMC侧数据"; else echo "仅OS侧数据"; fi
            return
        fi
        if [ "$3" = "num" ]; then
            on=$(echo "$ov" | grep -oE "[0-9.]+" | head -1); bn=$(echo "$bv" | grep -oE "[0-9.]+" | head -1)
            if [ -z "$on" ] || [ -z "$bn" ]; then echo "无法比较"; return; fi
            if awk -v a="$on" -v b="$bn" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(d<=1)}' < /dev/null; then echo "✓ 一致"; else echo "⚠️ 不一致"; fi
        else
            if [ "$ov" = "$bv" ]; then echo "✓ 一致"; else echo "⚠️ 不一致"; fi
        fi
    }
    # 1. 整机 SN（OS dmidecode system vs BMC IPMI FRU Product Serial）
    # 注意：fru_summary 头部 # Command 注释含 grep 模式文本（"Product Serial"），必须排除注释行再匹配数据行
    _os_v="${MB_SN:-N/A}"; _bmc_v=$(grep -v "^#" "${ipmi_fru_summary}" 2>/dev/null | grep -m1 "Product Serial" | cut -d: -f2- | xargs); [ -z "$_bmc_v" ] && _bmc_v="N/A"
    _res=$(consistency_verdict "$_os_v" "$_bmc_v" ""); BMC_CONSISTENCY="${BMC_CONSISTENCY}整机SN|${_os_v}|${_bmc_v}|${_res}"$'\n'
    # 2. BIOS 版本（OS dmidecode vs Redfish BiosVersion）
    _os_v="${BIOS_VERSION:-N/A}"; _bmc_v=$(redfish_val "BiosVersion"); [ -z "$_bmc_v" ] && _bmc_v="N/A"
    _res=$(consistency_verdict "$_os_v" "$_bmc_v" ""); BMC_CONSISTENCY="${BMC_CONSISTENCY}BIOS版本|${_os_v}|${_bmc_v}|${_res}"$'\n'
    # 3. 内存容量（OS MemTotal GiB vs Redfish TotalSystemMemoryGiB，±1 GiB 容差）
    _os_v="${MEM_TOTAL:-N/A}"; _bmc_v=$(redfish_num "TotalSystemMemoryGiB"); [ -n "$_bmc_v" ] && _bmc_v="${_bmc_v} GiB"; [ -z "$_bmc_v" ] && _bmc_v="N/A"
    _res=$(consistency_verdict "$_os_v" "$_bmc_v" "num"); BMC_CONSISTENCY="${BMC_CONSISTENCY}内存容量|${_os_v}|${_bmc_v}|${_res}"$'\n'
    # 4. CPU 型号（OS lscpu vs Redfish ProcessorSummary.Model）
    _os_v="${CPU_MODEL:-N/A}"; _bmc_v=$(redfish_val "Model"); [ -z "$_bmc_v" ] && _bmc_v="N/A"
    _res=$(consistency_verdict "$_os_v" "$_bmc_v" ""); BMC_CONSISTENCY="${BMC_CONSISTENCY}CPU型号|${_os_v}|${_bmc_v}|${_res}"$'\n'
    BMC_CONSISTENCY=$(printf '%b' "$BMC_CONSISTENCY")
fi


# ─── v1.64.0：深度固件（GPU/NVSwitch/PEX，nvflash 读出）───────────────────────
#   只在采集时开了 MODULE_GPUFW（`--gpu-fw`）才有数据；没有就整段不显示，
#   与「固件合规」段同一原则（未采集不显示，不制造空表）。
#   数据来源：firmware/nvflash_devices.csv（GPU+NVSwitch+PEX 逐设备）、
#             nvswitch_fw.csv、pex_fw.csv、nvflash_consistency.txt
GPUFW_ACTIVE=0
GPUFW_DEV_ROWS=""; GPUFW_NS_ROWS=""; GPUFW_PEX_ROWS=""
GPUFW_VERDICT=""; GPUFW_DETAIL=""
# v1.65.7：模块输出改到 gpufw/；旧采集在 firmware/ 下 → 先按新位置取，取不到再回退旧位置
GPUFW_DIR="${OUT}/gpufw"
[ -f "${GPUFW_DIR}/nvflash_devices.csv" ] || GPUFW_DIR="${FW_DIR}"
load_manifest "${GPUFW_DIR}" gpufw_devices "nvflash_devices.csv"
load_manifest "${GPUFW_DIR}" gpufw_nvswitch "nvswitch_fw.csv"
load_manifest "${GPUFW_DIR}" gpufw_pex "pex_fw.csv"

# 注意：文件存在且有表头 ≠ 有数据 —— 判据必须是「表头之外还有行」（原实现只 grep -qv '^#'，
#   CSV 只有表头时会误判为已采集，报告出空表 + 判定 PASS）
_gpufw_data_n=0
if [ -f "${gpufw_devices:-/nonexistent}" ]; then
    _gpufw_data_n=$(grep -vcE '^(idx,|#|$)' "${gpufw_devices}" 2>/dev/null)
fi
if [ "${_gpufw_data_n:-0}" -gt 0 ] 2>/dev/null; then
    GPUFW_ACTIVE=1
    GPUFW_NVFLASH=1

    # v1.67.48：--gpu-fw 采完后若驱动与 fabricmanager 版本不一致，采集端会写 GPUFW_VER_MISMATCH=1
    GPUFW_VER_MISMATCH=""; [ "$(grep -ac 'GPUFW_VER_MISMATCH=1' "${OUT}/gpufw/nvflash_audit.log" 2>/dev/null)" != "0" ] && GPUFW_VER_MISMATCH=1
    # GPU 逐卡（一致性问题最常出在这里）
    GPUFW_DEV_ROWS=$(grep -v '^idx,' "${gpufw_devices}" 2>/dev/null | awk -F, '
        $2 == "GPU" { n++; printf "| %s | %s | %s | %s | %s |\n", n, $3, $5, $6, $10 }')
    # NVSwitch 逐颗
    GPUFW_NS_ROWS=$(grep -v '^index,' "${gpufw_nvswitch:-/nonexistent}" 2>/dev/null | awk -F, '
        NF >= 3 { n++; printf "| %s | %s | %s | %s | %s |\n", n, $2, $3, $4, $7 }')
    # PEX 交换机
    GPUFW_PEX_ROWS=$(grep -v '^index,' "${gpufw_pex:-/nonexistent}" 2>/dev/null | awk -F, '
        NF >= 4 { n++; printf "| %s | %s | %s | %s |\n", n, $2, $3, $4 }')

    # 一致性判定：GPU VBIOS / InfoROM 分几种版本
    _g_rom_n=$(grep -v '^idx,' "$gpufw_devices" | awk -F, '$2=="GPU" {print $5}' | sort -u | grep -c .)
    _g_inf_n=$(grep -v '^idx,' "$gpufw_devices" | awk -F, '$2=="GPU" {print $6}' | sort -u | grep -c .)
    _g_rom_list=$(grep -v '^idx,' "$gpufw_devices" | awk -F, '$2=="GPU" {c[$5]++} END {for (k in c) printf "%s×%d ", k, c[k]}')
    _g_inf_list=$(grep -v '^idx,' "$gpufw_devices" | awk -F, '$2=="GPU" {c[$6]++} END {for (k in c) printf "%s×%d ", k, c[k]}')
    GPUFW_INF_N=${_g_inf_n:-0}
fi

# v1.68.25：**HMC 的 HGX 固件清单与 nvflash 解耦** —— 来源优先 Redfish FirmwareInventory，
#   缺 HGX 行时用 AMI BMC Web API 的 ami_fw_versions.log（实测 ASUS ESC N8-E11：Redfish 只有
#   BIOS/BMC/CPLD，AMI 私有 API 才有 HGX_FW_BMC_0 / NVSwitch / ERoT / Retimer / InfoROM）。
#   没有 nvflash 数据也能出 NVSwitch / HGX 底板组件固件表。
_HGX_FW_SRC=""
HGX_FW_SRC_AMI=0
if [ -f "${BMC_DIR}/redfish_fw_versions.log" ] && grep -qa '^HGX_FW_' "${BMC_DIR}/redfish_fw_versions.log" 2>/dev/null; then
    _HGX_FW_SRC="${BMC_DIR}/redfish_fw_versions.log"
elif [ -f "${BMC_DIR}/ami_fw_versions.log" ] && grep -qa '^HGX_FW_' "${BMC_DIR}/ami_fw_versions.log" 2>/dev/null; then
    _HGX_FW_SRC="${BMC_DIR}/ami_fw_versions.log"
    HGX_FW_SRC_AMI=1
fi
if [ -z "${GPUFW_NS_ROWS:-}" ] && [ -n "${_HGX_FW_SRC:-}" ]; then
    NVS_REDFISH_ROWS=$(grep -a -E '^HGX_FW_(ERoT_)?NVSwitch_[0-9]+=' "${_HGX_FW_SRC}" 2>/dev/null \
        | awk -F= '{printf "| %s | %s |\n", $1, $2}')
    NVS_REDFISH_N=$(printf '%s\n' "${NVS_REDFISH_ROWS:-}" | grep -c . 2>/dev/null)
    [ "${NVS_REDFISH_N:-0}" -gt 0 ] 2>/dev/null && GPUFW_ACTIVE=1
fi
if [ -n "${_HGX_FW_SRC:-}" ]; then
    HGFW_ROWS=$(grep -a -E '^HGX_FW_[A-Za-z0-9_]+=' "${_HGX_FW_SRC}" 2>/dev/null \
        | grep -avE '^HGX_FW_(ERoT_)?NVSwitch_[0-9]+=' \
        | grep -avE '^HGX_FW_GPU_[0-9]+=' \
        | sed 's/^HGX_FW_//' \
        | awk -f "$(dirname "${BASH_SOURCE[0]}")/../lib/hgx_fw_table.awk")
    HGFW_N=$(printf '%s' "${HGFW_ROWS:-}" | grep -c . 2>/dev/null)
    [ "${HGFW_N:-0}" -gt 0 ] 2>/dev/null && GPUFW_ACTIVE=1
fi

if [ "${GPUFW_NVFLASH:-0}" = "1" ]; then
    GPUFW_INF_LIST="${_g_inf_list:-}"
    _ns_list=$(grep -v '^index,' "${gpufw_nvswitch:-/nonexistent}" 2>/dev/null | awk -F, 'NF>=3 {c[$3]++} END {for (k in c) printf "%s×%d ", k, c[k]}')
    # v1.66.12：无 PCI NVSwitch 的平台（B200/B300 集成式）——NVSwitch 固件来自 HMC，判定文案改用其版本
    if [ "${_ns_n:-0}" -eq 0 ] 2>/dev/null && [ -n "${NVS_REDFISH_ROWS:-}" ]; then
        _ns_list=$(printf '%s\n' "$NVS_REDFISH_ROWS" | awk -F'|' '{v=$3; gsub(/ /,"",v); if (v!="") c[v]++} END {for (k in c) printf "%s×%d ", k, c[k]}')
        _ns_n=$(printf '%s\n' "$NVS_REDFISH_ROWS" | awk -F'|' '{v=$3; gsub(/ /,"",v); if (v!="") c[v]++} END {print length(c)}')
    fi
    if [ "${_g_rom_n:-0}" -eq 0 ] 2>/dev/null; then
        GPUFW_VERDICT="INFO"
        GPUFW_DETAIL="本次未读到 GPU 侧固件（只有 NVSwitch/PEX），不做「固件一致」判定"
    elif [ "${_g_rom_n:-0}" -gt 1 ] || [ "${_g_inf_n:-0}" -gt 1 ]; then
        GPUFW_VERDICT="WARN"
        GPUFW_DETAIL="同机 GPU 固件不一致 —— VBIOS：${_g_rom_list:-—}；InfoROM：${_g_inf_list:-—}（建议统一刷到同版本后再交付）"
    else
        GPUFW_VERDICT="PASS"
        GPUFW_DETAIL="GPU 固件一致（VBIOS ${_g_rom_list:-—}）；NVSwitch 固件 ${_ns_list:-—}${_ns_n:+（${_ns_n} 种版本）}"
    fi
fi
