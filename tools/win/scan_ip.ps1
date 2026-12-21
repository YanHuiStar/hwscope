<#
.SYNOPSIS
  局域网 IP 扫描 — 网线直连服务器时找 BMC/网口 IP
.DESCRIPTION
  并发 Ping 整个网段 + ARP 表关联 MAC，快速找出在线主机。
  场景：笔记本用网线直连服务器 BMC 管理口或网口，不接屏幕、
  不知道服务器是否设了固定 IP 时，用它扫出网段里所有活着的设备。
  在线设备的 MAC 会出现在 ARP 表，TTL 可辅助判断系统类型。
.PARAMETER Subnet
  扫描网段，如 192.168.1（默认自动取本机有线网卡所在网段）
.PARAMETER Range
  扫描范围，如 1-254（默认 1-254）
.PARAMETER Ports
  端口探测列表（默认 22,80,443,623,5900）。
    22    SSH（Linux 主机 / 服务器 OS）
    443/80  Web 管理界面（BMC / 交换机 / 存储）
    623   IPMI（带外 BMC 的标志性端口；标准为 UDP，这里用 TCP 连接仅探"该 IP 是否在 623 上有监听/拒绝行为"，不能作为 BMC 的充分证据）
    5900  VNC/KVM 远程控制台
    用 -NoPortScan 关闭端口探测（退回纯 ping 扫描，更快）
.PARAMETER PortTimeout
  单端口连接超时毫秒（默认 600）。内网直连可降到 300 提速。
.PARAMETER Csv
  额外导出 CSV（IP,MAC,TTL,端口,类型），便于盘点留档
.PARAMETER Cred
  可选：SSH 账号/密码，格式 账号/密码（多个用逗号分隔、按顺序尝试），如 root/123456。
  给定时：对「22 端口开着」的主机尝试 SSH 登录，在远端执行 ipmitool lan print 1..11 读出该机的
  BMC 地址，并在结果表新增「BMC」列 + 末尾打印「主机 ↔ BMC」对应清单（方便知道哪个带内 IP
  对应哪个带外 BMC）。一台机开了多个 BMC 通道（带外 + 共享/OCP）会出现多个 IP：按 ipmitool
  读到的各通道地址归并成「同机」分组（同一台机器的 IP 标同一个 G 编号，见结果表「同机」列与
  末尾「BMC 查询成功」表下的 G 说明）。密码只经环境变量传给助手脚本 scan_ip_bmc.py，不进
  命令行、不写 CSV。
  SSH 后端：优先仓库自带 tools\win\bin\plink.exe（PuTTY，MIT）；没有时用本机 python+paramiko，
  有 python 缺 paramiko 会自动 pip install paramiko，装不上/都没有则提示原因并跳过 BMC 查询。
.EXAMPLE
  .\scan_ip.ps1                     # 扫本机有线网卡网段（含端口识别）
  .\scan_ip.ps1 -Subnet 192.168.1   # 扫指定网段
  .\scan_ip.ps1 -Subnet 192.168.0 -Range 100-200
  .\scan_ip.ps1 -NoPortScan         # 只找在线主机（快）
  .\scan_ip.ps1 -Subnet 192.168.22 -Csv .\scan.csv
  .\scan_ip.ps1 -Subnet 192.168.22 -Cred root/123456   # 顺带查各 SSH 主机的 BMC 地址
#>
param(
    [string]$Subnet = "",
    [string]$Range = "1-254",
    [string]$Ports = "22,80,443,623,5900",
    [switch]$NoPortScan,
    [int]$PortTimeout = 600,
    [string]$Csv = "",
    [string]$Cred = ""
)

# 输出 UTF-8（配合 .bat 的 chcp 65001，也便于管道/重定向）
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ErrorActionPreference = "Stop"

