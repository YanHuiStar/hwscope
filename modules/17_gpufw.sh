#!/bin/bash
# =============================================================================
#EN: gpufw module — deep GPU / NVSwitch / PEX firmware readout via nvflash
#EN:
#EN: **Off by default** (MODULE_GPUFW=0). Unlike every other module this one is
#EN: NOT read-only with respect to the running system: nvflash refuses to answer
#EN: while the NVIDIA kernel driver is loaded, so the module stops the GPU
#EN: services (nvidia-dcgm / nvidia-fabricmanager / nvidia-persistenced),
#EN: unloads the driver, reads the firmware, then restores everything.
#EN: GPU work is paused while this module runs — it is an optional collector (acceptance, delivery,
#EN: or before/after a firmware update) and not for
#EN: routine delivery sweeps.
#EN:
#EN: Usage:
#EN:   bash modules/17_gpufw.sh <output-dir>            # collect into <output-dir>/firmware/
#EN:   bash modules/17_gpufw.sh <output-dir> -h [zh]    # this help
#EN:   sudo bash hwscope.sh --gpu-fw                   # one-shot enable for a full run
#EN:   MODULE_GPUFW=1 sudo bash hwscope.sh             # enable via environment
#EN:
#EN: Notes:
#EN:   - Requires an `nvflash` binary **inside the project**: tools/bin/nvflash/<version>/nvflash
#EN:     (prepare it with tools/nvflash_extract.sh).
#EN:     No project copy -> the module skips (no PATH / /tools scanning),
#EN:     or point at the copy bundled inside an NVIDIA FLD package.
#EN:   - Refuses to run while compute processes hold the GPUs (override with
#EN:     GPUFW_FORCE=1, e.g. after confirming the box is truly idle).
#EN:   - Restores services and verifies GPU count / NVSwitch nodes afterwards;
#EN:     the audit trail goes to firmware/nvflash_audit.log.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:
# 模块: 17_gpufw.sh — GPU/NVSwitch/PEX 深度固件（nvflash，默认关闭）
# 输出目录: <OUTPUT_DIR>/firmware/
#
# 【为什么必须卸驱动】实测 DGX A100（A100-SXM4-40GB ×8 + NVSwitch ×6）：
#   nvflash -i <idx> --version 在驱动加载时恒报
#   "ERROR: ... it is necessary to unload the NVIDIA kernel driver first"，
#   加 --offswdriver 也绕不过。只停 fabricmanager + persistenced 仍失败，
#   必须连 nvidia-dcgm 一起停（dcgm hostengine 持有 /dev/nvidia*），
#   之后 rmmod nvidia_uvm nvidia_drm nvidia_modeset nvidia 才能成功。
# 【能拿到什么】GPU VBIOS / InfoROM / Build GUID / Build Date / UEFI-GOP；
#   NVSwitch 固件 + InfoROM + CEC；PEX 交换机固件（这三类是 nvidia-smi 给不了的）。
# =============================================================================

MODULE_NAME="GPU/NVSwitch 深度固件"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../lib/common.sh" 2>/dev/null || true
parse_help "$@"

# 找 nvflash：显式指定 > PATH > FLD 包内的副本
_gpufw_find_nvflash() {
    # v1.65.10：初始选择与运行期重试共用同一份候选表（_gpufw_candidates）：
    #   NVFLASH_BIN（人工/远程推送指定）→ 项目缓存 → PATH → /tools,/opt 下各 FLD 包副本，
    #   同一优先级内**按版本号从高到低**（新版向后兼容老卡，实测 5.871 能读 A100）。
    #   原来 PATH 排在缓存之前、FLD 副本按 glob 字母序，可能先挑到旧版（如 A100 包里的 5.815），
    #   要等 --list 为空再重试才换到新版。
    local first
    first="$(_gpufw_candidates 2>/dev/null | head -1)"
    [ -n "$first" ] && [ -x "$first" ] && { printf '%s' "$first"; return 0; }
    return 1
}

