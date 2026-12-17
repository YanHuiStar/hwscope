#!/bin/bash
# =============================================================================
# HwScope - 变量解析：存储 + GPU 补全(REMAP/VBIOS/NVLink) + NVSwitch
# report/sections/30_storage_gpu_extra.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
# ─── 存储（只统计物理盘 TYPE=disk，避免把分区/LVM 计入容量） ───
STO_DIR="${OUT}/storage"
load_manifest "${STO_DIR}" block_devices_all "block_devices_all.log"
load_manifest "${STO_DIR}" disk_inventory "disk_inventory.csv"
STORAGE_COUNT=0; STORAGE_TOTAL="N/A"; STORAGE_MODELS=""
# 系统盘识别：根文件系统 / 挂载所在的物理盘（lsblk 树形回溯父盘）
SYS_DISK=""
# v1.54.51：系统盘介质（TRAN）——实测有机器整机跑在 USB 盘上（PHILIPS FM60PS051S/93），
#   原先只写盘名，客户看不出系统跑在外置介质；此处一并取出容量/型号/传输类型。
SYS_DISK_TRAN=""; SYS_DISK_DISP=""; SYS_DISK_EXT=0
if [ -f "${block_devices_all}" ]; then
    SYS_DISK=$(grep -v "^#" "${block_devices_all}" | awk '
        $1 ~ /^[a-zA-Z0-9_]+$/ {cur=$1}
        $0 ~ / \/ / && $0 !~ /\/boot/ {print cur; exit}
    ')
fi
if [ -f "${block_devices_all}" ] && [ -n "$SYS_DISK" ]; then
    _sysrow=$(grep -v "^#" "${block_devices_all}" | awk -v sys="$SYS_DISK" '$NF=="disk" && $1==sys {print; exit}')
    if [ -n "$_sysrow" ]; then
        # lsblk 列序 NAME MODEL SERIAL SIZE TRAN ROTA MOUNTPOINT FSTYPE TYPE，**空列会被省略**，
        #   故不能按固定列号取（实测行尾空列不同导致 $(NF-5) 取到 NAME）。改用结构解析：
        #   SIZE 是首个 ^[0-9.]+[KMGTP]$ 的令牌 → 其前一个令牌是 SERIAL、其后一个是 TRAN，
        #   NAME 与 SERIAL 之间整体是 MODEL（MODEL 本身可含空格与容量字样，如 "PHILIPS FM60PS051S/93 512GB"）。
        _sp=$(printf '%s' "$_sysrow" | awk '{
            # v1.56.7（自审）：判据改为「容量令牌的**下一个令牌必须是已知传输类型**」——
            #   ① 排除形如 "64G"/"512T" 的短序列号被当容量（其后不是 usb/sata/nvme…）；
            #   ② 相比固定 si>=4，不依赖 MODEL 是否存在（MODEL 列为空时也能取到容量）。
            for (i = 2; i <= NF; i++)
                if ($i ~ /^[0-9.]+[KMGTP]$/ && $i != "0B" && $(i+1) ~ /^(usb|sata|sas|nvme|mmc|iscsi|fc|spi|virtio|scsi)$/) { si = i; break }
            if (!si) exit
            mdl = ""
            for (j = 2; j < si - 1; j++) mdl = mdl (mdl == "" ? "" : " ") $j
            printf "%s\t%s\t%s", $(si-1), $(si+1), mdl
        }')
        _ser=$(printf '%s' "$_sp" | cut -f1)
        SYS_DISK_TRAN=$(printf '%s' "$_sp" | cut -f2)
        _mdl=$(printf '%s' "$_sp" | cut -f3)
        # lsblk 的 MODEL 列常把出厂容量并入型号（实测 "PHILIPS FM60PS051S/93 512GB"），
        #   与后面的 lsblk SIZE（476.9G，GiB 口径）并列会看成两个不同容量 → 去掉型号尾部的容量字样
        _mdl=$(printf '%s' "$_mdl" | sed 's/[[:space:]]\{1,\}[0-9]\{1,\}\(GB\|TB\|MB\)$//')
        _sz=$(printf '%s' "$_sysrow" | awk '{for(i=1;i<=NF;i++) if($i ~ /^[0-9.]+[KMGTP]$/ && $i != "0B"){print $i; exit}}')
        _tran_disp=""
        case "$SYS_DISK_TRAN" in
            usb)   _tran_disp="USB 接口"; SYS_DISK_EXT=1 ;;
            mmc)   _tran_disp="SD/eMMC"; SYS_DISK_EXT=1 ;;
            iscsi) _tran_disp="iSCSI 网络盘"; SYS_DISK_EXT=1 ;;
            sata)  _tran_disp="SATA 接口" ;;
            sas)   _tran_disp="SAS 接口" ;;
            nvme)  _tran_disp="NVMe" ;;
            *)     [ -n "$SYS_DISK_TRAN" ] && _tran_disp="${SYS_DISK_TRAN} 接口" ;;
        esac
        SYS_DISK_DISP="$SYS_DISK"
        [ -n "$_mdl" ] && SYS_DISK_DISP="$SYS_DISK_DISP — $_mdl"
        [ -n "$_sz" ]  && SYS_DISK_DISP="$SYS_DISK_DISP $_sz"
        [ -n "$_tran_disp" ] && SYS_DISK_DISP="$SYS_DISK_DISP，$_tran_disp"
    fi
fi
# ─── v1.61.0：USB / 外置介质判定 ───
#   判据（任一命中即算外置）：① disk_inventory.csv 的 type 列是 USB（采集端按 lsblk TRAN 写入）
#   ② block_devices_all.log 该盘行内出现独立单词 usb（旧采集兜底——那时 type 被误写成 SATA）
#   外置介质**不计入「硬盘（内置）」**（盘数/总容量/型号/寿命判定），在存储段单列一行如实呈现。
#   0B 的 BMC 虚拟介质（lsblk 显示 Virtual HDisk、removable=1）单独计数，不混进外置硬盘列表。
declare -A USB_DEV=()
USB_LIST=""
VIRT_DEV=0
if [ -f "${disk_inventory}" ]; then
    while IFS='|' read -r _un _ut _ur; do
        case "${_un:-}" in ''|'#'*) continue ;; esac
        case "$(printf '%s' "${_ut:-}" | tr 'A-Z' 'a-z')" in usb) USB_DEV["$_un"]=1 ;; esac
    done < <(grep -v "^#" "${disk_inventory}" 2>/dev/null)
