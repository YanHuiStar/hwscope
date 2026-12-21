#!/bin/bash
# =============================================================================
#EN: lib/amd_schema.sh — convert new amd-smi (ROCm 10+) static/metric JSON into
#EN:   rocm-smi flat-shaped files (inventory json / full log / ras log).
#EN:   Shared by modules/gpu/adapter_amd.sh (collection) and report/sections/20_gpu.sh
#EN:   (report-side fallback for old collections that only archived the raw JSON).
#EN: Usage: amd_new_schema_flat <src.new_schema.log> <out_inv.json> <out_full.log> <out_ras.log>
# =============================================================================
# lib/amd_schema.sh — 新版 amd-smi（ROCm 10+ static/metric）原始 JSON → rocm-smi 风格平铺
#
#   为什么单独成库：同一份转换既要给采集端用（adapter_amd.sh v1.68.0 起），
#   也要给报告端用（旧采集只留了 gpu_amd_new_schema.log、没留平铺 JSON 时兜底转换）。
#   两处共用一份实现，避免「改了一边另一边还是老逻辑」。
#
#   输出三份文件（报告端 20_gpu.sh 按 rocm-smi 字段名解析）：
#     <out_inv>  : {"card0": {"Card Series": ..., "VRAM Total Memory (B)": ..., ...}}
#     <out_full> : {"card0": {"PCI Bus": ..., "VBIOS version": ..., "Serial Number": ..., ...}}
#     <out_ras>  : "card0: SINGLE_ECC 0 DOUBLE_ECC 0 ..."
# =============================================================================