# 列出机器上**所有**可用的 nvflash 候选（按版本号从高到低）——
#   实测教训：某台 Gigabyte G894-SD1 上只有 A100 时代的 nvflash 5.815，
#   `--list` 直接 "No NVIDIA display adapters found"（不认识该机芯片）；
#   而机器上往往还有别的 FLD 包副本（更新版本）。所以 --list 为空时要换一个再试。
_gpufw_candidates() {
    local -a found=()
    [ -n "${NVFLASH_BIN:-}" ] && [ -x "${NVFLASH_BIN}" ] && found+=("${NVFLASH_BIN}")
    local c
    # v1.66.1：**只认「项目里的」nvflash** —— 用户口径「项目里有就用，没有就跳过」。
    #   项目里 = tools/bin/nvflash/<版本>/nvflash（自己放进去的那份）。
    #   不再扫描 PATH 与 /tools,/opt 下的 FLD 包副本 —— 那些属于「项目外」的额外查找。
    for c in "${SCRIPT_DIR}/../tools/bin/nvflash"/*/nvflash; do
        # v1.66.6：Windows 侧打包会丢执行位（实测解出来是 666）——不是 -x 就先补一次 chmod +x
        if [ -f "$c" ]; then
            [ -x "$c" ] || chmod +x "$c" 2>/dev/null
            [ -x "$c" ] && found+=("$c")
        fi
    done
    # 一个都没找到就直接返回（否则下面的 awk -F/ 对空输入会报 "access field -1"，看得人一头雾水）
    [ ${#found[@]} -eq 0 ] && return 1
    # 去重 + 按路径里的版本号排序（5.871 > 5.866 > 5.815 ...），同版本保持原序
    # 排序键 = 版本目录名（路径倒数第二段），版本号降序；sort 的 rV 必须写在 key 上
    #   （实测 `-k1,1V -r` 不反向，`-k1,1rV` 才正确）
    printf '%s
' "${found[@]}" | awk '!seen[$0]++' \
        | awk -F/ '{print $(NF-1) "	" $0}' | sort -k1,1rV | cut -f2-
}

# 从 --version 输出里取字段
_gpufw_field() { grep -a -m1 -E "^$2" "$1" 2>/dev/null | sed 's/^[^:]*:[[:space:]]*//' | tr -d '\r\000'; }

run_gpufw() {
    local output_dir="$1"
    # v1.65.7：写自己的模块目录（原先借 firmware/，导致主脚本汇总表按 ${OUTPUT}/gpufw 统计 → 永远 0 文件，
    #   看起来像没采到东西）。目录独立性也符合「每模块一目录」的约定。
    local dir="${output_dir}/gpufw"
    mkdir -p "$dir"

    module_start "$MODULE_NAME"

    # ① 平台门禁：无 NVIDIA GPU 直接跳过（AMD/昇腾无此能力）
    if ! has_nvidia_gpu; then
        module_skip "深度固件仅适用于 NVIDIA 平台（本机未识别到 NVIDIA GPU）"
        { echo "# --- SKIP: 本机无 NVIDIA GPU，GPU/NVSwitch 深度固件读取不适用 ---"
        } > "${dir}/00_skip_gpufw_no_nvidia.log"
        module_end "$MODULE_NAME"
        return 0
    fi

    # ② nvflash 工具门禁
    local nvf
    if ! nvf="$(_gpufw_find_nvflash)"; then
        module_skip "项目里没有 nvflash（tools/bin/nvflash/<版本>/nvflash）——深度固件本次跳过"
        { echo "# --- SKIP: nvflash 不可用（nvflash 是读取 GPU/NVSwitch ROM 的唯一手段，nvidia-smi 无此字段）"
          echo "# 怎么补：把该平台 FLD 诊断包里的 nvflash 放到 tools/bin/nvflash/<版本>/nvflash（下次自动用）"
          echo "# 也可 export NVFLASH_BIN=/path/to/nvflash 临时指定"
        } > "${dir}/00_skip_gpufw_no_nvflash.log"
        module_end "$MODULE_NAME"
        return 0
    fi
    run_and_log "${nvf} --version 2>&1 | head -3" "${dir}/nvflash_version.log"

    # ③ 记录环境基线（用于恢复校验）
    #   ★必须是模块级变量：restore 由 trap 在函数返回后触发，local 变量此时已销毁
    #   （实测第一版用 local → 恢复校验里「卸载前」为空、被误判为校验不通过）
    GPUFW_GPU_BEFORE=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | grep -c .)
    GPUFW_NS_BEFORE=$(ls /dev/nvidia-nvswitch* 2>/dev/null | wc -l)
    GPUFW_RESTORED=0

    # ④ 有用例占用时拒绝（除非显式强制）
    local busy
    busy=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader 2>/dev/null | grep -c .)
    if [ "${busy:-0}" -gt 0 ] && [ "${GPUFW_FORCE:-0}" != "1" ]; then
        { echo "# --- SKIP: 有 ${busy} 个计算进程占用 GPU，深度固件采集会中断它们"
          echo "#        确认机器空闲后重跑；确需强行采集设 GPUFW_FORCE=1"
          nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader 2>/dev/null
        } > "${dir}/00_skip_gpufw_busy.log"
        module_skip "有 ${busy} 个计算进程占用 GPU，跳过深度固件采集（不中断业务）"
        module_end "$MODULE_NAME"
        return 0
    fi

    # ★必须模块级：trap 在函数返回后触发，local 变量已销毁（实测因此服务没被拉起）
    # 默认清单参照 NVIDIA FLD 的 dgx/tests/scripts/tests/dgx_nvdriver.py：
    #   _ARG_SERVICES 默认 = nvidia-docker docker nvidia-persistenced fabricmanager nvidia-fabricmanager
    #                        dcgm dcgm-exporter dcgm-exporter.service nvidia-dcgm gdrdrv nv_peer_mem
    #                        nvsm* systemd-udevd systemd-udevd-kernel.socket systemd-udevd-control.socket
    #   _ARG_MODULES  默认 = nouveau nv_peer_mem nv_peermem nvidia_peermem gdrdrv nvidia_uvm nvidia_drm
    #                        nvidia_modeset nvidia nvidia_vgpu_vfio nvidia_fs
    # 取舍：docker/udevd 默认**不动**（对通用服务器破坏性太大），仅保留在可选开关里；
    #   nvsm* 必须停——DGX 上 nv-hostengine 属于 nvsm，它持有 /dev/nvidia*（实测只停 dcgm 也会被它挡住）。
    # v1.68.9（审查 P-04）：记录「停止前处于 active」的服务 —— 恢复时只重启这些，
    #   采集前本来就没运行的服务不能因为巡检被启动。★必须模块级（trap 恢复时 local 已销毁）
    GPUFW_SVC_WAS_ACTIVE="${GPUFW_SVC_WAS_ACTIVE:-}"
    GPUFW_SVC_LIST="${GPUFW_SERVICES:-nvidia-dcgm dcgm dcgm-exporter nvidia-fabricmanager fabricmanager nvidia-persistenced nvsm nv-hostengine}"
    GPUFW_MOD_LIST="${GPUFW_MODULES:-nouveau nv_peer_mem nv_peermem nvidia_peermem gdrdrv nvidia_uvm nvidia_drm nvidia_modeset nvidia nvidia_vgpu_vfio nvidia_fs}"
    [ "${GPUFW_STOP_DOCKER:-0}" = "1" ] && GPUFW_SVC_LIST="${GPUFW_SVC_LIST} nvidia-docker docker"
    local t_start; t_start=$(date '+%Y-%m-%d %H:%M:%S')

    _gpufw_restore() {
        [ "${GPUFW_RESTORED:-0}" = "1" ] && return 0
        GPUFW_RESTORED=1
        local s gpu_after ns_after
        local _m
        for _m in nvidia nvidia_modeset nvidia_drm nvidia_uvm; do modprobe "$_m" 2>/dev/null; done
        # v1.68.9（审查 P-04）：只重启「停止前确实 active」的服务（GPUFW_SVC_WAS_ACTIVE），
        #   采集前被运维有意停用的服务保持原样、不会被巡检拉起。
        for s in ${GPUFW_SVC_WAS_ACTIVE:-}; do
            systemctl list-unit-files "$s.service" >/dev/null 2>&1 || true
            systemctl start "$s" >/dev/null 2>&1
        done
        sleep 8
        # 有的平台上 fabricmanager/dcgm 首次 start 会因驱动刚加载而失败 → 逐个复查，未起来的再 restart 一次
        local _retry=""
        for s in ${GPUFW_SVC_WAS_ACTIVE:-}; do
            [ "$(systemctl is-active "$s" 2>/dev/null)" = "active" ] || _retry="${_retry} $s"
        done
        if [ -n "$_retry" ]; then
            for s in $_retry; do systemctl restart "$s" >/dev/null 2>&1; done
            sleep 6
        fi
        if [ "${GPUFW_STOP_UDEV:-0}" = "1" ]; then
            systemctl start systemd-udevd systemd-udevd-kernel.socket systemd-udevd-control.socket >/dev/null 2>&1
        fi
        gpu_after=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | grep -c .)
        ns_after=$(ls /dev/nvidia-nvswitch* 2>/dev/null | wc -l)
        {
            echo "===== 恢复 ====="
            for s in ${GPUFW_SVC_LIST:-}; do printf '%-24s %s\n' "$s" "$(systemctl is-active "$s" 2>&1)"; done
            printf 'GPU 数量   : %s（卸载前 %s）\n' "$gpu_after" "${GPUFW_GPU_BEFORE:-?}"
            printf 'NVSwitch节点: %s（卸载前 %s）—— 口径为 /dev/nvidia-nvswitch* 计数；B200/B300 等集成式平台正常只有 ctl 控制节点（=1），\n' "$ns_after" "${GPUFW_NS_BEFORE:-?}"
            printf '             判断 NVSwitch 是否存在请看 fabricmanager 状态 + HMC Redfish 的 HGX_FW_NVSwitch_*，不要只看本计数\n' 
            # v1.67.13：**MST 层也一并记录** —— 本模块虽然不碰 mst，但把 GPU 服务停掉又重起之后，
            #   紧接着跑 FLD/one-diag 会用到 mst（它会 `mst restart --with_lpcdev`）。实测过一台机：
            #   gpufw 采完不重启直接跑 FLD，FLD 报 `mst_pciconf module is in use` → `Unable to start MST`
            #   → connectivity FAILED；重启后同一台机、同一个 FLD 包全部 OK。故这里把 mst 现状写清，
            #   并在末尾直接给出"要跑诊断就先重启"的结论，别让人自己去猜。
            _mst_nodes=$(ls /dev/mst/ 2>/dev/null | wc -l)
            _mst_loaded=no
            grep -qE '^mst_pciconf[[:space:]]' /proc/modules 2>/dev/null && _mst_loaded=yes
            printf 'MST 状态   : /dev/mst 节点 %s 个；mst_pciconf 已加载=%s\n' "$_mst_nodes" "$_mst_loaded"
            # v1.67.48：驱动 vs fabricmanager 版本一致性 —— 实测版本不一致时会出现
            #   "Version mismatch, kernel version <驱动>, user version <FM>" →
            #   nvidia-nvswitch*: Non-fatal PRI WRITE SYSB error (SXid 10001) / SOE command timeout /
            #   "Failed during device post init"。这种不一致**重启也不能自愈**，必须先统一版本。
            _drv_v=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 | tr -d ' ')
            _fm_v=""
            _fm_v=$(nv-fabricmanager --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
            [ -z "$_fm_v" ] && _fm_v=$(dpkg -l 2>/dev/null | awk '/nvidia-fabricmanager/ && $1=="ii" {print $3; exit}' | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
            [ -z "$_fm_v" ] && _fm_v=$(rpm -qa 2>/dev/null | grep -m1 fabricmanager | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
            printf '驱动版本   : %s\nfabricmgr  : %s\n' "${_drv_v:-未知}" "${_fm_v:-未安装/未取到}"
            if [ -n "${_drv_v:-}" ] && [ -n "${_fm_v:-}" ]; then
                _drv_mm=$(printf '%s' "$_drv_v" | cut -d. -f1,2)
                _fm_mm=$(printf '%s' "$_fm_v"  | cut -d. -f1,2)
                if [ "$_drv_mm" != "$_fm_mm" ]; then
                    echo "GPUFW_VER_MISMATCH=1"
                    printf '⚠️ 版本对照 : 驱动 %s ≠ fabricmanager %s —— 若确认是配套安装，优先排查残留旧进程/旧二进制；\n' "$_drv_v" "$_fm_v"
                    printf '                post init 失败；**重启不能自愈，必须先把 fabricmanager 升/降到与驱动一致**。\n'
                else
                    echo "GPUFW_VER_MISMATCH=0"
                fi
            fi
            printf '建议       : 本模块停过 GPU 服务并卸过驱动。**接下来要跑 FLD/one-diag 等诊断工具前请先重启**\n'
            printf '             （实测不重启时 FLD 的 mst restart 会报 mst_pciconf module is in use → Unable to start MST）\n' 
            if [ "$gpu_after" != "${GPUFW_GPU_BEFORE:-0}" ] || [ "$ns_after" != "${GPUFW_NS_BEFORE:-0}" ]; then
                echo "⚠️ 恢复校验不通过！请立刻人工核对："
                echo "   modprobe nvidia && systemctl restart nvidia-persistenced nvidia-fabricmanager nvidia-dcgm"
            else
                echo "恢复校验通过 ✓"
            fi
        } 2>&1 | tee -a "${dir}/nvflash_audit.log"
    }
    trap _gpufw_restore EXIT INT TERM

    # ⑤ 停服务 + 卸驱动
    {
        echo "===== 深度固件采集审计 ====="
        echo "开始时间   : ${t_start}"
        echo "nvflash    : ${nvf}"
        echo "停止服务   : ${GPUFW_SVC_LIST}"
        echo "前置基线   : GPU ${GPUFW_GPU_BEFORE} 张 / NVSwitch 节点 ${GPUFW_NS_BEFORE} 个（口径：/dev/nvidia-nvswitch* 计数；B200/B300 等集成式平台正常只有 1 个 ctl 控制节点，不代表缺卡，判据见末行）"
    } > "${dir}/nvflash_audit.log"

    local s m _try
    # GPUFW_STOP_UDEV=1：先停 udevd，避免 rmmod 后 udev 立刻把驱动拉回来（FLD 的做法；默认不启用）
    if [ "${GPUFW_STOP_UDEV:-0}" = "1" ]; then
        systemctl stop systemd-udevd systemd-udevd-kernel.socket systemd-udevd-control.socket >/dev/null 2>&1
        echo "已停止 systemd-udevd 及其 sockets（GPUFW_STOP_UDEV=1）" >> "${dir}/nvflash_audit.log"
    fi
    # 只对 active 的服务动手；停完复查（FLD 也是 stop → is-active 复查，最多 10 次）
    for s in ${GPUFW_SVC_LIST:-}; do
        [ "$(systemctl is-active "$s" 2>/dev/null)" = "active" ] || continue
        # v1.68.9（审查 P-04）：只有停之前 active 的才记入"待恢复"清单
        GPUFW_SVC_WAS_ACTIVE="${GPUFW_SVC_WAS_ACTIVE} $s"
        systemctl stop "$s" >/dev/null 2>&1
        _try=0
        while [ "$(systemctl is-active "$s" 2>/dev/null)" = "active" ] && [ "$_try" -lt 10 ]; do
            sleep 1; _try=$((_try + 1)); systemctl stop "$s" >/dev/null 2>&1
        done
        echo "已停止服务: $s" >> "${dir}/nvflash_audit.log"
    done
    sleep 3
    # 卸载模块：按 FLD 的顺序（依赖在前），每个模块最多 4 次重试 + lsmod 复查
    for m in ${GPUFW_MOD_LIST:-}; do
        lsmod 2>/dev/null | awk '{print $1}' | grep -qx "$m" || continue
        _try=0
        while lsmod 2>/dev/null | awk '{print $1}' | grep -qx "$m" && [ "$_try" -lt 4 ]; do
            [ "$_try" -gt 0 ] && sleep 1
            rmmod "$m" 2>/dev/null
            _try=$((_try + 1))
        done
        echo "卸载模块: ${m}（尝试 ${_try} 次）" >> "${dir}/nvflash_audit.log"
    done
    sleep 2
    # udev 自动回加载检查（FLD 会停 systemd-udevd + 屏蔽 nvidia udev 规则；这里只检测并如实记录）
    if [ -n "$(lsmod 2>/dev/null | awk '/^nvidia/ {print $1}')" ]; then
        echo "注意：卸载后 nvidia 模块被自动重新加载（多半是 udev 规则 systemd-udevd 触发）" >> "${dir}/nvflash_audit.log"
        if [ "${GPUFW_STOP_UDEV:-0}" = "1" ]; then
            # udevd 在「停服务」阶段已停；这里只做二次卸载（udevd 恢复在 restore 里）
            for m in nvidia_uvm nvidia_drm nvidia_modeset nvidia; do rmmod "$m" 2>/dev/null; done
            sleep 2
            echo "已按 GPUFW_STOP_UDEV=1 重试卸载（udevd 保持停止直到恢复阶段）" >> "${dir}/nvflash_audit.log"
        fi
    fi
    if [ -n "$(lsmod 2>/dev/null | awk '/^nvidia/ {print $1}')" ]; then
        {
            echo "卸载失败：仍加载 [$(lsmod | awk '/^nvidia/ {print $1}' | tr '\n' ' ')]"
            echo "常见原因：仍有进程持有 /dev/nvidia*（docker 容器、自定义服务）；用 fuser -v /dev/nvidia* 排查"
        } >> "${dir}/nvflash_audit.log"
        echo -e "${YELLOW:-}[WARN] 驱动未能完全卸载，深度固件采集放弃（已恢复服务）${NC:-}"
        _gpufw_restore
        module_end "$MODULE_NAME"
        return 0
    fi

    # ⑥ 设备清单
    timeout 120 "$nvf" --list 2>&1 | tr -d '\r\000' > "${dir}/nvflash_list.log"
    # nvflash 版本与芯片代际绑定：新版向后兼容老卡（实测 5.871 能列 A100），
    # 老版未必认识新卡。--list 空 → **先自动换本机其它 nvflash 重试**（实测 Gigabyte G894 上只有 A100 版 5.815，
    #   换新版就能读），全都读不出才放弃。
    if ! grep -qE '^<[0-9]+>' "${dir}/nvflash_list.log" 2>/dev/null; then
        local cand
        while IFS= read -r cand; do
            [ -z "$cand" ] && continue
            [ "$cand" = "$nvf" ] && continue
            echo "尝试其它 nvflash: ${cand}（当前 $(basename "$(dirname "$nvf")")/nvflash 不认识本机芯片）" >> "${dir}/nvflash_audit.log"
            if timeout 120 "$cand" --list 2>&1 | tr -d '\r' > "${dir}/nvflash_list_$(basename "$(dirname "$cand")").log"; then
                if grep -qE '^<[0-9]+>' "${dir}/nvflash_list_$(basename "$(dirname "$cand")").log" 2>/dev/null; then
                    cp -f "${dir}/nvflash_list_$(basename "$(dirname "$cand")").log" "${dir}/nvflash_list.log"
                    nvf="$cand"
                    echo "改用 nvflash: ${nvf}（能识别本机设备）" >> "${dir}/nvflash_audit.log"
                    break
                fi
            fi
        done < <(_gpufw_candidates)
    fi
    if ! grep -qE '^<[0-9]+>' "${dir}/nvflash_list.log" 2>/dev/null; then
        _pci_n=$(lspci 2>/dev/null | grep -c 'NVIDIA')
        {
            echo "nvflash --list 未列出任何设备（PCI 上 NVIDIA 设备 ${_pci_n} 个）"
            echo "多半是 nvflash 版本不认识本机芯片：请改用**该平台 FLD 包自带的 nvflash**"
            echo "  export NVFLASH_BIN=<FLD包>/nvflash   或把那份放到 tools/bin/nvflash/<版本>/"
            echo "已知对应关系：A100→5.815 / H100→5.80x / B200(hgx-8-gpu)→5.866 / B300 NVL8→5.871"
        } >> "${dir}/nvflash_audit.log"
        echo -e "${YELLOW:-}[WARN] nvflash 未识别到设备（版本可能不匹配本机芯片），详见 nvflash_audit.log${NC:-}"
        _gpufw_restore
        module_end "$MODULE_NAME"
        return 0
    fi
    timeout 120 "$nvf" --lspci 2>&1 | tr -d '\r\000' > "${dir}/nvflash_lspci.log"

    # ⑦ 逐设备读版本（GPU + NVSwitch + PEX）
    : > "${dir}/nvflash_devices.csv"
    echo "idx,type,bdf,device_id,version,infrom,uefi,build_guid,build_number,build_date,board_id,project,chip_sku,modify_date" > "${dir}/nvflash_devices.csv"
    # v1.67.2：CSV 追加 4 列（board_id/project/chip_sku/modify_date）——nvflash --version 本来就给了这些，
    #   换板/批次核对要用（Project 对应 InfoROM 系列，Modification Date 与 Build Date 不同，
    #   Board ID 是 NVIDIA 板号）。**新列只追加在末尾**，报告端按列号取前 10 列不受影响。
    : > "${dir}/nvswitch_fw.csv";  echo "index,bdf,version,infrom,build_guid,build_number,build_date,cec" > "${dir}/nvswitch_fw.csv"
    : > "${dir}/pex_fw.csv";       echo "index,bdf,model,version" > "${dir}/pex_fw.csv"

    local idx dtype tbdf dmodel dver dinf duef dguid dnum ddate did dboard dproj dsku dmod
    while read -r idx dtype tbdf dmodel; do
        [ -z "$idx" ] && continue
        # v1.66.9：Blackwell（B200/B300）的 --version 输出夹着 component 二进制块（含 NUL），带 NUL 的文件会被 grep 判为 binary → 字段解析全空（实测 B300 上 8 张卡版本全显示 "—"）
        timeout 90 "$nvf" -i "$idx" --version 2>&1 | tr -d '\r\000' > "${dir}/nvflash_idx_${idx}.log"
        local f="${dir}/nvflash_idx_${idx}.log"
        dver=$(_gpufw_field "$f" "Version")
        dinf=$(_gpufw_field "$f" "InfoROM Version")
        duef=$(_gpufw_field "$f" "UEFI Version")
        dguid=$(_gpufw_field "$f" "Build GUID")
        dnum=$(_gpufw_field "$f" "Build Number")
        ddate=$(_gpufw_field "$f" "Build Date")
        did=$(_gpufw_field "$f" "Device ID")
        dboard=$(_gpufw_field "$f" "Board ID")
        dproj=$(_gpufw_field "$f" "Project")
        dsku=$(_gpufw_field "$f" "Chip SKU")
        dmod=$(_gpufw_field "$f" "Modification Date")
        printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
            "$idx" "$dtype" "$tbdf" "${did:-—}" "${dver:-—}" "${dinf:-—}" "${duef:-—}" \
            "${dguid:-—}" "${dnum:-—}" "${ddate:-—}" \
            "${dboard:-—}" "${dproj:-—}" "${dsku:-—}" "${dmod:-—}" >> "${dir}/nvflash_devices.csv"
        case "$dtype" in
            NVSwitch)
                local cec
                cec=$(timeout 60 "$nvf" -i "$idx" --querycec 2>&1 | tr -d '\r' | grep -iE 'cec|error' | head -1)
                case "$cec" in *"No NVIDIA display adapters"*) cec="Not Present" ;; esac
                printf '%s,%s,%s,%s,%s,%s,%s,"%s"\n' "$idx" "$tbdf" "${dver:-—}" "${dinf:-—}" \
                    "${dguid:-—}" "${dnum:-—}" "${ddate:-—}" "${cec:-—}" >> "${dir}/nvswitch_fw.csv" ;;
            PEX)
                printf '%s,%s,%s,%s\n' "$idx" "$tbdf" "$dmodel" "${dver:-—}" >> "${dir}/pex_fw.csv" ;;
        esac
    done < <(awk '
        # nvflash --list 行格式：<0>  Graphics Device      (10DE,20B0,10DE,134F) S:00,B:07,D:00,F:00
        #   字段按空白切分后 $1=<0> $2=Graphics/PEXxxxx $3=Device $4=(ids) $5=S:..,B:..,D:..,F:..
        /^<[0-9]+>/ {
            idx = $1; gsub(/[<>]/, "", idx)
            model = $2
            bdf = ""
            for (i = 2; i <= NF; i++) {
                if ($i ~ /B:[0-9A-Fa-f]+/) {
                    bus = $i; sub(/.*B:/, "", bus); sub(/,.*/, "", bus)
                    dev = $i; sub(/.*D:/, "", dev); sub(/,.*/, "", dev)
                    bdf = bus ":" dev ".0"
                    break
                }
            }
            type = "Other"
            # 精确匹配 device id（$4 形如 (10DE,1AF1,10DE,13B8)），不用整行子串匹配，防止 BDF/子系统串误命中
            if ($4 ~ /,1AF1,|,1AF2,|,22A3,|,22A4,/)  type = "NVSwitch"
            else if (model ~ /^PEX/)                type = "PEX"
            else if (model == "Graphics")           type = "GPU"
            printf "%s|%s|%s|%s\n", idx, type, bdf, model
        }' "${dir}/nvflash_list.log" | tr '|' '\t')

    # ⑧ 一致性快照（供报告端判定，不在这里下结论）
    {
        echo "GPU VBIOS 版本分布:"
        awk -F, '$2=="GPU" {c[$5]++} END {for (k in c) printf "  %s ×%d\n", k, c[k]}' "${dir}/nvflash_devices.csv"
        echo "GPU InfoROM 分布:"
        awk -F, '$2=="GPU" {c[$6]++} END {for (k in c) printf "  %s ×%d\n", k, c[k]}' "${dir}/nvflash_devices.csv"
        echo "NVSwitch 固件分布:"
        awk -F, 'NR>1 {c[$3]++} END {for (k in c) printf "  %s ×%d\n", k, c[k]}' "${dir}/nvswitch_fw.csv"
        echo "PEX 固件分布:"
        awk -F, 'NR>1 {c[$4]++} END {for (k in c) printf "  %s ×%d\n", k, c[k]}' "${dir}/pex_fw.csv"
    } > "${dir}/nvflash_consistency.txt" 2>/dev/null

    write_manifest "${dir}/manifest.txt" \
        "gpufw_devices" "nvflash_devices.csv" \
        "gpufw_nvswitch" "nvswitch_fw.csv" \
        "gpufw_pex" "pex_fw.csv" \
        "gpufw_consistency" "nvflash_consistency.txt" \
        "gpufw_list" "nvflash_list.log" \
        "gpufw_lspci" "nvflash_lspci.log" \
        "gpufw_audit" "nvflash_audit.log"

    # 显式恢复（trap 只是兜底）：被 hwscope.sh source 时 EXIT trap 会拖到整轮采集结束才触发，
    #   那样后续模块会在驱动卸载状态下运行。
    _gpufw_restore

    module_end "$MODULE_NAME"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ -z "$1" ]; then
        echo "Usage: $0 <output_dir>"
        exit 1
    fi
    run_gpufw "$1"
fi