# ── 自动取网段（优先有线，回退任意 Up 网卡） ──
if (-not $Subnet) {
    $adapter = Get-NetAdapter | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch "Virtual|Loopback|Wireless|Wi-?Fi|Bluetooth|蓝牙" } | Select-Object -First 1
    if (-not $adapter) { $adapter = Get-NetAdapter | Where-Object { $_.Status -eq "Up" } | Select-Object -First 1 }
    $addr = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "169.254*" } | Select-Object -First 1
    if (-not $addr) {
        Write-Host "无法确定本机网段（网卡无有效 IP）。请用 -Subnet 指定，如: .\scan_ip.ps1 -Subnet 192.168.1" -ForegroundColor Yellow
        exit 1
    }
    $Subnet = $addr.IPAddress.Substring(0, $addr.IPAddress.LastIndexOf('.'))
    Write-Host "[网卡] $($adapter.Name)  ($($adapter.InterfaceDescription))" -ForegroundColor Cyan
    Write-Host "[网段] 自动检测: $Subnet.x" -ForegroundColor Cyan
}

# ── 解析网段与范围 ──
# v1.49.22：原来 `$Subnet.TrimEnd('.').TrimEnd('/24')` —— TrimEnd 的参数是**字符集**（'/', '2', '4'），
#   会把网段尾部的 2/4 一起削掉：192.168.2 → 192.168.、192.168.12 → 192.168.1、192.168.4 → 192.168.（实测）。
#   自动检测路径直接取网卡 IP，于是 192.168.2.x 主机会被扫成 192.168..1，SendPingAsync 对非法 IP 静默返回空
#   → 工具安静地报"在线主机 0 个"。改为先剥 /NN 后缀，再 TrimEnd('.')。
if ($Subnet -match '^(.*)/\d+$') { $Subnet = $Matches[1] }
$s = $Subnet.TrimEnd('.')
if ($s -match '/') { $s = ($s -split '/')[0] }
try { $start, $end = ($Range -split '-') | ForEach-Object { [int]$_ } } catch {
    Write-Host "范围格式错误: $Range（应为 1-254）" -ForegroundColor Yellow; exit 1
}
if ($start -lt 1) { $start = 1 }; if ($end -gt 254) { $end = 254 }

Write-Host "扫描 $s.$start - $s.$end ..." -ForegroundColor Cyan
$sw = [System.Diagnostics.Stopwatch]::StartNew()

# ── 并发 Ping（SendPingAsync，254 个约 3-6 秒；每个 IP 独立 Ping 实例，同一实例不允许并发） ──
$tasks = @{}
for ($i = $start; $i -le $end; $i++) {
    $ip = "$s.$i"
    $tasks[$ip] = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($ip, 800)
}
$alive = @{}
foreach ($ip in $tasks.Keys) {
    $reply = $tasks[$ip].Result
    if ($reply.Status -eq 'Success') { $alive[$ip] = $reply }
}
$sw.Stop()

# ── ARP 表关联 MAC ──
$arpMap = @{}
foreach ($line in (arp -a)) {
    if ($line -match '^\s*(\d+\.\d+\.\d+\.\d+)\s+([0-9a-f\-]{17})\s+(\S+)') {
        $arpMap[$matches[1]] = $matches[2]
    }
}

