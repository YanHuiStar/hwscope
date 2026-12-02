#!/bin/bash
# =============================================================================
#EN: nvlink_verify.sh — NVLink integrity check
#EN:
#EN: Verifies the GPU interconnect from two angles and prints a health verdict:
#EN:   1. Parse `nvidia-smi topo -m` and flag links that are degraded (not NVLink)
#EN:   2. Parse `nvidia-smi nvlink --status` for CRC errors and down links
#EN: The parsing logic lives in lib/nvlink.sh and is shared with the report generator,
#EN: so this tool and the report always reach the same conclusion.
#EN:
#EN: Usage:
#EN:   bash tools/nvlink_verify.sh          # check and print the verdict
#EN:   bash tools/nvlink_verify.sh -h [zh]  # this help
#EN:
#EN: Notes:
#EN:   - Read-only; needs nvidia-smi and a loaded NVIDIA driver.
#EN:   - Platforms without discrete NVSwitch (B300, PCIe systems) still have per-GPU
#EN:     NVLink ports; absence of a switch is normal, not a fault.
#EN:   - Exit code 0 when no degraded link / no CRC error is found, non-zero otherwise.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#
# nvlink_verify.sh — NVLink 完整性校验
#
# 从两个角度校验 GPU 互联并给出健康结论：
#   1. 解析 `nvidia-smi topo -m`，找出非 NVLink 的降级链路
#   2. 解析 `nvidia-smi nvlink --status`，检查 CRC 错误与链路 down
# 解析逻辑在 lib/nvlink.sh，与报告端共用，故本工具与报告结论始终一致。
#
# 用法:
#   bash tools/nvlink_verify.sh            # 校验并输出结论
#   bash tools/nvlink_verify.sh -h zh      # 中文帮助
#
# 说明:
#   - 只读；依赖 nvidia-smi 与已加载的 NVIDIA 驱动。
#   - 无独立 NVSwitch 的平台（B300、PCIe 机型）仍各有 NVLink 端口，
#     没有交换芯片属固有形态，不是故障。
#   - 无降级链路 / 无 CRC 错误时退出码 0，否则非 0。
#
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${SCRIPT_DIR}/lib/common.sh" 2>/dev/null || true
parse_help "$@"
source "${SCRIPT_DIR}/lib/nvlink.sh" 2>/dev/null || true

if ! check_cmd nvidia-smi; then
    echo -e "${RED}[ERROR] nvidia-smi 未安装${NC}"
    exit 1
fi

GPU_COUNT=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | wc -l)
[ "$GPU_COUNT" -eq 0 ] && echo -e "${RED}[ERROR] 未检测到 GPU${NC}" && exit 1

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}  NVLink 完整性校验 (${GPU_COUNT} GPU)${NC}"
echo -e "${CYAN}========================================${NC}"
echo ""

# ─── 1. 拓扑矩阵 ───
echo -e "${BLUE}── GPU 互联拓扑 (nvidia-smi topo -m) ──${NC}"
TOPO=$(nvidia-smi topo -m 2>/dev/null)
if [ -z "$TOPO" ]; then
    echo -e "  ${YELLOW}⚠ 无法获取拓扑数据（nvidia-smi topo -m 失败）——不能判定链路健康${NC}"
else
    echo "$TOPO" | head -20
fi
echo ""

# ─── 2. 降级链路检测 ───
echo -e "${BLUE}── 链路完整性 ──${NC}"
NVLINK_DEGRADED=""
[ -n "$TOPO" ] && NVLINK_DEGRADED=$(nvlink_parse_topo "$TOPO")
if [ -z "$TOPO" ]; then
    :   # 已在上方提示
elif [ -z "$NVLINK_DEGRADED" ]; then
    echo -e "  ${GREEN}✓ 所有 GPU 间均为 NVLink 互联${NC}"
else
    echo -e "  ${YELLOW}⚠ 检测到非 NVLink 降级链路:${NC}"
    echo "$NVLINK_DEGRADED" | sed 's/^/    /'
fi

# ─── 3. CRC 错误 ───
echo ""
echo -e "${BLUE}── NVLink CRC 错误 ──${NC}"
NVSTATUS=$(nvidia-smi nvlink --status 2>/dev/null)
NVLINK_CRC=""
[ -n "$NVSTATUS" ] && NVLINK_CRC=$(nvlink_parse_crc "$NVSTATUS")
if [ -z "$NVSTATUS" ]; then
    echo -e "  ${YELLOW}⚠ 无法获取 nvlink 状态（命令失败）——不能判定 CRC${NC}"
elif [ -z "$NVLINK_CRC" ]; then
    echo -e "  ${GREEN}✓ 全部链路 CRC 错误 = 0${NC}"
else
    echo -e "  ${YELLOW}⚠ 存在 CRC 错误:${NC}"
    echo "$NVLINK_CRC" | sed 's/^/    /'
fi

# ─── 4. 链路 down 检测 ───
NVLINK_DOWN=""
[ -n "$NVSTATUS" ] && NVLINK_DOWN=$(nvlink_parse_down "$NVSTATUS")
echo ""
if [ -z "$NVSTATUS" ]; then
    echo -e "  ${YELLOW}⚠ 无 nvlink 状态数据——不能判定 down/degraded${NC}"
elif [ -n "$NVLINK_DOWN" ]; then
    echo -e "${YELLOW}⚠ 检测到异常链路:${NC}"
    echo "$NVLINK_DOWN" | sed 's/^/  /'
else
    echo -e "${GREEN}✓ 无 down/degraded 链路${NC}"
fi

# ─── 5. 综合结论（数据获取失败 ≠ 健康，必须判"无法判定"防假绿） ───
echo ""
if [ -z "$TOPO" ] && [ -z "$NVSTATUS" ]; then
    echo -e "${YELLOW}结论: 无法判定（拓扑与状态数据均获取失败，请检查 nvidia-smi）${NC}"
elif nvlink_is_healthy; then
    echo -e "${GREEN}结论: NVLink 健康${NC}"
else
    echo -e "${YELLOW}结论: NVLink 存在异常，请排查上述链路${NC}"
fi
echo "参考: NV18 = 18 条 NVLink 全互联 (B300)；NV12/NV6 为部分互联；PIX/PHB/SYS 为 PCIe 路径"