fi
if [ -f "${block_devices_all}" ]; then
    while IFS= read -r _bl; do
        case "$_bl" in ''|'#'*) continue ;; esac
        [ "$(printf '%s' "$_bl" | awk '{print $NF}')" = "disk" ] || continue
        printf '%s' "$_bl" | grep -qw usb || continue
        _bn=$(printf '%s' "$_bl" | awk '{print $1}')
        USB_DEV["$_bn"]=1
        # 容量取行内第一个「数字+单位」；0B 或 Virtual 型号 = BMC 虚拟介质
        _bsz=$(printf '%s' "$_bl" | grep -oE '[0-9.]+[KMGTP]\b' | head -1)
        case "$_bl" in *Virtual*) [ "${_bsz:-0B}" = "0B" ] && VIRT_DEV=$((VIRT_DEV+1)) ;; esac
    done < <(grep -v "^#" "${block_devices_all}" 2>/dev/null)
fi
# 外置介质列表：只列**有容量的真实盘**（0B 虚拟介质单独说明）
for _ud in $(printf '%s\n' "${!USB_DEV[@]}" | sort); do
    _umdl=""; _usz=""
    if [ -f "${disk_inventory}" ]; then
        _uline=$(grep -m1 "^${_ud}|" "${disk_inventory}" 2>/dev/null)
        [ -n "$_uline" ] && { _umdl=$(printf '%s' "$_uline" | awk -F'|' '{print $4}'); _usz=$(printf '%s' "$_uline" | awk -F'|' '{print $3}'); }
    fi
    if [ -z "$_usz" ] && [ -f "${block_devices_all}" ]; then
        _uline=$(grep "^${_ud}[[:space:]]" "${block_devices_all}" 2>/dev/null | awk '$NF=="disk"' | head -1)
        [ -n "$_uline" ] && _usz=$(printf '%s' "$_uline" | grep -oE '[0-9.]+[KMGTP]\b' | head -1)
    fi
    case "${_usz:-0B}" in 0B|"") continue ;; esac      # 0B 虚拟介质不进列表
    [ "${_umdl:-N/A}" = "N/A" ] && _umdl=""
    USB_LIST="${USB_LIST}${USB_LIST:+、}${_ud}（${_umdl:+${_umdl}，}${_usz}，USB）"
done

