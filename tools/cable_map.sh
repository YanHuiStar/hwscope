#!/bin/bash
# shellcheck disable=SC2010  # /sys/class 接口名无空格，ls|grep 过滤安全
# =============================================================================
#EN: cable_map.sh — discover the physical cable wiring (which port links to which)
#EN:
#EN: Builds a port-level wiring table without unplugging anything:
#EN:   1. PCI BDF <-> mlx5 device mapping, taken from sysfs (authoritative)
#EN:   2. Cable pairing: two ports whose module EEPROM serial numbers match are the
#EN:      two ends of the same physical cable
#EN:   3. Output: physical connection table (source port -> peer port)
#EN:
#EN: Usage:
#EN:   sudo bash tools/cable_map.sh         # scan and print the wiring table
#EN:   bash tools/cable_map.sh -h [zh]      # this help
#EN:
#EN: Notes:
#EN:   - Requires root (reads module EEPROM via mlxlink).
#EN:   - Passive DAC cables usually expose no serial, so they cannot be paired this way;
#EN:     for those, fall back to physically tracing or swapping one cable at a time.
#EN:   - Pairs with the HwScope report's NIC table (physical slot + GPU-direct columns).
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#
# cable_map.sh — 线缆拓扑图（自动发现物理连线关系，不用拔线）
#
# 生成端口级物理连线表：
#   1. PCI BDF ↔ mlx5 设备映射（sysfs 权威）
#   2. 线缆配对：两端光模块 EEPROM serial 相同 = 同一根线
#   3. 输出物理连线表（源端口 → 对端端口）
#
# 用法:
#   sudo bash tools/cable_map.sh           # 扫描并打印连线表
#   bash tools/cable_map.sh -h zh          # 中文帮助
#
# 说明:
#   - 需要 root（通过 mlxlink 读模块 EEPROM）。
#   - 无源铜缆（DAC）多数读不出 serial，无法配对，只能拔线法或逐根替换确认。
#   - 与 HwScope 报告的网络段（物理位置 / GPU 直连列）可对照使用。
#
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true

# v1.67.38：`--sn-only` = 只做只读的 SN 分组，不做断口联动（交付机/带业务时用这个）
SN_ONLY=0
for _a in "$@"; do
    case "$_a" in --sn-only) SN_ONLY=1 ;; esac
done
parse_help "$@"

if ! check_cmd mlxlink; then
    echo -e "${RED}[ERROR] mlxlink 未安装 (需 MFT)${NC}"
    echo "        安装: bash tools/install_tool.sh (MFT)"
    exit 1
fi

# ─── 1. 设备列表 ───
DEVS=$(ls /sys/class/infiniband/ 2>/dev/null | grep mlx5)
if [ -z "$DEVS" ]; then
    echo -e "${YELLOW}[WARN] 未发现 mlx5 设备${NC}"
    exit 1
fi

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}  线缆拓扑图${NC}"
echo -e "${CYAN}========================================${NC}"
echo ""

# ─── 2. BDF ↔ mlx5 ↔ netdev 映射 ───
echo -e "${BLUE}── 设备映射 (BDF ↔ mlx5 ↔ netdev) ──${NC}"
for dev in $DEVS; do
    bdf=$(readlink -f "/sys/class/infiniband/${dev}/device" 2>/dev/null | xargs basename 2>/dev/null)
    netdev=$(ls "/sys/class/infiniband/${dev}/device/net/" 2>/dev/null | head -1)
    rate=$(cat "/sys/class/infiniband/${dev}/ports/1/rate" 2>/dev/null)
    printf "  %-10s  BDF:%-14s  netdev:%-14s  %s\n" "$dev" "${bdf:-N/A}" "${netdev:-N/A}" "${rate:-}"
done

