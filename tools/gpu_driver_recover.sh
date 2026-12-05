#!/bin/bash
# =============================================================================
#EN: gpu_driver_recover — repair a broken NVIDIA driver after a stuck FLD run
#EN:
#EN: Background: when the NVIDIA FLD/fieldiag run hangs, the box is usually
#EN: rebooted with the driver left in a broken state (nvidia-smi fails, GPU
#EN: nodes missing). Field experience: running the same FLD package once more
#EN: (pass or fail does not matter) and then rebooting brings the driver back.
#EN: This tool does exactly that, but keeps a full log of every step so the
#EN: next person can see what happened.
#EN:
#EN: Usage:
#EN:   sudo bash tools/gpu_driver_recover.sh --check                  # 只检查现状（不动任何东西）
#EN:   sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --yes      # 跑一次 FLD（沿用现有做法）
#EN:   sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --mode setup --yes
#EN:                                    # 只跑 FLD 的「卸载驱动 + 环境准备」阶段（更快）
#EN:   sudo bash tools/gpu_driver_recover.sh -p ... --yes --reboot   # 跑完自动重启
#EN:   bash tools/gpu_driver_recover.sh -h [zh]                      # 帮助
#EN:
#EN: Logs: logs/driver_recover/<时间戳>/  (before.txt / fld_run.log / after.txt /
#EN:       summary.txt / fld/ 为 FLD 自己产出的日志目录)
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
# 工具: tools/gpu_driver_recover.sh — FLD 卡死/驱动损坏后的修复助手
#
# 背景: FLD(fieldiag) 跑卡住后重启，NVIDIA 驱动常处于坏状态（nvidia-smi 失败、/dev/nvidia* 缺失）。
#       现场经验是「再跑一次同一个 FLD 包（不看 PASS/FAIL）→ 重启」即恢复；本工具把这一步固化并留日志。
#
# 用法:
#   sudo bash tools/gpu_driver_recover.sh --check                          # 只检查现状，不改任何东西
#   sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --yes              # 跑一次 FLD（默认整包 run）
#   sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --mode setup --yes # 只跑「卸驱动+环境准备」阶段
#   sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --yes --reboot     # 跑完自动重启
#   bash tools/gpu_driver_recover.sh -h [zh]                               # 本帮助
#
# 选项:
#   -p, --package <目录>    FLD 包目录（也可给 .tgz，脚本解包到 /tmp）；省略则自动探测 /tools,/opt
#       --mode run|setup    run=整包跑一次（默认，沿用现场做法）；setup=只做卸载驱动+环境准备
#       --timeout <秒>      单次运行上限（默认 2400），超时即中止并在日志标注「FLD 卡住」
#       --log <目录>        日志根目录（默认 <项目>/logs/driver_recover）
#       --check             只检查当前驱动/GPU 状态
#       --reboot            跑完自动重启（默认只提示）
#   -y, --yes               跳过确认
#
# 日志: logs/driver_recover/<时间戳>/{before.txt,fld_run.log,after.txt,summary.txt,fld/}
# 语言: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh。
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${PROJECT_ROOT}/lib/common.sh" 2>/dev/null || true
parse_help "$@"

FLD_PKG="${FLD_PKG:-}"
MODE="run"            # run = 整包跑一次（现场既有做法）；setup = 只做卸载/环境准备
TIMEOUT_S="${FLD_TIMEOUT:-2400}"
DO_REBOOT=0
CONFIRM=0
CHECK_ONLY=0
LOG_ROOT="${PROJECT_ROOT}/logs/driver_recover"
TS="$(date '+%Y%m%d%H%M%S')"

usage_short() {
    cat <<EOF
用法: sudo bash $0 [选项]
  -p, --package <目录>   FLD 包目录（含 fdmain.sh / fieldiag.sh；也可给 .tgz 由脚本解包到临时目录）
      --mode run|setup    run=整包跑一次（默认，现场既有做法）；setup=只跑卸载驱动+环境准备阶段
      --timeout <秒>      单次运行上限，超时即中止并记录（默认 2400）
      --log <目录>        日志根目录（默认 <项目>/logs/driver_recover）
      --check             只检查当前驱动/GPU 状态，不做任何改动
      --reboot            跑完自动重启（默认只提示重启）
  -y, --yes               跳过确认
  -h, --help [zh]         帮助
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -p|--package) FLD_PKG="${2:-}"; shift 2 ;;
        --mode)       MODE="${2:-run}"; shift 2 ;;
        --timeout)    TIMEOUT_S="${2:-2400}"; shift 2 ;;
        --log)        LOG_ROOT="${2:-}"; shift 2 ;;
        --check)      CHECK_ONLY=1; shift ;;
        --reboot)     DO_REBOOT=1; shift ;;
        -y|--yes)     CONFIRM=1; shift ;;
        -h|--help)    usage_short; exit 0 ;;
        *) echo "未知参数: $1"; usage_short; exit 1 ;;
    esac
