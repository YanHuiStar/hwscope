# psu_power_align.awk — 把逐颗 PSU 输入功率对齐到 PSU 明细行（第 6 字段）
#
# 用法:
#   awk -f psu_power_align.awk -v sens="1:400W 2:400W 3:392W" < PSU_DETAILS行(desc|model|pn|sn|cap|power)
#
# 为什么需要它：
#   SMBIOS Type 39 的 Designation 常是 **0 基**（PSU0..PSU9），而 BMC 的功率传感器是 **1 基**
#   （Pwr_PSU1_In..Pwr_PSU10_In）。严格按编号匹配会得到「首颗恒 —、末颗读数无处安放」，
#   读者只会看到一颗 N/A 和 9 个可能错位一位的数值。
#
# 判定（只在证据充分时才改，否则原样输出）：
#   明细行编号最小 = 0、传感器编号最小 = 1、且两边数量相同 → 视为同一批电源的两种编号，
#   按「行 k ← 传感器 k+1」重写第 6 字段；其余情况一律原样输出，不做猜测。

function numof(s,   t) {
    t = s
    gsub(/[^0-9]/, "", t)
    return t
}

BEGIN {
    FS = "|"; OFS = "|"
    ns = split(sens, arr, " ")
    for (i = 1; i <= ns; i++) {
        if (arr[i] == "") continue
        m = split(arr[i], kv, ":")
        if (m < 2) continue
        P[kv[1]] = kv[2]
        cnt++
        if (smin == "" || kv[1] + 0 < smin + 0) smin = kv[1] + 0
    }
    nr = 0
}

{ rows[++nr] = $0 }

END {
    if (cnt == 0) { for (i = 1; i <= nr; i++) print rows[i]; exit }

    rmin = ""
    filled = 0
    for (i = 1; i <= nr; i++) {
        split(rows[i], f, "|")
        n = numof(f[1])
        if (n != "" && (rmin == "" || n + 0 < rmin + 0)) rmin = n + 0
        if (f[6] != "" && f[6] != "N/A") filled++
    }

    shift = (rmin == 0 && smin == 1 && cnt == nr) ? 1 : 0

    for (i = 1; i <= nr; i++) {
        split(rows[i], f, "|")
        n = numof(f[1])
        v = ""
        if (n != "") {
            if (shift) {
                if ((n + 1) in P) v = P[n + 1]
            } else if (n in P) {
                v = P[n]
            }
            # 未启用移位但本行缺值、且移位后恰好有值 → 用移位值（仅补空，不覆盖已有值）
            if (v == "" && (f[6] == "" || f[6] == "N/A") && ((n + 1) in P) && cnt == nr && rmin == 0) v = P[n + 1]
        }
        if (v != "") {
            f[6] = v
            out = f[1]
            for (j = 2; j <= 6; j++) out = out "|" (f[j] == "" ? "N/A" : f[j])
            print out
        } else {
            print rows[i]
        }
    }
}
