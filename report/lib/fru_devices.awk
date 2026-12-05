# fru_devices.awk — 从 ipmi_fru_all.log 里列出每个 FRU 设备及其可读性
# 用法: awk -f fru_devices.awk < ipmi_fru_all.log   → 输出 "id|name|status"
#
# 为什么单独成文件：这段逻辑曾内联在 40_network_bmc.sh 的 $( ) 里，
#   换行转义被改写后 awk 报语法错（又被 2>/dev/null 吞掉）→ 报告显示「未取到逐设备清单」。
#   独立文件后 awk -f 调用，不再经过 shell 的转义层。
#
# status 判据（与报告「FRU 完整性」口径一致）：
#   可读     —— 段内**至少一个字段值是可读文本**（见 valid()）
#   设备未装 —— 段内出现 "Device not present"
#   读不出   —— 字段全无且出现 "Unknown FRU header version"（EEPROM 头部非法）
#   内容无效 —— 有字段但值全是乱码（v1.67.3 新增）：
#                实测 B300 的 GPU_MB_FRU(ID 193) 读出的是未编程 EEPROM，ipmitool 把每个字节
#                映成 U+FFFD（UTF-8 的 EF BF BD），渲染后写出非法字节 —— 报告 .md 直接被
#                grep 判成 binary、HTML 也乱码。旧实现「字段存在即算可读」，于是把垃圾当 SN。
#   内容为空 —— 字段全无且未被标记为未装/读不出

function invalid_char(s) {
    # 判据（v1.67.3）：值里出现**未编程 EEPROM 的填充字节**（0xFF / 0xFE）或被映成 U+FFFD
    #   （EF BF BD）即判不可读。**不放宽到"所有高位字节"** —— 部分 OEM FRU 的 Product Name
    #   会写中文/符号（合法 UTF-8，首字节 0xC0~0xF4），放宽会把正常部件误判成内容无效。
    #   awk 需在 LC_ALL=C 下运行才按字节匹配（调用处已设）。
    if (index(s, "\377") > 0) return 1
    if (index(s, "\376") > 0) return 1
    return (index(s, "\357\277\275") > 0)
}

function valid(v,   t) {
    t = v
    gsub(/^[ \t]+|[ \t]+$/, "", t)
    gsub(/\r/, "", t)
    if (t == "") return 0
    if (invalid_char(t)) return 0
    return 1
}

function flush() {
    if (name == "") return
    if (fields > 0)      st = "可读"
    else if (np)         st = "设备未装"
    else if (hdr)        st = "读不出"
    else if (junk)       st = "内容无效"
    else                 st = "内容为空"
    printf "%s|%s|%s\n", (id == "" ? "?" : id), name, st
    fields = 0; np = 0; hdr = 0; junk = 0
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
/Board Serial|Board Part Number|Product Serial|Product Part Number|Chassis Serial|Chassis Part/ {
    v = $0
    sub(/^[^:]*:[ \t]*/, "", v)
    if (valid(v)) fields++
    else          junk = 1     # 字段在，但值不可读（乱码/空）
    next
}

END { flush() }
