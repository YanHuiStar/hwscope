#!/bin/bash
# =============================================================================
#EN: storage module — block devices, NVMe/SATA SMART health and wear
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/storage/).
#EN:
#EN: Usage:
#EN:   bash modules/08_storage.sh <output-dir>      # collect into <output-dir>/storage/
#EN:   bash modules/08_storage.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only: no hardware state is changed.
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 08_storage.sh — 存储设备（硬盘）信息采集
# 输出目录: <OUTPUT_DIR>/storage/
#
# 覆盖范围：
#   - SATA/SAS/NVMe 全部物理盘
#   - lsblk 设备清单 + 传输类型分类
#   - SMART 健康信息（smartctl）
#   - HDD vs SSD 区分
#   - 分区/挂载情况
#   - SCSI 链路（lsscsi）
# =============================================================================

MODULE_NAME="Storage"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_storage() {
    local output_dir="$1"
    local dir="${output_dir}/storage"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    # WSL 环境检测（虚拟磁盘 ext4.vhdx 不支持 SMART）
    local IS_WSL=0
    grep -qi microsoft /proc/version 2>/dev/null && IS_WSL=1

    # ─── 通用块设备总览 + 分类汇总 + 类型标签（并行采集） ───
    if check_cmd lsblk; then
        run_and_log_parallel 4 \
            "lsblk -o NAME,MODEL,SERIAL,SIZE,TRAN,ROTA,MOUNTPOINT,FSTYPE,TYPE 2>/dev/null" "${dir}/block_devices_all.log" \
            "lsblk -o NAME,TRAN,SIZE,ROTA,MODEL 2>/dev/null | grep -v 'loop' | grep -v 'rom'" "${dir}/block_devices_summary.log" \
            "echo '=== SATA ==='; lsblk -d -o NAME,MODEL,SERIAL,SIZE,ROTA 2>/dev/null | grep 'sata' || true; echo '=== SAS ==='; lsblk -d -o NAME,MODEL,SERIAL,SIZE,ROTA 2>/dev/null | grep 'sas' || true; echo '=== NVMe ==='; lsblk -d -o NAME,MODEL,SERIAL,SIZE,ROTA 2>/dev/null | grep 'nvme' || true; echo '=== USB ==='; lsblk -d -o NAME,MODEL,SERIAL,SIZE,ROTA 2>/dev/null | grep 'usb' || true" "${dir}/block_devices_by_type.log" \
            "echo '=== ROTA=1 (HDD) ==='; lsblk -d -o NAME,MODEL,SIZE,TRAN 2>/dev/null | grep -v 'NAME' | while read n m s t; do rota=\$(cat /sys/block/\$n/queue/rotational 2>/dev/null); [ \"\$rota\" = \"1\" ] && echo \"\$n \$m \$s \$t (HDD)\"; done; echo '=== ROTA=0 (SSD/NVMe) ==='; lsblk -d -o NAME,MODEL,SIZE,TRAN 2>/dev/null | grep -v 'NAME' | while read n m s t; do rota=\$(cat /sys/block/\$n/queue/rotational 2>/dev/null); [ \"\$rota\" = \"0\" ] && echo \"\$n \$m \$s \$t (SSD)\"; done; true" "${dir}/drive_type_ssd_hdd.log"
    else
        run_and_log "lsblk -o NAME,MODEL,SERIAL,SIZE,TRAN,ROTA,MOUNTPOINT,FSTYPE,TYPE 2>/dev/null" "${dir}/block_devices_all.log"
    fi

    # ─── SMART 信息（smartctl 覆盖所有支持 SMART 的盘） ───
    if check_cmd smartctl; then
        if [ "$IS_WSL" -eq 1 ]; then
            # WSL 虚拟磁盘（ext4.vhdx）不支持 SMART，跳过避免误报 WARN
            echo "[SKIP] WSL 虚拟磁盘不支持 SMART，跳过 smartctl 详细检测" > "${dir}/00_skip_smart_wsl.log"
        else
        run_and_log "smartctl --scan 2>&1" "${dir}/smart_scan.log"

        # ─── v1.68.17：RAID 控制器透传盘（smartctl --scan 的 "/dev/bus/0 -d megaraid,N"）───
        #   盘挂在 RAID 卡后但未以 /dev/sdX 暴露时（iMR 未建 VD / 未开 JBOD），lsblk 与 /dev 都看不到，
        #   只有 `smartctl -d megaraid,N /dev/bus/0` 能读到 型号/SN/容量/健康——实测 Supermicro
        #   B200（板载 MegaRAID SAS38xx）960G SSD 如此，旧实现整块盘在报告里消失。
        #   /dev/bus/N 是 smartctl 的伪路径（文件不存在），不能套 -b/-c 判据，直接按 scan 给的 $1 用。
        local mr_jobs=()
        while IFS= read -r _mline; do
            [ -z "$_mline" ] && continue
            local _mdev _mtyp _mid
            _mdev=$(printf '%s' "$_mline" | awk '{print $1}')
            _mtyp=$(printf '%s' "$_mline" | awk '{for(i=1;i<=NF;i++) if($i=="-d"){print $(i+1); exit}}')
            case "$_mtyp" in megaraid,*) ;; *) continue ;; esac
            _mid="${_mtyp#megaraid,}"
            mr_jobs+=("smartctl -a -d $_mtyp $_mdev 2>&1" "${dir}/smart_megaraid_${_mid}.log")
            mr_jobs+=("smartctl -a -d $_mtyp $_mdev 2>/dev/null | grep --line-buffered -iE 'SMART Health Status|Temperature|Percentage used endurance|Accumulated power on' " "${dir}/smart_megaraid_${_mid}_health.log")
        done < <(smartctl --scan 2>/dev/null | grep -E -- ' -d megaraid,')
        [ "${#mr_jobs[@]}" -gt 0 ] && run_and_log_parallel 4 "${mr_jobs[@]}"

        # 找出所有物理盘（非分区、非 dm、非 loop）
        local smart_devs
        smart_devs=$(smartctl --scan 2>/dev/null | grep -vE 'dm-|loop|/dev/disk' | awk '{print $1}' | sort -u)
        if [ -z "$smart_devs" ]; then
            # 回退：从 lsblk 取物理盘
            smart_devs=$(lsblk -d -o NAME 2>/dev/null | grep -vE 'loop|rom' | grep -v 'NAME' | sed 's|^|/dev/|')
        fi

        if [ -n "$smart_devs" ]; then
            local smart_jobs=()
            while IFS= read -r dev; do
                [ -z "$dev" ] && continue
                # smartctl --scan 对 NVMe 输出控制器设备（/dev/nvme0，字符设备），
                # 对 SATA/SAS 输出块设备（/dev/sda）——两者都要接受，否则 NVMe 全被跳过
                [ ! -b "$dev" ] && [ ! -c "$dev" ] && continue
                local dev_short
                dev_short=$(basename "$dev")

                # v1.62.5：**0B 设备不跑 smartctl** —— BMC 虚拟介质（Virtual HDisk/CDROM）
                #   没有 SMART，旧实现照样采、照样记 WARN（实测 B300 上 sdb~sde 全 0B 各记 1 条）。
                # v1.62.16 修正：只判**真正的 0B**，不能把「取不到 SIZE」当 0B ——
                #   NVMe 控制器节点（/dev/nvme0）在 lsblk 里没有 SIZE（lsblk 只列命名空间 nvme0n1），
                #   旧判据「空即跳过」会**整块跳过 NVMe**：实测某机三块 NVMe 全被跳过，
                #   smart 日志只剩一行「跳过」，报告因此判「SMART 健康状态 N/A」。
                #   故：NVMe 用命名空间容量判断，其它设备按 SIZE 判断，只有明确 0B 才跳过。
                local _sz=""
                case "$dev_short" in
                    nvme*)
                        local _ns
                        _ns=$(lsblk -ln -o NAME,TYPE "/dev/${dev_short}" 2>/dev/null | awk '$2=="disk"{print $1; exit}')
                        [ -n "$_ns" ] && _sz=$(lsblk -dno SIZE "/dev/${_ns}" 2>/dev/null | tr -d '[:space:]')
                        ;;
                    *)
                        _sz=$(lsblk -dno SIZE "/dev/${dev_short}" 2>/dev/null | tr -d '[:space:]')
                        ;;
                esac
                if [ "$_sz" = "0B" ] || [ "$_sz" = "0" ]; then
                    { echo "# --- 跳过 ${dev_short}：容量 ${_sz}（BMC 虚拟介质/空设备，无 SMART）---"; } > "${dir}/smart_${dev_short}.log"
                    continue
                fi

                case "$dev_short" in
                    nvme*)
                        smart_jobs+=("smartctl -a '$dev' 2>&1" "${dir}/smart_${dev_short}.log")
                        smart_jobs+=("smartctl -a '$dev' 2>/dev/null | grep --line-buffered -E 'Temperature|Percentage Used|Power On Hours|Data Units|Media Errors|Warning'" "${dir}/smart_${dev_short}_health.log")
                        ;;
                    sd*)
                        # v1.62.5：USB 桥接盘先用 `-d sat` 直采——实测 RE100（0bda:9201 桥）走 SAT
                        #   能拿到 Model/SN/健康/Power_On_Hours/Wear，而裸 `smartctl -a` 只报
                        #   `Unknown USB bridge`（旧实现因此寿命恒 N/A）。SAT 也失败时（虚拟介质）
                        #   输出保留在日志里，内容级豁免已认定属设备形态、不记 WARN。
                        local _dt
                        _dt=$(lsblk -dno TRAN "/dev/${dev_short}" 2>/dev/null | tr -d '[:space:]')
                        if [ "$_dt" = "usb" ]; then
                            smart_jobs+=("smartctl -a -d sat '$dev' 2>&1" "${dir}/smart_${dev_short}.log")
                        else
                            smart_jobs+=("smartctl -a '$dev' 2>&1" "${dir}/smart_${dev_short}.log")
                        fi
                        # v1.48.69：USB 桥接盘不支持 SCSI SMART 透传（走 SAT），`-d scsi` 返回 exit=4
                        # → run_and_log 记 WARN 误报（22.84 的 PHILIPS USB 盘实测）。按传输类型条件添加。
                        if [ "$_dt" != "usb" ]; then
                            smart_jobs+=("smartctl -a -d scsi '$dev' 2>&1" "${dir}/smart_${dev_short}_scsi.log")
                        else
                            { echo "# --- N/A: ${dev_short} 传输类型为 USB（SAT 桥接），不支持 SCSI SMART 命令 ---"
                              echo "# 已跳过 smartctl -d scsi（该调用必然 exit=4，属设备形态而非故障）"; } \
                                > "${dir}/smart_${dev_short}_scsi.log"
                        fi
                        # v1.62.14（审查）：健康摘要同样按传输类型选 `-d` —— 原实现无条件用 `-d sat`，
                        #   内置 SAS 盘 / 部分 SATA 走 SAT 会失败 → 摘要为空（主日志仍有数据，但摘要缺失）。
                        if [ "$_dt" = "usb" ]; then
                            smart_jobs+=("smartctl -a -d sat '$dev' 2>/dev/null | grep --line-buffered -iE 'Temperature|Reallocated|Pending|Offline|Current|Read Error|Write Error|Spin_Up|Hours|Power_Cycle|SAS|Wear|SMART overall'" "${dir}/smart_${dev_short}_health.log")
                        else
                            smart_jobs+=("smartctl -a '$dev' 2>/dev/null | grep --line-buffered -iE 'Temperature|Reallocated|Pending|Offline|Current|Read Error|Write Error|Spin_Up|Hours|Power_Cycle|SAS|Wear|SMART overall'" "${dir}/smart_${dev_short}_health.log")
                        fi
                        ;;
                    hd*|vd*)
                        smart_jobs+=("smartctl -a '$dev' 2>&1" "${dir}/smart_${dev_short}.log")
                        ;;
                esac
            done < <(printf '%s\n' "$smart_devs")
            [ "${#smart_jobs[@]}" -gt 0 ] && run_and_log_parallel 8 "${smart_jobs[@]}"
        fi
        fi  # IS_WSL
    else
        echo -e "${YELLOW}[SKIP] 未安装 smartctl（apt install smartmontools）${NC}"
    fi

    # ─── SCSI/SAS 设备链路 + 磁盘分区和挂载（并行） ───
    local storage_tail_jobs=()
    if check_cmd lsscsi; then
        storage_tail_jobs+=("lsscsi -v 2>&1" "${dir}/lsscsi_all.log")
        storage_tail_jobs+=("lsscsi --long 2>&1" "${dir}/lsscsi_detail.log")
    fi
    storage_tail_jobs+=("df -h" "${dir}/df_h.log")
    storage_tail_jobs+=("mount" "${dir}/mount.log")
    storage_tail_jobs+=("cat /proc/partitions" "${dir}/proc_partitions.log")
    run_and_log_parallel 5 "${storage_tail_jobs[@]}"
    local storage_ret=$?
    [ "$storage_ret" -ne 0 ] && echo -e "${YELLOW}[WARN] 存储采集部分失败，请检查日志${NC}" >&2 

    # ─── 盘一览清单（name|type|size|model|sn|fw|bdf|power_on|power_cyc|spare）───
    {
        echo "# disk inventory: name|type|size|model|serial|firmware|bdf|power_on_hours|power_cycles|spare_percent"
        # NVMe
        for ndev in /dev/nvme*n1; do
            [ -b "$ndev" ] || continue
            local nname
            nname=$(basename "$ndev")
            local ctrl="${nname%n1}"
            local nsize
            nsize=$(lsblk -d -n -o SIZE "$ndev" 2>/dev/null | tr -d ' ')
            local nmodel
            nmodel=$(cat "/sys/block/${nname}/device/model" 2>/dev/null | xargs)
            local nsn
            nsn=$(cat "/sys/block/${nname}/device/serial" 2>/dev/null | xargs)
            local nfw
            nfw=$(cat "/sys/block/${nname}/device/firmware_rev" 2>/dev/null | xargs)
            local nbdf
            nbdf=$(basename "$(readlink -f "/sys/class/nvme/${ctrl}/device" 2>/dev/null)" 2>/dev/null | sed 's/^0000://')
            local npo="" npc="" nspare=""
            if check_cmd nvme; then
                local nsmart
                nsmart=$(nvme smart-log "$ndev" 2>/dev/null)
                npo=$(echo "$nsmart" | grep "power_on_hours" | awk '{print $3}')
                npc=$(echo "$nsmart" | grep "power_cycles" | awk '{print $3}')
                # v1.43.7 修复：nvme smart-log 字段是 percentage_used（非 percent_used——少 age 子串匹配不到）
                nspare=$(echo "$nsmart" | grep "percentage_used" | awk '{print $3}')
                # percentage_used 是已用百分比，Spare% = 100 - used（先去 % 再算术，防 "3%" 语法错误）
                if [ -n "$nspare" ]; then
                    nspare=$(echo "$nspare" | tr -d '%')
                    if [[ "$nspare" =~ ^[0-9]+$ ]]; then nspare=$((100 - nspare)); else nspare="N/A"; fi
                fi
                # v1.48.90：NVMe 错误日志（盘级错误历史）——SMART 只给健康度与计数，
                #   错误日志才有**每一次错误的类型/时间戳/LBA**，是判断「盘曾经出过错」的直接证据
                #   （如 Invalid Field / Write Fault / Unsafe Shutdown 会指向掉电或线缆问题）。
                #   落盘为独立文件（按盘名区分），report 端按盘聚合展示。
                nvme error-log "$ndev" > "${dir}/nvme_error_${nname}.log" 2>/dev/null || true
            fi
            # nvme 命令缺失时 fallback smartctl（smart_<dev>_health.log 的 "Percentage Used"）
            if [ -z "$nspare" ] && [ -f "${dir}/smart_${nname}_health.log" ]; then
                nspare=$(grep -i "Percentage Used" "${dir}/smart_${nname}_health.log" | awk '{print $3}' | tr -d '%')
                if [[ "$nspare" =~ ^[0-9]+$ ]]; then nspare=$((100 - nspare)); else nspare=""; fi
            fi
            [ -z "$npo" ] && npo="0"; [ -z "$npc" ] && npc="0"; [ -z "$nspare" ] && nspare="N/A"
            echo "${nname}|NVMe|${nsize:-N/A}|${nmodel:-N/A}|${nsn:-N/A}|${nfw:-N/A}|${nbdf:-N/A}|${npo}|${npc}|${nspare}%"
        done
        # SATA/SAS（sd[a-z] + sd[a-z][a-z] 覆盖 >26 盘场景；分区号过滤：仅 /sys/block 下的物理盘）
        for sdev in /dev/sd[a-z] /dev/sd[a-z][a-z]; do
            [ -b "$sdev" ] || continue
            local sname
            sname=$(basename "$sdev")
            # 排除分区（sda1 等）：物理盘在 /sys/block 有直接条目
            [ -d "/sys/block/${sname}" ] || continue
            local sz
            sz=$(blockdev --getsize64 "$sdev" 2>/dev/null)
            # blockdev 缺失时回退 lsblk 字节数（防极简系统/容器静默丢盘）
            if [ -z "$sz" ] && check_cmd lsblk; then
                sz=$(lsblk -b -d -n -o SIZE "$sdev" 2>/dev/null | tr -d ' ')
            fi
            [ -z "$sz" ] || [ "$sz" = "0" ] && continue
            local ssize
            ssize=$(lsblk -d -n -o SIZE "$sdev" 2>/dev/null | tr -d ' ')
            local smodel="" ssn="" sfw="" stype="SATA"
            # v1.61.0：接口类型以 lsblk 的 TRAN 为准——原实现默认 SATA、只按 smartctl 文案区分 SATA/SAS，
            #   于是 **USB 移动盘/U 盘被写成 SATA**（实测一台 B300 系统盘 TRAN=usb 被计成内置 SATA）。
            local stype_tran=""
            stype_tran=$(lsblk -d -n -o TRAN "/dev/${sname}" 2>/dev/null | xargs)
            case "$(printf '%s' "$stype_tran" | tr 'A-Z' 'a-z')" in
                usb) stype="USB" ;;
                sas) stype="SAS" ;;
                sata) stype="SATA" ;;
                nvme) stype="NVMe" ;;
            esac
            # 无法从 TRAN 判定时再看 removable 位（U 盘常见 removable=1）
            if [ -z "$stype_tran" ] && [ "$(cat "/sys/block/${sname}/removable" 2>/dev/null)" = "1" ]; then
                stype="USB"
            fi
            if check_cmd smartctl; then
                local sinfo
                sinfo=$(smartctl -i "$sdev" 2>/dev/null)
                ssn=$(echo "$sinfo" | grep "Serial Number:" | awk '{print $3}')
                smodel=$(echo "$sinfo" | grep "Device Model:" | cut -d':' -f2- | xargs)
                sfw=$(echo "$sinfo" | grep "Firmware Version:" | awk '{print $3}')
                # SCSI 格式回退（RAID 逻辑盘/SAS：Serial number:/Product:/Revision:，ATA 关键字匹配不到）
                [ -z "$ssn" ] && ssn=$(echo "$sinfo" | grep --line-buffered -iE "^Serial number:" | cut -d: -f2- | xargs)
                [ -z "$smodel" ] && smodel=$(echo "$sinfo" | grep --line-buffered -iE "^Product:" | cut -d: -f2- | xargs)
                [ -z "$sfw" ] && sfw=$(echo "$sinfo" | grep --line-buffered -iE "^Revision:" | cut -d: -f2- | xargs)
                # 类型区分：SATA 盘有 "SATA Version is"；SAS 盘走 SCSI 格式（Product:/Serial number:）或 Transport protocol 明确为 SAS
                # （注意：Transport protocol 行对 SATA 盘也输出 "Transport protocol: SATA"，必须值判断，勿无条件判 SAS）
                # USB 盘也可能报 "SATA Version is"（桥接芯片），已判 USB 就不要被覆盖
                if [ "$stype" = "USB" ]; then :
                elif echo "$sinfo" | grep -qi "SATA Version is"; then stype="SATA"
                elif echo "$sinfo" | grep -qiE "^Product:|^Serial number:" || echo "$sinfo" | grep -qi "Transport protocol:.*SAS"; then stype="SAS"; fi
            fi
            [ -z "$smodel" ] && smodel=$(cat "/sys/block/${sname}/device/model" 2>/dev/null | xargs)
            [ -z "$ssn" ] && ssn=$(cat "/sys/block/${sname}/device/serial" 2>/dev/null | xargs)
            # SMART 属性只查一次缓存到变量（原实现每盘 4 次 smartctl -A，24 盘阵列显著拖慢）
            local sattrs=""
            check_cmd smartctl && sattrs=$(smartctl -A "$sdev" 2>/dev/null)
            local spo
            spo=$(echo "$sattrs" | grep --line-buffered -i "Power_On_Hours" | awk '{print $NF; exit}')
            if [ -z "$spo" ] || ! echo "$spo" | grep -qE "^[0-9]+$"; then spo="0"; fi
            local spc
            spc=$(echo "$sattrs" | grep --line-buffered -i "Power_Cycle" | awk '{print $NF; exit}')
            if [ -z "$spc" ] || ! echo "$spc" | grep -qE "^[0-9]+$"; then spc="0"; fi
            echo "${sname}|${stype}|${ssize:-N/A}|${smodel:-N/A}|${ssn:-N/A}|${sfw:-N/A}|N/A|${spo}|${spc}|N/A"
        done
    } > "${dir}/disk_inventory.csv" 2>/dev/null || true

    # ─── v1.68.17：RAID 透传盘补进盘清单（megaraid_N，OS 无块设备所以 lsblk 看不到）───
    #   按 SN 去重：有的机器同一块盘同时以 /dev/sda 和 megaraid,0 出现（实测 5611785 同类机），
    #   已有同 SN 的 sd 行就不再重复计；容量取 smartctl User Capacity 的字节值折算 GiB。
    {
        for _mlog in "${dir}"/smart_megaraid_*.log; do
            [ -f "$_mlog" ] || continue
            case "$_mlog" in *_health.log) continue ;; esac
            _mname=$(basename "$_mlog" .log)          # smart_megaraid_3 → megaraid_3
            _mname="${_mname#smart_}"
            _msn=$(grep -m1 -iE '^Serial number:' "$_mlog" 2>/dev/null | cut -d: -f2- | xargs)
            [ -z "$_msn" ] && _msn=$(grep -m1 -iE '^Serial Number:' "$_mlog" 2>/dev/null | cut -d: -f2- | xargs)
            if [ -n "$_msn" ] && grep -q "|${_msn}|" "${dir}/disk_inventory.csv" 2>/dev/null; then
                continue
            fi
            _mmdl=$(grep -m1 -iE '^Product:' "$_mlog" 2>/dev/null | cut -d: -f2- | xargs)
            [ -z "$_mmdl" ] && _mmdl=$(grep -m1 -iE '^Device Model:' "$_mlog" 2>/dev/null | cut -d: -f2- | xargs)
            _mfw=$(grep -m1 -iE '^Revision:' "$_mlog" 2>/dev/null | cut -d: -f2- | xargs)
            [ -z "$_mfw" ] && _mfw=$(grep -m1 -iE '^Firmware Version:' "$_mlog" 2>/dev/null | cut -d: -f2- | xargs)
            # 容量：User Capacity: 960,197,124,096 bytes [960 GB] → 894.3G（GiB 口径，与 lsblk 一致）
            _mcap=$(grep -m1 -iE '^User Capacity:' "$_mlog" 2>/dev/null | grep -oE '[0-9,]+ bytes' | grep -oE '[0-9]+' | tr -d '\n')
            _msize="N/A"
            if [ -n "$_mcap" ]; then
                _msize=$(awk -v b="$_mcap" 'BEGIN{printf "%.1fG", b/1024/1024/1024}')
            fi
            _mtype=SAS
            grep -qiE '^Transport protocol:.*NVMe' "$_mlog" 2>/dev/null && _mtype=NVMe
            _mpo=$(grep -m1 -iE 'Accumulated power on time' "$_mlog" 2>/dev/null | grep -oE '[0-9]+:[0-9]+' | head -1 | cut -d: -f1)
            _mspare="N/A"
            _mused=$(grep -m1 -iE '^Percentage used endurance indicator:' "$_mlog" 2>/dev/null | grep -oE '[0-9]+' | head -1)
            if [ -n "$_mused" ] && [ "$_mused" -le 100 ] 2>/dev/null; then
                _mspare="$((100 - _mused))%"
            fi
            echo "${_mname}|${_mtype}|${_msize}|${_mmdl:-N/A}|${_msn:-N/A}|${_mfw:-N/A}|N/A|${_mpo:-0}|0|${_mspare}"
        done
    } >> "${dir}/disk_inventory.csv" 2>/dev/null || true