if [ -f "${block_devices_all}" ]; then
    # 物理盘行遍历找 size 字段（model 可能含空格导致列偏移，不能用固定列）；默认排除系统盘
    STORAGE_COUNT=$(grep -v "^#" "${block_devices_all}" | awk -v sys="$SYS_DISK" -v usb="$(printf '%s\n' "${!USB_DEV[@]}")" '
        BEGIN{n=split(usb,u,"\n"); for(i=1;i<=n;i++) U[u[i]]=1}
        $NF=="disk" && $1 != sys && !($1 in U) {
            hasusb=0; for(j=1;j<=NF;j++) if($j=="usb") hasusb=1
            if(!hasusb) for(i=1;i<=NF;i++) if($i ~ /^[0-9.]+[KMGTP]$/ && $i != "0B") c++
        } END{print c+0}')
    STORAGE_TOTAL=$(grep -v "^#" "${block_devices_all}" | awk -v sys="$SYS_DISK" -v usb="$(printf '%s\n' "${!USB_DEV[@]}")" '
        BEGIN{n=split(usb,u,"\n"); for(i=1;i<=n;i++) U[u[i]]=1}
        $NF=="disk" && $1 != sys && !($1 in U) {
            hasusb=0; for(j=1;j<=NF;j++) if($j=="usb") hasusb=1
            if(hasusb) next
            v=""; for(i=1;i<=NF;i++) if($i ~ /^[0-9.]+[KMGTP]$/ && $i != "0B") {v=$i; break}
            if(v!=""){n2=substr(v,1,length(v)-1); uu=substr(v,length(v));
                if(uu=="T")s+=n2*1024; else if(uu=="G")s+=n2; else if(uu=="M")s+=n2/1024; else if(uu=="K")s+=n2/1024/1024}
        }
        END{printf "%.0f GiB", s}' 2>/dev/null)
    # 盘型号：从 disk_inventory.csv 取（MODEL/SERIAL 已分离）；排除系统盘（与盘数/容量口径一致）；回退 block_devices 提取
    if [ -f "${disk_inventory}" ]; then
        STORAGE_MODELS=$(grep -v "^#" "${disk_inventory}" 2>/dev/null | awk -F'|' -v sys="$SYS_DISK" -v usb="$(printf '%s\n' "${!USB_DEV[@]}")" '
            BEGIN{n=split(usb,u,"\n"); for(i=1;i<=n;i++) U[u[i]]=1}
            $1!="" && $1!=sys && !($1 in U) && $4!="N/A" && $4!="" && $4 !~ /MegaRAID|MR[0-9][0-9][0-9]|PERC|Smart Array|Adaptec/ {print $4}' | sort -u | sed 's/\(^.\{40\}\).*/\1…/' | tr '\n' ',' | sed 's/,$//')
    else
        STORAGE_MODELS=$(grep -v "^#" "${block_devices_all}" | awk -v sys="$SYS_DISK" '$NF=="disk" && $1 != sys {for(i=1;i<=NF;i++) if($i ~ /^[0-9.]+[KMGTP]$/ && $i != "0B") {print $(i-1); break}}' | sort -u | sed 's/\(^.\{40\}\).*/\1…/' | tr '\n' ',' | sed 's/,$//')
    fi
fi

# ─── v1.68.17：盘清单里有、lsblk 没有的盘（RAID 透传盘 megaraid_N）───
#   为什么：盘挂在 RAID 卡后未以 /dev/sdX 暴露时（iMR 未建 VD），lsblk 看不到 → 上面按
#   block_devices_all 算的盘数/容量缺它（明细表却有这行，口径打架）。从 disk_inventory 补计。
if [ -f "${disk_inventory}" ] && [ -f "${block_devices_all}" ]; then
    _x_n=0; _x_g=0
    while IFS='|' read -r _en _et _esz _erest; do
        case "${_en:-}" in ''|'#'*) continue ;; esac
        [ "$_en" = "$SYS_DISK" ] && continue
        [ "${USB_DEV[$_en]:-0}" = "1" ] && continue
        grep -q "^${_en}[[:space:]]" "${block_devices_all}" 2>/dev/null && continue
        _x_n=$((_x_n + 1))
        _x_g=$(awk -v cur="$_x_g" -v v="$_esz" 'BEGIN{n=substr(v,1,length(v)-1)+0; u=substr(v,length(v));
            if(u=="T") s=n*1024; else if(u=="G") s=n; else if(u=="M") s=n/1024; else s=0;
            printf "%.2f", cur+s}')
    done < <(grep -v "^#" "${disk_inventory}" 2>/dev/null)
    if [ "${_x_n:-0}" -gt 0 ] 2>/dev/null; then
        STORAGE_COUNT=$(( ${STORAGE_COUNT:-0} + _x_n ))
        _cur_g=$(printf '%s' "${STORAGE_TOTAL:-0}" | grep -oE '^[0-9]+')
        [ -z "$_cur_g" ] && _cur_g=0
        STORAGE_TOTAL=$(awk -v a="$_cur_g" -v b="$_x_g" 'BEGIN{printf "%.0f GiB", a+b}')
    fi
fi

# 盘明细（disk_inventory.csv: name|type|size|model|serial|fw|bdf|power_on）
# RAID 虚拟盘（逻辑盘）与物理盘分表：虚拟盘型号是 RAID 卡型号，SN 是 LUN，无 SMART，混在物理盘表会误导
DISK_DETAILS=""
RAID_VD_DETAILS=""
if [ -f "${disk_inventory}" ]; then
    while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare; do
        [ -z "$dname" ] || [ "$dname" = "N/A" ] && continue
        [ "$dname" = "#" ] && continue
        [ "$dname" = "$SYS_DISK" ] && continue   # 默认排除系统盘
        [ "${USB_DEV[$dname]:-0}" = "1" ] && continue   # v1.61.0：USB/外置介质不进「硬盘（内置）」明细
        # RAID 虚拟盘判定：型号是 RAID 卡型号（MegaRAID/MRxxxx/PERC/Smart Array/Adaptec）
        is_raid_vd=0
        case "$dmodel" in
            *MegaRAID*|*MR[0-9][0-9][0-9]*|*PERC*|*"Smart Array"*|*Adaptec*|*ServeRAID*) is_raid_vd=1 ;;
        esac
        # 额定容量：优先从型号字符串自动提取（如 "PM1733a RI 3.84TB"、"MTFDKBA480TFR"→480GB），
        # Samsung 硬编码表兜底（型号无容量字样时）
        dspec=""
        # 权威来源优先：盘自报的容量（SMART 的十进制括号值 [3.84 TB]），胜过按型号字符串推测——
        # 型号编码规则各厂不一且不断出新，实测两块三星盘均被型号提取读错（见下方 N-T-N 注释）。
        # nvme0n1 → smart_nvme0.log（控制器级）；SATA 盘用 User Capacity 行。
        for _dcap_log in "${STO_DIR}/smart_$(printf '%s' "$dname" | sed 's/n[0-9]*$//').log" "${STO_DIR}/smart_${dname}.log"; do
            [ -f "$_dcap_log" ] || continue
            _dcap_line=$(grep -m1 -iE 'Total NVM Capacity|User Capacity|Namespace 1 Size/Capacity' "$_dcap_log" 2>/dev/null)
            [ -n "$_dcap_line" ] || continue
            _dcap_dec=$(printf '%s' "$_dcap_line" | grep -oE '\[[0-9]+(\.[0-9]+)? ?[TGM]B\]' | head -1 | tr -d '[] ')
            [ -n "$_dcap_dec" ] && dspec="额定${_dcap_dec}"
            [ -n "$dspec" ] && break
        done
        case "$dmodel" in
            *MZWL61T9HFLT*|*MZWL61T9HBLN*) dspec="额定1.92TB" ;;
            *MZWL63T8HFLT*|*MZWL63T8HBLN*) dspec="额定3.84TB" ;;
            *MZWL67T6HFLT*) dspec="额定7.68TB" ;;
            *MZ7L31T9*|*MZ7LH1T9*) dspec="额定1.92TB" ;;
            *MZ7L33T8*|*MZ7LH3T8*) dspec="额定3.84TB" ;;
            *MZ7L37T6*) dspec="额定7.68TB" ;;
            *MZQL21T9*) dspec="额定1.92TB" ;;
            *MZQL23T8*) dspec="额定3.84TB" ;;
            *MZQL27T6*) dspec="额定7.68TB" ;;
            *MZIL21T6*) dspec="额定1.6TB" ;;
            *MZIL23T8*) dspec="额定3.2TB" ;;
            *MZIL27T6*) dspec="额定6.4TB" ;;
            *)
                # 三星 N-T-N 容量码：型号 = MZ + 3 位系列码 + 容量码，容量码按「整数位 + 一位小数位」编码
                #   （MZ1L21T9HCLS → 1T9 → 1.92TB、MZWLJ3T8HBLS → 3T8 → 3.84TB）。
                # 上面硬编码表未覆盖的三星系列会落到这里；若直接走下方的通用字面提取，
                # 型号里的 "3T8" 会被读成 3TB、"…L2 1T9" 会被读成 21TB（实测 DGX A100 两块盘均误标）。
                if [ -z "$dspec" ]; then
                    # 注意型号常带厂商前缀（disk_inventory 里是 "SAMSUNG MZWLJ3T8HBLS-00007"），
                    # 故不可锚定行首；grep 取最左匹配后再按偏移(5)切出容量码——不可二次 grep 取码，
                    # 那会在整串上重新找最左匹配，把 "MZ1L2 1T9" 中 L2 后的 "2" 一并吞掉得到 21T9。
                    _stn=$(printf '%s' "$dmodel" | grep -oE 'MZ[A-Z0-9]{3}[0-9]{1,2}T[0-9]' | head -1)
                    _stn="${_stn:5}"
                    case "$_stn" in
                        1T9)  dspec="额定1.92TB" ;;
                        3T8)  dspec="额定3.84TB" ;;
                        7T6)  dspec="额定7.68TB" ;;
                        15T3) dspec="额定15.36TB" ;;
                        1T6)  dspec="额定1.6TB" ;;
                        3T2)  dspec="额定3.2TB" ;;
                        6T4)  dspec="额定6.4TB" ;;
                    esac
                fi
                # Micron 型号规则: MTFDKBA480TFR / MTFDHBE960TFR / MTFDKCC960TGP → 数字=容量GB（T 是家族代号非 TB）
                # v1.48.34：TFR 后缀扩展为 T+家族字母（TGP 等系列——960TGP 曾落通用提取被当 960TB）
                if echo "$dmodel" | grep -qE 'MTFD[KHC][A-Z]{2}[0-9]{3,4}T[A-Z]{1,2}'; then
                    micap=$(echo "$dmodel" | grep -oE '[0-9]{3,4}T[A-Z]{1,2}' | head -1 | grep -oE '[0-9]+')
                    [ -n "$micap" ] && dspec="额定${micap}GB"
                # Micron N-T-N 结构（3T8=3.84TB 等；通用提取会把 "3T" 误判为 3TB）
                elif echo "$dmodel" | grep -qE 'MTFD[KHC][A-Z]{2}[0-9]T[0-9]TFR'; then
                    case "$dmodel" in
                        *1T9*) dspec="额定1.92TB" ;;
                        *3T8*) dspec="额定3.84TB" ;;
                        *7T6*) dspec="额定7.68TB" ;;
                        *1T6*) dspec="额定1.60TB" ;;
                        *3T2*) dspec="额定3.20TB" ;;
                        *6T4*) dspec="额定6.40TB" ;;
                        *15T*) dspec="额定15.36TB" ;;
                    esac
                fi
                # 通用提取：型号中显式容量（3.84TB / 1.92T / 480G 等）
                if [ -z "$dspec" ]; then
                    cap=$(echo "$dmodel" | grep -oE '[0-9]+(\.[0-9]+)?[TtGg][Bb]?' | head -1)
                    if [ -n "$cap" ]; then
                        # 统一单位：T→TB，G→GB（保留一位小数）
                        num=$(echo "$cap" | grep -oE '[0-9]+(\.[0-9]+)?')
                        unit=$(echo "$cap" | grep -oE '[TtGg]' | tr '[:lower:]' '[:upper:]')
                        dspec="额定${num}${unit}B"
                    fi
                fi
                ;;
        esac
        # 寿命归一化：N/A%（未采集到 SMART 数据）→ 显示 "—"（避免客户误读为盘异常）
        # v1.62.1：**从 smartctl 日志回捞寿命**——采集端 spare 只从 `nvme smart-log` 取，
        #   走 smartctl 路径的盘（部分 NVMe / 全 SATA）因此恒为 N/A：实测一台机器
        #   `storage/smart_nvme0.log` 里明写 `Percentage Used: 0%`，报告却判「无 SMART 剩余寿命数据」。
        #   回捞顺序：Available Spare（NVMe 剩余备用块）→ 100 - Percentage Used（磨损度换算）。
        case "$dspare" in
            ""|N/A|N/A%|na|NA)
                _dc=$(echo "$dname" | sed 's/n[0-9]*$//')
                for _slog in "smart_${dname}.log" "smart_${_dc}.log"; do
                    [ -f "${STO_DIR}/$_slog" ] || continue
                    _sv=$(grep -m1 -iE "^[[:space:]]*Available Spare:" "${STO_DIR}/$_slog" 2>/dev/null | grep -oE "[0-9]+" | head -1)
                    if [ -z "$_sv" ]; then
                        _pu=$(grep -m1 -iE "Percentage Used:" "${STO_DIR}/$_slog" 2>/dev/null | grep -oE "[0-9]+" | head -1)
                        [ -n "$_pu" ] && [ "$_pu" -le 100 ] 2>/dev/null && _sv=$((100 - _pu))
                    fi
                    # v1.62.5：SATA/USB-SAT 盘靠 Wear_Leveling_Count / Media_Wearout_Indicator 的
                    #   **归一化值**（smartctl -A 第 4 列，100=剩余 100%）反推剩余寿命——
                    #   实测 RE100 走 `-d sat` 时只有这两条属性、没有 Percentage Used。
                    if [ -z "$_sv" ]; then
                        _wv=$(grep -m1 -iE "^[[:space:]]*[0-9]+[[:space:]]+(Wear_Leveling_Count|Media_Wearout_Indicator|SSD_Life_Left)" "${STO_DIR}/$_slog" 2>/dev/null | awk '{print $4}')
                        [ -n "$_wv" ] && [ "$_wv" -le 100 ] 2>/dev/null && _sv="$_wv"
                    fi
                    if [ -n "$_sv" ]; then dspare="${_sv}%"; break; fi
                done
                ;;
        esac
        case "$dspare" in
            ""|N/A|N/A%|na|NA) dspare="—" ;;
        esac
        # SMART 整体健康（overall-health PASSED/FAILED 或 NVMe Critical Warning 0x00）
        dhealth="—"
        _disk_ctl=$(echo "$dname" | sed 's/n[0-9]*$//')   # nvme0n1 → nvme0（控制器），sda → sda
        for _hlog in "smart_${dname}.log" "smart_${_disk_ctl}.log"; do
            [ -f "${STO_DIR}/$_hlog" ] || continue
            _h=$(grep -m1 -iE "SMART overall-health|SMART Health Status" "${STO_DIR}/$_hlog" 2>/dev/null)
            if [ -n "$_h" ]; then
                case "$_h" in
                    *PASSED*|*OK*) dhealth="PASSED" ;;
                    *FAILED*|*FAILING*|*BAD*) dhealth="FAILED" ;;
                esac
                break
            fi
            _cw=$(grep -m1 -i "Critical Warning" "${STO_DIR}/$_hlog" 2>/dev/null | grep -oE "0x[0-9a-fA-F]+" | head -1)
            if [ -n "$_cw" ]; then
                [ "$_cw" = "0x00" ] && dhealth="OK" || dhealth="⚠️${_cw}"
                break
            fi
        done
        # SN/FW 回退：disk_inventory 的 SN/FW 为 N/A 时，从 smartctl 日志回退（RAID 逻辑盘是 SCSI 格式 Serial number:/Revision:）
        if [ "$dsn" = "N/A" ] || [ -z "$dsn" ]; then
            for _slog in "smart_${dname}_scsi.log" "smart_${dname}.log"; do
                [ -f "${STO_DIR}/$_slog" ] || continue
                _s=$(grep -m1 -iE "^Serial number:" "${STO_DIR}/$_slog" 2>/dev/null | cut -d: -f2- | xargs)
                [ -z "$_s" ] && _s=$(grep -m1 -iE "^Serial Number:" "${STO_DIR}/$_slog" 2>/dev/null | cut -d: -f2- | xargs)
                if [ -n "$_s" ] && [ "$_s" != "N/A" ]; then dsn="$_s"; break; fi
            done
        fi
        if [ "$dfw" = "N/A" ] || [ -z "$dfw" ]; then
            for _slog in "smart_${dname}_scsi.log" "smart_${dname}.log"; do
                [ -f "${STO_DIR}/$_slog" ] || continue
                _f=$(grep -m1 -iE "^Revision:" "${STO_DIR}/$_slog" 2>/dev/null | cut -d: -f2- | xargs)
                [ -z "$_f" ] && _f=$(grep -m1 -iE "Firmware Version:" "${STO_DIR}/$_slog" 2>/dev/null | cut -d: -f2- | xargs)
                if [ -n "$_f" ] && [ "$_f" != "N/A" ]; then dfw="$_f"; break; fi
            done
        fi
        if [ "$is_raid_vd" -eq 1 ]; then
            RAID_VD_DETAILS="${RAID_VD_DETAILS}${dname}|${dmodel}|${dsize}|${dsn}"$'\n'
        else
            DISK_DETAILS="${DISK_DETAILS}${dname}|${dtype}|${dsize}|${dmodel}|${dsn}|${dfw}|${dbdf}|${dpo}|${dpc}|${dspare}|${dspec}|${dhealth}"$'\n'
        fi
    done < <(grep -v "^#" "${disk_inventory}" 2>/dev/null)
