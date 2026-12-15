#!/bin/bash
# =============================================================================
# HwScope — 报告在线预览
# report/tools/report_server.sh
# 用法: bash report/tools/report_server.sh [--port 8080] [--open] [--stop]
# 功能: 本地 HTTP 服务浏览历次报告归档（logs/report/）：自动解包各
#       <SN>-<时间戳>-report.tar.gz 到 web 缓存目录，生成索引页，点开即见 HTML 报告。
# 场景: 交付现场/内部巡检快速翻阅历史报告，无需逐个解压。
# 依赖: python3（http.server，系统自带）— 零新依赖
# =============================================================================

#EN: report_server.sh — serve generated reports over HTTP for on-line preview
#EN:
#EN: Unpacks report archives into a web root, writes an index page and starts a lightweight
#EN: python3 http.server so a colleague can open a report in a browser instead of receiving a
#EN: tarball.
#EN:
#EN: Usage:
#EN:   bash report/tools/report_server.sh               # unpack + serve, print the URL
#EN:   bash report/tools/report_server.sh --port 8081
#EN:   bash report/tools/report_server.sh --stop        # stop the running server
#EN:   bash report/tools/report_server.sh -h [zh]
#EN:
#EN: Options:
#EN:   --port <N>          listening port (default 8000)
#EN:   --token <str>       require ?token=<str> in the URL (simple access control)
#EN:   --open              open the browser after starting
#EN:   --stop              stop the server started earlier
#EN:   -h, --help [en|zh]  this help (default English)
#EN:
#EN: Security:
#EN:   - Binds 127.0.0.1 by design: reports carry real SN/MAC/BMC IPs and must not be exposed
#EN:     to the LAN without authentication. Do not change the bind address.
#EN:
#EN: Language: `-h zh` / `--help=zh` / HWSCOPE_LANG=zh.
#EN:


# 统一帮助（默认英文；`-h zh` / `--help=zh` / HWSCOPE_LANG=zh 切中文）——实现见 lib/help.sh
HELP_LIB="$(cd "$(dirname "$0")/.." && pwd)/lib/help.sh"
[ -f "$HELP_LIB" ] || HELP_LIB="$(cd "$(dirname "$0")/../.." && pwd)/lib/help.sh"
if [ -f "$HELP_LIB" ]; then
    . "$HELP_LIB"
    parse_help "$@"
fi
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
ARCHIVE_DIR="${SCRIPT_DIR}/logs/report"
WEB_DIR="${ARCHIVE_DIR}/web"
PORT=8080; OPEN=0; TOKEN=""
# v1.54.38（审查 L3/M5）：
#   L3 —— 归档名/SN 直接拼进索引 HTML 未转义（当前 SN 已被清洗为 [A-Za-z0-9_-]，
#          属纵深防御，仍统一过 html_esc）
#   M5 —— 服务仅绑 127.0.0.1（v1.33.1 已修），但无鉴权：多用户运维机上任何本地进程都能读。
#          默认保持"点开即看"，需要时用 --token 生成一次性口令（?token=xxx）
html_esc() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e "s/'/\&#39;/g"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --port) [ -n "${2:-}" ] || { echo "[ERROR] --port 需要端口号（如 --port 8081）"; exit 1; }
                PORT="$2"; shift 2 ;;
        --token) [ -n "${2:-}" ] || { echo "[ERROR] --token 需要令牌字符串"; exit 1; }
                 TOKEN="$2"; shift 2 ;;
        --open) OPEN=1; shift ;;
        --stop) ACTION=stop; shift ;;
        -h|--help|--help=*|-help) parse_help "$@" ;;
        *) ACTION="${1:-start}"; shift ;;
    esac
done
[ -z "${ACTION:-}" ] && ACTION=start
PID_FILE="${WEB_DIR}/report_server.pid"

usage() {
    echo "用法: bash report/tools/report_server.sh [--port 8080] [--open] [--stop]"
    echo "  --port N    HTTP 端口（默认 8080）"
    echo "  --open      自动打开浏览器"
    echo "  --stop      停止服务"
    echo "服务目录: ${ARCHIVE_DIR}/（自动解包各 -report.tar.gz 到 web/ 缓存）"
}