amd_new_schema_flat() {
    local src="$1" out_inv="$2" out_full="$3" out_ras="$4"
    [ -f "$src" ] || return 1
    local _o
    _o=$(awk '
        BEGIN { phase = 0; gpu = -1; depth = 0; maxg = -1 }
        /^# --- amd-smi static ---/ { phase = 1; next }
        /^# --- amd-smi metric ---/ { phase = 2; next }
        /^[ \t]*$/ { next }
        /^#/ { next }
        /^[ \t]*"[a-z_0-9]+"[ \t]*:[ \t]*\{[ \t]*$/ {
            ind = match($0, /[^ ]/) - 1
            k = $0; sub(/^[ \t]*"/, "", k); sub(/".*/, "", k)
            depth++; pkey[depth] = k; pind[depth] = ind
            next
        }
        /^[ \t]*\},?[ \t]*$/ {
            ind = match($0, /[^ ]/) - 1
            while (depth > 0 && pind[depth] >= ind) depth--
            next
        }
        /^[ \t]*"gpu"[ \t]*:[ \t]*[0-9]+/ {
            v = $0; sub(/.*"gpu"[ \t]*:[ \t]*/, "", v); sub(/[^0-9].*/, "", v)
            gpu = v + 0
            if (gpu > maxg) maxg = gpu
            next
        }
        {
            p = ""
            for (i = 1; i <= depth; i++) p = p (i > 1 ? "." : "") pkey[i]
            if ($0 ~ /^[ \t]*"[a-z_0-9]+"[ \t]*:[ \t]*"/) {
                k = $0; sub(/^[ \t]*"/, "", k); sub(/".*/, "", k)
                v = $0; sub(/^[ \t]*"[a-z_0-9]+"[ \t]*:[ \t]*"/, "", v); sub(/".*/, "", v)
                if (phase == 1) {
                    if (p == "asic" && k == "market_name")     s_name[gpu] = v
                    if (p == "board" && k == "product_name")   s_bprod[gpu] = v
                    if (p == "asic" && k == "asic_serial")     s_uid[gpu] = v
                    if (p == "bus"  && k == "bdf")             s_bdf[gpu] = v
                    # v1.68.26：amd-smi 27.x（ROCm 10）叫 ifwi，26.x（ROCm 7）叫 vbios —— 两个都认
                    if (p == "ifwi" && k == "part_number")     s_vbios[gpu] = v
                    if (p == "vbios" && k == "part_number")    s_vbios[gpu] = v
                    if (p == "board" && k == "product_serial") s_sn[gpu] = v
                    if (p == "driver" && k == "version")       s_drv[gpu] = v
                }
                next
            }
            if ($0 ~ /^[ \t]*"[a-z_0-9]+"[ \t]*:[ \t]*[0-9]+/) {
                k = $0; sub(/^[ \t]*"/, "", k); sub(/".*/, "", k)
                v = $0; sub(/^[ \t]*"[a-z_0-9]+"[ \t]*:[ \t]*/, "", v); sub(/[^0-9.].*/, "", v)
                if (phase == 1) {
                    if (p == "vram.size" && k == "value")                   s_vram[gpu] = v
                    # v1.68.26：ROCm 10: limit.ppt0.max_power_limit；ROCm 7: limit.max_power
                    if (p == "limit.ppt0.max_power_limit" && k == "value")  s_maxpwr[gpu] = v
                    if (p == "limit.max_power" && k == "value")             s_maxpwr[gpu] = v
                }
                if (phase == 2) {
                    if (p == "power.socket_power" && k == "value")   m_pwr[gpu] = v
                    if (p == "temperature.hotspot" && k == "value")  m_hot[gpu] = v
                    if (p == "temperature.edge" && k == "value")     m_edge[gpu] = v
                    if (p == "temperature.mem" && k == "value")      m_tmem[gpu] = v
                    if (p == "usage.gfx_activity" && k == "value")   m_use[gpu] = v
                    if (p == "ecc" && k == "total_correctable_count")     m_ce[gpu] = v
                    if (p == "ecc" && k == "total_uncorrectable_count")   m_ue[gpu] = v
                }
                next
            }
        }
        END {
            if (maxg < 0) exit 1
            inv = "{"
            for (g = 0; g <= maxg; g++) {
                if (g > 0) inv = inv ","
                # v1.68.35：ROCm 7.2.4 的 asic.market_name 对 MI355X 返回泛称「AMD Radeon Graphics」
                #   （ROCm 7.0.2 / 10.1.0 正常）——泛称/N/A 时用 board.product_name 兜底
                #   （同一张卡在这里是「AMD Instinct MI355 AC OAM」）。
                nm = s_name[g]
                if (nm == "" || nm == "N/A" || nm == "AMD Radeon Graphics" || nm == "Radeon Graphics" || nm == "AMD Radeon") {
                    if (s_bprod[g] != "") nm = s_bprod[g]
                }
                bytes = sprintf("%.0f", (s_vram[g] + 0) * 1048576)
                tmem = (m_tmem[g] == "" ? "N/A" : m_tmem[g])
                # v1.68.26：junction 用 hotspot（无则 edge → mem）——与 rocm-smi 的
                #   "Temperature (Sensor junction) (C)"（=热热点）同语义；memory 单列
                thot = (m_hot[g] != "" ? m_hot[g] : (m_edge[g] != "" ? m_edge[g] : tmem))
                pwr  = (m_pwr[g] == "" ? "N/A" : m_pwr[g])
                use  = (m_use[g] == "" ? "N/A" : m_use[g])
                inv = inv sprintf("\"card%d\": {\"Card Series\": \"%s\", \"Unique ID\": \"%s\", \"VRAM Total Memory (B)\": \"%s\", \"Temperature (Sensor junction) (C)\": \"%s\", \"Temperature (Sensor memory) (C)\": \"%s\", \"Current Socket Graphics Package Power (W)\": \"%s\", \"GPU use (%%)\": \"%s\"}", g, nm, s_uid[g], bytes, thot, tmem, pwr, use)
            }
            print inv "}"
            full = "{"
            for (g = 0; g <= maxg; g++) {
                if (g > 0) full = full ","
                full = full sprintf("\"card%d\": {\"PCI Bus\": \"%s\", \"VBIOS version\": \"%s\", \"Serial Number\": \"%s\", \"Driver version\": \"%s\", \"Max Graphics Package Power (W)\": \"%s\"}", g, s_bdf[g], s_vbios[g], s_sn[g], s_drv[g], s_maxpwr[g])
            }
            print full "}"
            ras = ""
            for (g = 0; g <= maxg; g++)
                ras = ras (g > 0 ? " " : "") sprintf("card%d: SINGLE_ECC %d DOUBLE_ECC %d", g, m_ce[g] + 0, m_ue[g] + 0)
            print ras
        }
    ' "$src") || true
    [ -z "$_o" ] && return 1
    local _l1 _l2 _l3
    _l1=$(printf '%s\n' "$_o" | sed -n '1p')
    _l2=$(printf '%s\n' "$_o" | sed -n '2p')
    _l3=$(printf '%s\n' "$_o" | sed -n '3p')
    [ -z "$_l1" ] && return 1
    { echo "# rocm-smi 风格平铺 JSON（v1.68.0 由 amd-smi static/metric 转换）"; echo "$_l1"; } > "$out_inv"
    { echo "# showallinfo 等效字段（v1.68.0 由 amd-smi static 转换）"; echo "$_l2"; } > "$out_full"
    { echo "# AMD RAS（v1.68.0 由 amd-smi metric ecc 转换）"; echo "$_l3"; } > "$out_ras"
    return 0
}