# ─── 3. 线缆配对（serial 分组） ───
#   v1.67.38 三处修正（与报告端 v1.67.37 判据一致）：
#   ① 端口不再只读 P1：双口卡读 P1/P2，标识写成 dev/Pn；
#   ② **同一 serial 恰好 2 个口才是一根线**；≥3 个口共享 → 判为批次号（AOC/光模块常见），
#      不产出配对，单独列出——旧实现"首次出现即记住、后面都配它"会输出一堆假配对；
#   ③ 只有一份的 serial 视为单端（另一端未连或不在本机），单独列出。
echo ""
echo -e "${BLUE}── 线缆配对 (EEPROM serial 相同 = 同一根线) ──${NC}"
declare -A CABLE_SER_PORTS
UNREADABLE=()
for dev in $DEVS; do
    _got=0
    for _p in 1 2; do
        # v1.67.38：必须带 -m（模块 EEPROM 视图）——不带 -m 的普通状态输出**没有 Serial 行**，
        #   旧实现因此在实测机上把 20/20 个口都判成"读不出 serial"，配对结果恒空。
        serial=$(sudo mlxlink -d "$dev" -p "$_p" -m 2>/dev/null | grep -iE "Vendor Serial Number|Serial Number" | head -1 | awk -F': *' '{print $2}' | tr -d ' \r')
        [ -z "$serial" ] || [ "$serial" = "N/A" ] || [ "$serial" = "-" ] && continue
        # v1.67.39：按**物理卡**折叠——双 PF 卡会让同一物理口的 PF0/PF1 读到同一个模块 SN，
        #   若按 CA 计数，一根线会被算成 4 个口（实测 B300：4 个 SN × 4 口），真配对反被误判成批次号。
        #   校验：折叠后得到的 4 对与「断口联动」结果 4/4 完全一致。
        _bdf=$(readlink -f "/sys/class/infiniband/${dev}/device" 2>/dev/null | xargs basename 2>/dev/null)
        _card=$(printf '%s' "${_bdf:-$dev}" | sed 's/\.[0-9]*$//')
        case " ${CABLE_SER_PORTS[$serial]:-} " in
            *" $_card "*) : ;;
            *) CABLE_SER_PORTS[$serial]="${CABLE_SER_PORTS[$serial]:-}${CABLE_SER_PORTS[$serial]:+ }${_card}" ;;
        esac
        _got=1
    done
    [ "$_got" -eq 0 ] && UNREADABLE+=("$dev")
done

PAIRS_FOUND=0; SINGLE_ENDS=()
for serial in "${!CABLE_SER_PORTS[@]}"; do
    read -r -a _pl <<< "${CABLE_SER_PORTS[$serial]}"
    case "${#_pl[@]}" in
        2) echo -e "  ${GREEN}${_pl[0]} ↔ ${_pl[1]}${NC}   (serial: ${serial})"; PAIRS_FOUND=$((PAIRS_FOUND+1)) ;;
        1) SINGLE_ENDS+=("${_pl[0]}(单端, serial ${serial})") ;;
        *) echo -e "  ${YELLOW}批次号 ${serial} 覆盖 ${#_pl[@]} 个口（${_pl[*]}）——同一 SN 非唯一，无法据此配对${NC}" ;;
    esac
done
[ "$PAIRS_FOUND" -eq 0 ] && echo -e "  ${YELLOW}未发现可确认的配对（见上：批次号/单端/不可读三类）${NC}"
for _s in "${SINGLE_ENDS[@]}"; do UNREADABLE+=("$_s"); done