fi

# ─── NVMe 错误日志汇总（v1.48.90；v1.48.96 按 status_field 分类）───
# nvme error-log 给出每次错误的类型/时间戳/LBA，是「这块盘曾经出过错」的直接证据——
# SMART 只给健康度百分比，看不出错误发生过没有。
#
# 为什么必须分类（v1.48.96）：初版只统计「非零 error_count」，把两类性质完全不同的
#   错误混为一谈，导致误报。实测 B300（B300-sample-a）：nvme0n1/nvme1n1 各 1~2 条
#   `0x6002 Invalid Field in Command`（opcode=0、lba=0xffffffffffffffff、parm_err_loc=0x28
#   ——**没有任何读写失败**，是主机侧发了固件不支持的管理命令，典型成因是 nvme-cli/libnvme
#   比盘固件新），却被渲染成「2 块盘有非零错误」，看着像盘要坏了。
#
# 分类依据 = status_field 低 12 位（`0x6` 是固定前缀，其后 3 位是 status code）：
#   尾部 `0x28x/0x282` 等 = status code type **介质/掉电/路径类** → 盘自身或供电问题 → 报 WARN
#   尾部 `0x00x`        = status code type **通用（命令）类** → 主机侧命令不兼容 → 仅提示
#   无法归类            = 保守按介质类处理（宁可报，不可漏）
NVME_ERR_MEDIA=0; NVME_ERR_SHUTDOWN=0; NVME_ERR_CMD=0
NVME_ERR_MEDIA_D=""; NVME_ERR_SHUTDOWN_D=""; NVME_ERR_CMD_D=""
for _ne in "${STO_DIR}"/nvme_error_*.log; do
    [ -f "$_ne" ] || continue
    _devname=$(basename "$_ne" | sed 's/^nvme_error_//; s/\.log$//')
    # 逐条 Entry 取 status_field 的括号描述（每块盘可能有多种错误）
    _sf=$(grep -oE "status_field[[:space:]]*:[[:space:]]*0x[0-9a-f]+\([^)]*\)" "$_ne" 2>/dev/null \
          | sed -E 's/.*0x([0-9a-f]+)\(([^)]*)\).*/\1|\2/')
    [ -z "$_sf" ] && continue
    _m=0; _s=0; _c=0
    while IFS='|' read -r _code _desc; do
        [ -z "$_code" ] && continue
        case "$_desc" in
            # 命令/参数不兼容（主机侧问题，非盘故障）
            *"Invalid Field in Command"*|*"Invalid Opcode"*|*"Invalid Namespace"*|*"Invalid Field"*|*"Invalid Command Opcode"*)
                _c=$((_c+1)) ;;
            # 非正常掉电（供电环境问题，非盘坏）
            *"Unsafe Shutdown"*)
                _s=$((_s+1)) ;;
            # 其余（Write Fault/Unrecovered Read/Data Protection/介质/路径…）保守按介质类
            *)
                _m=$((_m+1)) ;;
        esac
    done < <(printf '%s\n' "$_sf")
    [ "$_m" -gt 0 ] && { NVME_ERR_MEDIA=$((NVME_ERR_MEDIA+_m)); NVME_ERR_MEDIA_D="${NVME_ERR_MEDIA_D}${_devname}:${_m}条 "; }
    [ "$_s" -gt 0 ] && { NVME_ERR_SHUTDOWN=$((NVME_ERR_SHUTDOWN+_s)); NVME_ERR_SHUTDOWN_D="${NVME_ERR_SHUTDOWN_D}${_devname}:${_s}条 "; }
    [ "$_c" -gt 0 ] && { NVME_ERR_CMD=$((NVME_ERR_CMD+_c)); NVME_ERR_CMD_D="${NVME_ERR_CMD_D}${_devname}:${_c}条 "; }
