# fru_table.awk — 从 ipmi_fru_all.log / ipmi_fru.log 提取「FRU 部件清单」明细
# 用法: awk -f fru_table.awk < ipmi_fru_all.log
# 输出: id|设备名|型号/名称|部件号|SN
#
# 为什么需要：HMC 卡、PDB、FCB、IOEL/IOER、GPU_MB 这些子板的 SN 一直采到了（ipmi_fru_all.log 全量），
#   但报告只显示「N 个设备全部可读」，客户没法逐块对 SN。
#
# 取值优先级：Board 段（子板本体）> Product 段（成品）——
#   实测 HMC_FRU: Board Product=P2312-C00、Board Part=699-22312-0123-500、Product Name=HGX BKW ULTRA, HMC CARD，
#   Board/Product 两段都有值 —— 取 Board 段（子板本体）更贴近实物。
#   两者都保留不了时留空，由渲染端显示 —。

function clean(v,   t) {
    # v1.67.3：值里出现高位字节（>=0x80）即判无效并留空 —— 未编程 EEPROM 实测是 0xFF 填充，
    #   原样写进报告会让 .md 含非法 UTF-8 字节（grep 直接判为 binary、HTML 也乱码）。
    #   FRU 的 SN/部件号按 IPMI 规范是 ASCII，因此这里从严；awk 需 LC_ALL=C（调用处已设）。
    # 只判未编程填充（0xFF/0xFE）与 U+FFFD；合法 UTF-8 中文（0xC0~0xF4 首字节）照常保留
    if (index(v, "\377") > 0) return ""
    if (index(v, "\376") > 0) return ""
    if (index(v, "\357\277\275") > 0) return ""
    t = v
    gsub(/^[ \t]+|[ \t]+$/, "", t)
    gsub(/\r/, "", t)
    return t
}

function flush() {
    if (name == "") return
    prod = clean(bproduct != "" ? bproduct : pname)
    pn   = clean(bpn != "" ? bpn : ppn)
    sn   = clean(bsn != "" ? bsn : psn)
    if (prod == "" && pn == "" && sn == "") return     # 全空/全乱码（设备枚举到但内容无效）不列
    printf "%s|%s|%s|%s|%s\n", (id == "" ? "?" : id), name, prod, pn, sn
}

/^FRU Device Description/ {
    flush()
    line = $0
    sub(/^[^:]*:[ \t]*/, "", line)
    name = line
    sub(/[ \t]*\(ID [0-9]+\)[ \t]*$/, "", name)
    id = ""
    if (match(line, /\(ID [0-9]+\)/)) { id = substr(line, RSTART + 4, RLENGTH - 5); gsub(/[^0-9]/, "", id) }
    bproduct = ""; bpn = ""; bsn = ""; pname = ""; ppn = ""; psn = ""
    next
}
/^[ \t]*Board Product[ \t]*:/        { v = $0; sub(/^[^:]*:[ \t]*/, "", v); bproduct = v; next }
/^[ \t]*Board Part Number[ \t]*:/    { v = $0; sub(/^[^:]*:[ \t]*/, "", v); bpn = v; next }
/^[ \t]*Board Serial[ \t]*:/         { v = $0; sub(/^[^:]*:[ \t]*/, "", v); bsn = v; next }
/^[ \t]*Product Name[ \t]*:/         { v = $0; sub(/^[^:]*:[ \t]*/, "", v); pname = v; next }
/^[ \t]*Product Part Number[ \t]*:/  { v = $0; sub(/^[^:]*:[ \t]*/, "", v); ppn = v; next }
/^[ \t]*Product Serial[ \t]*:/       { v = $0; sub(/^[^:]*:[ \t]*/, "", v); psn = v; next }
END { flush() }