done

OUT="${LOG_ROOT}/${TS}"
mkdir -p "$OUT"

# ─── 状态快照 ───
snapshot() {
    local f="$1"
    {
        echo "== 时间 =="; date '+%F %T'
        echo; echo "== GPU（nvidia-smi -L）=="
        nvidia-smi -L 2>&1 | head -20
        echo; echo "== 驱动模块 =="
        lsmod 2>/dev/null | awk '/^(nvidia|nouveau|nv_peer_mem|nv_peermem|nvidia_peermem|gdrdrv|nvidia_fs)/ {print $1, "refcnt="$3}'
        echo; echo "== 相关服务 =="
        for s in nvidia-dcgm dcgm dcgm-exporter nvidia-fabricmanager fabricmanager nvidia-persistenced nvsm nv-hostengine nvidia-docker docker; do
            printf '  %-24s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || echo -)"
        done
        echo; echo "== PCI 上的 NVIDIA 设备 =="
        lspci -Dnn 2>/dev/null | grep -ci '10de:' ; lspci -D 2>/dev/null | grep -c 'NVIDIA'
        echo; echo "== /dev/nvidia* =="
        ls /dev/nvidia* 2>/dev/null | tr '\n' ' '; echo
        echo; echo "== 内核日志尾部（nvidia 相关）=="
        dmesg 2>/dev/null | grep -i 'nvidia\|nvrm' | tail -20
    } > "$f" 2>&1
    echo "  已记录: $f"
}

echo "=============================================="
echo " GPU 驱动修复助手（FLD 卡死/驱动损坏场景）"
echo "=============================================="
echo "日志目录: $OUT"
snapshot "${OUT}/before.txt"

# ─── --check：只看现状 ───
if [ "$CHECK_ONLY" -eq 1 ]; then
    echo
    echo "── 现状判断 ──"
    if nvidia-smi >/dev/null 2>&1; then
        echo "  ✅ nvidia-smi 正常，驱动当前可用（无需修复；若只是 FLD 卡过，可直接重启观察）"
    else
        echo "  ❌ nvidia-smi 失败 —— 驱动异常，符合本工具的修复场景"
    fi
    echo "  详细快照: ${OUT}/before.txt"
    exit 0
fi

# ─── 定位 FLD 包 ───
resolve_pkg() {
    local p="$1" d
    [ -z "$p" ] && return 1
    if [ -d "$p" ]; then printf '%s' "$p"; return 0; fi
    if [ -f "$p" ]; then
        # 支持直接给 tgz：解到临时目录
        d="/tmp/fld_unpack_${TS}"
        mkdir -p "$d"
        echo "解包 $p → $d" >&2
        tar xzf "$p" -C "$d" >/dev/null 2>&1 || return 1
        # 找出含 fdmain.sh / fieldiag.sh 的目录
        find "$d" -maxdepth 3 -name 'fdmain.sh' -printf '%h\n' 2>/dev/null | head -1
        return 0
    fi
    return 1
}

PKG_DIR=""
# 各版本 FLD 的入口脚本名不同：40212/60014 用 fdmain.sh，38440 解包后是 fieldiag.sh + run-fld.sh
pick_entry() {
    local d="$1"
    for e in fdmain.sh run-fld.sh fieldiag.sh; do
        [ -f "${d}/${e}" ] && { printf '%s' "$e"; return 0; }
    done
    return 1
}

if [ -n "$FLD_PKG" ]; then
    PKG_DIR="$(resolve_pkg "$FLD_PKG")"
    [ -n "$PKG_DIR" ] && [ -d "$PKG_DIR" ] || { echo "❌ 无法解析 FLD 包路径: $FLD_PKG"; exit 1; }
else
    # 自动探测常见位置
    for c in /tools/nvidia/*/ /tools/nvidia/*/*/ /opt/nvidia/*/ "$PROJECT_ROOT"/../*FLD*/; do
        [ -f "${c}fdmain.sh" ] || [ -f "${c}fieldiag.sh" ] || [ -f "${c}run-fld.sh" ] || continue
        PKG_DIR="$c"; break
    done
fi
[ -n "$PKG_DIR" ] || {
    echo "❌ 未找到 FLD 包（含 fdmain.sh / fieldiag.sh）。"
    echo "   请用 -p <FLD包目录> 指定，例如:"
    echo "   sudo bash $0 -p /tools/nvidia/A100-Diag/629-23587-XX86-FLD-38440 --yes"
    exit 1
}
echo "FLD 包: $PKG_DIR"

# ─── 防重复运行 ───
if pgrep -f 'fieldiag|fdmain' >/dev/null 2>&1; then
    echo "❌ 检测到已有 FLD 进程在运行（pgrep 命中）："
    pgrep -af 'fieldiag|fdmain' | head -5
    echo "   先处理掉它再跑本脚本，否则会出现两个实例抢设备。"
    exit 1
