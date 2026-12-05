# chassis_table.awk — HMC/Redfish Chassis 清单 → 报告表格行（v1.67.0 / 过滤修正 v1.67.6）
# 输入（stdin）：`bmc/redfish_chassis.log`，每行 `Id|类型|型号|P/N|SN`
# 输出：markdown 表格行 `| 部件 | 类型 | 型号 | 部件号 | SN |`
#
# 取舍：
#   - 底板（ChassisType=Zone，如 HGX_Chassis_0）**固定排第一行**——这是要交付的「模组底板 SN」。
#     输入按 Id 字母序排，所以要缓存后分两段输出；
#   - 关键部件全列：底板 + HMC 本体 + ConnectX 网卡 + **GPU 模组** + **NVSwitch**
#     （v1.67.6 修正：原过滤只认 `HGX_GPU_[0-9]+`，而实际命名是 `HGX_GPU_SXM_1`、
#      `HGX_NVSwitch_0` —— 实测 Gigabyte B200 的 36 条里只显示了 2 行，8 个 GPU 模组与
#      2 颗 NVSwitch 的序列号全被挡掉）；
#     ERoT / IRoT / PCIeRetimer / FPGA / *_SMA_* 属固件或内部件，逐条列会让表格淹没重点
#     （全量仍在日志里，可回溯）；
#   - 空值 / "-" / "NA" 渲染为「—」；**占位值**（全 0、连号 0123…、全同字符）渲染为
#     「未填充」—— BMC 未编程时会给 25 个 0，原样显示会让客户以为序列号真的是 0。

BEGIN { FS = "|"; n = 0; zone = ""; nz = 0 }

# 占位值判据（与 section 40 的 _is_placeholder 同口径）
function placeholder(v,   t, i, first, same) {
    t = v
    gsub(/^[ \t]+|[ \t]+$/, "", t)
    if (t == "") return 1
    if (t ~ /^[0-9]+$/ && t ~ /^0+$/) return 1
    if (t ~ /^0123456789/) return 1
    if (length(t) >= 6) {
        first = substr(t, 1, 1); same = 1
        for (i = 2; i <= length(t); i++) if (substr(t, i, 1) != first) { same = 0; break }
        if (same) return 1
    }
    return 0
}

function dash(v,   t) {
    t = v
    gsub(/^[ \t]+|[ \t]+$/, "", t)
    if (placeholder(t)) return "未填充"
    if (t == "-" || t == "NA" || t == "N/A") return "—"
    return t
}

function emit(id, ty, md, pn, sn) {
    n++
    row[n] = sprintf("| %s | %s | %s | %s | %s |", id, dash(ty), dash(md), dash(pn), dash(sn))
}

$2 == "Zone" {
    zone = sprintf("| %s | 底板(Zone) | %s | %s | %s |", $1, dash($3), dash($4), dash($5))
    next
}

# 只要关键部件；SMA 小卡与 ERoT/IRoT 等不进表
$1 ~ /^HGX_GPU(_SXM)?_[0-9]+$/ || $1 ~ /^HGX_ConnectX_[0-9]+$/ || \
$1 ~ /^HGX_BMC_[0-9]+$/ || $1 ~ /^HGX_NVSwitch_[0-9]+$/ {
    # 去重**只针对 GPU**：实测 ASUS B300 同时给 `HGX_GPU_0..7`(Component) 与
    #   `HGX_GPU_SXM_1..8`(Module)，SN 完全相同 → 按 SN 去重，优先保留 Module 形态。
    #   **不能对 ConnectX / NVSwitch 按 SN 去重**：实测 B300 的 8 个 HGX_ConnectX_0..7
    #   与 B200 的 2 个 HGX_NVSwitch_0/1 BMC 填的是同一个 SN（整卡 SN），按 SN 去重会把
    #   8 个端口/2 颗芯片并成 1 行，等于丢数据。
    if ($1 ~ /^HGX_GPU/) {
        if ($5 != "" && ($5 in seen)) {
            k = seen[$5]
            if ($2 == "Module" && row[k] !~ / \| Module \| /) {
                row[k] = sprintf("| %s | %s | %s | %s | %s |", $1, dash($2), dash($3), dash($4), dash($5))
            }
            next
        }
        emit($1, $2, $3, $4, $5)
        if ($5 != "") seen[$5] = n
        next
    }
    emit($1, $2, $3, $4, $5)
}

END {
    if (zone != "") print zone
    for (i = 1; i <= n; i++) print row[i]
}
