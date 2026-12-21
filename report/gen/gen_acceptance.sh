#!/bin/bash
# =============================================================================
# HwScope - 验收清单生成器 gen_acceptance（默认判定项 + 检出才追加的条件项 + 配置单）
#   注：默认判定项 17 项（随平台能力裁剪），条件项 5 项（GPU 功耗上限 / PCIe AER /
#   GPU XID / CPU MCE / RAID 缓存电池）——
#   仅检出时追加、不改变默认项数（v1.48.90 立规）；早期注释写的"18 项"从未与实现一致（v1.49.23 更正）
# report/gen/gen_acceptance.sh
# 拆分自原 tools/report.sh（v1.35.0 refactor，行为不变）；由 report/report.sh source 装配
# =============================================================================
gen_acceptance() {
    local f="${OUT}/hwscope_acceptance.md"
    local n=0 pass=0 fail=0 warn=0 na=0 info=0
    local rows="" st=""
    local verdict="合格"
    NA_INHERENT=""   # v1.48.41：平台固有 N/A 项名收集（表尾汇总；不渲染行避免满表 N/A）
    NA_PENDING=""    # v1.53.3：**未启用/未配置**类 N/A 项名收集——与「平台固有」严格分开。
    #   区分依据：平台固有 = 这台机物理上就没有（机头无模组→无 GPU/NVLink/DCGM/VBIOS）；
    #   未启用/未配置 = 机器**有**这个东西，只是没开开关（--bmc-verify）或没录基线
    #   （conf/fw_required.txt）。旧实现把两者一并归入固有并豁免，等于把"没做"说成"不适用"
    #   ——与项目「『0 条』不等于『没有』」(v1.48.88) 的口径冲突。

    # 逐项评估函数：add_item "名称" "状态" "说明" [不计入N/A=1]
    # 第4参数=1 时 N/A 为平台固有（不计数、不渲染行——折叠到表尾汇总，避免消费台式等平台满表 N/A 噪音）
    add_item() {
        case "$2" in
            PASS) pass=$((pass + 1)); st="✅ PASS" ;;
            FAIL) fail=$((fail + 1)); st="❌ FAIL" ;;
            WARN) warn=$((warn + 1)); st="⚠️ WARN" ;;
            # v1.55.1：INFO = 已确认非故障的事件（如 XID 149 属 NVLink/NVSwitch Fabric 管理事件，
            #   实测测试全过、不影响卡与显存）——**列出但不计入 WARN**，否则把正常机判成"有条件通过"。
            INFO) info=$((info + 1)); st="ℹ️ 提示" ;;
            *)
                st="— N/A"
                if [ "${4:-0}" = "1" ]; then
                    # v1.48.41：平台固有 N/A——不计入 na、不渲染行（表尾汇总），序号不占位
                    NA_INHERENT="${NA_INHERENT}${1}|"
                    return 0
                fi
                if [ "${4:-0}" = "2" ]; then
                    # v1.53.3：未启用/未配置——同样不渲染行（避免噪音），但**单独汇总**，
                    #   不与平台固有混列。读者据此能看出"这台机本来能判、只是没开开关/没录基线"。
                    NA_PENDING="${NA_PENDING}${1}|"
                    return 0
                fi
                na=$((na + 1))
                ;;
        esac
        n=$((n + 1))
        # v1.49.19：说明文本里的 `|` 会撑破 Markdown 表格与 HTML 单元格——实测两处来源：
        #   ① PCIe 降速链路串自带分隔符（`37:00.0 X710 | cap 5GT/s x8, sta …`）
        #   ② 内存混插说明（`tr '\n' '|'` 把多值拼成"32 GB|64 GB"）
        #   结果该行 MD 出 6 个竖线、HTML 该行 5 个 <td>（其余行 4 个）→ 表格错位。
        #   在唯一出口统一替换为全角"／"，一处修复覆盖全部判定项。
        _desc=$(printf '%s' "$3" | tr '|' '／')
        # v1.54.29：说明里的「——」一律作为「结论 / 解释·建议」的分行点（13 处用法一致），
        #   避免一条长句把验收项表格拉宽；MD 里写 <br>，HTML 由 md2html 还原为真实换行。
        # v1.54.34：仅 WARN/FAIL（带解释或建议）才把 —— 断成第二行；
        #   PASS/N/A 的说明常常只是一句括注，断行反而零碎（实测 IB 误码的 N/A 说明被拆两行）。
        case "$2" in
            WARN|FAIL) _desc=$(printf '%s' "$_desc" | sed 's/——/<br>/g') ;;
        esac
        # v1.54.27：行按**报告章节顺序**排列（原先按代码执行顺序，读者看到的是东一个西一个）。
        #   存 `${rank}|${序号}|名称|状态|说明`，渲染时 sort 再重排序号；
        #   名称与说明里的 `|` 已在上方 / 下方各自处理，不会破坏分隔。
        rows="${rows}$(_acc_rank "$1")|${n}|$1|${st}|${_desc}|"$'\n'
    }

    # v1.54.27：验收项分组 rank —— 与报告正文章节顺序一致
    #   PCIe 链路 → CPU → 内存 → GPU → 存储 → 温度/风扇 → 电源 → 固件 → 健康检查（SEL/XID/MCE/AER）
    #   未命中映射的项排最后（rank 200），保持其原始插入顺序。
    _acc_rank() {
        # v1.54.27：验收项排序 = 「数据可信度 → 平台通路 → 部件（对齐配置单）→ 合规 → 事件」，
        #   条件项（AER/XID/MCE/RAID 电池）跟各自部件走，不集中堆在末尾——
        #   它们只是"检出才出现"，不代表优先级低。
        case "$1" in
            # ⓪ 数据可信度（命中即解释后续 GPU 项为何全 N/A，必须最先看到）
            # ① 平台通路
            "PCIe 链路完整")             echo 20 ;;
            "PCIe AER 错误")            echo 21 ;;   # 链路层错误，紧跟链路判定
            "AMD 启动参数")              echo 22 ;;
            "AMD 驱动错误")              echo 23 ;;
            "AMD xGMI 互联")             echo 24 ;;
            # ② 部件（顺序对齐验收清单「硬件概览/配置单」：CPU → 内存 → GPU → 存储 → 电源 → 风扇）
            "CPU 配置一致")              echo 30 ;;
            "CPU MCE")                  echo 31 ;;   # 机器检查异常归 CPU
            "内存容量一致")              echo 40 ;;
            "内存运行速率")              echo 41 ;;
            "内存 ECC")                 echo 42 ;;
            # GPU 组内顺序（用户口径 v1.54.27）：固件/静态配置 → 运行计数 → 链路 → 错误历史 → 互联 → 主动诊断
            "GPU VBIOS 版本一致")        echo 50 ;;
            "GPU 功耗上限")              echo 51 ;;
            "GPU ECC")                  echo 52 ;;
            "GPU PCIe 链路完整")         echo 53 ;;
            "GPU XID 错误历史")          echo 54 ;;
            "NVLink 互联")              echo 55 ;;
            "DCGM 诊断")                echo 56 ;;
            "磁盘寿命")                  echo 60 ;;
            "SMART 健康状态")            echo 61 ;;
            "RAID 缓存电池")             echo 62 ;;   # RAID 控制器归存储
            "电源状态")                  echo 70 ;;   # 配置单里电源在风扇之前
            "整机温度正常")              echo 80 ;;   # 环境读数，位于部件判定之后
            # ③ 合规与一致性（跨部件）
            "固件版本合规")              echo 90 ;;
            "OS-BMC 口径一致")           echo 91 ;;
            "FRU 完整性")                echo 92 ;;   # BMC 侧部件 FRU 读取，属"合规与一致性"（v1.58.0）
            # ④ 平台事件汇总（SEL 跨部件，作兜底收口）
            "SEL 事件")                 echo 95 ;;
            *)                          echo 200 ;;
        esac
    }

    # v1.53.41：GPU 项在「读不到 GPU」时分两种情形——
    #   unknown（采集过早 / PCI 有卡但工具无数据）→ N/A 且**计入数据不足**（不许当成平台形态放过）
    #   absent （开机正常、PCI 无加速卡）→ N/A 平台固有（原行为）
    _gpu_item_na() {   # $1=项名；其余参数忽略
        if [ "${GPU_MODULE_STATE:-present}" = "unknown" ]; then
            add_item "$1" "N/A" "未识别到 GPU 模组（本次采集未枚举到加速卡：${GPU_MODULE_REASON}）——本项无法判定，计入数据不足"
        else
            add_item "$1" "N/A" "未识别到 GPU 模组（PCI 未枚举到加速卡；采集时系统已运行 ${COLLECT_UPTIME_DISP:-较长时间}）——如本机应有模组请现场核查在位/上电；模组经 PCIe Fabric 接入时单独采集验收" 1
        fi
    }

    # 1. GPU PCIe 链路完整（无 GPU 机器判 N/A 且不计入"数据不足"——无 GPU 是平台形态非数据缺失；
    #    有 GPU 但驱动异常（lspci 3D controller 存在但 nvidia-smi 无数据）→ WARN，无法验收即问题）
    if [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
        if [ "${GPU_MODULE_STATE:-present}" = "unknown" ]; then
            _gpu_item_na "GPU PCIe 链路完整"
        elif [ "$HEAD_NODE" -eq 1 ]; then
            add_item "GPU PCIe 链路完整" "N/A" "GPU 机头（无本地 GPU，模组单独采集验收）" 1
        elif [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
            add_item "GPU PCIe 链路完整" "WARN" "检测到 ${GPU_PCI_PRESENT} 个 ${GPU_PCI_VENDOR:-} GPU（PCI 3D controller）但对应管理工具无数据（驱动未安装或异常）"
        else
            add_item "GPU PCIe 链路完整" "N/A" "无 GPU" 1
        fi
    elif [ -n "$GPU_DEGRADED" ]; then
        add_item "GPU PCIe 链路完整" "FAIL" "${GPU_DEGRADED%%,}（期望最高速率）"
    else
        # v1.56.14：有卡未被接管时，"全部 GPU 满速" 只代表**可用**那几张——必须写明范围，
        #   否则与 XID/数量差异并列时会让人以为 8 张都正常（实测 A100 掉卡机）
        _gpcie_scope=""
        if [ "${GPU_PCI_PRESENT:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then
            _gpcie_scope="（仅统计驱动可用的 ${GPU_COUNT} 张；另有 $(( GPU_PCI_PRESENT - GPU_COUNT )) 张未接管，见 GPU 段「数量差异」）"
        fi
        add_item "GPU PCIe 链路完整" "PASS" "全部 GPU 处于最高 PCIe 速率${_gpcie_scope}"
    fi

    # 1b. AMD Instinct 验收指南基础健康检查（v1.68.26；仅 AMD 平台且有对应采集数据时追加）
    if [ "${GPU_PLATFORM:-}" = "amd" ] && [ "${AMD_BOOT_CHK:-0}" = "1" ]; then
        _amd_opt_note=""
        if [ -n "${AMD_BOOT_OPT_MISSING:-}" ]; then
            _amd_opt_note="；指南标为 optional 的未配置：${AMD_BOOT_OPT_MISSING}"
        fi
        if [ -z "${AMD_BOOT_MISSING:-}" ]; then
            _amd_req_disp="pci=realloc=off / pci=bfsort / iommu=pt"
            case "${CPU_MODEL:-}" in *Intel*) _amd_req_disp="${_amd_req_disp} / intel_iommu=on" ;; esac
            add_item "AMD 启动参数" "PASS" "已满足 AMD Instinct 验收指南必需项（${_amd_req_disp}）${_amd_opt_note}"
        else
            # v1.68.30：现阶段（采集信息为主）不作为警告——指南把启动参数列为验收必需，
            #   但缺失不影响只读采集（实测 8 卡枚举/PCIe/固件/遥感均正常）→ 记「提示」，
            #   不计 WARN、不影响结论；压测/性能验收阶段再按指南配置 GRUB。
            add_item "AMD 启动参数" "INFO" "AMD Instinct 验收指南将内核启动参数列为必需（缺：${AMD_BOOT_MISSING}${_amd_opt_note}）——现阶段仅采集信息，保持现状不改配置；压测/性能验收前再按指南配置 GRUB 并重启（instinct.docs.amd.com/projects/system-acceptance → Kernel Parameters）"
        fi
    fi
    if [ "${GPU_PLATFORM:-}" = "amd" ] && [ "${GPU_XGMI_HEALTH:-}" = "warn" ]; then
        add_item "AMD xGMI 互联" "WARN" "${GPU_XGMI_SUMMARY:-xGMI 链路异常（详见 gpu_amd_topo.log）}"
    fi
    if [ "${GPU_PLATFORM:-}" = "amd" ] && [ "${AMD_DRV_ERR_SRC:-0}" = "1" ]; then
        if [ "${AMD_DRV_ERR:-0}" -gt 0 ] 2>/dev/null; then
            add_item "AMD 驱动错误" "WARN" "dmesg/journal 检出 ${AMD_DRV_ERR} 条 amdgpu 驱动错误（${AMD_DRV_ERR_FIRST:-见 os/dmesg_amd.log}）——按 AMD 验收指南应排查 amdgpu 驱动错误（见 os/dmesg_amd.log / journal_amd_err.log）"
        elif [ "${AMD_DRV_ERR_BENIGN:-0}" -gt 0 ] 2>/dev/null; then
            _amd_benign_note=""
            [ "${AMD_DRV_ERR_BENIGN_RAS:-0}" -gt 0 ] 2>/dev/null && _amd_benign_note="RAS early init service failure ret:-95 ×${AMD_DRV_ERR_BENIGN_RAS}"
            if [ "${AMD_DRV_ERR_BENIGN_THROTTLE:-0}" -gt 0 ] 2>/dev/null; then
                _amd_benign_note="${_amd_benign_note}${_amd_benign_note:+、}GPU is throttled ×${AMD_DRV_ERR_BENIGN_THROTTLE}（GPU 负载/功耗管理下的正常降频提示，非故障）"
            fi
            add_item "AMD 驱动错误" "PASS" "未检出 amdgpu 驱动错误（已忽略良性提示：${_amd_benign_note}）"
        else
            add_item "AMD 驱动错误" "PASS" "未检出 amdgpu 驱动错误"
        fi
    fi

    # 2. NVLink 互联
    case "${NVLINK_HEALTH:-N/A}" in
        OK)   if [ "${NVLINK_CAPABLE:-0}" -eq 0 ] 2>/dev/null; then
                  # v1.48.40：消费卡/无桥 PCIe 的 topo -m 矩阵也有 GPU0 行 → 假 OK；无 NVLink 能力判 N/A 而非 PASS
                  add_item "NVLink 互联" "N/A" "该 GPU 无 NVLink 能力（消费级 GeForce/RTX 或 A100-PCIe 无桥形态——topo 矩阵非 NVLink 数据）" 1
              else
                  add_item "NVLink 互联" "PASS" "全互联无降级链路"
              fi ;;
        异常) add_item "NVLink 互联" "FAIL" "存在降级链路${NVLINK_CRC:+，且有非零 CRC 错误}" ;;
        *)    case "${GPU_PLATFORM:-}" in
                  amd) if [ -n "${GPU_XGMI_SUMMARY:-}" ]; then
                           add_item "NVLink 互联" "N/A" "AMD 平台无 NVLink；${GPU_XGMI_SUMMARY}" 1
                       else
                           add_item "NVLink 互联" "N/A" "AMD 平台无 NVLink（Instinct 经 xGMI/Infinity Fabric 互联，不适用）" 1
                       fi ;;
                  ascend) add_item "NVLink 互联" "N/A" "昇腾平台无 NVLink（Atlas 模组经 HCCS 互联；HCCS 拓扑日志已采集，判定解析待真机校准）" 1 ;;
                  *)    if [ "${GPU_MODULE_STATE:-present}" = "unknown" ] && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
                            _gpu_item_na "NVLink 互联"
                        elif [ "$HEAD_NODE" -eq 1 ]; then
                            add_item "NVLink 互联" "N/A" "机头无 NVLink（模组另采）" 1
                        elif [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
                            # v1.48.22：文案按 lspci 层厂商区分（原写死 NVIDIA）
                            case "${GPU_PCI_VENDOR:-}" in
                                AMD) add_item "NVLink 互联" "N/A" "AMD 平台无 NVLink；${GPU_XGMI_SUMMARY:-xGMI 拓扑未采集}" 1 ;;
                                *)   if [ "${NVLINK_CAPABLE:-0}" -eq 0 ] 2>/dev/null; then
                                         # v1.48.40：无 NVLink 能力（消费卡）→ N/A 而非 WARN"驱动异常"
                                         add_item "NVLink 互联" "N/A" "该 GPU 无 NVLink 能力（消费级或无 NVLink 桥接的 PCIe 形态）" 1
                                     else
                                         add_item "NVLink 互联" "WARN" "检测到 NVIDIA GPU 但驱动异常，NVLink 状态不可用"
                                     fi ;;
                            esac
                        elif [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
                            add_item "NVLink 互联" "N/A" "无 GPU" 1
                        else
                            add_item "NVLink 互联" "N/A" "无 topo 数据（旧采集）"
                        fi ;;
              esac ;;
    esac

    # 3. DCGM 诊断
    case "${DCGM_SUMMARY:-N/A}" in
        通过*) add_item "DCGM 诊断" "PASS" "${DCGM_SUMMARY}" ;;
        Fail*硬件:[1-9]*) add_item "DCGM 诊断" "FAIL" "${DCGM_SUMMARY}" ;;
        配置项*Fail*|Fail*)
            # v1.56.14：有卡未被驱动接管时，DCGM 失败是掉卡的必然结果，不能套「软件/配置类」的旧结论
            if [ "${GPU_PCI_PRESENT:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then
                add_item "DCGM 诊断" "WARN" "${DCGM_SUMMARY}（本机有 $(( GPU_PCI_PRESENT - GPU_COUNT )) 张卡未被驱动接管，DCGM 必然失败——先处理掉卡再复测）"
            else
                add_item "DCGM 诊断" "WARN" "${DCGM_SUMMARY}（软件/配置类，非硬件故障）"
            fi ;;
        *)    case "${GPU_PLATFORM:-}" in
                  amd) add_item "DCGM 诊断" "N/A" "AMD 平台无 DCGM（ROCm 诊断：rocminfo + amd-smi ras 见 GPU 段附录）" 1 ;;
                  ascend) add_item "DCGM 诊断" "N/A" "昇腾平台无 DCGM（Atlas 诊断：npu-smi info / npu-smi health 见 GPU 段附录）" 1 ;;
                  *)    if [ "${GPU_MODULE_STATE:-present}" = "unknown" ] && [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
                            _gpu_item_na "DCGM 诊断"
                        elif [ "$HEAD_NODE" -eq 1 ]; then
                            add_item "DCGM 诊断" "N/A" "机头无 GPU（模组另采）" 1
                        elif [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
                            # v1.48.22：文案按 lspci 层厂商区分（原写死 NVIDIA）
                            case "${GPU_PCI_VENDOR:-}" in
                                AMD) add_item "DCGM 诊断" "N/A" "AMD 平台无 DCGM（ROCm 诊断：rocminfo + amd-smi ras 见 GPU 段附录）" 1 ;;
                                *)   case "${GPU_NAMES:-}" in
                                         # v1.48.40：消费级 NVIDIA 无 DCGM 支持 → N/A；数据中心卡无数据 → WARN（真异常）
                                         # v1.48.42 修正：匹配模式去掉裸 *RTX*——nvidia-smi 输出消费卡带 GeForce 前缀（GeForce RTX 4090）、
                                         # 专业/数据中心卡不带（RTX 6000 Ada / RTX A6000 支持 DCGM），裸 RTX 会把专业卡误判消费级
                                         *GeForce*|*GTX*|*GeForce\ RTX*) add_item "DCGM 诊断" "N/A" "消费级 GPU 无 DCGM 支持（DCGM 面向数据中心 GPU，诊断走 GPU 段明细）" 1 ;;
                                         *) add_item "DCGM 诊断" "WARN" "检测到 NVIDIA GPU 但驱动异常，DCGM 无法运行" ;;
                                     esac ;;
                            esac
                        elif [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
                            add_item "DCGM 诊断" "N/A" "无 GPU" 1
                        else
                            add_item "DCGM 诊断" "N/A" "未运行（DCGM 未安装或已禁用）"
                        fi ;;
              esac ;;
    esac

    # 4. GPU VBIOS 版本一致（混插固件是交付要记录的固件一致性问题）
    if [ "${GPU_COUNT:-0}" -eq 0 ] 2>/dev/null; then
        if [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
            # v1.48.22：文案按 lspci 层厂商区分（原写死 NVIDIA——AMD 平台误报）
            case "${GPU_PCI_VENDOR:-}" in
                AMD) add_item "GPU VBIOS 版本一致" "WARN" "检测到 ${GPU_PCI_PRESENT} 个 AMD GPU 但管理工具无数据（驱动异常或 ROCm 采集失败），VBIOS 不可读" ;;
                *)   add_item "GPU VBIOS 版本一致" "WARN" "检测到 NVIDIA GPU 但驱动异常，VBIOS 不可读" ;;
            esac
        else
            add_item "GPU VBIOS 版本一致" "N/A" "无 GPU" 1
        fi
    elif [ "$GPU_VBIOS" = "N/A" ]; then
        if [ "${GPU_PLATFORM:-}" = "amd" ]; then
            add_item "GPU VBIOS 版本一致" "N/A" "无固件数据（AMD 固件日志缺失或解析失败，见 GPU 段附录）"
        else
            add_item "GPU VBIOS 版本一致" "N/A" "无 VBIOS 数据（旧采集或驱动不可用）"
        fi
    elif echo "$GPU_VBIOS" | grep -q "不一致"; then
        _gpufw_inf_note=""
        [ "${GPUFW_ACTIVE:-0}" -eq 1 ] 2>/dev/null && [ "${GPUFW_INF_N:-0}" -gt 1 ] 2>/dev/null \
            && _gpufw_inf_note="；InfoROM（nvflash 深度采集）${GPUFW_INF_LIST:-不一致}"
        add_item "GPU VBIOS 版本一致" "WARN" "${GPU_VBIOS#⚠️ }${_gpufw_inf_note}"
    else
        _vb_scope=""
        if [ "${GPU_VBIOS_MISS:-0}" -gt 0 ] 2>/dev/null; then
            _vb_scope="<br>注：仅 ${GPU_VBIOS_COVER}/${GPU_COUNT:-0} 张取到 VBIOS（${GPU_VBIOS_MISS} 张无日志，见 GPU 段「数量差异」）"
        fi
        # 深度采集发现 InfoROM 批次不一致（VBIOS 号相同也可能混批次）→ 同样按固件一致性问题报
        if [ "${GPUFW_ACTIVE:-0}" -eq 1 ] 2>/dev/null && [ "${GPUFW_INF_N:-0}" -gt 1 ] 2>/dev/null; then
            add_item "GPU VBIOS 版本一致" "WARN" "VBIOS 号一致，但 InfoROM 批次不一致（nvflash 深度采集）：${GPUFW_INF_LIST:-}——建议统一刷到同批次固件"
        else
            add_item "GPU VBIOS 版本一致" "PASS" "${GPU_VBIOS}${_vb_scope}"
        fi
    fi
    # v1.67.27：原「GPU 模组底板 SN」验收项已移除——底板 SN 属配置清单信息（报告「模组」段
    #   已给出 SN + 来源），不是合格/不合格判据；且部分平台 BMC 根本不填充，列为判据会
    #   把平台固有形态算成"数据缺失"。
    #   需要人工录入时仍可用 --gpu-baseboard-sn / --gpu-baseboard-pn。

    # v1.54.25：GPU 功耗上限被改（Current ≠ Default）——仅检出时追加，不改变无此项机器的项数
    if [ -n "${GPU_PL_MISMATCH:-}" ]; then
        add_item "GPU 功耗上限" "WARN" "功耗上限被改：${GPU_PL_MISMATCH}<br>满载仅部分预算，会掉频且各卡算力不均；恢复：sudo nvidia-smi -pl ${GPU_PL_DEFAULT:-默认值} 后复测"
    fi

    # 5. 内存运行速率（v1.48.69 先定 DPC 口径；v1.51.9 增「混插」独立一档）
    #   v1.51.10 判据顺序修正（用户口径："内存插满/超过 1DPC 降速很正常，不该一刀切；
    #   只是料号不同仍能用，最多兼容性风险；额定或 Rank 不同才是真混插"）：
    #   ① >1DPC（含插满）→ PASS：降速属平台规范，与是否混插无关，**优先于混插判定**
    #   ② 真混插（额定档或 Rank 不同）→ WARN：控制器只能按最低档训练，兼容性风险实质存在
    #   ③ 仅部件号不同（额定/Rank 一致）→ PASS：同规格不同料号
    #   ④ 不混插 + ≤1DPC 仍降速 → WARN（真问题，建议核查 BIOS）
    if [ -z "$MEM_SPEED" ] || [ "$MEM_SPEED" = "N/A" ]; then
        add_item "内存运行速率" "N/A" "内存速率数据不可用"
    elif [ "${MEM_OVER_1DPC:-0}" -eq 1 ] || [ "${MEM_FULL:-0}" -eq 1 ]; then
        _mix_tail=""
        [ "${MEM_MIXED_SPEC:-0}" -eq 1 ] && _mix_tail="；另有规格混插（${MEM_NOM_KINDS} 档额定 / ${MEM_RANK_KINDS} 种 Rank）"
        add_item "内存运行速率" "PASS" "降速运行（现速 ${MEM_SPEED}，额定 ${MEM_NOM}；已插 ${MEM_POPULATED}/${MEM_SLOTS} 槽属 >1DPC 配置，降速为平台规范正常现象${_mix_tail}）"
    elif [ "${MEM_MIXED_SPEC:-0}" -eq 1 ]; then
        _at_min=""
        [ "$MEM_SPEED" = "$MEM_NOM" ] && _at_min="；现速 ${MEM_SPEED} 即该配置的最低额定，无额外降速"
        add_item "内存运行速率" "WARN" "内存规格混插（${MEM_NOM_KINDS} 档额定速率 / ${MEM_RANK_KINDS} 种 Rank / ${MEM_PN_KINDS} 种部件号），控制器按最低额定 ${MEM_NOM} 训练${_at_min}"
    # v1.56.0：运行在 CPU 内存控制器上限 → PASS（DIMM 额定更高属正常，非故障）
    elif [ "${MEM_AT_CPU_LIMIT:-0}" -eq 1 ] && [ "${MEM_MIXED_SPEC:-0}" -eq 0 ]; then
        add_item "内存运行速率" "PASS" "运行在 CPU 内存控制器上限（现速 ${MEM_SPEED}；DIMM 额定 ${MEM_NOM}，该 CPU 官方最高 ${MEM_CPU_LIMIT} MT/s，属正常）"
    # 注：料号差异（规格一致）不单独提示（市场常态），直接走「额定速率运行」分支
    elif [ -n "$MEM_SPEED_NOTE" ]; then
        if [ "${MEM_OVER_1DPC:-0}" -eq 1 ] || [ "${MEM_FULL:-0}" -eq 1 ]; then
            add_item "内存运行速率" "PASS" "降速运行（额定 ${MEM_NOM}，现速 ${MEM_SPEED}；已插 ${MEM_POPULATED}/${MEM_SLOTS} 槽属 >1DPC 配置，降速为平台规范正常现象）"
        else
            add_item "内存运行速率" "WARN" "降速运行（额定 ${MEM_NOM}，现速 ${MEM_SPEED}；仅插 ${MEM_POPULATED:-0}/${MEM_SLOTS:-N/A} 槽 ≤1DPC 仍降速，建议核查 BIOS 设置）"
        fi
    else
        add_item "内存运行速率" "PASS" "额定速率运行（${MEM_SPEED:-N/A}）"
    fi

    # v1.49.17：移除原「IB 线缆配对」验收项。
    #   ⚠️ v1.51.4 更正：原注释写"`CABLE_PAIRS` 恒空"**不成立**——实测 24 个真实样本中
    #   有 2 台取到了值（mlx5_10↔mlx5_11 / mlx5_11↔mlx5_1,...），它只在"IB 链路未起或
    #   该口无光模块"的机器上为空。移除该验收项的真正理由是：**配对信息是拓扑描述，
    #   不是合格判据**（缺值也可能只是链路没起，判 N/A 无意义），故不入验收清单；
    #   但报告正文保留该行（有值时为拓扑证据），且 N/A 时必须写明原因。
    #   该项判的是 IB 卡**成对直连**（同机 mlx5_11↔mlx5_1），而交付场景 IB 卡接交换机 →
    #   CABLE_PAIRS 恒空 → 该项恒 N/A，属"永远不判"的占位项。线缆配对信息仍保留在报告
    #   「网络」段（真有卡间直连拓扑时照常展示），只是不再占验收项位。
    # 7. 磁盘寿命充足（spare 第10列；<90% 提示，<50% FAIL；无盘数据或无 spare 数据 → N/A 禁止假阳性 PASS）
    local disk_warn="" disk_fail="" disk_spare_known=0
    if [ -n "$DISK_DETAILS" ]; then
        while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec; do
            [ -z "$dname" ] && continue
            local spare_num
            spare_num=$(echo "$dspare" | tr -dc '0-9')
            if [ -n "$spare_num" ]; then
                disk_spare_known=$((disk_spare_known+1))
                if [ "$spare_num" -lt 50 ] 2>/dev/null; then
                    disk_fail="${disk_fail}${dname}(${dspare}),"
                elif [ "$spare_num" -lt 90 ] 2>/dev/null; then
                    disk_warn="${disk_warn}${dname}(${dspare}),"
                fi
            fi
        done < <(printf '%s\n' "$DISK_DETAILS")
    fi
    if [ -z "$DISK_DETAILS" ]; then
        add_item "磁盘寿命" "N/A" "无数据盘（平台配置形态，磁盘寿命不适用）" 1
    elif [ "$disk_spare_known" -eq 0 ]; then
        add_item "磁盘寿命" "N/A" "无 SMART 剩余寿命数据（旧采集或盘不支持，无法判定）"
    elif [ -n "$disk_fail" ]; then
        add_item "磁盘寿命" "FAIL" "${disk_fail%,}（寿命不足 50%）"
    elif [ -n "$disk_warn" ]; then
        add_item "磁盘寿命" "WARN" "${disk_warn%,}（寿命 <90%，建议关注）"
    else
        add_item "磁盘寿命" "PASS" "全部磁盘寿命充足"
    fi

    # SMART 整体健康（overall-health PASSED/FAILED，比寿命%更直接的盘可用判定）
    local dhealth_fail="" dhealth_warn="" dhealth_known=0
    # 8. SMART 健康状态（有盘时必检；无盘=平台形态 N/A 不计数，有盘无数据=真缺数据计数）
    if [ -n "$DISK_DETAILS" ]; then
        while IFS='|' read -r dname dtype dsize dmodel dsn dfw dbdf dpo dpc dspare dspec dhealth; do
            [ -z "$dname" ] && continue
            case "$dhealth" in
                FAILED) dhealth_known=$((dhealth_known+1)); dhealth_fail="${dhealth_fail}${dname}," ;;
                ⚠️*)   dhealth_known=$((dhealth_known+1)); dhealth_warn="${dhealth_warn}${dname}(${dhealth#⚠️})," ;;
                PASSED|OK) dhealth_known=$((dhealth_known+1)) ;;
            esac
        done < <(printf '%s\n' "$DISK_DETAILS")
    fi
    if [ -z "$DISK_DETAILS" ]; then
        add_item "SMART 健康状态" "N/A" "无数据盘（平台配置形态，SMART 不适用）" 1
    elif [ "$dhealth_known" -eq 0 ]; then
        add_item "SMART 健康状态" "N/A" "无 SMART 健康数据（旧采集或盘不支持）"
    elif [ -n "$dhealth_fail" ]; then
        add_item "SMART 健康状态" "FAIL" "${dhealth_fail%,}（SMART 健康评估 FAILED）"
    elif [ -n "$dhealth_warn" ]; then
        add_item "SMART 健康状态" "WARN" "${dhealth_warn%,}（SMART 有警告）"
    else
        add_item "SMART 健康状态" "PASS" "全部盘 SMART 健康评估通过"
    fi

    # 9. 电源状态（v1.49.17：取代原「电源冗余（N+N）」）
    #   原项判据是 IPMI 的 PS_Redundant 冗余等级传感器，但**多数平台不暴露**——实测 8 台样本
    #   仅 1 台有该数据 → 长期恒 N/A（用户反馈"经常采集不到"属实）。改为多级判据判「电源是否
    #   正常」，实测覆盖面 8/8：① PS*_Status 传感器 0x1=正常（5/8，能报 FAIL）；
    #   ② SMBIOS/dmidecode 在位数量（8/8，兜底"有没有"）；③ 温度/功耗读数（写进说明佐证）；
    #   附：冗余等级有数据才提，不再作为独立判定。
    # v1.67.59：颗数以最终 PSU 清单为准（PSU_COUNT_FINAL）——BIOS 的 Type 39 可能写脏（装配件串位 /
    #   Default string），按它计数会把 10 颗算成 9 颗，与报告明细表自相矛盾。
    _pcf=${PSU_COUNT_FINAL:-0}
    [ "${_pcf:-0}" -gt 0 ] 2>/dev/null || _pcf=${PSU_COUNT_DMI:-0}
    _pwr_red=""
    [ -n "${PSU_REDUNDANT:-}" ] && [ "${PSU_REDUNDANT}" != "N/A" ] && _pwr_red="；冗余等级：${PSU_REDUNDANT}"
    # v1.50.0：在位/槽位对比——交付验收常遇场地供电受限导致不满配，把"插了几个槽位"
    #   写进判定说明供验收人对照采购配置单；不做"必须插满"硬判（机型槽位差异大，硬判必误报）
    _pwr_slot=""
    if [ -n "${PSU_SLOT_TOTAL:-}" ]; then
        _pn=${PSU_SENSOR_SEEN:-0}
        [ "$_pn" -eq 0 ] 2>/dev/null && _pn=${_pcf}
        # v1.61.2：三源冲突（SMBIOS/FRU 条数 ≠ IPMI 状态覆盖颗数 ≠ 槽位字段）时不报「在位 X/Y」——
        #   实测一台机 8 颗实装、状态传感器只覆盖 2 颗、槽位字段记 7 个，原逻辑写「在位 2/7」
        #   与本报告「SMBIOS 确认 8 颗」自相矛盾。以 SMBIOS/FRU 条数为实装数，其余只作说明。
        if [ "${_pcf}" -gt 0 ] 2>/dev/null && [ "${_pcf}" -ne "${PSU_SENSOR_SEEN:-0}" ] 2>/dev/null; then
            if [ "${_pcf}" -le "${PSU_SLOT_TOTAL}" ] 2>/dev/null; then
                _pwr_slot="；在位 ${PSU_COUNT_DMI}/${PSU_SLOT_TOTAL} 个电源槽位（IPMI 状态传感器覆盖 ${PSU_SENSOR_SEEN:-0} 颗）"
            else
                _pwr_slot="；实装 ${PSU_COUNT_DMI} 颗（SMBIOS/FRU），槽位字段记 ${PSU_SLOT_TOTAL} 个、IPMI 状态覆盖 ${PSU_SENSOR_SEEN:-0} 颗——来源不一致，建议现场核对"
            fi
        elif [ "$_pn" -gt 0 ] 2>/dev/null; then
            _pwr_slot="；在位 ${_pn}/${PSU_SLOT_TOTAL} 个电源槽位"
            [ "$_pn" -lt "$PSU_SLOT_TOTAL" ] 2>/dev/null && _pwr_slot="${_pwr_slot}（场地降配需确认冗余并在验收单备注）"   # v1.54.28 精简
        fi
    fi
    if [ "${PSU_STATUS_BAD:-0}" -gt 0 ] 2>/dev/null; then
        add_item "电源状态" "FAIL" "检测到 ${PSU_STATUS_BAD} 颗电源状态异常（IPMI PS*_Status 非 0x1）${PSU_STATUS_BAD_D:+：${PSU_STATUS_BAD_D}}${_pwr_slot}${_pwr_red}"
    elif [ "${PSU_STATUS_OK:-0}" -gt 0 ] 2>/dev/null; then
        # v1.62.37：空电源位（na/Not Readable）单独说明，不再并入"异常"
        _psu_unk_note=""
        if [ "${PSU_STATUS_UNK:-0}" -gt 0 ] 2>/dev/null; then
            _unk_kind="未装电源位"
            [ "${PSU_PH_N:-0}" -gt 0 ] 2>/dev/null && _unk_kind="SMBIOS 0 W 记录（无额定容量，不对应独立 AC 接口）"
            _psu_unk_note="；另有 ${PSU_STATUS_UNK} 个电源位传感器报 Not Readable（${PSU_STATUS_UNK_D}）——${_unk_kind}，判为未装/非电源，不是电源故障"
        fi
        add_item "电源状态" "PASS" "${PSU_STATUS_OK} 颗在位电源状态正常（IPMI ${PSU_STATUS_SEM_NOTE:-PS*_Status=0x1}${_psu_unk_note}${PSU_STATUS_TEMP:+；温度 ${PSU_STATUS_TEMP}}${PSU_STATUS_PWR:+；功耗 ${PSU_STATUS_PWR}}）${_pwr_slot}${_pwr_red}"
    elif [ "${_pcf}" -ge 2 ] 2>/dev/null; then
        add_item "电源状态" "PASS" "SMBIOS/FRU 确认 ${_pcf} 颗电源在位（该平台 IPMI 未暴露电源状态传感器，按在位数量判定）${_pwr_slot}${_pwr_red}"
    elif [ -n "${PSU_DETAILS:-}" ]; then
        _pc=$(printf '%s\n' "$PSU_DETAILS" | grep -c .)
        add_item "电源状态" "PASS" "PSU 明细 ${_pc} 条（电源 FRU/传感器可见，IPMI 无状态等级数据）${_pwr_slot}${_pwr_red}"
    else
        add_item "电源状态" "N/A" "该平台未暴露电源状态（IPMI 无 PS*_Status、SMBIOS 无 Type 39、FRU 无 PSU 条目；平台固有，不计数）" 1
    fi

    # 10. 整机温度正常范围（进风/出风/CPU/内存/电源/PCH 传感器均 ok）
    #     v1.52.16：补 OS 侧兜底。此前只读 BMC 侧 `TEMP_SUMMARY`，而 OS 侧聚合结果
    #     `TEMP_SUMMARY_OS`（lm-sensors，v1.45.16 引入）**只用于报告正文**、从未进入判定 ——
    #     表现是报告正文写着 `温度 CPU 38-106°C（OS 侧 lm-sensors）`，验收项却判
    #     「N/A 无温度传感器数据」，同一份报告自相矛盾（实测一台 B300 机即如此）。
    if [ -n "${TEMP_SUMMARY:-}" ]; then
        add_item "整机温度正常" "PASS" "${TEMP_SUMMARY}"
    elif [ -n "${TEMP_SUMMARY_OS:-}" ]; then
        add_item "整机温度正常" "PASS" "${TEMP_SUMMARY_OS}（BMC 温度传感器未暴露，取 OS 侧读数）"
    elif [ "${BMC_LOG_EXISTS:-0}" -eq 1 ] && [ "${BMC_PRESENT:-0}" -eq 0 ]; then
        add_item "整机温度正常" "N/A" "平台无 BMC（无 IPMI 温度传感器，温度判定不适用）" 1
    else
        add_item "整机温度正常" "N/A" "无温度传感器数据"
    fi

    # 10b. FRU 完整性（v1.58.0）
    #    BMC 读不出某块板的 FRU EEPROM 时会置 `Management Subsys Health / FRU failure`，
    #    并对该 FRU 只输出 `Unknown FRU header version 0x00`（块内无任何 SN/PN 字段）。
    #    这不影响开机与计算（FRU 只是资产信息），但前面板故障灯会亮、客户会追问，
    #    且交付后无法从 BMC 追溯该板 SN/PN —— 故判 WARN 并要求交付前处理。
    if [ "${FRU_DATA_OK:-0}" -ne 1 ] 2>/dev/null && [ "${FRU_SUMMARY_ONLY:-0}" = "1" ]; then
        # v1.62.23：旧采集的全量 fru 日志超时为空、但摘要（整机/主板/机箱字段）有数据 ——
        #   此时字段可用、仅缺逐设备块，不该判「数据不足」，如实给提示。
        add_item "FRU 完整性" "INFO" "仅取到 FRU 摘要（整机/主板/机箱字段可用）；无逐设备块，逐块完整性不可判（旧采集的全量 fru 日志为空）"
    elif [ "${FRU_DATA_OK:-0}" -ne 1 ] 2>/dev/null; then
        if [ "${BMC_LOG_EXISTS:-0}" -eq 1 ] && [ "${BMC_PRESENT:-0}" -eq 0 ]; then
            # 与「整机温度正常」「OS-BMC 口径一致」同口径：平台无 BMC 属固有形态，不计入数据不足
            add_item "FRU 完整性" "N/A" "平台无 BMC（IPMI 全部不可用），无 FRU 可读" 1
        else
            add_item "FRU 完整性" "N/A" "未取到 FRU 数据（ipmitool fru 采集失败或无权限）"
        fi
    elif [ "${FRU_BAD_N:-0}" -gt 0 ] 2>/dev/null && [ "${SEL_FRU_FAIL:-0}" -gt 0 ] 2>/dev/null; then
        # BMC 自己也判了 FRU failure → 与前面板故障灯对应，必须交付前处理
        add_item "FRU 完整性" "WARN" "**${FRU_BAD_N} 个 FRU 读不出**：${FRU_BAD_LIST}——BMC 同时报 \`FRU failure\` 并点亮前面板故障灯；FRU 仅存资产信息，不影响开机与计算，但交付后无法从 BMC 追溯该板 SN/PN。建议先 BMC 冷复位/断电重上，仍复现再查 FCB 与背板的 I2C 线缆、必要时换件"
    elif [ "${FRU_BAD_N:-0}" -gt 0 ] 2>/dev/null; then
        # **BMC 未报 FRU failure** → 多为该板本就不带 FRU（OEM GPU 基板常见）或仅 ipmitool 读不出，
        #   不给它判 WARN（否则把一批正常机拉成"有条件通过"）；如实列出，交付前人工核对即可。
        add_item "FRU 完整性" "INFO" "${FRU_BAD_N} 个 FRU 内容为空：${FRU_BAD_LIST}——BMC 未报 \`FRU failure\`（通常该板本就不带 FRU 或仅工具读不出），不影响判定，可向厂商核对是否应配置"
    elif [ "${SEL_FRU_FAIL:-0}" -gt 0 ] 2>/dev/null; then
        add_item "FRU 完整性" "WARN" "${FRU_POP_N} 个 FRU 内容均可读，但 SEL 中仍有 ${SEL_FRU_FAIL} 条 \`FRU failure\` 未解除——BMC 曾读失败，建议 BMC 冷复位后复查"
    elif [ "${FRU_POP_N:-0}" -gt 0 ] 2>/dev/null; then
        add_item "FRU 完整性" "PASS" "${FRU_POP_N} 个在位部件的 FRU 全部可读（SN/PN 完整）"
    else
        # 日志里没有任何在位部件的 FRU 记录（只有 Device not present 或空文件）——属真缺数据
        add_item "FRU 完整性" "N/A" "FRU 日志中未枚举到在位部件的记录"
    fi

    # 11. SEL 事件（v1.48.86：按「告警是否已解除」判，而非「是否出现过 Critical 字样」）
    #     旧实现只看 SEL_CRIT>0 → FAIL，而 SEL_CRIT 是 grep -ciE "critical|fatal" 的行数，
    #     连 Deasserted 行（描述里同样含 "Critical"）也计入 → 已自愈的历史事件被判 FAIL。
    #     现按终态：未解除=FAIL；已自愈=WARN（告知曾发生但不卡交付）；无 Critical=PASS。
    if [ "${SEL_DATA_VALID:-0}" -ne 1 ] 2>/dev/null; then
        add_item "SEL 事件" "N/A" "SEL 数据不可用（ipmitool 采集失败或无权限）"
    elif [ "${SEL_CRIT_UNRESOLVED:-0}" -gt 0 ] 2>/dev/null; then
        # v1.52.20：细分「未解除」的成因。未解除事件若**与断电事件同时间戳**，是掉电瞬间
        #   传感器读数触发的记录（风扇转速 0、温度骤降），BMC 恢复后不一定补 Deassert——
        #   实测一台 B300 机 8 条未解除的风扇 Lower Critical 全部落在同一秒，同秒有
        #   Power Supply AC lost，而当前风扇转速全部 ok。这类判 WARN（告知但不卡交付）；
        #   只有**存在与断电无关的未解除告警**时才判 FAIL。
        _sel_pwr="${SEL_CRIT_POWER_CAUSED:-0}"
        if [ "${_sel_pwr}" -gt 0 ] 2>/dev/null && [ "${_sel_pwr}" -ge "${SEL_CRIT_UNRESOLVED}" ] 2>/dev/null; then
            add_item "SEL 事件" "WARN" "共 ${SEL_TOTAL:-0} 条 SEL，${SEL_CRIT_UNRESOLVED} 条未收到解除事件，**全部落在断电时刻**（同秒伴随 Power Supply AC lost / Power off-down）——属掉电瞬间的传感器记录，非硬件故障；建议对照当前传感器读数确认"
        elif [ "${_sel_pwr}" -gt 0 ] 2>/dev/null; then
            add_item "SEL 事件" "FAIL" "共 ${SEL_TOTAL:-0} 条 SEL，${SEL_CRIT_UNRESOLVED} 条 Critical 告警尚未解除（其中 ${_sel_pwr} 条落在断电时刻）；**其余需处理后再交付**"
        else
            add_item "SEL 事件" "FAIL" "共 ${SEL_TOTAL:-0} 条 SEL，其中 ${SEL_CRIT_UNRESOLVED} 条 Critical 告警**尚未解除**（需处理后再交付）"
        fi
    elif [ "${SEL_PCIE_ERR:-0}" -gt 0 ] 2>/dev/null; then
        # v1.53.37：分级（旧实现只要 >0 就 FAIL，把「可纠正的 PCI PERR」与「不可纠正」同等对待）
        _pcie_detail="${SEL_PCIE_ERR} 条 PCIe/AER 记录"
        [ "${SEL_PCIE_ERR_UNCORR:-0}" -gt 0 ] 2>/dev/null && _pcie_detail="${_pcie_detail}（其中不可纠正 ${SEL_PCIE_ERR_UNCORR} 条）"
        if [ "${SEL_PCIE_ERR_UNCORR:-0}" -gt 0 ] 2>/dev/null; then
            add_item "SEL 事件" "FAIL" "${_pcie_detail}——含不可纠正错误，需处理后再交付"
        elif [ "${SEL_PCIE_ERR_HISTORY:-0}" -eq 1 ] 2>/dev/null; then
            add_item "SEL 事件" "WARN" "${_pcie_detail}，全部为历史记录${SEL_PCIE_ERR_NOTE#，}——非当前故障，建议交付前清 SEL"
        else
            add_item "SEL 事件" "WARN" "${_pcie_detail}（可纠正类，时间跨度 ${SEL_PCIE_ERR_SPAN:-未知}）——链路在持续纠错，建议结合「PCIe AER 错误」项一起看；如持续增长则交付前处理"
        fi
    elif [ "${SEL_CRIT_RECOVERED:-0}" -gt 0 ] 2>/dev/null; then
        _sel_rec_desc=""
        [ -n "${SEL_RECOVERED_DESC:-}" ] && _sel_rec_desc="（${SEL_RECOVERED_DESC}）"
        add_item "SEL 事件" "WARN" "共 ${SEL_TOTAL:-0} 条 SEL，无未解除告警；其中 ${SEL_CRIT_RECOVERED} 条 Critical${_sel_rec_desc} 已于 ${SEL_RECOVERED_WHEN:-N/A} 自愈（Asserted→Deasserted 成对，建议留意）"
    elif [ "${SEL_FRU_FAIL:-0}" -gt 0 ] 2>/dev/null; then
        # v1.58.0：`Management Subsys Health / FRU failure` 是 BMC 自判的部件读取异常，
        #   级别为 warning（不含 critical 字样，旧的 Critical 计数看不到它），但会点亮
        #   前面板故障灯——实测一台 P9000G7 全 SEL 只有这两条 warning，机器亮红灯而报告判合格。
        _fru_hint=""
        [ "${FRU_BAD_N:-0}" -gt 0 ] 2>/dev/null && _fru_hint="，读不出的是：${FRU_BAD_LIST}"
        add_item "SEL 事件" "WARN" "共 ${SEL_TOTAL:-0} 条 SEL，无未解除 Critical；但有 ${SEL_FRU_FAIL} 条 \`FRU failure\`（BMC 读部件 FRU 失败，warning 级，会点亮前面板故障灯）${_fru_hint}"
    elif [ "${SEL_TOTAL:-0}" -gt 0 ] 2>/dev/null; then
        _sel_extra=""
        [ -n "${SEL_NONCRIT_NOTES:-}" ] && _sel_extra="<br>${SEL_NONCRIT_NOTES}"
        add_item "SEL 事件" "PASS" "${SEL_TOTAL} 条 SEL，无 Critical/PCIe 错误（有历史事件）${_sel_extra}"
    else
        add_item "SEL 事件" "PASS" "无 SEL 事件"
    fi

    # 12. 固件版本合规（15_firmware 输出；落后=FAIL，无基线判未知=N/A 不误报——未配置基线是
    #     验收配置缺口而非硬件问题；全部未知即整体 N/A 提示补录基线）
    if [ -z "$FW_COMPLIANCE_DETAILS" ]; then
        # v1.53.37：区分「真没采」与「采了但没有可判定项」——实测 AMD 整机 15_firmware 正常执行
        #   （fw_versions.log 为空、fw_compliance.csv 仅表头），旧文案「未采集或旧数据」与事实不符，
        #   会让人以为模块失败而去排查采集。
        if [ -f "${OUT}/firmware/fw_versions.log" ] || [ -f "${OUT}/firmware/fw_compliance.csv" ]; then
            # 归类：**平台固有/宽容 N/A**（本机根本没这类固件项，不是数据缺口，不计入「数据不足」）
            add_item "固件版本合规" "N/A" "本机无可判定固件项（15_firmware 已执行：无 nvidia VBIOS / 网卡固件未匹配基线 / BMC 固件不在对比表）" 1
        else
            add_item "固件版本合规" "N/A" "无固件数据（该采集未跑 15_firmware，或为旧版本采集）"
        fi
    elif printf '%s\n' "$FW_COMPLIANCE_DETAILS" | grep -q "|落后|"; then
        _fw_behind=$(printf '%s\n' "$FW_COMPLIANCE_DETAILS" | awk -F'|' '$5=="落后"{printf "%s(%s→%s), ", $2, $4, $3}')
        add_item "固件版本合规" "FAIL" "固件落后于推荐版本: ${_fw_behind%,}"
    elif printf '%s\n' "$FW_COMPLIANCE_DETAILS" | grep -q "|无法比较|"; then
        add_item "固件版本合规" "WARN" "部分固件版本格式非标准，需人工核对"
    elif printf '%s\n' "$FW_COMPLIANCE_DETAILS" | grep -q "|未知|"; then
        add_item "固件版本合规" "N/A" "无基线配置（conf/fw_required.txt 未录入推荐版本，默认不对比；录入后自动启用）" 2
    else
        add_item "固件版本合规" "PASS" "全部固件版本满足推荐基线（较新不判落后）"
    fi

    # 13. OS vs BMC 口径一致（零新采集交叉校验；不一致=FAIL，仅单侧数据=WARN，无数据=N/A）
    # 默认关闭（--bmc-verify 开启）：未启用时 N/A 且不计入"数据不足"（该校验为可选深度核验，非交付必检项）
    if [ "$BMC_VERIFY" -eq 0 ]; then
        add_item "OS-BMC 口径一致" "N/A" "校验未启用（--bmc-verify 开启后执行，独立核验报告）" 2
    elif [ "${BMC_PRESENT:-0}" -eq 0 ] 2>/dev/null; then
        if ls "${BMC_DIR}"/ipmi_*.log >/dev/null 2>&1; then
            add_item "OS-BMC 口径一致" "N/A" "机器无 BMC（IPMI 日志为错误输出，平台固有形态，交叉校验不适用）" 1
        else
            add_item "OS-BMC 口径一致" "N/A" "无 IPMI/Redfish 数据（ipmitool 未安装或模块关闭），无法交叉校验"
        fi
    elif [ -z "$BMC_CONSISTENCY" ]; then
        add_item "OS-BMC 口径一致" "N/A" "无 BMC 对比数据（旧采集或采集失败）"
    elif printf '%s\n' "$BMC_CONSISTENCY" | grep -q "⚠️ 不一致"; then
        _bc_bad=$(printf '%s\n' "$BMC_CONSISTENCY" | awk -F'|' '$4 ~ /不一致/{printf "%s, ", $1}')
        add_item "OS-BMC 口径一致" "FAIL" "${_bc_bad%,} 不一致（潜在刷 SN/换件/固件不匹配风险）"
    elif printf '%s\n' "$BMC_CONSISTENCY" | grep -qE "仅(OS|BMC)侧数据"; then
        add_item "OS-BMC 口径一致" "WARN" "部分对比项仅单侧数据（建议补采 Redfish 完整核验）"
    else
        add_item "OS-BMC 口径一致" "PASS" "OS 与 BMC 口径完全一致"
    fi

    # 14.（已移除）风扇冗余（N+N）
    # v1.49.0 删除：实测 22 台样本（AMD/A100/B200/B300 全平台）无一提供有效信息——
    #   6 台采到的值是 `FAN_Redundancy | 0x00 | ok`（0x00 在 IPMI discrete 语义里是
    #   「无该状态/未定义」，**不是**「有冗余」；有冗余应为 0x01），另 16 台为空文件。
    #   且原解析 `*ok*` 会把 0x00 误判成「冗余满足」；即便修对，该平台也读不到冗余等级。
    #   结论：BMC 普遍不提供风扇冗余接口 → 本项为纯噪声，删除以免每次验收为「固有还是缺失」空纠结。
    #   （电源冗余（N+N）保留——B300 系列 7/22 台能读到 PSU 冗余等级，是有效信息）

    # 15. PCIe 链路完整（v1.41.0：PEX Fabric Switch 枚举 + 关键链路 LnkSta 满速/降速；
    #     交付验收看扩展板卡通路与模组接口链路——超微 H200 机头场景客户核对点）
    if [ -n "$PCIE_SLOW_LINKS" ]; then
        add_item "PCIe 链路完整" "WARN" "检测到降速/降宽链路: $(printf '%s\n' "$PCIE_SLOW_LINKS" | head -1 | cut -c1-60)..."
    elif [ "${PCIE_LINKS_TOTAL:-0}" -gt 0 ] 2>/dev/null; then
        if [ -n "$PCIE_PEX_DETAILS" ]; then
            add_item "PCIe 链路完整" "PASS" "PEX Fabric Switch 已枚举（${PCIE_PEX_DETAILS}），${PCIE_LINKS_TOTAL} 条链路满速"
        else
            add_item "PCIe 链路完整" "PASS" "${PCIE_LINKS_TOTAL} 条链路满速（无降速/降宽）"
        fi
    else
        add_item "PCIe 链路完整" "N/A" "无链路数据（旧采集无 pcie_full 全量日志，链路检测需重新采集）" 1
    fi

    # 16. CPU 配置一致（v1.48.40 类A 自洽校验：多颗 CPU 型号/Stepping/核数混插是交付大忌）
    if [ -n "$CPU_DETAILS" ]; then
        _cpu_n=$(printf '%s\n' "$CPU_DETAILS" | grep -c '|')
        if [ "$_cpu_n" -gt 1 ] 2>/dev/null; then
            _cpu_var=$(printf '%s\n' "$CPU_DETAILS" | awk -F'|' '{print $2"|step"$7"|"$3"核"}' | sort -u | wc -l)
            if [ "$_cpu_var" -gt 1 ] 2>/dev/null; then
                add_item "CPU 配置一致" "FAIL" "多颗 CPU 型号/Stepping/核数不一致（$(printf '%s\n' "$CPU_DETAILS" | awk -F'|' '{print $1": "$2" step"$7" "$3"核"}' | tr '\n' '; ')）"
            else
                add_item "CPU 配置一致" "PASS" "${_cpu_n} 颗 CPU 型号/Stepping/核数一致"
            fi
        else
            add_item "CPU 配置一致" "N/A" "单颗 CPU（无对称性可判）" 1
        fi
    else
        add_item "CPU 配置一致" "N/A" "无 CPU 明细数据（采集缺失）"
    fi

    # 17. 内存容量一致（类A 自洽校验：全槽同容量为对称配置；混插 WARN 提示）
    if [ -n "$MEM_DIMMS" ]; then
        # 按行计数（size 值含空格如 "64 GB"——不能用 wc -w 空格分词；空槽 "No Module Installed" 排除）
        # v1.50.3：排除空槽（EMPTY_SLOT 标记）与缺失值，否则空槽会被当成一种"容量"→ 误报混插
        _mem_sizes=$(printf '%s\n' "$MEM_DIMMS" | awk -F'|' '$2!="" && $2!="N/A" && $2!="EMPTY_SLOT" && $2 !~ /No Module/{print $2}' | sort -u)
        _mem_kind=$(printf '%s\n' "$_mem_sizes" | grep -c .)
        # v1.48.42 修复：已插条数排除空槽（原 grep -c '|' 数全部行——32 槽插 16 条报"已插 32 条"）
        _mem_cnt=$(printf '%s\n' "$MEM_DIMMS" | awk -F'|' '$2!="" && $2!="N/A" && $2!="EMPTY_SLOT" && $2 !~ /No Module/{c++} END{print c+0}')
        if [ "${_mem_kind:-0}" -eq 0 ] 2>/dev/null; then
            add_item "内存容量一致" "N/A" "无容量数据（采集缺失）"
        elif [ "$_mem_kind" -le 1 ] 2>/dev/null; then
            add_item "内存容量一致" "PASS" "已插 ${_mem_cnt} 条同容量（$(printf '%s\n' "$_mem_sizes" | head -1)）"
        else
            add_item "内存容量一致" "WARN" "容量混插（$(printf '%s\n' "$_mem_sizes" | tr '\n' '、' | sed 's/、$//')）——建议对称配置"
        fi
    else
        add_item "内存容量一致" "N/A" "无内存明细（采集缺失）"
    fi

    # 18. 内存 ECC 类型（类A 自洽校验：有 ECC 纠错即 PASS 并注明类型；无 ECC/未知 WARN 提示——服务器平台应 ECC）
    case "${MEM_ECC_TYPE:-}" in
        *Multi-bit*|*multibit*) add_item "内存 ECC" "PASS" "${MEM_ECC_TYPE}（服务器标准，多比特纠错）" ;;
        *ECC*)  add_item "内存 ECC" "PASS" "${MEM_ECC_TYPE}（ECC 纠错已启用）" ;;
        *)      if [ -n "$MEM_DIMMS" ]; then
                    add_item "内存 ECC" "WARN" "ECC 类型未知或无 ECC（${MEM_ECC_TYPE:-未检测到}）——服务器平台应 ECC，消费平台属正常"
                else
                    add_item "内存 ECC" "N/A" "无内存数据"
                fi ;;
    esac

    # 19. GPU ECC（v1.52.13：分性质与时机判定，不再把四类混加成一个数）
    #   口径依据 NVIDIA nvidia-smi：volatile = 本次驱动加载以来；aggregate = 终身计数（含出厂测试，RMA 依据）。
    #     volatile 不可纠正 > 0          → FAIL（当前存在不可纠正错误，数据完整性受影响）
    #     volatile 可纠正   > 0          → WARN（本次有可纠正错误，需观察是否持续增长）
    #     aggregate 不可纠正 > 0（vol=0）→ WARN（历史记录；建议压测复测确认 volatile 不增长）
    #     全 0                           → PASS
    #   背景：旧口径显示 "Enabled, errors: 48/0/849"，849 那台按旧读法像要坏了，
    #   实际 volatile 全为 0、真实情况是不可纠正累计 696 —— 混加会同时造成误读与误判。
    # v1.56.8：ECC **被关闭**必须单独判定——关闭后 volatile/aggregate 恒为 0，
    #   原实现会落进「全 0 → PASS」，等于用"计数为 0"证明"没有错误"，逻辑不成立。
    #   数据中心卡交付规格要求开启 ECC，关闭属配置异常（单比特错误失去纠正能力，
    #   静默数据损坏风险上升）。
    _ecc_disabled=0
    case "$(printf '%s' "${GPU_ECC_MODE:-}" | tr 'A-Z' 'a-z')" in
        *disabled*|*disable*|*"off"*) _ecc_disabled=1 ;;
    esac
    if [ "$_ecc_disabled" -eq 1 ]; then
        add_item "GPU ECC" "WARN" "ECC 已关闭（Mode=Disabled）——计数恒为 0，无法反映显存健康<br>数据中心卡应开启 ECC 以纠正单比特错误；恢复：nvidia-smi -i <卡号> -e 1 后重启，再复采确认"
    elif [ -n "${GPU_ECC_MODE:-}" ] || [ "${GPU_REMAP_FAIL:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_REMAP_PEND:-0}" -gt 0 ] 2>/dev/null; then
        if [ "${GPU_ECC_AMD_RAS:-0}" = "1" ]; then
            _ecc_desc="AMD RAS 单比特(CE) ${GPU_ECC_CORR_VOL:-?} / 双比特(UE) ${GPU_ECC_UNCORR_VOL:-?}（AMD RAS/ECC 计数，ROCm 口径）"
            # v1.68.31：AMD 显存坏页（语义≈NVIDIA 退役行）并入 ECC 项说明
            [ -n "${GPU_BADPAGES_SUMMARY:-}" ] && _ecc_desc="${_ecc_desc}；显存坏页 ${GPU_BADPAGES_SUMMARY}"
        else
        # v1.54.29：短标签 + 去掉 volatile/aggregate 英文（术语表有）；结论与建议分两行
        if [ -n "${GPU_ECC_MODE:-}" ]; then
            _ecc_desc="本次 CE ${GPU_ECC_CORR_VOL:-?} / UE ${GPU_ECC_UNCORR_VOL:-?}；累计 CE ${GPU_ECC_CORR_AGG:-?} / UE ${GPU_ECC_UNCORR_AGG:-?}"
        else
            # 走退役行分支进来时 ECC 计数本身没采到——不要把 ? 摆给客户看
            _ecc_desc="本次/累计 ECC 计数未取到"
        fi
        fi
        [ -n "${GPU_ECC_BADCARDS:-}" ] && _ecc_desc="${_ecc_desc}（UE 集中在 GPU${GPU_ECC_BADCARDS//,/,GPU}）"
        # v1.59.0：**退役行（remapped rows）并入 ECC 判定**——它是永久记录，重启/重置驱动都不清零，
        #   语义与 volatile/aggregate 计数不同（后者会归零，不能证明"从没出过错"）。
        #   实测一台 B300：8 卡 volatile/aggregate 全 0 判 PASS，而 GPU6 退役行 UE=1（该行因不可纠正
        #   错误被永久重映射）——报告里只有「退役行 CE:0 UE:1」一行数字，无人判、也看不出是哪张卡。
        #   分档：重映射失败(Yes)=厂商 RMA 条件 → FAIL；待复位(pending)=重启后可清 → WARN；
        #         UE>0 或 CE≥8 = 曾发生且已遮蔽 → WARN（记录并观察）；全 0 → 走原有 volatile 分档。
        _remap_scope=""
        if [ "${GPU_REMAP_BADCARDS:-}" != "" ] 2>/dev/null; then
            _remap_scope="<br>退役行（永久，重启不清零）：${GPU_REMAP_DETAIL}"
        fi
        if [ "${GPU_REMAP_FAIL:-0}" -gt 0 ] 2>/dev/null; then
            add_item "GPU ECC" "FAIL" "${_ecc_desc}${_remap_scope}<br>⚠️ 存在 **重映射失败**（Remapping Failure Occurred = Yes）——显存行无法被遮蔽，属厂商 RMA 条件，需报修换卡"
        elif [ "${GPU_REMAP_PEND:-0}" -gt 0 ] 2>/dev/null; then
            add_item "GPU ECC" "WARN" "${_ecc_desc}${_remap_scope}<br>有卡存在**待处理重映射**（pending = Yes）——重启后复查是否已处理；若持续 pending 需报修"
        elif [ "${GPU_REMAP_UE:-0}" -gt 0 ] 2>/dev/null || [ "${GPU_REMAP_CE:-0}" -ge 8 ] 2>/dev/null; then
            add_item "GPU ECC" "WARN" "${_ecc_desc}${_remap_scope}<br>当前计数虽已归零，但**退役行显示曾发生过不可纠正/大量可纠正错误**（行已被永久重映射）；属可靠性事件，建议记录到交付单并跑显存压力复测，看退役行是否继续增长"
        else
        case "${GPU_ECC_VERDICT:-PASS}" in
            FAIL) if [ "${GPU_ECC_UNCORR_VOL:-0}" -gt 0 ] 2>/dev/null; then
                      add_item "GPU ECC" "FAIL" "${_ecc_desc}<br>⚠️ 本次运行检出不可纠正错误（volatile > 0），数据完整性受影响，需报修"
                  else
                      # v1.62.36：历史累计不可纠正（aggregate UE>0）同样判 FAIL——显存已发生过不可纠正错误，
                      #   即便本次计数已归零/被清零，也不能按「合格」交付
                      add_item "GPU ECC" "FAIL" "${_ecc_desc}<br>⚠️ 历史累计存在**不可纠正错误（aggregate UE > 0）**——显存曾发生不可纠正错误（计数可能已被重置，但退役行/厂商记录仍可追溯），需报修确认"
                  fi ;;
            WARN) if [ "${GPU_ECC_CE_DRIVEN:-0}" = "1" ]; then
                      add_item "GPU ECC" "WARN" "${_ecc_desc}<br>⚠️ **累计可纠正错误（CE）已达需确认的量级**：GPU${GPU_ECC_CE_CARD:-?} 累计 ${GPU_ECC_CE_MAX:-?} 条（正常机为 0~数百）——错误已被 ECC 纠正、当前与退役行均无异常，但数量级说明该卡显存长期在纠错；建议跑 DCGM memtest/长时间压测复核是否继续增长，若增长应报修"
                  else
                      add_item "GPU ECC" "WARN" "${_ecc_desc}<br>当前无正在发生的错误，仅历史记录；建议跑显存压力后复测是否增长"
                  fi ;;
            *)    # v1.62.34：只要有 CE（任意数量）就先给蓝色「提示」，数量只决定级别
                  if [ "${GPU_ECC_CE_ANY:-0}" = "1" ] 2>/dev/null; then
                      add_item "GPU ECC" "INFO" "${_ecc_desc}<br>存在**可纠正错误（CE）**，已被 ECC 纠正、不影响数据完整性：${GPU_ECC_CE_LIST:-见报告逐卡明细}；建议压测后复测是否增长"
                  elif true; then    # 保持原 PASS 分支结构
                  # v1.54.28：全 0 时不必复述四组计数，一句话够用
                  # v1.56.13：有卡未被驱动接管时注明统计范围——否则「PASS」会被读成"整机 GPU 都健康"，
                  #   而掉卡那张根本没有读数（实测 A100 掉卡机 7/8 可用却全项 PASS）
                  _ecc_scope=""
                  if [ "${GPU_PCI_PRESENT:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then
                      _ecc_scope="<br>注：仅统计驱动可用的 ${GPU_COUNT} 张卡；另有 $(( GPU_PCI_PRESENT - GPU_COUNT )) 张未接管（见 GPU 段「数量差异」）"
                  fi
                  if [ "${GPU_ECC_AMD_RAS:-0}" = "1" ]; then
                      # v1.68.26：AMD 只有一套 RAS 计数（无 volatile/aggregate 之分），全 0 时用 AMD 口径说明
                      add_item "GPU ECC" "PASS" "${_ecc_desc}${_ecc_scope}"
                  elif echo "${GPU_ECC_CORR_VOL:-0}${GPU_ECC_UNCORR_VOL:-0}${GPU_ECC_CORR_AGG:-0}${GPU_ECC_UNCORR_AGG:-0}" | grep -qx '0000'; then
                      # 退役行是 NVIDIA 专属指标：AMD 平台根本不会生成该 CSV，
                      #   对 AMD 提「退役行无数据」会被读成"采集漏了"，属误导（v1.59.0 修正）。
                      _remap_tail=""
                      if [ "${GPU_ECC_AMD_RAS:-0}" = "1" ] || [ "${GPU_PLATFORM:-}" = "amd" ]; then
                          _remap_tail=""
                      elif [ "${GPU_REMAP_OK:-0}" -eq 1 ] 2>/dev/null; then
                          _remap_tail="，退役行全 0"
                      else
                          _remap_tail="（退役行无数据：本次采集未生成 gpu_remapped_rows.csv）"
                      fi
                      add_item "GPU ECC" "PASS" "本次与累计均无错误（volatile 0 / aggregate 0）${_remap_tail}${_ecc_scope}"
                  else
                      add_item "GPU ECC" "PASS" "${_ecc_desc}${_ecc_scope}"
                  fi
                  fi ;;
        esac
        fi
    elif [ "${GPU_COUNT:-0}" -gt 0 ] 2>/dev/null; then
        # v1.52.15：区分「采集缺失」与「平台工具链限制」——
        #   NVIDIA 无 gpu_ecc_inventory.csv = 采集缺失（该文件必生成）→ N/A 计入数据不足；
        #   AMD 的 ECC 由 ROCm 工具暴露（rocm-smi --showrasinfo / amd-smi metric -e / rocm-smi --query-ecc），
        #     驱动或工具版本不暴露时取不到，属平台工具链限制 → 平台固有 N/A，不计数。
        #   实测 MI300X 正因此项被计入「数据不足」，判定由「合格」掉成「基本通过」。
        if [ "${GPU_PLATFORM:-}" = "amd" ]; then
            add_item "GPU ECC" "N/A" "AMD ECC 依赖 ROCm 工具（rocm-smi / amd-smi），本次未取到（详见 gpu_amd_ras.log）——平台工具链限制，非采集缺失" 1
        else
            add_item "GPU ECC" "N/A" "无 ECC 数据（该采集版本未生成 gpu_ecc_inventory.csv）"
        fi
    fi

    # ── v1.62.38：GPU 数量完整性（仅 PCI>驱动 时追加，不改变默认项数）──
    #   实测一台 H100 SXM5 8 卡机：lspci 枚举 8 张、nvidia-smi 只接管 7 张（缺 9a:00.0），
    #   而其余项全部 PASS 或只报历史事件，整机仍判「有条件通过」——**掉一张卡不进结论**。
    #   PCI 有设备但驱动没接管 = 卡在、初始化失败；PCI 也看不到 = 物理不在（另属配置问题）。
    # v1.67.11：**诊断态（FLD/one-diag 的诊断驱动 mods.ko 接管）下不判 FAIL** ——
    #   实测：FLD 跑诊断时卸载 nvidia 驱动、插入自己的 mods.ko，此时 lspci 仍有 8 张、
    #   驱动接管 0 张，若照原判据就是「GPU 掉卡 FAIL」，属误判硬件故障。
    if [ "${GPU_PCI_N:-0}" -gt "${GPU_NVML_N:-0}" ] 2>/dev/null && [ -f "${OUT}/os/fld_active.log" ]; then
        _fld_r=$(sed -n 's/^reason=//p' "${OUT}/os/fld_active.log" 2>/dev/null | head -1)
        add_item "GPU 数量完整" "INFO" "本次采集处于 NVIDIA 诊断态（${_fld_r:-诊断驱动接管中}）：PCI 枚举 ${GPU_PCI_N} 张、驱动接管 ${GPU_NVML_N} 张，属诊断接管，非硬件故障；诊断结束后重采即可" 1
    elif [ "${GPU_PCI_N:-0}" -gt "${GPU_NVML_N:-0}" ] 2>/dev/null; then
        _miss_n=$(( GPU_PCI_N - GPU_NVML_N ))
        add_item "GPU 数量完整" "FAIL" "PCI 枚举 ${GPU_PCI_N} 张，驱动仅接管 ${GPU_NVML_N} 张——**${_miss_n} 张未接管**（BDF ${GPU_MISSING_BDFS:-未知}）${GPU_MISSING_CAUSE:+<br>dmesg: ${GPU_MISSING_CAUSE}}<br>处置：重插该卡 / 查供电与固件，必要时 RMA；此项反映「卡在但驱动起不来」，与「平台无卡」不同"
    fi


    # ── v1.53.37：PCIe AER 错误（仅检出才追加项，不改变默认项数）──
    #   与「PCIe 链路完整」互补：后者只看 LnkCap vs LnkSta（速率/宽度），
    #   看不到 AER 计数——实测一台 8×MI300X 在 32:01.0 上持续 255 处可纠正接收错误，
    #   而「链路完整」判 PASS。可纠正 → WARN（建议重插/换槽/查线缆后再判）；
    #   不可纠正 → FAIL（数据完整性受损，必须处理）。
    if [ "${PCIE_AER_UNCORR:-0}" -gt 0 ] 2>/dev/null; then
        add_item "PCIe AER 错误" "FAIL" "不可纠正 ${PCIE_AER_UNCORR} 处 / 可纠正 ${PCIE_AER_CORR} 处（${PCIE_AER_BDFS}；来源 ${PCIE_AER_SRC}）"
    elif [ "${PCIE_AER_CORR:-0}" -gt 0 ] 2>/dev/null; then
        add_item "PCIe AER 错误" "WARN" "可纠正 ${PCIE_AER_CORR} 处（${PCIE_AER_BDFS}；来源 ${PCIE_AER_SRC}）——链路持续纠错，建议重插该卡/换槽位/查线缆后复测"
    fi

    # ── 硬件故障历史项（v1.48.90：GPU XID / CPU MCE / RAID 缓存电池）──
    # 判据取向：这些都是「已经出过事」的历史记录，**判 WARN 而非 FAIL**——
    #   ① 历史事件可能已通过换卡/复位解决，据此否决交付不合理；
    #   ② 但绝不能沉默放过：XID 79（掉卡）/ 双bit ECC / MCE / 电池失效，
    #      是跟供应商谈判时最硬的证据，报告必须留痕。
    # 仅在检出时添加：无检出不加项，保证验收项数与既有基线一致。
    if [ -n "${GPU_XID:-}" ]; then
        _xid_lvl=$(xid_level "${GPU_XID_CODES:-}")
        add_item "GPU XID 错误历史" "$([ "$_xid_lvl" = "info" ] && echo INFO || echo WARN)" "XID ${GPU_XID_CODES:-?}：${GPU_XID_DEVS:-?} 张卡共 ${GPU_XID_TOTAL:-?} 条记录（去重 ${GPU_XID_COUNT} 行，来源 ${GPU_XID_SRC}）——$(xid_advice "${GPU_XID_CODES:-}")"
    fi
    if [ -n "${MCE_HITS:-}" ]; then
        add_item "CPU MCE" "WARN" "检出 ${MCE_COUNT} 条机器检查异常（来源 ${MCE_SRC}）——需复核 CPU/内存子系统"
    fi
    if [ "${RAID_BBU_WARN:-0}" -eq 1 ] 2>/dev/null; then
        add_item "RAID 缓存电池" "WARN" "${RAID_BBU_SUMMARY}（若写缓存为 WriteBack 则掉电有丢数据风险）"
    fi

    # 汇总判定（N/A 过多时不得判合格——数据不足无法验收）
    if [ "$fail" -gt 0 ]; then
        verdict="不合格（${fail} 项 FAIL，需处理后再交付）"
    elif [ "$warn" -gt 0 ]; then
        verdict="有条件通过（${warn} 项 WARN，建议记录后交付）"
    elif [ "$na" -ge 4 ]; then
        verdict="数据不足（${na} 项无数据，关键项缺失，无法完成验收判定）"
    elif [ "$na" -gt 0 ]; then
        verdict="基本通过（${na} 项无数据，其余项正常）"
    else
        verdict="合格（全部通过）"
    fi
    # v1.55.1：有「提示」项时在结论里点名（提示 = 已确认非故障，不参与判定）
    if [ "${info:-0}" -gt 0 ] 2>/dev/null; then
        verdict="${verdict}；另有 ${info} 项提示（非故障，不计入判定）"
    fi

    # ── 配置单派生（硬件概览表格数据：内存每槽/网卡归类/PSU 汇总/盘型号） ──
    ACC_MEM_DIMM="N/A"
    if [ "${MEM_POPULATED:-0}" -gt 0 ] 2>/dev/null && [ -n "${MEM_TOTAL_PHYS:-}" ]; then
        _mtp=$(echo "$MEM_TOTAL_PHYS" | grep -oE "[0-9.]+" | head -1)
        [ -n "$_mtp" ] && ACC_MEM_DIMM=$(awk -v t="$_mtp" -v p="$MEM_POPULATED" 'BEGIN{printf "%.0fGB", t/p}' < /dev/null)
    fi
    # v1.54.32：网卡归类统计已移至 report/sections/65_nic_accounting.sh（一处计算三端共用）
    ACC_PSU_MODEL="N/A"; ACC_PSU_CAP="N/A"; ACC_PSU_COUNT=0
    # v1.61.2：**多规格电源按「型号（容量）×N」分组**——原实现只取第一颗的型号/容量，
    #   实测一台机 8 颗里 6 颗 GWPST 3300W + 2 颗 Great 2000W，配置单只写「GWPST（3300W）｜个｜8」，
    #   混插被完全藏起来（客户会以为 8 颗同规格）。
    ACC_PSU_SPEC=""; ACC_PSU_SPEC_N=0
    if [ -n "$PSU_DETAILS" ]; then
        while IFS='|' read -r pdesc pmodel ppn psn pcap ppower; do
            [ -z "$pdesc" ] && continue
            ACC_PSU_COUNT=$((ACC_PSU_COUNT+1))
            [ "$ACC_PSU_MODEL" = "N/A" ] && [ "$pmodel" != "N/A" ] && [ -n "$pmodel" ] && ACC_PSU_MODEL="$pmodel"
            # v1.52.25：规格行要干净 —— 剥离「N/A（成因说明）」中的说明部分
            #   （成因说明只服务人工可读的明细表；JSON 同样剥离）。原判据 `$pcap != "N/A"`
            #   会让「N/A（该机 SMBIOS 无 Type 39 记录…）」被当作有效容量取走。
            _pcap_clean=$(printf '%s' "$pcap" | sed 's/^N\/A（.*）$/N\/A/')
            [ "$ACC_PSU_CAP" = "N/A" ] && [ "$_pcap_clean" != "N/A" ] && [ -n "$_pcap_clean" ] && ACC_PSU_CAP="$_pcap_clean"
        done < <(printf '%s\n' "$PSU_DETAILS")
    fi
    if [ -n "${PSU_DETAILS:-}" ]; then
        ACC_PSU_SPEC=$(printf '%s\n' "$PSU_DETAILS" | awk -F'|' '
            NF >= 4 {
                m = $2; c = (NF >= 5 ? $5 : "")
                # v1.62.39：空槽占位行（容量标「—（空槽）」）不参与规格聚合——数量已按在位计
                if (c ~ /空槽|风扇模块|SMBIOS 0 W 记录/) next
                gsub(/^[ \t]+|[ \t]+$/, "", m); gsub(/^[ \t]+|[ \t]+$/, "", c)
                # 容量列可能带成因说明（如「N/A（该机 SMBIOS 无 Type 39 记录…）」）→ 归成空
                if (c ~ /^N\/A/ || c == "—") c = ""
                if (m == "" || m == "N/A") {
                    # 型号缺失时用容量当标签（实测 DGX A100 的 Type 39 只有 3315W、无型号）
                    if (c == "") next
                    m = c; c = ""
                }
                k = m "\x1f" c
                if (!(k in n)) { order[++no] = k }
                n[k]++
            }
            END {
                for (i = 1; i <= no; i++) {
                    k = order[i]; split(k, p, "\x1f")
                    spec = p[1]
                    if (p[2] != "" && p[2] != "N/A") spec = spec "（" p[2] "）"
                    spec = spec "×" n[k]
                    printf "%s%s", (i > 1 ? " + " : ""), spec
                }
            }')
        [ -n "$ACC_PSU_SPEC" ] && ACC_PSU_SPEC_N=$(printf '%s' "$ACC_PSU_SPEC" | grep -o '×[0-9]*' | tr -d '×' | awk '{s+=$1} END{print s+0}')
    fi
    ACC_DISK_MODEL="N/A"
    if [ -n "${STORAGE_MODELS:-}" ]; then
        ACC_DISK_MODEL=$(echo "$STORAGE_MODELS" | tr ',' '\n' | head -1)
    fi
    # 存储规格：按「型号 + 类型 + 单盘额定容量」分组计数，渲染成
    #   <型号>（<类型> <单盘容量>）×<n>，多组用 " + " 连接
    # 目的：让配置单能看出「几块多大、什么接口」，而不是只有型号 + 总容量
    # 细节：① dspec 自带「额定」前缀（30_storage_gpu_extra.sh 生成），显示前剥掉，型号含该容量时括号内不重复
    #   ② RAID 卡伪盘（MR9xxx/PERC/MegaRAID…）与 16 进制伪"额定"不计入分组（非物理盘）
    #   ③ 分组数与 STORAGE_COUNT（块设备数）不一致时，数量列注明「其中物理盘 N」，避免看的人误判
    ACC_DISK_SPEC=""; ACC_DISK_GRP_N=""
    if [ -n "${DISK_DETAILS:-}" ]; then
        _dspec_out=$(printf '%s\n' "$DISK_DETAILS" | awk -F'|' '
            NF >= 4 {
                model = $4; type = $2; spec = $11; size = $3
                gsub(/^[ \t]+|[ \t]+$/, "", model)
                gsub(/^[ \t]+|[ \t]+$/, "", type)
                gsub(/^[ \t]+|[ \t]+$/, "", spec)
                gsub(/^[ \t]+|[ \t]+$/, "", size)
                sub(/^额定/, "", spec)
                if (model == "" || model == "N/A") model = "未知型号"
                if (spec == "" || spec == "N/A") spec = size
                if (type == "" || type == "N/A") type = ""
                if (type ~ /MegaRAID|MR[0-9][0-9][0-9]|PERC|Smart Array|Adaptec|RAID/) next
                if (spec ~ /^[0-9a-fA-F]{16,}$/) spec = ""
                d = type
                if (spec != "" && index(model, spec) == 0) d = (d == "" ? spec : d " " spec)
                key = model SUBSEP d
                if (!(key in cnt)) { order[++n] = key; mdl[key] = model; dsc[key] = d }
                cnt[key]++; total++
            }
            END {
                for (i = 1; i <= n; i++)
                    for (j = i + 1; j <= n; j++) {
                        a = order[i]; b = order[j]
                        if (cnt[b] > cnt[a] || (cnt[b] == cnt[a] && mdl[b] < mdl[a])) {
                            t = order[i]; order[i] = order[j]; order[j] = t
                        }
                    }
                out = ""
                for (i = 1; i <= n; i++) {
                    k = order[i]
                    s = mdl[k] (dsc[k] == "" ? "" : "（" dsc[k] "）") "×" cnt[k]
                    out = out (out == "" ? "" : " + ") s
                }
                print (total + 0) "|" out
            }')
        ACC_DISK_GRP_N="${_dspec_out%%|*}"
        ACC_DISK_SPEC="${_dspec_out#*|}"
    fi

    {
        echo "# HwScope 验收清单（Acceptance Checklist）"
        echo ""
        echo "## 硬件概览"      # v1.60.7：去掉「（配置单，自动生成自检测数据）」——交付文档不需要自述来源
        echo ""
        echo "| 项目 | 规格型号描述（含配置） | 单位 | 数量 |"
        echo "|------|------------------------|------|------|"
        echo "| 准系统 | ${MB_MANUFACTURER:-N/A} ${MB_PRODUCT:-N/A}（整机 SN: ${MB_SN:-N/A}，机箱 SN: ${CHASSIS_SN:-N/A}，BIOS: ${BIOS_VERSION:-N/A}） | 台 | 1 |"
        echo "| CPU | ${CPU_MODEL:-N/A}（${CPU_CORES:-0} 核/颗，${CPU_MAX_SPEED:-N/A}MHz） | 颗 | ${CPU_SOCKETS:-0} |"
        echo "| 内存 | ${MEM_VENDORS:+${MEM_VENDORS} }${MEM_TYPE:-DDR} ${ACC_MEM_DIMM:-N/A} ECC RDIMM（额定 ${MEM_NOM:-N/A}，实际 ${MEM_SPEED:-N/A}；合计 ${MEM_TOTAL:-N/A}） | 条 | ${MEM_POPULATED:-0} |"
        # GPU 显存类型（数据中心 HBM / 消费与专业 GDDR；未识别型号不标注，避免误导）
        ACC_GPU_MEMTYPE=""
        if [ "${GPU_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            if echo "$GPU_NAMES" | grep -qiE "B200|B300|H100|H200|H800|A100|A800|A30|A16|V100|P100|GH200|MI[0-9]"; then
                ACC_GPU_MEMTYPE="HBM"
            elif echo "$GPU_NAMES" | grep -qiE "GeForce|GTX|RTX|Quadro"; then
                ACC_GPU_MEMTYPE="GDDR"
            fi
        fi
        if [ "${GPU_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            # v1.62.39：数量列只写「驱动可用」，PCI 枚举数与未接管数放进描述——两者不同时最容易被读成矛盾
            _acc_gpu_note=""
            if [ "${GPU_PCI_N:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then
                # v1.62.44：硬件概览是客户向配置单——数量=驱动可用张数，**不再写「PCI 枚举 N 张 / M 张未接管」**
                #   这类核对结论（属判定内容，见验收项「GPU 数量完整」与报告 GPU 段「数量差异」）。
                _acc_gpu_note=""
            fi
            # v1.62.44：配置单的「数量」= **物理实装**（PCI 枚举数），不是驱动可用数——
            #   客户按配置单核对的是插了几张卡；「1 张未接管」属验收判定，见验收项「GPU 数量完整」。
            _acc_gpu_n=${GPU_COUNT}
            if [ "${GPU_PCI_N:-0}" -gt "${GPU_COUNT:-0}" ] 2>/dev/null; then _acc_gpu_n=${GPU_PCI_N}; fi
            echo "| GPU | ${GPU_NAMES:-N/A}（${GPU_MEM_SPEC:-N/A}${ACC_GPU_MEMTYPE:+ ${ACC_GPU_MEMTYPE}}${_acc_gpu_note}） | 张 | ${_acc_gpu_n} |"
        elif [ "${GPU_PCI_PRESENT:-0}" -gt 0 ] 2>/dev/null; then
            echo "| GPU | 检测到 ${GPU_PCI_PRESENT} 个 ${GPU_PCI_VENDOR:-} 加速卡（无对应管理工具，仅 PCI 存在性） | 张 | ${GPU_PCI_PRESENT} |"
        elif [ "${GPU_MODULE_STATE:-present}" = "unknown" ] 2>/dev/null; then
            # v1.53.42：**未识别到**就写未识别到——不写「无」（会读成"确认没装"），
            #   也不写"可能装有"（那是猜）。原因放括号里，需要的动作写清楚。
            echo "| GPU |  | — | — |"
        else
            echo "| GPU |  | — | — |"
        fi
        if [ "${ACC_NIC_IB_NONE:-0}" = "1" ] 2>/dev/null; then
            # v1.61.4：明显不是直连形态 → 直接写「无」，不再是"未判定（不推定）"这类口语化解释
            echo "| 网卡 | 无（本机网卡均为通用 PCIe 网卡） | 张 | 0 |"
        elif [ "${ACC_NIC_IB_INFERRED:-0}" = "1" ] 2>/dev/null; then
            # 配置单是「项目/型号/单位/数量」四列，依据文字塞进数量格会让读者把 ≥x8、16GT/s、GPU 数（8）
            # 都当成卡数（实测被指出「别人还以为 17 张卡」）。依据一律挪到表下脚注。
            # 概览里两行都写「网卡」，对应关系（v1.67.63）：
            #   第 1 行 = 计算网卡（ACC_NIC_IB*，GPU 物理直连的 RDMA 网卡）
            #   第 2 行 = 通用网卡（ACC_NIC_ETH*，管理/业务/板载网口）
            echo "| 网卡 | ${ACC_NIC_IB:-N/A}（GPU 直连） | 张 | ${ACC_NIC_IB_COUNT}（共 ${ACC_NIC_IB_PORT} 口） |"
        elif [ "${ACC_NIC_IB_UNKNOWN:-0}" = "1" ] 2>/dev/null; then
            # v1.59.1：topo 存在但无 NIC 列 → 计算网卡不可判定。宁可写 N/A + 原因，
            #   也不按接口名回退充数（同型号两台机会因此给出 9 张/12 口 vs 8 张/8 口两种结论）。
            # 口径：计算网卡 = GPU 直连网卡；本次采集拿不到 GPU↔网卡拓扑 → 不做推定（也不暗示硬件故障）
            # v1.61.4：措辞去口语化——只陈述事实（拓扑信息是否取得），不写「不推定」这类自我说明
            if [ "${GPU_TOPO_STATE:-none}" = "none" ]; then
                echo "| 网卡 | 待确认（本次未采集到 GPU 拓扑输出） | 张 | — |"
            else
                echo "| 网卡 | 待确认（GPU 拓扑输出未含网卡列，无法判定直连关系） | 张 | — |"
            fi
        elif [ "${ACC_NIC_IB_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            # v1.48.85：计算网卡改按 GPU 直连归类后，不能再标 "（IB …）"——直连与协议模式无关。
            # v1.49.8：单位由「口」改「张」——按物理卡计数（同卡多口只算一张），
            #   与配置单的「张」对得上；口数放括号内保留，因为线缆/端口数同样有意义。
            _ibd=$(_dist_str ib)
            echo "| 网卡 | ${ACC_NIC_IB:-N/A}（GPU 直连） | 张 | ${ACC_NIC_IB_COUNT}（${_ibd:-${ACC_NIC_IB_PORT} 口}，共 ${ACC_NIC_IB_PORT} 口） |"
        fi
        if [ "${ACC_NIC_DPU_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            _dpud=$(_dist_str dpu)
            echo "| DPU | ${ACC_NIC_DPU:-N/A} | 张 | ${ACC_NIC_DPU_COUNT}（${_dpud:-${ACC_NIC_DPU_PORT} 口}，共 ${ACC_NIC_DPU_PORT} 口） |"
        fi
        if [ "${ACC_NIC_ETH_COUNT:-0}" -gt 0 ] 2>/dev/null; then
            _ethd=$(_dist_str eth)
            echo "| 网卡 | ${ACC_NIC_ETH:-N/A} | 张 | ${ACC_NIC_ETH_COUNT}（${_ethd:-${ACC_NIC_ETH_PORT} 口}，共 ${ACC_NIC_ETH_PORT} 口） |"
        [ "${RAID_HW_COUNT:-0}" -gt 0 ] 2>/dev/null \
            && echo "| RAID | ${RAID_HW_MODEL:-RAID 控制器}（详见「RAID 控制器」段） | 张 | ${RAID_HW_COUNT} |"
        [ -n "${HBA_PCI_PRESENT:-}" ] 2>/dev/null \
            && echo "| HBA | $(printf '%s' "${HBA_PCI_PRESENT}" | sed 's/^[^ ]* //; s/^[A-Za-z ]*\[[0-9a-f]*\]: //; s/\[[0-9a-f:]*\]//g')（详见「HBA」段） | 张 | 1 |"
        if [ "${STORAGE_COUNT:-0}" -eq 0 ] 2>/dev/null && [ "${_stor_rows:-0}" -gt 0 ] 2>/dev/null; then
            # v1.61.0：项目名「存储」→「硬盘（内置）」；USB/虚拟盘不并入
            # v1.61.1：配置单只说明「无内置硬盘」，不列外置盘清单——
            #   设备名/容量/接口属于存储段「外置/USB 介质」那一行，塞进配置单又长又重复。
            if [ -n "${USB_LIST:-}" ] || [ "${VIRT_DEV:-0}" -gt 0 ] 2>/dev/null; then
                echo "| 硬盘 |  | 块 | 0 |"
            else
                echo "| 硬盘 |  | 块 | 0 |"
            fi
        else
            if [ -n "${ACC_DISK_SPEC:-}" ]; then
                _cntcell="${STORAGE_COUNT:-0}"
                if [ -n "${ACC_DISK_GRP_N:-}" ] && [ "${ACC_DISK_GRP_N}" != "${STORAGE_COUNT:-0}" ]; then
                    _cntcell="${STORAGE_COUNT:-0}（其中物理盘 ${ACC_DISK_GRP_N}）"
                fi
                echo "| 硬盘 | ${ACC_DISK_SPEC}（共 ${STORAGE_TOTAL:-0}） | 块 | ${_cntcell} |"
            else
                echo "| 硬盘 | ${ACC_DISK_MODEL:-N/A}（${STORAGE_TOTAL:-0}） | 块 | ${STORAGE_COUNT:-0} |"
            fi
        fi
        fi

        # v1.52.17：区分「平台无本地数据盘」与「采集失败」。实测一台 ASUS B300 本机只有
        #   USB 安装盘（sda 476.9G）+ 4 个 0B 虚拟盘 → STORAGE_COUNT=0，原渲染 `N/A（0 GiB）`
        #   让读者以为「没采到数据」；实际是「该机未配本地数据盘」（GPU 服务器常走网络存储）。
        #   判据：block_devices_all 有非注释数据行 → 采集本身成功。
        _stor_rows=$([ -f "${block_devices_all:-}" ] && grep -vcE '^#|^$' "${block_devices_all}" 2>/dev/null || echo 0)
        # v1.62.39：数量按「实际在位」计（空槽占位记录不算电源），三个分支统一
        _acc_psu_inplace=${ACC_PSU_COUNT:-0}
        # v1.62.43：明细表已剔除 0 W 记录，ACC_PSU_COUNT 就是在位电源数，不再二次相减（否则 6-2 得 4）
        # v1.62.44：硬件概览是客户向配置单，只放「型号 + 数量」；0 W 记录说明属内部对账口径，
        #   已写在报告正文「电源」段的平台限制注里，不再进本表。
        _psu_ph_note=""
        # v1.61.2：多规格时列全（型号（容量）×N），单规格保持原来的简洁写法
        _psu_specs=$(printf '%s' "${ACC_PSU_SPEC:-}" | grep -o '×[0-9]*' | wc -l)
        if [ "${_psu_specs:-0}" -ge 2 ] 2>/dev/null; then
            # v1.62.39：数量按「实际在位」计——空槽占位记录（0 W）不算电源，数量改为 在位颗数
            _acc_psu_inplace=${ACC_PSU_COUNT:-0}
            # v1.62.43：明细表已剔除 0 W 记录，ACC_PSU_COUNT 就是在位电源数，不再二次相减（否则 6-2 得 4）
            echo "| 电源 | ${ACC_PSU_SPEC}${_psu_ph_note} | 个 | ${_acc_psu_inplace} |"
        elif [ -n "${ACC_PSU_SPEC:-}" ]; then
            # 单一规格：去掉尾部「×N」（数量列已有颗数），型号缺失时也不会出现「N/A（3315W）」这种写法
            echo "| 电源 | $(printf '%s' "${ACC_PSU_SPEC}" | sed 's/×[0-9][0-9]*$//')${_psu_ph_note} | 个 | ${_acc_psu_inplace} |"
        else
            echo "| 电源 | ${ACC_PSU_MODEL:-N/A}（${ACC_PSU_CAP:-N/A}）${_psu_ph_note} | 个 | ${_acc_psu_inplace} |"
        fi
        # v1.54.12：风扇补进概览——原来只在正文有，配置单/交接单上看不到。
        #   （阵列不进概览：硬件概览只列硬件部件，阵列属 RAID 段，有阵列卡时在 RAID 控制器段呈现。）
        if [ "${FAN_DATA_OK:-0}" -eq 1 ] 2>/dev/null; then
            echo "| 风扇 | ${FAN_COUNT_BREAKDOWN:-${FAN_COUNT:-0}} | 个 | ${FAN_COUNT:-0} |"
        fi
        # v1.54.27：① 无 BMC 的平台不显示本行（原先恒写 `BMC（固件 N/A）` 属噪音）
        #   ② 有 BMC 时补管理地址——交接单上登记管理口比"固件版本"更常用
        if [ "${BMC_PRESENT:-0}" = "1" ] 2>/dev/null || [ -n "${BMC_FW:-}" ]; then
            _sm_val="BMC（固件 ${BMC_FW:-N/A}"
            # v1.54.30：管理地址带来源（DHCP / 静态）——换网/换机是否需改回固定 IP 取决于此
            if [ -n "${BMC_IP:-}" ] && [ "${BMC_IP}" != "0.0.0.0" ]; then
                _sm_val="${_sm_val} · 管理地址 ${BMC_IP}"
                [ -n "${BMC_IP_SRC:-}" ] && _sm_val="${_sm_val}（${BMC_IP_SRC}）"
            elif [ "${BMC_IP:-}" = "0.0.0.0" ]; then
                # v1.54.30：地址全 0 表示管理口未配置，直接写 0.0.0.0 会被当成有效地址
                _sm_val="${_sm_val} · 管理地址未配置"
            fi
            _sm_val="${_sm_val}）"
            # v1.61.0：按用户口径**去掉「系统管理」行**——采购配置单不含 BMC（属主板集成），
            #   BMC 固件与管理地址仍在报告「BMC」段与验收「OS-BMC 口径一致」项里可查。
            : "${_sm_val}"
        fi
        # v1.60.7：电源计数两处口径不一致时如实说明——实测一台 B300：PSU FRU 列 PSU0..PSU10（11 颗），
        #   而 SMBIOS Type 39 只记 10 条、电源风扇 10 组；配置单按 FRU 报 11、验收项按 SMBIOS 报 10，
        #   读者会觉得前后矛盾。这里不选边，摆出三个来源并建议现场核对。
        # v1.61.2：多规格电源 → 表下说明混插事实与冗余条件（不判 WARN：混插本身不是故障）
        _psu_kinds=$(printf '%s' "${ACC_PSU_SPEC:-}" | grep -o '×[0-9]*' | wc -l)
        if [ "${_psu_kinds:-0}" -ge 2 ] 2>/dev/null; then
            echo ""
            _psu_pwr=$(printf '%s\n' "${PSU_DETAILS:-}" | awk -F'|' 'NF>=6 {p=$6; gsub(/[ \t]/,"",p); if (p!="" && p!="—" && p!="N/A") c++} END{print c+0}' 2>/dev/null)
            # v1.61.3：**两种规格不是"混插"，而是按供电域分开设计**（用户口径：主板供电与模组供电分开）。
            #   实测 P9000G7：6 颗 3300W 挂模组基板（BMC 侧 B_PSU0..5，B_PSU_Redundant ok），
            #   2 颗 2000W 供主板（PS6/PS7，有输入/输出功率读数）。措辞不得再写"混插/按较低规格计 N+N"。
            _bb=$(grep -cE '^B_PSU[0-9]+_Status' "${ipmi_sdr:-}" 2>/dev/null)
            _hs=$(grep -cE '^PS[0-9]+_Status' "${ipmi_sdr:-}" 2>/dev/null)
            _bb=${_bb:-0}; _hs=${_hs:-0}
            if [ "${_bb:-0}" -gt 0 ] 2>/dev/null; then
                echo "> 注：电源含 ${_psu_kinds} 种规格，**按供电域分列**（平台设计，非混插）——模组侧 ${_bb} 颗（BMC 传感器 B_PSU*，状态见「电源」段）＋主板侧 ${_hs:-0} 颗（PS*）。${_psu_pwr:+本机 BMC 仅对主板侧 ${_psu_pwr} 颗提供功耗读数，模组侧由基板 BMC 管理。}"
            else
                echo "> 注：电源含 ${_psu_kinds} 种规格——${ACC_PSU_SPEC}；不同规格对应不同供电域/槽位分组（平台设计），各自的在位与状态见「电源」段传感器明细。${_psu_pwr:+当前 ${_psu_pwr} 颗有功耗读数。}"
            fi
        fi
        # v1.62.44：这段「三来源不一致 / 建议现场核对」属内部对账，已移出客户向硬件概览；
        #   口径差异写在报告正文「电源」段与验收「电源状态」项里。

        # v1.60.6：配置单表下的脚注——推断依据放这里，不进表格数量列
        if [ "${ACC_NIC_IB_INFERRED:-0}" = "1" ] 2>/dev/null; then
            echo ""
            echo "> 注：计算网卡按 GPU 直连归类；本次采集未包含 GPU↔网卡拓扑信息，数量按设备配置推定，端口明细可供核对。"
        fi
        echo ""
        echo "## 验收信息"
        echo ""
        # v1.48.41：验收口径声明——平台形态 + 适用项计数（固有 N/A 折叠后客户一眼看懂按什么口径验收）
        _na_n=$(printf '%s' "$NA_INHERENT" | tr -cd '|' | wc -c)
        _na_p=$(printf '%s' "$NA_PENDING" | tr -cd '|' | wc -c)
        # v1.54.27：三条信息改两列表格（原先 bullet 长短不齐、冒号不对齐）
        echo "| 项 | 内容 |"
        echo "|----|------|"
        # v1.54.47：原「验收口径」一行塞了四层信息（形态 + 形态判定依据 + 固有N/A 计数 + 判定项数），
        #   三层括号嵌套且"判定依据不足"放错位置。拆成四行各司其职：
        #     ① 平台形态（含判定依据，依据不足时才追加）
        #     ② 验收范围（判定项数 + 是否含条件项）
        #     ③ N/A 说明（**两类 N/A 一并给出**——原先只报固有 N/A，而表尾又列着待启用 N/A，像两套账）
        #     ④ 判定规则（客户/监理要能自己算出结论）
        _na_inc=$(printf '%s' "$NA_INHERENT" | sed 's/|$//; s/|/、/g')
        _na_pend=$(printf '%s' "$NA_PENDING" | sed 's/|$//; s/|/、/g')
        echo "| 平台形态 | ${MACHINE_CLASS_LABEL:-N/A} |"
        echo "| 验收范围 | 逐项判定 ${n} 项（含仅在检出时才出现的条件项） |"
        _na_line="${_na_n:-0} 项平台固有 N/A（不计入数据不足）"
        if [ "${_na_p:-0}" -gt 0 ] 2>/dev/null; then
            _na_line="${_na_line}；${_na_p} 项待启用/待配置 N/A（${_na_pend}，同样不计入数据不足）"
        fi
        echo "| N/A 说明 | ${_na_line} |"
        echo "| 判定规则 | 有「失败」判不合格；有「警告」无「失败」判有条件通过；无数据项 ≥4 判数据不足；否则合格（「提示」= 已确认非故障的事件，不影响结论） |"
        echo "| 生成时间 | $(date '+%Y-%m-%d %H:%M:%S') |"
        # v1.54.52：拆成两行——两列版本号并排时列宽参差，且"采集版本/报告版本"作为行名过长
        echo "| 采集版本 | ${VERSION:-unknown} |"
        echo "| 报告版本 | ${REPORT_VERSION:-unknown} |"
        echo ""
        echo "## 验收项目"
        echo ""
        echo "| # | 检查项 | 结果 | 说明 |"
        echo "|---|--------|------|------|"
        # v1.54.27：按 rank（章节顺序）稳定排序后连续重排序号
        printf '%s' "$rows" | grep -v '^$' | sort -t'|' -k1,1n -k2,2n \
            | awk -F'|' '{ printf "| %d | %s | %s | %s |\n", NR, $3, $4, $5 } '
        if [ -n "$NA_INHERENT" ]; then
            echo ""
            echo "> 本平台固有/宽容 N/A（不计入数据不足，共 ${_na_n:-0} 项）：$(printf '%s' "$NA_INHERENT" | sed 's/|$//; s/|/、/g')"
        fi
        if [ "${_na_p:-0}" -gt 0 ] 2>/dev/null; then
            echo ""
            echo "> 本机待启用/待配置 N/A（**不计入平台固有**——这些项本机具备条件，只是开关未开或基线未录，共 ${_na_p} 项）：$(printf '%s' "$NA_PENDING" | sed 's/|$//; s/|/、/g')"
        fi
        echo ""
        echo "## 结论"
        echo ""
        echo "| 项 | 数值 |"
        echo "|----|------|"
        echo "| 通过 | ${pass} |"
        echo "| 警告 | ${warn} |"
        echo "| 失败 | ${fail} |"
        [ "${info:-0}" -gt 0 ] 2>/dev/null && echo "| 提示（非故障） | ${info} |"
        echo "| 无数据 | ${na} |"
        echo "| **判定** | **${verdict}** |"
        echo ""
        echo "---"
        echo "*由 HwScope ${REPORT_VERSION:-unknown} 生成（--acceptance 模式）*"
    } > "$f"
    echo -e "${GREEN}[REPORT] 验收清单: ${f}${NC}"
    echo -e "${GREEN}[REPORT] 判定: ${verdict}${NC}"
    # 验收清单 HTML（同 md2html.awk 转换，交付交接单展示用）
    awk -f "${SCRIPT_DIR}/report/lib/md2html.awk" "$f" > "${OUT}/hwscope_acceptance.html" 2>/dev/null && \
        echo -e "${GREEN}[REPORT] 验收清单 HTML: ${OUT}/hwscope_acceptance.html${NC}"
}