# ─── 构建 web 缓存 + 索引页 ───
build_web() {
    mkdir -p "$WEB_DIR"
    # 解包各报告归档（已存在则跳过）
    local n=0
    for f in "${ARCHIVE_DIR}"/*-report.tar.gz; do
        [ -f "$f" ] || continue
        base=$(basename "$f" .tar.gz)
        if [ ! -d "${WEB_DIR}/${base}" ]; then
            mkdir -p "${WEB_DIR}/${base}"
            # v1.68.9（审查 P-14）：解包失败不能静默——删掉空目录，否则以后每次都被"目录已存在"跳过
            if tar xzf "$f" -C "${WEB_DIR}/${base}" 2>/dev/null; then
                n=$((n+1))
            else
                rmdir "${WEB_DIR}/${base}" 2>/dev/null || rm -rf "${WEB_DIR}/${base}" 2>/dev/null
                echo -e "[0;33m[WARN] 归档解包失败，已跳过: $(basename "$f")[0m" >&2
            fi
        fi
    done
    # 索引页
    {
        echo "<!DOCTYPE html><html lang=zh><head><meta charset=utf-8>"
        echo "<title>HwScope 报告归档</title>"
        echo "<style>body{font-family:system-ui,sans-serif;margin:2em;max-width:900px}"
        echo "h1{color:#0b5394}table{border-collapse:collapse;width:100%}"
        echo "th,td{border:1px solid #ccc;padding:8px;text-align:left}"
        echo "th{background:#e8f0fe}a{color:#0b5394;text-decoration:none}"
        echo ".na{color:#999}</style></head><body>"
        echo "<h1>HwScope 报告归档</h1><p>生成时间: $(date '+%Y-%m-%d %H:%M:%S') · 服务: report_server.sh</p>"
        echo "<table><tr><th>机器/归档</th><th>报告</th><th>验收清单</th></tr>"
        for d in "${WEB_DIR}"/*/; do
            [ -d "$d" ] || continue
            name=$(basename "$d")
            # 机器名 = SN（归档名格式 <SN>-<TS>-report）
            sn=$(echo "$name" | sed 's/-[0-9]\{14\}-report$//')
            # v1.68.9（审查 P-06）：html_esc 此前定义了从未调用 —— 名字进 HTML/属性前统一转义
            name_h=$(html_esc "$name")
            sn_h=$(html_esc "$sn")
            html="<span class=na>—</span>"; acc="<span class=na>—</span>"
            [ -f "${d}/hwscope_report.html" ] && html="<a href='${name_h}/hwscope_report.html'>HTML</a>"
            [ -f "${d}/hwscope_report.md" ] && html="${html} <a href='${name_h}/hwscope_report.md'>MD</a>"
            [ -f "${d}/hwscope_acceptance.html" ] && acc="<a href='${name_h}/hwscope_acceptance.html'>HTML</a>"
            [ -f "${d}/hwscope_acceptance.md" ] && acc="${acc} <a href='${name_h}/hwscope_acceptance.md'>MD</a>"
            # v1.63.0：硬件信息清单入口
            [ -f "${d}/hwscope_hwinfo.html" ] && acc="${acc} <a href='${name_h}/hwscope_hwinfo.html'>HW</a>"
            echo "<tr><td>${sn_h}</td><td>${html}</td><td>${acc}</td></tr>"
        done
        echo "</table></body></html>"
    } > "${WEB_DIR}/index.html"
    echo -e "\033[0;32m[OK] 索引页: ${WEB_DIR}/index.html（本次新解包 ${n} 个归档）\033[0m"
}

case "$ACTION" in
    help) usage ;;
    stop)
        if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            kill "$(cat "$PID_FILE")" 2>/dev/null
            rm -f "$PID_FILE"
            echo -e "\033[0;32m[OK] 已停止报告服务\033[0m"
        else
            rm -f "$PID_FILE"
            echo -e "\033[1;33m[INFO] 服务未在运行\033[0m"
        fi
        ;;
    start)
        command -v python3 >/dev/null 2>&1 || { echo -e "\033[0;31m[ERROR] 未安装 python3（需要 http.server）\033[0m"; exit 1; }
        [ -d "$ARCHIVE_DIR" ] || { echo -e "\033[1;33m[WARN] 归档目录不存在: ${ARCHIVE_DIR}（先跑一次采集生成报告归档）\033[0m"; mkdir -p "$ARCHIVE_DIR"; }
        if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            echo -e "\033[1;33m[WARN] 服务已在运行（pid $(cat "$PID_FILE")）；--stop 先停\033[0m"; exit 0
        fi
        build_web
        # 必须 --bind 127.0.0.1：python http.server 默认监听 0.0.0.0，会把含 SN/MAC 的报告无鉴权暴露局域网（v1.33.1 安全修复）
        # M5：--token 时用带口令校验的静态服务；默认仍是纯 http.server（点开即看）
        if [ -n "${TOKEN:-}" ]; then
            cat > "${WEB_DIR}/_auth_server.py" <<'PY'
import http.server, socketserver, sys, os, urllib.parse
PORT, TOKEN, ROOT = int(sys.argv[1]), sys.argv[2], sys.argv[3]
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **kw): super().__init__(*a, directory=ROOT, **kw)
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if q.get("token", [""])[0] != TOKEN:
            self.send_error(403, "token required"); return
        super().do_GET()
    def list_directory(self, path):     # 关闭目录列举，只提供已知文件
        self.send_error(403, "directory listing disabled")
        return None
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(("127.0.0.1", PORT), H) as httpd:
    httpd.serve_forever()
PY
            nohup python3 "${WEB_DIR}/_auth_server.py" "$PORT" "$TOKEN" "$WEB_DIR" > "${WEB_DIR}/server.log" 2>&1 &
        else
            nohup python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WEB_DIR" > "${WEB_DIR}/server.log" 2>&1 &
        fi
        echo $! > "$PID_FILE"
        sleep 1
        if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            if [ -n "${TOKEN:-}" ]; then
                echo -e "\033[0;32m[OK] 报告预览服务（需口令）: http://127.0.0.1:${PORT}/?token=${TOKEN}\033[0m"
            else
                echo -e "\033[0;32m[OK] 报告预览服务: http://127.0.0.1:${PORT}/\033[0m"
                echo "     提示：报告含 SN/MAC/BMC IP，多人共用的运维机建议加 --token <口令> 再启动"
            fi
            [ "$OPEN" -eq 1 ] && { command -v xdg-open >/dev/null 2>&1 && xdg-open "http://127.0.0.1:${PORT}/" >/dev/null 2>&1 || true; }
        else
            echo -e "\033[0;31m[ERROR] 启动失败，日志: ${WEB_DIR}/server.log\033[0m"; rm -f "$PID_FILE"; exit 1
        fi
        ;;
    *) echo "未知动作: $ACTION"; usage; exit 1 ;;
esac