if [ ${#UNREADABLE[@]} -gt 0 ]; then
    echo ""
    echo -e "${YELLOW}⚠ 以下设备 EEPROM 读不出 serial (常见于无源 DAC):${NC}"
    printf "  %s\n" "${UNREADABLE[@]}"
    echo "  建议: 拔线法确认（拔 P1 看哪个设备 Down）或 ethtool -p 闪灯"
fi

# ─── 4. 断口联动验证（serial 读不出的 DAC 场景；借鉴 NVIDIA onediagfield 引擎逻辑） ───
# 原理: 把一端 link down（mlxlink -a DN），若另一端"联动 down"（Recommendation 变化）→ 物理相连
# 仅对 serial 不可读且未配对的设备执行（避免打断已确认的配对）；全程自动恢复
# 注意：这是对真实物理端口的写操作（逐口 down，生产 IB 网短暂断流），必须显式确认（v1.33.3）
if [ "${SN_ONLY:-0}" -eq 1 ]; then
    echo ""
    echo -e "${BLUE}── 断口联动验证：已按 --sn-only 跳过（只读模式） ──${NC}"
elif [ ${#UNREADABLE[@]} -gt 0 ]; then
    echo ""
    echo -e "${BLUE}── 断口联动验证 (DAC 无 serial 场景) ──${NC}"
    echo -e "${YELLOW}  将逐口 down 再恢复（每个口约 3-5 秒），生产 IB 网会短暂断流${NC}"
    read -rp "确认执行联动验证? (y/N) " confirm
    [[ ! "$confirm" =~ ^[Yy] ]] && { echo -e "  ${YELLOW}跳过联动验证（未配对设备请用拔线法确认）${NC}"; }
    if [[ "$confirm" =~ ^[Yy] ]]; then
    declare -A LINK_VERIFIED
    # 记录各口原始状态，中断时按原状恢复（无条件置 UP 会误拉起运维主动禁用的口——v1.33.3）
    declare -A ORIG_STATE
    for _d in $DEVS; do
        _st=$(sudo mlxlink -d "$_d" -p 1 2>/dev/null | grep -iE "^State|Active|Link" | head -1 | awk -F': ' '{print $2}' | tr -d ' ')
        ORIG_STATE[$_d]="${_st:-UP}"
    done
    trap 'for _d in $DEVS; do sudo mlxlink -d "$_d" -p 1 -a "${ORIG_STATE[$_d]:-UP}" >/dev/null 2>&1; done; exit 130' INT TERM
    for dev in $DEVS; do
        # 只验证 serial 不可读 且 未配对 的设备（跳过已通过 serial 配对的）
        if echo "$PAIRED_DEVS" | grep -qw "$dev"; then continue; fi
        # 检查该口是否可管理（有 mlxlink 权限且状态非 Down/disabled——注释原意，补状态判断）
        cur_state=$(sudo mlxlink -d "$dev" -p 1 2>/dev/null | grep -iE "^State|Active|Link" | head -1 | awk -F': ' '{print $2}' | tr -d ' ')
        [ -z "$cur_state" ] && continue
        echo "$cur_state" | grep -qiE "down|disabled" && continue
        # 记录当前 Recommendation（联动基线）
        base_rec=$(sudo mlxlink -d "$dev" -p 1 2>/dev/null | grep -i "Recommendation" | head -1 | awk -F': ' '{print $2}' | tr -d ' ')
        # 对每个其他未配对口做联动测试（只测 serial 不可读的，减少打扰）
        for other in $DEVS; do
            [ "$other" = "$dev" ] && continue
            echo "$PAIRED_DEVS" | grep -qw "$other" && continue
            [ -n "${LINK_VERIFIED[$other]:-}" ] && continue
            # down 掉 other → 看 dev 是否联动变化
            sudo mlxlink -d "$other" -p 1 -a DN >/dev/null 2>&1
            sleep 1
            new_rec=$(sudo mlxlink -d "$dev" -p 1 2>/dev/null | grep -i "Recommendation" | head -1 | awk -F': ' '{print $2}' | tr -d ' ')
            sudo mlxlink -d "$other" -p 1 -a UP >/dev/null 2>&1
            if [ -n "$base_rec" ] && [ -n "$new_rec" ] && [ "$base_rec" != "$new_rec" ]; then
                echo -e "  ${GREEN}$dev ↔ $other${NC}  (联动验证通过)"
                LINK_VERIFIED[$dev]="1"; LINK_VERIFIED[$other]="1"
                break
            fi
        done
    done
    # 未验证的（可能单端/未接）
    for dev in $DEVS; do
        if [ -z "${LINK_VERIFIED[$dev]:-}" ] && ! echo "$PAIRED_DEVS" | grep -qw "$dev"; then
            echo -e "  ${YELLOW}$dev: 未能验证配对（可能未连线或对端未上电）${NC}"
        fi
    done
    fi
fi

echo ""
echo -e "${GREEN}完成${NC}"
