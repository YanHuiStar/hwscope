# fru_devices.awk — 从 ipmi_fru_all.log 里列出每个 FRU 设备及其可读性
# 用法: awk -f fru_devices.awk < ipmi_fru_all.log   → 输出 "id|name|status"
#
# 为什么单独成文件：这段逻辑曾内联在 40_network_bmc.sh 的 $( ) 里，
#   换行转义被改写后 awk 报语法错（又被 2>/dev/null 吞掉）→ 报告显示「未取到逐设备清单」。
#   独立文件后 awk -f 调用，不再经过 shell 的转义层。
#
# status 判据（与报告「FRU 完整性」口径一致）：
#   可读    —— 段内有 Board/Product/Chassis 的 Serial 或 Part Number 字段
#   设备未装 —— 段内出现 "Device not present"
#   读不出  —— 字段全无且出现 "Unknown FRU header version"（EEPROM 头部非法）
#   内容为空 —— 字段全无且未被标记为未装/读不出

function flush() {
    if (name == "") return
    if (fields > 0)      st = "可读"
    else if (np)         st = "设备未装"
    else if (hdr)        st = "读不出"
    else                 st = "内容为空"
    printf "%s|%s|%s\n", (id == "" ? "?" : id), name, st
    fields = 0; np = 0; hdr = 0
}

/^#/ { next }

/FRU Device Description/ {
    flush()
    line = $0
    sub(/.*FRU Device Description[ \t]*:[ \t]*/, "", line)
    if (match(line, /\(ID [0-9]+\)/)) {
        id = substr(line, RSTART + 4, RLENGTH - 5)
        sub(/[ \t]*\(ID [0-9]+\)[ \t]*$/, "", line)
    } else {
        id = ""
    }
    name = line
    gsub(/[ \t]+$/, "", name)
    next
}

/Unknown FRU header version/ { hdr = 1; next }
/Device not present/         { np = 1; next }
/Board Serial|Board Part Number|Product Serial|Product Part Number|Chassis Serial|Chassis Part/ { fields++ }

END { flush() }
