#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""scan_ip_bmc.py — SSH 登录 Linux 主机读取其 BMC（带外）地址。

用途：tools/win/scan_ip.ps1 -Cred 的助手——把「主机 IP ↔ BMC IP」对应起来。
调用方式（由 scan_ip.ps1 设置环境变量后调用，密码不进命令行参数）:
    SCAN_BMC_HOSTS=192.168.1.10,192.168.1.11
    SCAN_BMC_CREDS=root/123456,ubuntu/abc
    python scan_ip_bmc.py
输出（每行一条，制表符分隔）:
    192.168.1.10<TAB>192.168.1.254 (ch8)
    192.168.1.11<TAB>认证失败
可能的结果文案：认证失败 / SSH 超时或拒绝 / 无 ipmitool / 无 BMC 地址 /
              权限不足（非 root 且无 sudo -n） / 查询超时
"""
import os
import sys
from concurrent.futures import ThreadPoolExecutor

HOSTS = [h.strip() for h in os.environ.get("SCAN_BMC_HOSTS", "").split(",") if h.strip()]
CREDS = []
for item in os.environ.get("SCAN_BMC_CREDS", "").split(","):
    item = item.strip()
    if "/" not in item:
        continue
    u, p = item.split("/", 1)
    if u:
        CREDS.append((u, p))

REMOTE_SCRIPT = r'''
SUDO=""
[ "$(id -u)" = "0" ] || SUDO="sudo -n"
if command -v ipmitool >/dev/null 2>&1; then
  for c in 1 2 3 4 5 6 7 8 9 10 11; do
    $SUDO ipmitool lan print $c 2>/dev/null | awk -F: -v ch=$c '
      /^IP Address/ && !/Source/ { gsub(/[ 	]/,"",$2); ip=$2 }
      /^IP Address Source/ { sub(/^[^:]*:[ 	]*/, ""); gsub(/[ 	]+$/, ""); src=$0 }
      END {
        if (ip != "" && ip != "0.0.0.0") {
          sub(/Address.*/, "", src)
          printf "CH%d=%s|%s\n", ch, ip, src
        }
      }
    '
  done
  echo "DONE"
else
  echo "NOIPMITOOL"
fi
'''


def probe(ip):
    try:
        import paramiko
    except ImportError:
        return "缺少 python paramiko"

    last_err = "认证失败"
    for (user, pw) in CREDS:
        cli = paramiko.SSHClient()
        cli.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        try:
            cli.connect(ip, username=user, password=pw, timeout=4,
                        banner_timeout=4, auth_timeout=4,
                        allow_agent=False, look_for_keys=False)
        except paramiko.AuthenticationException:
            last_err = "认证失败"
            try:
                cli.close()
            except Exception:
                pass
            continue
        except Exception:
            try:
                cli.close()
            except Exception:
                pass
            return "SSH 连接失败/超时"
        try:
            stdin, stdout, stderr = cli.exec_command("sh -s", timeout=15)
            stdin.write(REMOTE_SCRIPT)
            stdin.flush()
            try:
                stdin.channel.shutdown_write()
            except Exception:
                pass
            out = stdout.read().decode("utf-8", "replace")
            err = stderr.read().decode("utf-8", "replace")
            if stdout.channel.recv_exit_status() == -1:
                return "查询超时"
        except Exception:
            return "查询失败"
        finally:
            try:
                cli.close()
            except Exception:
                pass

        chans = []
        no_ipmi = False
        for line in out.splitlines():
            line = line.strip()
            if line.startswith("CH") and "=" in line:
                ch, _, val = line.partition("=")
                bip, _, bsrc = val.partition("|")
                chans.append((ch[2:], bip.strip(), bsrc.strip()))
            elif line == "NOIPMITOOL":
                no_ipmi = True
        if no_ipmi:
            return "无 ipmitool"
        if chans:
            out = []
            for ch, bip, bsrc in chans:
                out.append("%s (ch%s, %s)" % (bip, ch, bsrc) if bsrc else "%s (ch%s)" % (bip, ch))
            return " / ".join(out)
        if "sudo" in err.lower():
            return "权限不足（非 root 且无 sudo -n）"
        return "无 BMC 地址"
    return last_err


def main():
    if not HOSTS:
        return 0
    if not CREDS:
        for h in HOSTS:
            print("%s\t未提供账号密码" % h)
        return 0
    workers = min(8, len(HOSTS))
    with ThreadPoolExecutor(max_workers=workers) as ex:
        for (ip, res) in zip(HOSTS, ex.map(probe, HOSTS)):
            print("%s\t%s" % (ip, res))
    return 0


if __name__ == "__main__":
    sys.exit(main())