done
# 纯命令类 = 全部错误都在命令类（无介质/掉电）→ 报告按「兼容性提示」呈现，不计 WARN
NVME_CMD_ONLY=0
[ "$NVME_ERR_CMD" -gt 0 ] && [ "$NVME_ERR_MEDIA" -eq 0 ] && [ "$NVME_ERR_SHUTDOWN" -eq 0 ] && NVME_CMD_ONLY=1

# GPU 退役行（gpu_remapped_rows.csv）——v1.59.0 重写：
#   ① 旧实现把 pending/failure 两列（值是 No/Yes）当数字相加，`p+=$3` 永远得 0，
#      **Remapping Failure Occurred=Yes（厂商 RMA 条件）在报告里恒显示 fail:0**；
#   ② 旧实现只给整机汇总，看不出是哪张卡（实测某 B300 上 8 卡里仅 GPU6 有 UE:1）。
#   现逐卡解析、分项计数，并点名有记录的卡。
GPU_REMAP="N/A"; GPU_REMAP_OK=0
GPU_REMAP_CE=0; GPU_REMAP_UE=0; GPU_REMAP_PEND=0; GPU_REMAP_FAIL=0
GPU_REMAP_DETAIL=""; GPU_REMAP_BADCARDS=""
load_manifest "${GPU_DIR}" gpu_remapped_rows "gpu_remapped_rows.csv"
if [ -f "${gpu_remapped_rows}" ]; then
    _rr=$(awk -F',' '
        /^#/ { next }
        /remapped_rows\.correctable/ { next }          # 表头行
        {
            for (i = 1; i <= 4; i++) gsub(/^ +| +$/, "", $i)
            if ($1 == "" && $2 == "") next
            idx++
            ce = $1 + 0
            ue = $2 + 0
            pend = ($3 == "Yes") ? 1 : 0
            fl   = ($4 == "Yes") ? 1 : 0
            CE += ce; UE += ue; PEND += pend; FAIL += fl
            if (ce > 0 || ue > 0 || pend || fl) {
                bad = bad (bad == "" ? "" : "、") sprintf("GPU%d", idx - 1)
                det = det (det == "" ? "" : "；") sprintf("GPU%d CE %d/UE %d%s%s", idx - 1, ce, ue,
                        (pend ? " 待复位" : ""), (fl ? " **重映射失败**" : ""))
            }
        }
        END { printf "%d %d %d %d|%s|%s", CE, UE, PEND, FAIL, det, bad }' "${gpu_remapped_rows}" 2>/dev/null)
    if [ -n "$_rr" ]; then
        GPU_REMAP_OK=1
        GPU_REMAP_CE=${_rr%% *};            _rr2=${_rr#* }
        GPU_REMAP_UE=${_rr2%% *};           _rr3=${_rr2#* }
        GPU_REMAP_PEND=${_rr3%% *};         _rr4=${_rr3#* }
        GPU_REMAP_FAIL=${_rr4%%|*};         _rr5=${_rr4#*|}
        GPU_REMAP_DETAIL=${_rr5%%|*}
        GPU_REMAP_BADCARDS=${_rr5#*|}
        for _v in GPU_REMAP_CE GPU_REMAP_UE GPU_REMAP_PEND GPU_REMAP_FAIL; do
            eval "_n=\${$_v:-0}"; case "$_n" in ''|*[!0-9]*) eval "$_v=0" ;; esac
        done
        if [ "${GPU_REMAP_CE}" -eq 0 ] 2>/dev/null && [ "${GPU_REMAP_UE}" -eq 0 ] 2>/dev/null \
           && [ "${GPU_REMAP_PEND}" -eq 0 ] 2>/dev/null && [ "${GPU_REMAP_FAIL}" -eq 0 ] 2>/dev/null; then
            GPU_REMAP="CE:0 UE:0 pending:0 fail:0"
        else
            GPU_REMAP="CE:${GPU_REMAP_CE} UE:${GPU_REMAP_UE} pending:${GPU_REMAP_PEND} fail:${GPU_REMAP_FAIL}<br>${GPU_REMAP_DETAIL}"
        fi
    fi
fi

# VBIOS 版本（每卡 detail 聚合去重；混插时标不一致而非只取第一张卡）
# v1.48.23：不再无条件重置——AMD 平台 GPU_VBIOS 已在 20_gpu 设置（SMC 固件一致性），
# 仅 NVIDIA detail map 非空时聚合覆盖；AMD 平台走 20_gpu 的值（此处 N/A 覆盖会误清）
GPU_VBIOS="${GPU_VBIOS:-N/A}"
# v1.56.15：VBIOS 覆盖统计——可用卡里若有 detail 日志缺失（旧采集按 0..N-1 枚举，掉卡时会漏采
#   最大索引那张），一致性结论只覆盖取到值的那几张，报告必须写明范围。
  # v1.57.2：覆盖统计**仅对 per-card detail 来源（NVIDIA）成立**——AMD 的 VBIOS 取自
  #   gpu_amd_full.log（不进 map）、旧数据走 gpu_full 兜底，此时 COVER=0 会让注记误报
  #   「0/8 张取到值」（实测 MI300X 样本），故 map 为空时不启用该注记。
  if [ "${#GPU_VBIOS_MAP[@]}" -gt 0 ]; then
      GPU_VBIOS_COVER=${#GPU_VBIOS_MAP[@]}
      GPU_VBIOS_MISS=$(( ${GPU_COUNT:-0} - GPU_VBIOS_COVER ))
      [ "$GPU_VBIOS_MISS" -lt 0 ] 2>/dev/null && GPU_VBIOS_MISS=0
  else
      GPU_VBIOS_COVER=0; GPU_VBIOS_MISS=0
  fi
if [ "${#GPU_VBIOS_MAP[@]}" -gt 0 ]; then
    _vbios_agg=$(for _k in "${!GPU_VBIOS_MAP[@]}"; do echo "${GPU_VBIOS_MAP[$_k]}"; done | sort | uniq -c | sort -rn)
    _vbios_uniq=$(printf '%s\n' "$_vbios_agg" | wc -l)
    if [ "$_vbios_uniq" -eq 1 ]; then
        GPU_VBIOS=$(printf '%s\n' "$_vbios_agg" | awk '{print $2}')
    else
        GPU_VBIOS="⚠️ 不一致（$(printf '%s\n' "$_vbios_agg" | awk '{printf "%s×%s ", $2, $1}' | sed 's/ $//')）"
    fi
fi
# 回退：无每卡 detail 日志（旧数据）时用 gpu_full 取第一个（gpu_full 已在环境段 load）
if [ "$GPU_VBIOS" = "N/A" ] && [ -f "${gpu_full}" ]; then
    GPU_VBIOS=$(grep -m1 "VBIOS Version" "${gpu_full}" 2>/dev/null | awk -F': ' '{print $2}' | tr -d ' ')
    [ -z "$GPU_VBIOS" ] && GPU_VBIOS="N/A"
fi

# NVLink 链路（gpu_nvlink_status.log：每 GPU 链路数 + 速率 + 异常链路）
NV_LINK_SUMMARY="N/A"
load_manifest "${GPU_DIR}" gpu_nvlink_status "gpu_nvlink_status.log"
if [ -f "${gpu_nvlink_status}" ]; then
    NV_GPU_LINKS=$(grep -c "Link [0-9]" "${gpu_nvlink_status}" 2>/dev/null)
    NV_GPU_COUNT=$(grep -c "^GPU " "${gpu_nvlink_status}" 2>/dev/null)
    NV_LINK_RATE=$(grep -m1 "Link 0:" "${gpu_nvlink_status}" 2>/dev/null | awk '{print $(NF-1)" "$NF}')
    # 异常链路：速率明确为 0 / N/A / Down / Off（避免匹配 "200.0" 里的 0）
    NV_LINK_DOWN=$(grep -E "Link [0-9]+: *(0|N/A|Down|Off)( |$)" "${gpu_nvlink_status}" 2>/dev/null | wc -l)
    if [ "$NV_GPU_COUNT" -gt 0 ] 2>/dev/null; then
        # 每卡链路数 = 总链路/卡数（B300 每卡 18 条）；显示"卡数 × 每卡链路数 × 单链路速率"避免误读为整卡带宽
        NV_LINKS_PER_GPU=0
        if [ "$NV_GPU_COUNT" -gt 0 ] && [ "$NV_GPU_LINKS" -gt 0 ] 2>/dev/null; then
            NV_LINKS_PER_GPU=$((NV_GPU_LINKS / NV_GPU_COUNT))
        fi
        if [ "$NV_LINKS_PER_GPU" -gt 0 ]; then
            NV_LINK_SUMMARY="${NV_GPU_COUNT}卡 全互联 (${NV_LINKS_PER_GPU}条/卡 × ${NV_LINK_RATE})"
        else
            NV_LINK_SUMMARY="${NV_GPU_COUNT}卡 × ${NV_LINK_RATE}"
        fi
        [ "$NV_LINK_DOWN" -gt 0 ] && NV_LINK_SUMMARY="${NV_LINK_SUMMARY} ⚠️${NV_LINK_DOWN}链路异常"
    fi
fi

# ─── NVSwitch 可达性矩阵（v1.51.3：数据源由不存在的 nvswitch CLI 换成 nvswitch-audit）───
# 旧实现解析 nvswitch_N.log 的 "Switch State / Temperature / Active Nvlink Ports"——那是
#   **NVIDIA 不存在的命令**的输出格式，该命令从未在本项目任何平台上跑过，解析长期空转
#   （与 v1.51.1 修的那四条采集命令同源）。改读 nvswitch-audit 落盘的两份：
#     nvswitch_audit_csv.log     矩阵 CSV（每对 GPU 之间实际编程的 NVLink 条数）
#     nvswitch_audit_verbose.log 含 `Switch Arch = N` 与 devId/phyid/switchId 表
#   结论并入下方 NVSWITCH_FABRIC 合成句——**不塞进 NVS_DETAILS**：那 4 个字段是
#   「ID|状态|温度|端口」，语义对不上可达性矩阵，硬塞会让三个渲染端都显示错列。
NVS_DIR="${OUT}/nvswitch"
NVS_DETAILS=""
NSA_LINKS=""; NSA_CNT=""; NSA_ARCH=""; NSA_NOPATH=0
_nsa_csv="${NVS_DIR}/nvswitch_audit_csv.log"
_nsa_ver="${NVS_DIR}/nvswitch_audit_verbose.log"
if [ -f "$_nsa_csv" ]; then
    NSA_ARCH=$(grep -m1 'Switch Arch' "$_nsa_ver" 2>/dev/null | sed 's/.*= *//' | tr -d ' ')
    if [ -f "$_nsa_ver" ]; then
        NSA_CNT=$(grep -vE '^#|^Switch Arch|^devId' "$_nsa_ver" 2>/dev/null | awk -F'\t' 'NF>=3 && $3 ~ /^[0-9]+$/ {print $3}' | sort -u | wc -l)
        [ "${NSA_CNT:-0}" -eq 0 ] && NSA_CNT=""
    fi
    NSA_LINKS=$(grep -vE '^#|^GPU' "$_nsa_csv" 2>/dev/null | tr ',' '\n' | grep -E '^[0-9]+$' | grep -v '^0$' | sort -nu | tr '\n' '/' | sed 's|/$||')
    NSA_NOPATH=$(grep -vE '^#|^GPU' "$_nsa_csv" 2>/dev/null | tr ',' '\n' | grep -c '^-1$')
fi
# ─── NVSwitch 域（Fabric）健康判定（v1.48.72）───
# 原实现解析 nvswitch_smi_status.log 的 "Switch N:" 段——该文件自 v1.48.61 起不再生成（nvidia-smi
# 无 nvswitch 子命令），解析分支长期空转，且会误读历史残留文件（22.84 目录里还留着 v1.48.58 的残留）。
# 改用实测有效的四份数据合成一句判定（22.84 真机格式实证）：
#   nvswitch_fabric_q.log      nvidia-smi -q → Fabric 段（State=In Progress/Completed、ClusterUUID）
#   nvlink_remote_info.log     nvidia-smi nvlink -R → 各链路对端（FFFFFFFF 的含义见下）
#   fabricmanager_service.log  systemctl status nvidia-fabricmanager（Active: active/inactive/failed）
#   nvlink_error_count.log     nvidia-smi nvlink -e → 逐链路错误计数
#
# v1.52.11 关键修正：**FFFFFFFF 不是故障信号**。原实现在 FM active 时若检出
#   「NVLink 对端不可见（FFFFFFFF）」即告警，隐含假设是「FFFFFFFF = NVSwitch 未枚举」。
#   实测该假设只对 Hopper（独立 NVSwitch 芯片）成立：Blackwell（B200/B300）的 NVSwitch
#   集成在 GPU 内，NVLink 对端本身就是交换机而非 GPU，`nvidia-smi nvlink -R` 一律返回
#   FFFFFFFF —— **所有正常 B200/B300 都被误报**为「核查 NVSwitch 供电/复位」。
#   更糟的是**真故障机反而漏报**：NVLink 域完全没建立时（链路全 inactive）该文件里
#   一行 Remote Device 都没有，条件 `_pg > 0` 不成立，压根进不了那个分支。
#   即「好机器被点名、坏机器被放过」，与判定目的正好相反。故删除该分支：
#   FM active 本身已说明域已建立；链路健康由下一条（_nerr 错误计数）与 nvlink --status 兜住。
# 判定的价值：FM 未运行时 NVLink 对端不可见/ClusterUUID 未注册/DCGM 全 Fail 是同一根因的五种表现，
# 报告里合成一句即可指向"FM 没起来"而非"硬件坏了"。
NVSWITCH_FABRIC=""
_fq="${NVS_DIR}/nvswitch_fabric_q.log"
_nr="${NVS_DIR}/nvlink_remote_info.log"
_fms="${NVS_DIR}/fabricmanager_service.log"
_ne="${NVS_DIR}/nvlink_error_count.log"
if [ -f "$_fq" ] || [ -f "$_nr" ]; then
    _fmst=""
    [ -f "$_fms" ] && _fmst=$(grep -v "^#" "$_fms" 2>/dev/null | grep -m1 "Active:" | sed 's/.*Active: *//; s/[ (].*//' | tr -d '\r')
    _fstate=""
    [ -f "$_fq" ] && _fstate=$(grep -v "^#" "$_fq" 2>/dev/null | grep -A2 "^[[:space:]]*Fabric$" | grep -m1 "State" | sed 's/.*: *//; s/ *$//' | tr -d '\r')
    _uuid=""
    [ -f "$_fq" ] && _uuid=$(grep -v "^#" "$_fq" 2>/dev/null | grep -m1 "ClusterUUID" | sed 's/.*: *//' | tr -d ' \r')
    _pt=0; _pg=0
    if [ -f "$_nr" ]; then
        _pt=$(grep -c "Remote Device" "$_nr" 2>/dev/null || true)
        _pg=$(grep -c "Remote Device FFFFFFFF" "$_nr" 2>/dev/null || true)
    fi
    _nerr=0
    [ -f "$_ne" ] && _nerr=$(grep -v "^#" "$_ne" 2>/dev/null | grep -cE "Errors: [1-9]" || true)

    if [ "$_fmst" = "failed" ] || [ "$_fmst" = "inactive" ]; then
        if [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
            # v1.53.3：机头形态（无本地 GPU）——无 GPU 模组就没有 NVSwitch 硬件，
            #   FM 起不来是**必然**，不是故障；旧实现报 ⚠️ 并建议「拉起 FM 后重测」，
            #   而机头拉起 FM 也没用（无硬件可管），属误导。改判平台固有，不给重测建议。
            # v1.54.2：措辞与 GPU 段统一——只陈述「未识别到」，不断言「无模组」
            NVSWITCH_FABRIC="平台固有：未识别到 GPU 模组（Fabric Manager 状态 Active: ${_fmst}）——NVSwitch 域不适用于本形态，模组接入后另行采集验收"
        else
            _seg="⚠️ NVSwitch 域未建立：Fabric Manager 未运行（Active: ${_fmst}）"
            [ -n "$_fstate" ] && _seg="${_seg}；Fabric State=${_fstate}"
            [ -n "$_uuid" ] && _seg="${_seg}；ClusterUUID=${_uuid}"
            [ "${_pt:-0}" -gt 0 ] && _seg="${_seg}；NVLink 对端不可见 ${_pg}/${_pt} 条"
            NVSWITCH_FABRIC="${_seg}。FM 未拉起会使 DCGM 对 NVSwitch 域的诊断整体失败，非 GPU/NVSwitch 硬件故障——拉起 nvidia-fabricmanager 后重测（FM 版本须与驱动一致）"
        fi
    elif [ "$_fmst" = "active" ] && [ "${_nerr:-0}" -gt 0 ]; then
        NVSWITCH_FABRIC="⚠️ NVLink 链路错误计数非零（${_nerr} 项，详见 nvlink_error_count.log）"
    else
        # v1.51.3：以上皆无异常时，用 nvswitch-audit 的可达性矩阵给一句结论
        #   （矩阵里「GPU 之间的连接数」排除 X 自身、0 空槽、-1 无路径后的集合）
        if [ -n "$NSA_LINKS" ]; then
            _nsa_uniq=$(printf '%s' "$NSA_LINKS" | tr '/' '\n' | grep -c .)
            _nsa_txt="${NSA_LINKS} 条 NVLink/对"
            [ -n "${NSA_CNT:-}" ] && _nsa_txt="${_nsa_txt}，NVSwitch ${NSA_CNT} 颗"
            [ -n "${NSA_ARCH:-}" ] && _nsa_txt="${_nsa_txt}、Arch ${NSA_ARCH}"
            if [ "${_nsa_uniq:-0}" -eq 1 ] && [ "${NSA_NOPATH:-0}" -eq 0 ]; then
                NVSWITCH_FABRIC="✅ NVSwitch 域正常：可达性矩阵各对一致（${_nsa_txt}），无不可达项"
            elif [ "${_nsa_uniq:-0}" -eq 1 ]; then
                NVSWITCH_FABRIC="✅ NVSwitch 域正常：可达性矩阵各对一致（${_nsa_txt}）；另有 ${NSA_NOPATH} 格为非 GPU 槽位（-1，正常）"
            else
                NVSWITCH_FABRIC="⚠️ NVSwitch 域连接数不一致（${_nsa_txt}）——部分 GPU 对之间未建立全部链路，核查 NVSwitch 与线缆"
            fi
        fi
    fi
fi

# ─── v1.53.34：NVSwitch 域是 **NVIDIA 专有** 概念 ───
# 非 NVIDIA 平台（AMD/昇腾/国产）根本没有 NVSwitch/Fabric Manager，上面那套判定会把
# 「FM 未运行」渲染成「NVSwitch 域未建立」，客户看到会以为硬件有问题（实测 8×MI300X 整机）。
# 判据用 GPU_PLATFORM（lspci 厂商）；none/mixed/nvidia 保持原行为。
case "${GPU_PLATFORM:-none}" in
    nvidia|mixed|none) : ;;
    *) NVSWITCH_FABRIC="" ;;
esac
