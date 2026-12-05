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

function flush() {
    if (name == "") return
    prod = (bproduct != "" ? bproduct : pname)
    pn   = (bpn != "" ? bpn : ppn)
    sn   = (bsn != "" ? bsn : psn)
    gsub(/^[ \t]+|[ \t]+$/, "", prod)
    gsub(/^[ \t]+|[ \t]+$/, "", pn)
    gsub(/^[ \t]+|[ \t]+$/, "", sn)
    if (prod == "" && pn == "" && sn == "") return     # 空块（设备枚举到但读不到内容）不列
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