# ── 端口探测（识别 SSH / BMC Web / IPMI / KVM）──
#   为什么放在这里：ping 只能证明"活着"，分不清是服务器 OS、BMC 管理口还是交换机。
#   端口才是判据：22=SSH、443/80=Web 管理、623=IPMI、5900=KVM。
#   实现要点：先把所有 (IP,端口) 的 ConnectAsync 全部发起（异步并行），再统一按**全局截止时间**
#   等待——逐个 host 串行连接会让 254 个 IP 各等 600ms，扫一轮要几分钟。
$openPorts = @{}
$portList = @()
if (-not $NoPortScan) {
    $portList = @($Ports -split '[, ]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ } | Select-Object -Unique)
}
if ($portList.Count -gt 0 -and $alive.Count -gt 0) {
    Write-Host "探测端口 $($portList -join ',')（超时 ${PortTimeout}ms）..." -ForegroundColor Cyan
    $conns = New-Object System.Collections.ArrayList
    foreach ($ip in $alive.Keys) {
        foreach ($pt in $portList) {
            $c = New-Object System.Net.Sockets.TcpClient
            try {
                $t = $c.ConnectAsync($ip, $pt)
                [void]$conns.Add([PSCustomObject]@{ IP = $ip; Port = $pt; Client = $c; Task = $t })
            } catch {
                try { $c.Close() } catch { }
            }
        }
    }
    $deadline = [DateTime]::UtcNow.AddMilliseconds($PortTimeout)
    foreach ($cn in $conns) {
        $left = [int]($deadline - [DateTime]::UtcNow).TotalMilliseconds
        if ($left -lt 1) { $left = 1 }
        $ok = $false
        try { $ok = ($cn.Task.Wait($left) -and $cn.Client.Connected) } catch { $ok = $false }
        if ($ok) {
            if (-not $openPorts.ContainsKey($cn.IP)) { $openPorts[$cn.IP] = @() }
            $openPorts[$cn.IP] += $cn.Port
        }
        try { $cn.Client.Close() } catch { }
    }
}

# 设备类型判定（**只按端口推断，不猜型号**；拿不准就如实写"未确定"）
function Get-DeviceKind {
    param([int[]]$OpenPorts, [int]$Ttl)
    $hasSsh = $OpenPorts -contains 22
    $hasWeb = ($OpenPorts -contains 443) -or ($OpenPorts -contains 80)
    $hasIpmi = $OpenPorts -contains 623
    $hasKvm = $OpenPorts -contains 5900
    if ($hasIpmi -and $hasSsh) { return '服务器（BMC+SSH 同网段）' }
    if ($hasIpmi -and $hasWeb) { return '服务器带外 BMC（Web+623）' }
    if ($hasIpmi) { return 'BMC/IPMI 设备（623）' }
    if ($hasSsh -and $hasWeb) { return '服务器/设备（SSH+Web）' }
    if ($hasSsh) { return 'Linux/Unix 主机（SSH）' }
    if ($hasWeb) { return 'Web 管理设备（80/443）' }
    if ($hasKvm) { return 'KVM/VNC 控制台（5900）' }
    if ($Ttl -gt 128) { return '可能网络设备（仅 ICMP）' }
    return '仅 ICMP（端口被过滤）'
}

# ── v1.68.8：-Cred 给定时，对可 SSH 的主机查询 BMC 地址（主机 IP ↔ BMC IP 对应） ──
#    SSH 后端优先级（都不影响扫描本身，缺了只 WARN）：
#      ① tools\win\bin\plink.exe —— 仓库自带 PuTTY plink（MIT，见 docs/NOTICE.md），不依赖 Python
#      ② python + paramiko —— 没有 plink 时用；有 python 缺 paramiko 会自动 pip install paramiko，
#         装不上就明说原因并跳过 BMC 查询
$bmcMap = @{}
if ($Cred -and $openPorts.Count -gt 0) {
    $sshHosts = @()
    # v1.68.10：只对「Linux/Unix 主机（SSH）」这类做 SSH 查询（有 22、且没有 Web/IPMI 端口）。
    #   带 443/623 的多为 BMC 或服务器带外地址 —— 对它们试 SSH 只会得到成片「认证失败」。
    foreach ($k in $openPorts.Keys) {
        $op = @($openPorts[$k])
        if (($op -contains 22) -and (-not ($op -contains 443)) -and (-not ($op -contains 80)) -and (-not ($op -contains 623))) {
            $sshHosts += $k
        }
    }
    $sshHosts = @($sshHosts | Sort-Object { [int]($_ -split '\.')[-1] })
    if ($sshHosts.Count -gt 0) {
        Write-Host "查询 BMC 地址（SSH 登录 $($sshHosts.Count) 台；账号/密码来自 -Cred）..." -ForegroundColor Cyan
        $eap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"      # 原生程序 stderr 不炸（见 v1.68.7）

        $plink = Join-Path $PSScriptRoot "bin\plink.exe"
        $py = $null
        $backend = $null

        if (Test-Path $plink) {
            $backend = "plink"
        } else {
            # ② python + paramiko：先找 python（多个候选逐个试），缺 paramiko 自动装
            $cands = @()
            foreach ($n in @("python", "python3", "py")) {
                foreach ($c in @(Get-Command $n -All -ErrorAction SilentlyContinue)) { $cands += $c.Source }
            }
            $cands = @($cands | Select-Object -Unique)
            $pyNoMod = $null
            foreach ($exe in $cands) {
                $null = & $exe -c "import paramiko" 2>&1
                if ($LASTEXITCODE -eq 0) { $py = $exe; break }
                if (-not $pyNoMod) { $pyNoMod = $exe }
            }
            if (-not $py -and $pyNoMod) {
                Write-Host "[INFO] python 已安装（$pyNoMod）但缺 paramiko —— 尝试自动安装 pip install paramiko ..." -ForegroundColor Cyan
                $null = & $pyNoMod -m pip install --quiet --disable-pip-version-check paramiko 2>&1
                $pipRc = $LASTEXITCODE
                $null = & $pyNoMod -c "import paramiko" 2>&1
                if ($LASTEXITCODE -eq 0) { $py = $pyNoMod; Write-Host "[INFO] paramiko 安装完成" -ForegroundColor Cyan }
                else { Write-Host "[WARN] 已安装 python 但 paramiko 自动安装失败（pip 退出码 $pipRc）——跳过 BMC 查询；可手动执行: `"$pyNoMod`" -m pip install paramiko" -ForegroundColor Yellow }
            }
            if ($py) { $backend = "python" }
            elseif (-not $cands.Count) {
                Write-Host "[WARN] 未找到 SSH 后端：无 tools\win\bin\plink.exe，本机也没有 python —— 跳过 BMC 查询" -ForegroundColor Yellow
            }
        }

        if ($backend -eq "plink") {
            # 远端脚本：逐通道读 ipmitool lan print（非 root 试 sudo -n）
            $rscript = @"
SUDO=""
[ "`$(id -u)" = "0" ] || SUDO="sudo -n"
if command -v ipmitool >/dev/null 2>&1; then
  for c in 1 2 3 4 5 6 7 8 9 10 11; do
    `$SUDO ipmitool lan print `$c 2>/dev/null | awk -F: -v ch=`$c '
      /^IP Address/ && !/Source/ { gsub(/[ 	]/,"",`$2); ip=`$2 }
      /^IP Address Source/ { sub(/^[^:]*:[ 	]*/, ""); gsub(/[ 	]+`$/, ""); src=`$0 }
      END {
        if (ip != "" && ip != "0.0.0.0") {
          sub(/Address.*/, "", src)            # "DHCPAddress" → DHCP；"StaticAddress" → Static
          printf "CH%d=%s|%s\n", ch, ip, src
        }
      }
    '
  done
  echo "DONE"
else
  echo "NOIPMITOOL"
fi
"@
            # 远端 sh 必须用 LF（CRLF 会让 sh -s 报错）
            # 另外 PowerShell 往原生命令管道会补末尾 CRLF，会让最后一行 fi 粘上 CR，
            # dash 报 end of file unexpected (expecting fi) —— 所以先 TrimEnd 再补一个换行
            $rscript = ($rscript -replace "`r", "").TrimEnd() + "`n"
            # v1.68.11：不用 ssh-keyscan/ssh-keygen 取指纹（Windows 自带 ssh-keyscan 版本旧，
            #   不支持服务端偏好的 kex —— "choose_kex: unsupported KEX method sntrup761x25519…"，
            #   于是所有主机都拿不到 key）。改为向 plink 自己要：-batch 且不带 -hostkey 时，
            #   plink 会把 "The server's … key fingerprint is:  SHA256:…" 打在报错里 → 解析出来
            #   再带 -hostkey 连（TOFU：首次见到的这台主机密钥即被信任）。
            foreach ($ip in $sshHosts) {
                $res = ""
                # ① 先"问"主机指纹（hostkey 校验发生在认证之前，随便用第一个凭据的密码文件即可）
                $fp = $null
                $fc = "$Cred".Split(",")[0].Trim()
                if ($fc -match '/') {
                    $fu, $fpw = $fc -split '/', 2
                    $tmpProbe = [System.IO.Path]::GetTempFileName()
                    try {
                        [System.IO.File]::WriteAllText($tmpProbe, $fpw)
                        $probeOut = @($rscript | & $plink -batch -ssh -pwfile $tmpProbe -l $fu $ip "sh -s" 2>&1)
                        $ptxt = ($probeOut -join "`n")
                        if ($ptxt -match '(SHA256:[A-Za-z0-9+/=]+)') { $fp = $Matches[1] }
                    } finally {
                        Remove-Item $tmpProbe -Force -ErrorAction SilentlyContinue
                    }
                }
                if (-not $fp) { $bmcMap[$ip] = "拿不到主机密钥指纹（plink 未返回指纹）"; continue }
                foreach ($item in ($Cred -split ',')) {
                    $item = "$item".Trim(); if ($item -notmatch '/') { continue }
                    $u, $p = $item -split '/', 2
                    $tmp = [System.IO.Path]::GetTempFileName()
                    try {
                        [System.IO.File]::WriteAllText($tmp, $p)
                        $out = @($rscript | & $plink -batch -ssh -hostkey $fp -pwfile $tmp -l $u $ip "sh -s" 2>&1)
                        $txt = ($out -join "`n")
                        if ($txt -match 'Access denied|Authentication failed|Authentication rejected') { $res = "认证失败"; continue }
                        if ($txt -match 'Network error|timed out|Connection (refused|reset)|Unable to open connection|host key|Connection abandoned') { $res = "SSH 连接失败/超时"; break }
                        $chans = @()
                        foreach ($ln in $out) {
                            # v1.68.12：CH<ch>=<ip>|<source>（source: DHCP / Static，可空）
                            if ("$ln" -match '^CH(\d+)=([^|]+)\|(.*)$') {
                                $bn = $Matches[2].Trim(); $bs = $Matches[3].Trim()
                                if ($bs) { $chans += "$bn (ch$($Matches[1]), $bs)" }
                                else     { $chans += "$bn (ch$($Matches[1]))" }
                            }
                        }
                        if ($txt -match 'NOIPMITOOL') { $res = "无 ipmitool" }
                        elseif ($chans.Count -gt 0) { $res = ($chans -join ' / ') }
                        elseif ($txt -match 'sudo') { $res = "权限不足（非 root 且无 sudo -n）" }
                        else { $res = "无 BMC 地址" }
                        break
                    } finally {
                        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
                    }
                }
                if (-not $res) { $res = "认证失败" }
                $bmcMap[$ip] = $res
            }
        } elseif ($backend -eq "python") {
            $helper = Join-Path $PSScriptRoot "scan_ip_bmc.py"
            if (-not (Test-Path $helper)) {
                Write-Host "[WARN] 缺少助手脚本: $helper" -ForegroundColor Yellow
            } else {
                $env:SCAN_BMC_HOSTS = ($sshHosts -join ",")
                $env:SCAN_BMC_CREDS = $Cred
                try { $out = & $py $helper } catch { $out = @() }
                Remove-Item Env:SCAN_BMC_HOSTS -ErrorAction SilentlyContinue
                Remove-Item Env:SCAN_BMC_CREDS -ErrorAction SilentlyContinue
                foreach ($line in @($out)) {
                    if ("$line" -match "^\s*(\d+\.\d+\.\d+\.\d+)\t(.*)$") {
                        $bmcMap[$matches[1]] = $matches[2].Trim()
                    }
                }
            }
        }
        $ErrorActionPreference = $eap
    }
}