# NOTE: smart_N.log, smart_N_health.log, smart_N_scsi.log are generated per disk
    # NOTE: sysfs_*/info.log, sysfs_*/all_fields.log are generated per PSU (conditional)
    write_manifest "${dir}/manifest.txt" \
        "block_devices_all" "block_devices_all.log" \
        "block_devices_summary" "block_devices_summary.log" \
        "block_devices_by_type" "block_devices_by_type.log" \
        "drive_type_ssd_hdd" "drive_type_ssd_hdd.log" \
        "smart_scan" "smart_scan.log" \
        "lsscsi_all" "lsscsi_all.log" \
        "lsscsi_detail" "lsscsi_detail.log" \
        "df_h" "df_h.log" \
        "mount" "mount.log" \
        "proc_partitions" "proc_partitions.log" \
        "disk_inventory" "disk_inventory.csv"

    # v1.56.11：条件产出的文件改为**产出时才登记**（AGENTS v1.52.4）——
    #   原实现把它们写在主 write_manifest 里，未产出时 manifest 指向不存在的文件，
    #   「真没采到」与「本来就不产出」无法区分。判据与 07_network 的 mlxlink_failures 一致。
    [ -f "${dir}/00_skip_smart_wsl.log" ] && write_manifest --append "${dir}/manifest.txt" "skip_smart_wsl" "00_skip_smart_wsl.log"
    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_storage "$1"
fi
