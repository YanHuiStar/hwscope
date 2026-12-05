# chassis_table.awk — HMC/Redfish Chassis 清单 → 报告表格行（v1.67.0）
# 输入（stdin）：`bmc/redfish_chassis.log`，每行 `Id|类型|型号|P/N|SN`
# 输出：markdown 表格行 `| 部件 | 类型 | 型号 | 部件号 | SN |`
#
# 取舍：
#   - 底板（ChassisType=Zone，如 HGX_Chassis_0）**固定排第一行**——这是要交付的「模组底板 SN」。
#     输入按 Id 字母序排（HGX_BMC_0 在 HGX_Chassis_0 之前），故缓存后分两段输出；
#   - 只列关键部件：底板 + HMC 本体 + ConnectX 网卡 + GPU 模组；
#     ERoT_x / FPGA / *_SMA_* / NVLinkManagementNIC 属固件表范畴，逐条列会让 50 行表格淹没重点
#     （全量仍在日志里，可回溯）；
#   - 空值 / "-" / "NA" 一律渲染为「—」，不制造"空字符串"观感。

BEGIN { FS = "|"; n = 0; zone = "" }

function dash(v) { return (v == "" || v == "-" || v == "NA") ? "—" : v }

$2 == "Zone" {
    zone = sprintf("| %s | 底板(Zone) | %s | %s | %s |", $1, dash($3), dash($4), dash($5))
    next
}

$1 ~ /^HGX_GPU_[0-9]+$/ || $1 ~ /^HGX_ConnectX_[0-9]+$/ || $1 ~ /^HGX_BMC_[0-9]+$/ {
    n++
    row[n] = sprintf("| %s | %s | %s | %s | %s |", $1, dash($2), dash($3), dash($4), dash($5))
}

END {
    if (zone != "") print zone
    for (i = 1; i <= n; i++) print row[i]
}
