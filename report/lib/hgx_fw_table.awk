# hgx_fw_table.awk — HMC/Redfish 的 HGX 底板组件固件表（合并同版本连续编号）
# 输入（stdin）：每行 `ID=VERSION`（ID 前缀 HGX_FW_ 已剥掉，如 ConnectX_0、SMA_3、BMC_0、FPGA_0）
# 输出：markdown 表格行 `| 组件 | 版本 |`，同版本同前缀的编号合并为 `前缀_0..7`
#
# 设计要点（v1.66.13）：
#   - B300 一类平台有 26 条 HGX 组件，逐条列会让表格噪音过大；同前缀同版本合并成一行
#   - 保持首次出现顺序（BMC → ConnectX → SMA → ERoT → FPGA …），不排序，便于和固件包清单对照
#   - 只有 1 条时不加编号区间（如 BMC_0 保持原样）；多条时写 `前缀_<首个>..<末个>`

BEGIN { FS = "="; n = 0 }

{
    id = $1; ver = $2
    if (id == "" || ver == "") next
    if (match(id, /_[0-9]+$/)) {
        base = substr(id, 1, RSTART - 1)
        num  = substr(id, RSTART + 1) + 0
    } else {
        base = id
        num  = -1
    }
    key = base SUBSEP ver
    if (!(key in seen)) {
        seen[key] = ++n
        order[n] = key
        b[n] = base; v[n] = ver; lo[n] = num; hi[n] = num; cnt[n] = 1
    } else {
        k = seen[key]
        cnt[k]++
        if (num >= 0) {
            if (lo[k] < 0 || num < lo[k]) lo[k] = num
            if (num > hi[k]) hi[k] = num
        }
    }
}

END {
    for (i = 1; i <= n; i++) {
        name = b[i]
        if (lo[i] >= 0) {
            if (cnt[i] > 1 && hi[i] > lo[i]) name = b[i] "_" lo[i] ".." hi[i]
            else name = b[i] "_" lo[i]
        }
        printf "| %s | %s |\n", name, v[i]
    }
}
