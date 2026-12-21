#!/bin/bash
# =============================================================================
#EN: bmc module — BMC/IPMI inventory, SEL, FRU (in-band and out-of-band), Redfish
#EN:
#EN: Normally executed by hwscope.sh; it can also run standalone for a single
#EN: component re-collection (one log file per command, written under <dir>/bmc/).
#EN:
#EN: Usage:
#EN:   bash modules/12_bmc.sh <output-dir>      # collect into <output-dir>/bmc/
#EN:   bash modules/12_bmc.sh -h [zh]           # this help
#EN:
#EN: Notes:
#EN:   - Read-only: no hardware state is changed.
#EN:   - Missing tools are reported as [SKIP], the module still finishes.
#EN:   - Declares its output files through write_manifest so the report generator
#EN:     stays decoupled from file names.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 12_bmc.sh — BMC/IPMI 信息采集
# 输出目录: <OUTPUT_DIR>/bmc/
# =============================================================================

MODULE_NAME="BMC"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
# 统一帮助（默认英文；`-h zh` 切中文）
parse_help "$@"

run_bmc() {
    local output_dir="$1"
    # 加载配置（如果存在）
    local conf_file="${SCRIPT_DIR}/../conf/hwscope.conf"
    [ -f "$conf_file" ] && source "$conf_file"

    local dir="${output_dir}/bmc"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    # ─── 本地 IPMI（OS 内 /dev/ipmi0） ───
    if check_cmd ipmitool; then
        # v1.48.57：IPMI 命令统一加超时——BMC 慢/无响应时单命令无限挂起会拖垮整模块（曾致 PSU/FAN/BMC/Power 4 模块 300s 超时）
        # v1.49.9：分级超时 + 全项目共享 IPMI 快照（详见 lib/common.sh 的 ipmi_snapshot 说明）。
        #   ① 最贵的 sensor list / sdr list 走快照：全项目原共 7 次 sensor list + 3 次 sdr list，
        #      慢机单次 200s+ → 累计 1000s+，把 BMC 打满。现改为全局只跑一次、各模块派生。
        #   ② 其余命令按代价分三级超时：轻（chassis/guid/power/lan/mc）30s、
        #      中（sel/fru）90s、慢（sdr/sensor）240s。一刀切 30s 会把慢机的 sdr/sensor 全砍掉。
        local ipmi_fast="timeout ${IPMI_TIMEOUT_FAST:-30}"; check_cmd timeout || ipmi_fast=""
        local ipmi_to="timeout ${IPMI_TIMEOUT:-90}"; check_cmd timeout || ipmi_to=""
        # 并发 4 → 2：IPMI 走 KCS 单通道，多个 ipmitool 并发只在 BMC 侧排队，反而互相拖慢。
        run_and_log_parallel 2 \
            "${ipmi_fast} bash -c \"ipmitool mc info 2>&1\"" "${dir}/ipmi_mc.log" \
            "${ipmi_to} bash -c \"ipmitool sel list 2>&1\"" "${dir}/ipmi_sel.log" \
            "${ipmi_to} bash -c \"ipmitool sel elist 2>&1\"" "${dir}/ipmi_sel_elist.log" \
            "${ipmi_fast} bash -c \"ipmitool chassis status 2>&1\"" "${dir}/ipmi_chassis.log" \
            "${ipmi_fast} bash -c \"ipmitool chassis power status 2>&1\"" "${dir}/ipmi_power.log" \
            "${ipmi_fast} bash -c \"ipmitool lan print 1 2>&1\"" "${dir}/ipmi_lan1.log" \
            "${ipmi_fast} bash -c \"ipmitool lan print 2 2>&1\"" "${dir}/ipmi_lan2.log" \
            "for ch in 1 2 3 4 5 6 7 8 9 10 11; do echo \"=== Channel \$ch ===\"; ${ipmi_fast} ipmitool lan print \$ch 2>&1 | grep --line-buffered -E 'IP Address |MAC Address|IP Address Source' ; done; true" "${dir}/ipmi_lan_all.log" \
            "${ipmi_fast} bash -c \"ipmitool bmc guid 2>&1\"" "${dir}/ipmi_bmc_guid.log" \
            "${ipmi_fast} bash -c \"ipmitool user list 1 2>&1\"" "${dir}/ipmi_users.log" \
        # 共享快照：sensor list / sdr list 各只跑一次（全项目共用），本模块先落盘两份主日志
        _ss=$(ipmi_snapshot sensors)
        [ -n "$_ss" ] && [ -f "$_ss" ] && cp "$_ss" "${dir}/ipmi_sensors.log" 2>/dev/null || snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 sensor/sdr 命令超时）' "${dir}/ipmi_sensors.log"
        _sd=$(ipmi_snapshot sdr)
        [ -n "$_sd" ] && [ -f "$_sd" ] && cp "$_sd" "${dir}/ipmi_sdr.log" 2>/dev/null || snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 sensor/sdr 命令超时）' "${dir}/ipmi_sdr.log"
        # v1.49.9：temp/fan/volt/power 四份**从快照派生**（原为各跑一次 sensor list，慢机上等于多拷打 BMC 4 次）
        for _kind in temp fan volt; do
            ipmi_snapshot_derive "$_ss" "${dir}/ipmi_sensors_${_kind}.log" "$_kind" || snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 sensor/sdr 命令超时）' "${dir}/ipmi_sensors_${_kind}.log"
        done
        ipmi_snapshot_derive "$_ss" "${dir}/ipmi_sensors_power.log" 'power|watt' || snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 sensor/sdr 命令超时）' "${dir}/ipmi_sensors_power.log"
        # ipmi_fru.log 与 ipmi_fru_all.log 内容相同（同一条命令），只跑一次后复制，省一次 2-5s 的 BMC 查询
        # v1.62.19：全量 FRU 改为**共享快照**（全局只真正跑一次 `ipmitool fru print`）——
        #   原来 bmc 全量 1 次 + 摘要 2 次 + psu 1 次共 4 次，Dell 机上单次约 9s。
        _sfru=$(ipmi_snapshot fru)
        if [ -n "$_sfru" ] && [ -f "$_sfru" ]; then
            cp "$_sfru" "${dir}/ipmi_fru_all.log" 2>/dev/null || true
        else
            snapshot_na 'IPMI 快照不可用（ipmitool 缺失或 fru print 超时）' "${dir}/ipmi_fru_all.log"
        fi
        cp "${dir}/ipmi_fru_all.log" "${dir}/ipmi_fru.log" 2>/dev/null || true

        # v1.62.19：**摘要改为本地派生**（原来为了它又跑 2 次 `ipmitool fru print`，Dell 机上单次 ~9s，
        #   整个摘要实测 27s）。结构与字段名保持不变（Product / Board / Chassis 三段 + 相同 grep 集合），
        #   报告端解析无需改动；`grep -v '^#'` 排除日志头（头部命令行本身含这些字段名，不过滤会自匹配）。
        if [ -s "${dir}/ipmi_fru.log" ]; then
            run_and_log "{ echo '=== Product (整机) ==='; grep -v '^#' '${dir}/ipmi_fru.log' | grep -E 'Product Manufacturer|Product Name|Product Part Number|Product Serial|Product Asset' || true; echo ''; echo '=== Board (主板) ==='; grep -v '^#' '${dir}/ipmi_fru.log' | grep -E 'Board Mfg|Board Product|Board Serial|Board Part Number' || true; echo ''; echo '=== Chassis (机箱) ==='; grep -v '^#' '${dir}/ipmi_fru.log' | grep -E 'Chassis Serial|Chassis Part' || true; }" "${dir}/ipmi_fru_summary.log"
        fi
    else
        echo -e "${YELLOW}[SKIP] ipmitool not found${NC}"
    fi

    # ─── 远程 BMC（通过配置 IP，加 8s 超时防卡死；密码经 IPMI_PASSWORD 环境变量传递，命令字符串不含密码，杜绝明文落盘） ───
    if [ -n "$BMC_IP" ] && check_cmd ipmitool; then
        echo -e "${BLUE}[BMC] Remote BMC: ${BMC_IP}${NC}"
        export IPMI_PASSWORD="${BMC_PASS}"
        # -E: 从 IPMI_PASSWORD 环境变量读密码（无 -E 会交互式等密码，被 timeout 杀掉）；timeout 缺失兜底（精简容器）
        local bmc_timeout="timeout ${IPMI_TIMEOUT:-30}"
        check_cmd timeout || bmc_timeout=""
        local ipmi_cmd="${bmc_timeout} ipmitool -E -H ${BMC_IP} -U ${BMC_USER} -I ${BMC_INTERFACE}"

        run_and_log_parallel 4 \
            "${ipmi_cmd} fru print" "${dir}/remote_bmc_fru.log" \
            "${ipmi_cmd} mc info" "${dir}/remote_bmc_mc.log" \
            "${ipmi_cmd} sensor list" "${dir}/remote_bmc_sensors.log" \
            "${ipmi_cmd} sel list" "${dir}/remote_bmc_sel.log" \
            "${ipmi_cmd} chassis status" "${dir}/remote_bmc_chassis.log"

        # v1.54.18：**并发抢占 IPMI 会话**的兜底重试。
        #   实测（DGX A100，BMC 固件 0.18）：4 条并发 + 紧随其后的校验会话超过 BMC 并发上限时，
        #   5 条命令会在 0.1~0.2s 内**同时**返回 "Unable to establish IPMI v2 / RMCP+ session"，
        #   看起来像"密码错"，实则 BMC 没有空闲会话（间隔几分钟再跑就又正常）。
        #   处理：对含该报错的日志**串行**重试一次（间隔 3s），仍失败才认作真失败。
        _bmc_retry_serial() {
            local _log="$1" _cmd="$2"
            grep -q "Unable to establish IPMI" "$_log" 2>/dev/null || return 0
            sleep 3
            run_and_log "$_cmd" "$_log"
            if grep -q "Unable to establish IPMI" "$_log" 2>/dev/null; then
                echo -e "${YELLOW}[WARN] $(basename "$_log") 仍无法建立 IPMI 会话（BMC 会话已满或凭据不可用）${NC}" >&2
            else
                [ "${QUIET:-0}" -eq 1 ] 2>/dev/null || echo -e "${CYAN}[INFO] $(basename "$_log") 串行重试成功（原为并发抢占 BMC 会话）${NC}" >&2
            fi
        }
        # v1.68.4：首轮 5 项全失败时只串行探一条（mc info）：
        #   探不通 → 跳过其余 4 项重试（每条 20s 超时，省 ~80s）；探通 → 其余 4 项照常串行重试。
        _all_fail=1
        for _l in mc chassis sel sensors fru; do
            grep -q "Unable to establish IPMI" "${dir}/remote_bmc_${_l}.log" 2>/dev/null || { _all_fail=0; break; }
        done
        if [ "${_all_fail}" -eq 1 ] && [ -f "${dir}/remote_bmc_mc.log" ]; then
            sleep 3
            run_and_log "${ipmi_cmd} mc info" "${dir}/remote_bmc_mc.log"
            if grep -q "Unable to establish IPMI" "${dir}/remote_bmc_mc.log" 2>/dev/null; then
                echo -e "${YELLOW}[WARN] 带外通路不通（探针 mc info 仍失败）——跳过其余 4 项串行重试（省约 80s）${NC}" >&2
            else
                echo -e "${CYAN}[INFO] 串行探针成功（原为并发抢占 BMC 会话）——其余 4 项照常重试${NC}"
                _bmc_retry_serial "${dir}/remote_bmc_chassis.log" "${ipmi_cmd} chassis status"
                _bmc_retry_serial "${dir}/remote_bmc_sel.log"     "${ipmi_cmd} sel list"
                _bmc_retry_serial "${dir}/remote_bmc_sensors.log" "${ipmi_cmd} sensor list"
                _bmc_retry_serial "${dir}/remote_bmc_fru.log"     "${ipmi_cmd} fru print"
            fi
        else
            _bmc_retry_serial "${dir}/remote_bmc_mc.log"      "${ipmi_cmd} mc info"
            _bmc_retry_serial "${dir}/remote_bmc_chassis.log" "${ipmi_cmd} chassis status"
            _bmc_retry_serial "${dir}/remote_bmc_sel.log"     "${ipmi_cmd} sel list"
            _bmc_retry_serial "${dir}/remote_bmc_sensors.log" "${ipmi_cmd} sensor list"
            _bmc_retry_serial "${dir}/remote_bmc_fru.log"     "${ipmi_cmd} fru print"
        fi

        # v1.54.19：带外**全部**失败时给出一份排查清单。
        #   实测 DGX A100：BMC 网页/Redfish 能登、带内 KCS 正常，但本机走 lanplus 一律
        #   "Unable to establish IPMI v2 / RMCP+ session"（0.1~0.3s 即失败），而**从另一台主机
        #   用同一账号密码却能成功** —— 说明不是密码、不是 OS，而是「该主机 → BMC 的 IPMI-LAN 通路」。
        _fail_n=$(grep -l "Unable to establish IPMI" "${dir}"/remote_bmc_*.log 2>/dev/null | wc -l)
        if [ "${_fail_n:-0}" -ge 5 ]; then
            echo -e "${YELLOW}[WARN] 带外 5 项全部失败——请按下面顺序排查（不是密码问题时的常见原因）${NC}" >&2
            echo -e "       ① BMC 侧是否允许「IPMI over LAN」/ 是否有 IP 访问白名单（网页 → 设置 → 网络/IPMI）" >&2
            echo -e "       ② 本机到 BMC 的 UDP 623 是否被拦：ping $BMC_IP ｜ sudo ufw status ｜ 交换机 ACL" >&2
            echo -e "       ③ cipher suite 不匹配：手工试 ipmitool -E -C 17 -I lanplus -H $BMC_IP -U $BMC_USER mc info" >&2
            echo -e "       ④ 对照测试：换一台主机用同账号同密码跑 ipmitool mc info，若成功即定位为本机↔BMC 通路" >&2
        fi
    else
        # v1.56.9：区分两种情形——「本次探测到地址、但未提供密码」与「根本没有地址」，
        #   否则与主流程「已探测到 BMC 地址 …」的提示互相矛盾
        if [ -n "${BMC_IP_DETECTED:-}" ]; then
            echo -e "${YELLOW}[SKIP] 已探测到 BMC 地址 ${BMC_IP_DETECTED}，本次未提供密码——带外未采（仅带内 KCS）${NC}"
        else
            if [ "${BMC_UNREACHABLE:-0}" = "1" ]; then
                echo -e "${YELLOW}[SKIP] 带外 BMC 地址不可达（启动时已做连通性测试）——跳过带外 IPMI 与 Redfish 采集${NC}"
            else
                echo -e "${YELLOW}[SKIP] 未配置带外 BMC 地址（BMC_IP 为空）${NC}"
            fi
        fi
    fi

    # ─── HGX 基板 BMC（独立管理 GPU/NVSwitch，加 8s 超时防卡死；仅配置了 HGX_BMC_IP 时启用） ───
    if [ -n "$HGX_BMC_IP" ] && check_cmd ipmitool; then
        echo -e "${BLUE}[BMC] HGX Baseboard BMC: ${HGX_BMC_IP}${NC}"
        export IPMI_PASSWORD="${HGX_BMC_PASS}"
        local hgx_timeout="timeout ${IPMI_TIMEOUT:-30}"
        check_cmd timeout || hgx_timeout=""
        local hgx_cmd="${hgx_timeout} ipmitool -E -H ${HGX_BMC_IP} -U ${HGX_BMC_USER} -I ${BMC_INTERFACE}"

        run_and_log_parallel 4 \
            "${hgx_cmd} fru print 2>&1" "${dir}/hgx_bmc_fru.log" \
            "${hgx_cmd} sensor list 2>&1" "${dir}/hgx_bmc_sensors.log" \
            "${hgx_cmd} sdr list 2>&1" "${dir}/hgx_bmc_sdr.log" 
    else
        echo -e "${YELLOW}[SKIP] 未配置 HGX 基板 BMC 地址${NC}"
    fi

    # ─── Redfish 检查（如果装了 curl/jq；密码经 CURL_NETRC 临时文件传递，不落盘日志） ───
    if [ -n "$BMC_IP" ] && check_cmd curl; then
        echo -e "${BLUE}[BMC] Redfish API check: ${BMC_IP}${NC}"
        # 临时 netrc（权限 600，用完即删）：curl --netrc-file 读取，命令字符串不含密码
        # 中断/超时也清理（模块被 timeout 杀时 trap 兜底，防密码文件残留 /tmp）
        # v1.54.9（外部审查 P5）：优先落在 /dev/shm（tmpfs，重启即清）——弥补 kill -9 / OOM 时
        #   trap 来不及执行导致的密码文件残留；/dev/shm 不可用时退回默认临时目录。
        NETRC_TMP=$(mktemp -p /dev/shm 2>/dev/null || mktemp)
        chmod 600 "$NETRC_TMP"
        trap 'rm -f "$NETRC_TMP"' EXIT INT TERM
        printf 'machine %s login %s password %s\n' "$BMC_IP" "$BMC_USER" "$BMC_PASS" > "$NETRC_TMP"
        # ─── FirmwareInventory（v1.48.46）：AMI BMC 固件完整版——ipmitool mc info 只给主次（1.01），
        # FirmwareInventory 给完整号（1.01.00）；BIOS/CPLD/PSU 成员 Version 空 = AMI 实现不填——如实采集不伪造
        run_and_log_parallel 6 \
            "bash ${SCRIPT_DIR}/../tools/redfish_system_get.sh ${BMC_IP} '${NETRC_TMP}'" "${dir}/redfish_system.log" \
            "curl -sk --connect-timeout 5 --max-time 30 --netrc-file '${NETRC_TMP}' https://${BMC_IP}/redfish/v1/Managers 2>&1" "${dir}/redfish_managers.log" \
            "bash ${SCRIPT_DIR}/../tools/redfish_chassis_list.sh ${BMC_IP} '${NETRC_TMP}'" "${dir}/redfish_chassis.log" \
            "bash ${SCRIPT_DIR}/../tools/redfish_extra_list.sh ${BMC_IP} '${NETRC_TMP}'" "${dir}/redfish_extra.log" \
            "bash ${SCRIPT_DIR}/../tools/redfish_fw_list.sh ${BMC_IP} '${NETRC_TMP}'" "${dir}/redfish_fw_versions.log" \
            "curl -sk --connect-timeout 5 --max-time 30 --netrc-file '${NETRC_TMP}' 'https://${BMC_IP}/redfish/v1/' 2>&1" "${dir}/redfish_service_root.log" \
            "curl -sk --connect-timeout 5 --max-time 30 --netrc-file '${NETRC_TMP}' 'https://${BMC_IP}/redfish/v1/JsonSchemas' 2>&1" "${dir}/redfish_jsonschemas.log" \
            "curl -sk --connect-timeout 5 --max-time 30 --netrc-file '${NETRC_TMP}' 'https://${BMC_IP}/redfish/v1/\$metadata' 2>&1" "${dir}/redfish_metadata.log"  # v1.68.39：服务能力快照（接口清单/架构，均为单次 GET）
        # v1.68.25：AMI MegaRAC BMC 的 Web 后端 API（不是 Redfish）——实测 ASUS ESC N8-E11 的
        #   Redfish 不暴露 HGX 资源，但 /api/host_inventory/* 有 HGX 固件清单与模组底板型号；
        #   非 AMI BMC 会登录失败快速退出（不产生文件、不影响其它采集）
        run_and_log "bash ${SCRIPT_DIR}/../tools/ami_bmc_api.sh ${BMC_IP} '${NETRC_TMP}' '${dir}'" "${dir}/ami_api.log"
        rm -f "$NETRC_TMP"

        # v1.67.10：**这个并行块已被「行尾注释 + 漏续行符」搞坏过两次**（一次 chassis、一次 extra）——
        #   漏续行符会把后面那对挤出参数列表、单独成命令失败，而且**没有任何报错**（实测那轮
        #   bmc/redfish_fw_versions.log 直接缺失，报告少了固件合规/Redfish 明细）。加运行期自检：
        for _rf_exp in redfish_system redfish_managers redfish_chassis redfish_extra redfish_fw_versions redfish_service_root redfish_jsonschemas redfish_metadata; do
            [ -f "${dir}/${_rf_exp}.log" ] || \
                echo -e "${YELLOW}[WARN]${NC} Redfish 采集产物缺失: ${_rf_exp}.log（检查 run_and_log_parallel 参数配对/续行符）" >&2
        done
        trap - EXIT INT TERM
    fi

write_manifest "${dir}/manifest.txt" \
        "ipmi_fru" "ipmi_fru.log" \
        "ipmi_mc" "ipmi_mc.log" \
        "ipmi_sensors" "ipmi_sensors.log" \
        "ipmi_sdr" "ipmi_sdr.log" \
        "ipmi_sel" "ipmi_sel.log" \
        "ipmi_sel_elist" "ipmi_sel_elist.log" \
        "ipmi_chassis" "ipmi_chassis.log" \
        "ipmi_power" "ipmi_power.log" \
        "ipmi_lan1" "ipmi_lan1.log" \
        "ipmi_lan2" "ipmi_lan2.log" \
        "ipmi_lan_all" "ipmi_lan_all.log" \
        "ipmi_bmc_guid" "ipmi_bmc_guid.log" \
        "ipmi_users" "ipmi_users.log" \
        "ipmi_fru_all" "ipmi_fru_all.log" \
        "ipmi_fru_summary" "ipmi_fru_summary.log" \
        "ipmi_sensors_temp" "ipmi_sensors_temp.log" \
        "ipmi_sensors_fan" "ipmi_sensors_fan.log" \
        "ipmi_sensors_volt" "ipmi_sensors_volt.log" \
        "ipmi_sensors_power" "ipmi_sensors_power.log" \

    # v1.56.11：条件产出的文件改为**产出时才登记**（AGENTS v1.52.4）——
    #   原实现把它们写在主 write_manifest 里，未产出时 manifest 指向不存在的文件，
    #   「真没采到」与「本来就不产出」无法区分。判据与 07_network 的 mlxlink_failures 一致。
    [ -f "${dir}/remote_bmc_fru.log" ] && write_manifest --append "${dir}/manifest.txt" "remote_bmc_fru" "remote_bmc_fru.log"
    [ -f "${dir}/remote_bmc_mc.log" ] && write_manifest --append "${dir}/manifest.txt" "remote_bmc_mc" "remote_bmc_mc.log"
    [ -f "${dir}/remote_bmc_sensors.log" ] && write_manifest --append "${dir}/manifest.txt" "remote_bmc_sensors" "remote_bmc_sensors.log"
    [ -f "${dir}/remote_bmc_sel.log" ] && write_manifest --append "${dir}/manifest.txt" "remote_bmc_sel" "remote_bmc_sel.log"
    [ -f "${dir}/remote_bmc_chassis.log" ] && write_manifest --append "${dir}/manifest.txt" "remote_bmc_chassis" "remote_bmc_chassis.log"
    [ -f "${dir}/hgx_bmc_fru.log" ] && write_manifest --append "${dir}/manifest.txt" "hgx_bmc_fru" "hgx_bmc_fru.log"
    [ -f "${dir}/hgx_bmc_sensors.log" ] && write_manifest --append "${dir}/manifest.txt" "hgx_bmc_sensors" "hgx_bmc_sensors.log"
    [ -f "${dir}/hgx_bmc_sdr.log" ] && write_manifest --append "${dir}/manifest.txt" "hgx_bmc_sdr" "hgx_bmc_sdr.log"
    [ -f "${dir}/redfish_system.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_system" "redfish_system.log"
    [ -f "${dir}/redfish_managers.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_managers" "redfish_managers.log"
    [ -f "${dir}/redfish_chassis.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_chassis" "redfish_chassis.log" 2>/dev/null
    [ -f "${dir}/redfish_extra.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_extra" "redfish_extra.log" 2>/dev/null
    [ -f "${dir}/redfish_fw_versions.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_fw_versions" "redfish_fw_versions.log"
    [ -f "${dir}/redfish_service_root.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_service_root" "redfish_service_root.log"
    [ -f "${dir}/redfish_jsonschemas.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_jsonschemas" "redfish_jsonschemas.log"
    [ -f "${dir}/redfish_metadata.log" ] && write_manifest --append "${dir}/manifest.txt" "redfish_metadata" "redfish_metadata.log"
    [ -f "${dir}/ami_fw_versions.log" ] && write_manifest --append "${dir}/manifest.txt" "ami_fw_versions" "ami_fw_versions.log"
    [ -f "${dir}/ami_gpubaseboard.log" ] && write_manifest --append "${dir}/manifest.txt" "ami_gpubaseboard" "ami_gpubaseboard.log"
    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_bmc "$1"
fi