# ── v1.68.21：同机分组（哪些 IP 属于同一台机器） ──
#   问题：一台机启用多个 BMC 通道（带外 + 共享网口/OCP）会扫出多个 IP，主表各占一行，
#   看不出哪几个属于同一台机。依据 = -Cred 走 SSH 读到的 ipmitool lan print 1..11：
#   一台主机的所有 BMC 通道 IP 属同一台机器；若两台 SSH 主机读到同一 BMC IP（双网口同机），
#   同样并成一组。用并查集把「主机 IP ↔ BMC 通道 IP」连起来，每个连通分量 = 一台机器，
#   依次编号 G1/G2…；主表「同机」列所有成员填同一编号，末尾 G 说明列出主机与各通道地址。
#   没加 -Cred / 读不到 BMC 的机器无法判定归属（同机列 = —）。
$ipGroup = @{}       # IP -> G 编号
$hostChans = @{}     # 主机 IP -> @(@{IP;Ch;Src})
$groupRows = @()     # 逐通道行（组/主机/BMC/通道/来源）
if ($bmcMap.Count -gt 0) {
    foreach ($h in $bmcMap.Keys) {
        $v = "$($bmcMap[$h])"
        $chans = @()
        foreach ($m in [regex]::Matches($v, '(\d+\.\d+\.\d+\.\d+) \(ch(\d+)(?:,\s*([^)]*))?\)')) {
            $chans += [PSCustomObject]@{ IP = $m.Groups[1].Value; Ch = $m.Groups[2].Value; Src = $m.Groups[3].Value.Trim() }
        }
        if ($chans.Count -gt 0) { $hostChans[$h] = $chans }
    }
    $par = @{}
    $rootOf = { param($x) while ($par.ContainsKey($x) -and $par[$x] -ne $x) { $x = $par[$x] }; return $x }
    foreach ($h in $hostChans.Keys) {
        if (-not $par.ContainsKey($h)) { $par[$h] = $h }
        foreach ($c in $hostChans[$h]) {
            if (-not $par.ContainsKey($c.IP)) { $par[$c.IP] = $c.IP }
            $ra = & $rootOf $h; $rb = & $rootOf $c.IP
            if ($ra -ne $rb) { $par[$rb] = $ra }
        }
    }
    $gi = 0
    $rootLabel = @{}
    foreach ($h in @($hostChans.Keys | Sort-Object { [int]($_ -split '\.')[-1] })) {
        $r = & $rootOf $h
        if (-not $rootLabel.ContainsKey($r)) { $gi++; $rootLabel[$r] = "G$gi" }
        $g = $rootLabel[$r]
        $ipGroup[$h] = $g
        foreach ($c in $hostChans[$h]) {
            $ipGroup[$c.IP] = $g
            $groupRows += [PSCustomObject]@{ 组 = $g; 主机 = $h; BMC = $c.IP; 通道 = "ch$($c.Ch)"; 来源 = $c.Src }
        }
    }
}

