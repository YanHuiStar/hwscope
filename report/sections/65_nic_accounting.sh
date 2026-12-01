#!/bin/bash
# =============================================================================
# HwScope - 网卡归类统计（计算网卡 / DPU / 其它网卡，按「张」与「口」双口径）
#   v1.54.32：从 gen_acceptance.sh 抽出——原来这段统计只服务验收清单「硬件概览」，
#   报告「网络」段想显示「计算网卡 张/口」时只能重复实现一遍，同一台机会得出
#   「9 张」与「0 张」两个答案（实测 B300：概览 9 张，网络段按 topo 标记算出 0）。
#   现在一处计算、三端共用（验收概览 / 报告网络段 / JSON 如需）。
#   依赖：60_nic_fan_temp.sh 的 NIC_DETAILS、GPU_TOPO_AVAIL（source 顺序即保证）
# =============================================================================
ACC_NIC_IB="N/A"; ACC_NIC_IB_COUNT=0; ACC_NIC_IB_PORT=0; ACC_NIC_ETH="N/A"; ACC_NIC_ETH_COUNT=0; ACC_NIC_ETH_PORT=0
ACC_NIC_DPU="N/A"; ACC_NIC_DPU_COUNT=0; ACC_NIC_DPU_PORT=0
# v1.49.15：按「卡」记录口数分布——配置单要能看出"每张卡几口"（用户要求）。
#   口数取 nport 的分母（形如 1/2 → 2 口）；分布串如 "1口×8" / "2口×1+4口×1"。
declare -A _ib_dist _eth_dist _dpu_dist _ib_model_ports _eth_model_ports
_card_ports() { printf '%s' "${1:-1/1}" | awk -F/ '{p=$2+0; print (p>0)?p:1}'; }
_dist_add() {   # $1=分布串引用名 $2=口数  → 递增计数（用全局数组避免 nameref 兼容问题）
    local _n=$2
    case "$1" in
        ib)  _ib_dist[$_n]=$(( ${_ib_dist[$_n]:-0} + 1 )) ;;
        dpu) _dpu_dist[$_n]=$(( ${_dpu_dist[$_n]:-0} + 1 )) ;;
        *)   _eth_dist[$_n]=$(( ${_eth_dist[$_n]:-0} + 1 )) ;;
    esac
}
_port_name() {   # v1.49.17：口数用行业叫法（Intel/NVIDIA 官方 Single/Dual/Quad-Port）
    case "$1" in
        1) printf '单口' ;; 2) printf '双口' ;; 3) printf '三口' ;;
        4) printf '四口' ;; 8) printf '八口' ;; *) printf '%s 口' "$1" ;;
    esac
}
_dist_str() {   # $1=ib|dpu|eth → "1口×8" / "2口×1+4口×1"（口数升序）
    local _k _out=""
    case "$1" in
        ib)  for _k in $(printf '%s\n' "${!_ib_dist[@]}" | sort -n); do _out="${_out}${_out:+ + }$(_port_name "$_k")×${_ib_dist[$_k]}"; done ;;
        dpu) for _k in $(printf '%s\n' "${!_dpu_dist[@]}" | sort -n); do _out="${_out}${_out:+ + }$(_port_name "$_k")×${_dpu_dist[$_k]}"; done ;;
        *)   for _k in $(printf '%s\n' "${!_eth_dist[@]}" | sort -n); do _out="${_out}${_out:+ + }$(_port_name "$_k")×${_eth_dist[$_k]}"; done ;;
    esac
    printf '%s' "$_out"
}
# 注：型号的口数后缀由 sections/60_nic_fan_temp.sh 统一拼接（一处生效三端），
#   此处直接用 $_nm，勿再加一次（曾导致「（2 口）（2 口）」重复）。
# v1.49.8：数量单位由「口」改「张」——nport 列形如 `1/2`（该卡第 1 口 / 共 2 口），
#   只数「第 1 口」的行，每行 = 1 张物理卡。旧实现每端口 +1，导致「双口卡 ×2 + 板载 ×1」
#   被写成「5 口」，与配置单的「张」对不上（实测 DGX A100：5 口实为 3 张卡）。
#   nport 为空（老采集/无该字段）时按单口卡处理，保持向后兼容。
#   另累计 *口数* 供硬件概览显示「N 张（M 口）」。
_nic_is_card_head() { case "${1:-1/1}" in 1/*|"") return 0 ;; *) return 1 ;; esac; }
# v1.59.1：计算网卡归类**不可判定**的两种情形，都不许回退到接口名猜：
#   ① topo 存在但无 NIC 列（no_nic）——NVML 没给 GPU↔NIC 亲和
#   ② **NVIDIA 平台但 topo 文件缺失/为空**（none + GPU_PLATFORM=nvidia）——NVIDIA 一定有
#      `nvidia-smi topo -m`，缺了就是采集失败，此时按接口名回退会把不在 GPU 域的 IB 口算成计算网卡
#      （实测两台同型号 P9000G7 因此得出 9 张/12 口 vs 8 张/8 口）。AMD/昇腾确实没有该工具，仍回退。
ACC_NIC_IB_UNKNOWN=0
case "${GPU_TOPO_STATE:-none}" in
    no_nic) ACC_NIC_IB_UNKNOWN=1 ;;
    none)   [ "${GPU_PLATFORM:-none}" = "nvidia" ] && ACC_NIC_IB_UNKNOWN=1 ;;
esac

# v1.60.5：**推断必须在归类之前决定**，不能归类完再补数——
#   旧实现事后把 8 张 CX-8 记成「计算网卡」，可前面主循环已把同样 8 张算进「其它网卡」，
#   于是硬件概览出现 8 张（计算）+ 9 张（其它网卡）= 17 张卡的假象（用户实测指出）。
#   现在先判定哪些端口算计算网卡（写进 INFER_NIC 数组），再让主循环正常归类，只归一次。
declare -A INFER_NIC=()
ACC_NIC_IB_INFERRED=0; ACC_NIC_IB_NONE=0
if [ "${ACC_NIC_IB_UNKNOWN:-0}" = "1" ] && [ "${GPU_COUNT:-0}" -gt 0 ] 2>/dev/null && [ -n "$NIC_DETAILS" ]; then
    _inf_cards=0
    while IFS='|' read -r _innic _inbdf _inmac _insn _inpn _infw _inpcie _inpsid _ingd _inchip _inport _inlink _inloc; do
        [ -z "$_innic" ] && continue
        # 只认 Mellanox **高速**计算卡（ConnectX-6/7/8、BlueField）：
        #   ① 型号串明确写了 ConnectX-6/7/8 或 BlueField → 纳入
        #   ② 明确是 ConnectX-1..5（如 MCX556A [ConnectX-5]）→ 排除（它们在 A100 机上做管理口，
        #      若因"放宽"被算进候选，8 GPU + 6 CX-6 + 2 CX-5 会正好凑成 8 张而推断出错）
        #   ③ 两者都判不出（老采集无 lspci 芯片、型号无 ConnectX 字样）时，用「芯片 MTxxxx 或型号含
        #      MLX/MCX/MT」作保守纳入——否则会把"没数据"当成"没有卡"而误判为「无」。
        _imn=$(printf '%s' "${_inpn:-}" | tr 'A-Z' 'a-z')
        case "$_imn" in
            *connectx-6*|*connectx-7*|*connectx-8*|*bluefield*) : ;;
            *connectx-1*|*connectx-2*|*connectx-3*|*connectx-4*|*connectx-5*) continue ;;
            *) case "${_inchip:-}" in
                   MT[0-9]*) : ;;
                   *) case "$_imn" in *mlx*|*mcx*|*mt[0-9]*) : ;; *) continue ;; esac ;;
               esac ;;
        esac
        _iw=$(printf '%s' "${_inpcie:-}" | sed -n 's|.*/x\([0-9][0-9]*\).*|\1|p')
        _is=$(printf '%s' "${_inpcie:-}" | sed -n 's|^\([0-9][0-9.]*\)GT/s.*|\1|p')
        [ -n "$_iw" ] && [ "$_iw" -ge 8 ] 2>/dev/null || continue             # 宽度 ≥ x8
        [ -n "$_is" ] && [ "${_is%%.*}" -ge 16 ] 2>/dev/null || continue     # 速率 ≥ 16GT/s
        INFER_NIC["$_innic"]=1
        _nic_is_card_head "$_inport" && _inf_cards=$((_inf_cards + 1))
    done < <(printf '%s\n' "$NIC_DETAILS")
    if [ "$_inf_cards" -gt 0 ] 2>/dev/null && [ "$_inf_cards" -eq "${GPU_COUNT:-0}" ] 2>/dev/null; then
        ACC_NIC_IB_INFERRED=1
        ACC_NIC_IB_UNKNOWN=0        # 已可推断 → 不再走「未判定」文案
    else
        # v1.61.4：**不成组就直接说"没有"**——原来一律写"未判定（未获取 GPU↔网卡拓扑，不推定）"，
        #   既口语化又对客户没信息量（实测 Supermicro B200 8 卡机只有 1 张 CX-7 四口，
        #   明显不是 1:1 直连形态，客户看到"无法判定"反而要追问）。
        #   判据（仍然只用证据）：高速计算卡型张数 < GPU 张数的一半（含 0）→ 判「无 GPU 直连网卡」；
        #   介于一半与 GPU 数之间（可能是部分直连/配置不全）→ 保留「未判定」。
        if [ "${_inf_cards:-0}" -eq 0 ] 2>/dev/null || [ $(( _inf_cards * 2 )) -lt "${GPU_COUNT:-0}" ] 2>/dev/null; then
            ACC_NIC_IB_NONE=1
            ACC_NIC_IB_UNKNOWN=0
            ACC_NIC_IB_COUNT=0
            ACC_NIC_IB_PORT=0
        fi
        INFER_NIC=()
    fi
fi

if [ -n "$NIC_DETAILS" ]; then
    # v1.62.0：计算网卡/DPU 型号**多型号拼接**——原实现只取第一张卡的型号
    #   （`[ "$ACC_NIC_IB" = "N/A" ] && ACC_NIC_IB="$_nm"`），混装机器会丢掉后续型号：
    #   实测 12 台 Dell XE9680 里 10 台是「CX-7 单口 ×8 + CX-7 双口 ×1 + CX-6 Dx 双口 ×1」，
    #   配置单只写 MCX75310AAS-NEAT，双口 CX-7（MCX755106AS-HEAT）与 CX-6 Dx（MCX623106AN-CDAT）
    #   在型号列完全看不到，而数量列又写「10（单口×8 + 双口×2）」——型号与数量自相矛盾。
    #   去重口径同「其它网卡」（v1.49.17）：按基础型号比对，避免「A（双口） A（双口）」重复。
    _model_add() {   # $1=当前拼接串 $2=新型号
        local _cur="$1" _new="$2" _nb
        [ -z "$_new" ] && { printf '%s' "$_cur"; return; }
        [ "$_cur" = "N/A" ] || [ -z "$_cur" ] && { printf '%s' "$_new"; return; }
        _nb="${_new%%（*}"
        if printf '%s' "$_cur" | grep -qF "$_nb"; then printf '%s' "$_cur"; else printf '%s + %s' "$_cur" "$_new"; fi
    }
    _ib_add_model()  { ACC_NIC_IB=$(_model_add "${ACC_NIC_IB:-N/A}" "$1"); }
    _dpu_add_model() { ACC_NIC_DPU=$(_model_add "${ACC_NIC_DPU:-N/A}" "$1"); }
    while IFS='|' read -r nnic nnbdf nmac nsn npn nfw npcie npsid ngd nchip nport nlink nloc; do
        [ -z "$nnic" ] && continue
        # v1.48.85：归类判据改为「物理直连」而非「接口名」——
        #   ① DPU（BlueField 系列）优先判定：它可能同时 GPU 直连（实测 BlueField-3 挂在 GPU 下游），
        #      先判 DPU 才不会在两个桶里各统计一次
        #   ② 标记为 GPU直连（nvidia-smi topo PIX = 与 GPU 同 PCIe switch）→ 计算网卡
        #   ③ 其余 → 其它网卡
        # 旧实现按接口名 ^ib 归类（= 当前跑 IB 模式），判的是**可配置的模式**而非物理直连：
        #   实测 B200-sample-c 上 18 口真 GPU 直连网卡全跑 ETH 模式而被划入「以太」，
        #   唯一跑 IB 的 CX-7（PCIe 仅 x2、物理位置 M2_1、不在 GPU 域）反被当成计算网卡。
        #   v1.43.10 当时按 ConnectX|MCX 前缀归类失效，改为接口名是"打补丁"；本次从物理属性重新定义。
        # v1.49.15：型号清理必须**保护口数后缀**——原 `s/ for 10GBASE-T.*//` 贪婪，
        #   会把 60 段拼上的「（2 口）」一起吃成 `X710`（实测 X710 双口卡在概览里丢了口数）。
        #   做法：先摘出后缀 → 再清理冗长前缀/rev → 最后拼回。
        # v1.49.17 修复：后缀保护原先只认「（N 口）」数字形式，改用**通用**的
        #   参数展开——口数叫法改成「双口/四口」后原正则失配，_nm_suf 会取到整个型号串，
        #   而 _nm_raw 也没剥掉后缀 → 最终拼接成「A（双口）A（双口）」（实测到的重复）。
        #   参数展开不依赖具体文案，今后改叫法也不会再踩。
        _nm_raw="${npn:-N/A}"
        _nm_suf=""
        case "$_nm_raw" in
            *（*口）) _nm_suf="（${_nm_raw##*（}"
                      _nm_raw="${_nm_raw%（*}"        # 删掉「（双口）」这类后缀（%）* 匹配最后一个「（」起） ;;
        esac
        _nm=$(echo "$_nm_raw" | sed 's/Intel Corporation Ethernet Controller //; s/ for 10GBASE-T.*//; s/ (rev [0-9]*)//')
        _nm="${_nm}${_nm_suf}"
        if echo "${npn:-}" | grep -qiE "BlueField"; then
            ACC_NIC_DPU_PORT=$((ACC_NIC_DPU_PORT+1))
            if _nic_is_card_head "$nport"; then
                ACC_NIC_DPU_COUNT=$((ACC_NIC_DPU_COUNT+1))
                _cp=$(_card_ports "$nport"); _dist_add dpu "$_cp"
                _dpu_add_model "$_nm"
            fi
        elif { [ "${ngd:-}" = "GPU直连" ] || [ "${INFER_NIC[$nnic]:-0}" = "1" ]; } && echo "${npn:-}" | grep -qE "ConnectX-[678]|BlueField|MLX|MCX"; then
            # v1.48.86：GPU直连 之外再加「卡型」过滤——PXB 级距离会把同 PCIe 域的
            #   非计算卡一并纳入（实测 A100 机上 MCX556A-ECAT（CX-5）也是 PXB），
            #   只认高速计算卡（ConnectX-6/7/8、BlueField）才算计算网卡。
            ACC_NIC_IB_PORT=$((ACC_NIC_IB_PORT+1))
            if _nic_is_card_head "$nport"; then
                ACC_NIC_IB_COUNT=$((ACC_NIC_IB_COUNT+1))
                _cp=$(_card_ports "$nport"); _dist_add ib "$_cp"
                _ib_add_model "$_nm"
            fi
        elif [ "${GPU_TOPO_STATE:-none}" = "none" ] && [ "${GPU_PLATFORM:-none}" != "nvidia" ] && echo "$nnic" | grep -qE "^ib"; then
            # v1.48.86 回退分支：**无 topo 数据时**按接口名判（IB 模式口 = 计算网卡，同旧实现）。
            #   必须保留这条——AMD/昇腾平台没有 nvidia-smi topo，GPU_DIRECT_NIC 恒为空，
            #   若不回退会把这类平台的计算网卡整批丢进「其它网卡」：
            #   实测 AMD MI300X（AMD-sample-a）8 口 CX-7 400G 计算网卡因此全部消失。
            #   与「GPU直连」判据的分工是：有 topo → 用物理直连（准确）；无 topo → 用协议口兜底（可用）。
            ACC_NIC_IB_PORT=$((ACC_NIC_IB_PORT+1))
            if _nic_is_card_head "$nport"; then
                ACC_NIC_IB_COUNT=$((ACC_NIC_IB_COUNT+1))
                _cp=$(_card_ports "$nport"); _dist_add ib "$_cp"
                _ib_add_model "$_nm"
            fi
        else
            ACC_NIC_ETH_PORT=$((ACC_NIC_ETH_PORT+1))
            if _nic_is_card_head "$nport"; then
                ACC_NIC_ETH_COUNT=$((ACC_NIC_ETH_COUNT+1))
                _cp=$(_card_ports "$nport"); _dist_add eth "$_cp"
                _mm="$_nm"
                # v1.49.17：去重按**基础型号**（去掉口数后缀）比对——原整串比对在型号
                #   带上「（双口）」这类后缀后失效，同一型号被拼接两次（实测 "A A + B B"）。
                _mbase="${_nm%%（*}"
                if [ "$ACC_NIC_ETH" = "N/A" ]; then
                    ACC_NIC_ETH="$_mm"
                elif ! printf '%s' "$ACC_NIC_ETH" | grep -qF "$_mbase"; then
                    ACC_NIC_ETH="${ACC_NIC_ETH} + ${_mm}"
                fi
            fi
        fi
    done < <(printf '%s\n' "$NIC_DETAILS")
fi

# v1.61.4：**topo 权威且判定无直连网卡**时同样明确写「无」——
#   原实现这种情况下整行不渲染，读者看不出"没有"还是"没采到"（实测 8 GPU + 通用网卡的机会命中）。
if [ "${GPU_TOPO_STATE:-none}" = "ok" ] && [ "${ACC_NIC_IB_COUNT:-0}" -eq 0 ] 2>/dev/null \
   && [ "${GPU_COUNT:-0}" -gt 0 ] 2>/dev/null; then
    ACC_NIC_IB_NONE=1
fi