fi

# ─── 确认 ───
echo
echo "将执行："
if [ "$MODE" = "setup" ]; then
    echo "  模式 setup —— 只跑 FLD 的「卸载驱动 + 环境准备」阶段（fieldiag.sh --setup_env_only，若该包支持）"
else
    echo "  模式 run   —— 完整跑一次 FLD（与现场既有做法一致；不看 PASS/FAIL，跑完建议重启）"
fi
echo "  包目录：$PKG_DIR"
echo "  超时  ：${TIMEOUT_S}s（超时会中止并记录，不会一直挂着）"
[ "$DO_REBOOT" -eq 1 ] && echo "  ★ 结束将自动重启"
if [ "$CONFIRM" -ne 1 ]; then
    printf '确认执行？[y/N] '
    read -r ans
    case "$ans" in y|Y|yes|YES) ;; *) echo "已取消"; exit 0 ;; esac
fi

cd "$PKG_DIR" || exit 1
chmod +x ./fdmain.sh ./fieldiag.sh 2>/dev/null

ENTRY="$(pick_entry "$PKG_DIR")" || { echo "❌ 该目录找不到 fdmain.sh / run-fld.sh / fieldiag.sh"; exit 1; }
echo "入口脚本: ${PKG_DIR}/${ENTRY}"

# --log 不是所有 FLD 版本都支持（老包会把它当未知参数报错中断）——先看 usage 里有没有
LOG_ARG=""
if grep -qs -- '--log' "${PKG_DIR}/fieldiag.sh" "${PKG_DIR}/${ENTRY}" 2>/dev/null; then
    LOG_ARG="--log=${OUT}/fld"
    echo "日志参数: ${LOG_ARG}"
else
    echo "日志参数: 该包不支持 --log，日志将由 FLD 自行放到其默认目录（跑完会一并收拢）"
fi

t_start=$(date +%s)
RC=0
if [ "$MODE" = "setup" ] && [ -f "${PKG_DIR}/fieldiag.sh" ]; then
    timeout "$TIMEOUT_S" sudo ./fieldiag.sh --setup_env_only ${LOG_ARG} > "${OUT}/fld_run.log" 2>&1
    RC=$?
    if [ "$RC" -ne 0 ]; then
        echo "  setup 阶段失败/不支持（exit=$RC），回退到整包 run 模式…"
        timeout "$TIMEOUT_S" sudo "./${ENTRY}" ${LOG_ARG} >> "${OUT}/fld_run.log" 2>&1
        RC=$?
    fi
else
    timeout "$TIMEOUT_S" sudo "./${ENTRY}" ${LOG_ARG} > "${OUT}/fld_run.log" 2>&1
    RC=$?
fi
t_end=$(date +%s)
DUR=$((t_end - t_start))

snapshot "${OUT}/after.txt"

# ─── FLD 自己的日志一并收进来 ───
for cand in "${OUT}/fld" ./logs ./log; do
    [ -d "$cand" ] && { cp -r "$cand" "${OUT}/" 2>/dev/null; break; }
done
for f in unloadnvidiamodule.log; do
    [ -f "./$f" ] && cp "$f" "${OUT}/" 2>/dev/null
done

# ─── 汇总 ───
{
    echo "FLD 驱动修复记录"
    echo "开始时间: $(date -d @"$t_start" '+%F %T' 2>/dev/null || echo "$t_start")"
    echo "耗时    : ${DUR}s"
    echo "模式    : $MODE"
    echo "FLD 包  : $PKG_DIR（入口 ${ENTRY:-?}）"
    echo "退出码  : $RC $([ "$RC" -eq 124 ] && echo '（超时被中止——这就是「FLD 卡住」的情形，已记录）')"
    echo
    echo "跑前 nvidia-smi: $(grep -q 'GPU 0:' "${OUT}/before.txt" && echo 正常 || echo 异常)"
    echo "跑后 nvidia-smi: $(grep -q 'GPU 0:' "${OUT}/after.txt" && echo 正常 || echo 异常)"
    echo
    echo "下一步：**重启本机**（重启后驱动一般恢复正常）。"
    echo "重启后自检：nvidia-smi -L；systemctl is-active nvidia-fabricmanager nvidia-dcgm nvidia-persistenced"
} > "${OUT}/summary.txt"

echo
echo "=============================================="
echo " 完成（exit=$RC，耗时 ${DUR}s）"
echo "=============================================="
cat "${OUT}/summary.txt"
echo
echo "日志: $OUT"

if [ "$DO_REBOOT" -eq 1 ]; then
    echo "→ 10 秒后重启（Ctrl-C 可取消）"; sleep 10; reboot
else
    echo "→ 请手动重启机器：sudo reboot"
fi