# ── 输出结果 ──
Write-Host ""
Write-Host ("=" * 60)
Write-Host "在线主机 ($($alive.Count) 个，耗时 $($sw.Elapsed.TotalSeconds.ToString('0.0'))s)"
Write-Host ("=" * 60)
$results = @()
foreach ($ip in ($alive.Keys | Sort-Object { [int]($_ -split '\.')[-1] })) {
    $reply = $alive[$ip]
    $ttl = $reply.Options.Ttl
    $os = if ($ttl -le 64) { 'Linux/网络设备' } elseif ($ttl -le 128) { 'Windows' } else { '未知' }
    $mac = if ($arpMap.ContainsKey($ip)) { $arpMap[$ip] } else { '-' }
    $op = @()
    if ($openPorts.ContainsKey($ip)) { $op = @($openPorts[$ip] | Sort-Object) }
    $portStr = if ($op.Count -gt 0) { ($op -join ' ') } elseif ($portList.Count -gt 0) { '（无）' } else { '—' }
    $kind = if ($portList.Count -gt 0) { Get-DeviceKind -OpenPorts $op -Ttl $ttl } else { $os }
    if ($Cred -and $ipGroup.Count -gt 0) {
        $bmc = if ($bmcMap.ContainsKey($ip)) { $bmcMap[$ip] } else { '—' }
        $grp = if ($ipGroup.ContainsKey($ip)) { $ipGroup[$ip] } else { '—' }
        $results += [PSCustomObject]@{ IP = $ip; MAC = $mac; TTL = $ttl; 端口 = $portStr; 类型 = $kind; 同机 = $grp; BMC = $bmc }
    } elseif ($Cred) {
        $bmc = if ($bmcMap.ContainsKey($ip)) { $bmcMap[$ip] } else { '—' }
        $results += [PSCustomObject]@{ IP = $ip; MAC = $mac; TTL = $ttl; 端口 = $portStr; 类型 = $kind; BMC = $bmc }
    } else {
        $results += [PSCustomObject]@{ IP = $ip; MAC = $mac; TTL = $ttl; 端口 = $portStr; 类型 = $kind }
    }
}
$results | Format-Table -AutoSize

