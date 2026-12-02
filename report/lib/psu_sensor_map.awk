# psu_sensor_map.awk — 从 IPMI 传感器日志里抽出「PSU 编号:输入功率」映射
#
# 输入: sensor list / sdr list 风格的行（Name | Reading | Unit | Status | ...）
# 输出: "1:400W 2:400W 10:392W "（同一行内，供 -v sens= 传给 psu_power_align.awk）
#
# 支持的命名（覆盖各厂商/各代平台，实测均有出现）：
#   Pwr_PSU1_In        华硕 / AMI（本平台）
#   PS1_Pin            Inventec 等（bmc 侧）
#   PSU1_Pin
#   PSU1 Power In      HGX 机头（AMAX 机箱）
#   PSU_PIN_1          HGX 早期
#   PWR_PSU1           DGX A100（值在第 2 列，无 _In 后缀）
#
# 只取**输入功率**（_In / _Pin）；输出功率（_Pout）口径不同，不混入。

{
    k = $1
    gsub(/^[ \t]+/, "", k)
    gsub(/[ \t]+$/, "", k)          # 传感器名右侧常有对齐空格，不 trim 则 $_$ 锚定的正则全部失配
    kl = tolower(k)

    if (kl !~ /pwr_psu[0-9]+_in$/ &&
        kl !~ /^ps[0-9]+_pin$/ &&
        kl !~ /^psu[0-9]+_pin$/ &&
        kl !~ /^psu[0-9]+[ _]pin$/ &&
        kl !~ /psu[0-9]+ power in$/ &&
        kl !~ /^psu_pin_[0-9]+$/ &&
        kl !~ /^pwr_psu[0-9]+$/) next

    n = k
    gsub(/[^0-9]/, "", n)

    v = $2
    gsub(/ /, "", v)
    if (v ~ /\./) sub(/\.+0+$/, "", v)

    # 大小写不敏感**必须用 tolower()**，不能写 /re/i —— gawk 5.4 会把它当成
    #   「正则后接变量 i」，实测对任意值都判为匹配（曾把 8 颗读数全过滤掉）。
    if (n != "" && v != "" && tolower(v) != "na") printf "%s:%sW ", n, v
}