# 汇总（按判据分桶，便于快速挑出 BMC 与可 SSH 的主机）
if ($portList.Count -gt 0 -and $results.Count -gt 0) {
    $bmcCount = @($results | Where-Object { $_.端口 -match '(^| )623( |$)' }).Count
    $sshCount = @($results | Where-Object { $_.端口 -match '(^| )22( |$)' }).Count
    $webCount = @($results | Where-Object { $_.端口 -match '(^| )443( |$)' }).Count
    Write-Host ""
    Write-Host ("小结: 带 IPMI/623 $bmcCount 台 ｜ 可 SSH/22 $sshCount 台 ｜ 有 Web/443 $webCount 台") -ForegroundColor Cyan
    if ($Cred -and $bmcMap.Count -gt 0) {
        # v1.68.21：按「通道」逐行列出（旧版一台主机一行把多个通道挤在一格），并带「组」列
        $okHostN = $hostChans.Count
        Write-Host ""
        if ($groupRows.Count -gt 0) {
            Write-Host "BMC 查询成功（主机 → BMC 通道；同组 = 同一台机器）:" -ForegroundColor Cyan
            $groupRows | Sort-Object @{Expression = { [int]($_.组 -replace 'G', '') }}, @{Expression = { [int]($_.通道 -replace 'ch', '') }}, 主机 |
                Select-Object 组, 主机, BMC, 通道, 来源 | Format-Table -AutoSize
            # 每组一行：主机 + 该机全部 BMC 通道 IP（与主表「同机」列的 G 编号对应）
            foreach ($g in @($groupRows | Group-Object 组 | Sort-Object { [int]($_.Name -replace 'G', '') })) {
                $hs = @($g.Group | Select-Object -ExpandProperty 主机 -Unique)
                $bs = @($g.Group | ForEach-Object { if ($_.来源) { "$($_.BMC) ($($_.通道), $($_.来源))" } else { "$($_.BMC) ($($_.通道))" } } | Select-Object -Unique)
                Write-Host ("  {0} = 主机 {1} ← BMC {2}" -f $g.Name, ($hs -join ' / '), ($bs -join ' / ')) -ForegroundColor Gray
            }
        } else {
            Write-Host "BMC 查询：无成功结果（原因见上表 BMC 列）" -ForegroundColor Yellow
        }
        $failN = $bmcMap.Count - $okHostN
        if ($failN -gt 0) {
            Write-Host ("  另有 $failN 台未查到（认证失败/连接失败等，见上表 BMC 列）") -ForegroundColor Gray
        }
    }
}

if ($Csv) {
    try {
        $results | Export-Csv -Path $Csv -NoTypeInformation -Encoding UTF8
        Write-Host "已导出: $Csv" -ForegroundColor Green
    } catch {
        Write-Host "CSV 导出失败: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}
Write-Host ""
Write-Host "提示:" -ForegroundColor Cyan
Write-Host "  1. 在线设备里 TTL 64 + MAC 带常见 BMC 厂商前缀的，很可能是服务器 BMC" -ForegroundColor Gray
Write-Host "  2. 用 .\detect_bmc.ps1 -Hosts 进一步确认哪个是 BMC" -ForegroundColor Gray
Write-Host "  3. 直连时若本机网卡没 IP，先跑 .\nic_switch.ps1 -Action Set 设个同网段 IP" -ForegroundColor Gray
Write-Host "  4. 端口判据: 623 是 IPMI 的标志性端口（BMC 带外）；22 是 SSH；443/80 是 Web 管理" -ForegroundColor Gray
Write-Host "  5. 想直接看「主机 ↔ 它自己的 BMC」：加 -Cred root/123456（走 SSH 远端读 ipmitool lan print）" -ForegroundColor Gray
Write-Host "  6. 一台机开了多个 BMC 通道（带外 + 共享/OCP）会出多个 IP：加 -Cred 后看结果表「同机」列，" -ForegroundColor Gray
Write-Host "     同一 G 编号即同一台机器（G 说明 = 主机 + 该机各通道，见「BMC 查询成功」表下方）" -ForegroundColor Gray
Write-Host "     623 标准走 UDP，本工具用 TCP 连接探测——能连上/被拒绝说明该端口有响应，连不上不代表没有 BMC" -ForegroundColor DarkGray
Write-Host "     要确认 BMC 身份请用 .\detect_bmc.ps1（读 Redfish/IPMI 指纹），端口只是初筛" -ForegroundColor DarkGray
