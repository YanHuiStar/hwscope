# 第三方组件声明（Third-Party Notices）

本仓库分发以下第三方组件（**原样分发，未作任何修改**）。各组件仍受其自身许可约束；
本项目自身代码以 Apache License 2.0 授权（见 `LICENSE`）。

## PuTTY plink.exe

| 项 | 内容 |
|----|------|
| 文件 | `tools/win/bin/plink.exe` |
| 版本 | PuTTY 0.85（plink Release 0.85, 64-bit x86 Windows） |
| 来源 | <https://www.chiark.greenend.org.uk/~sgtatham/putty/latest.html> |
| SHA-256 | `969f36879d5716aa1a9811f43a6a6510e8f08372dbeb9695b810b9c776f39c75` |
| 许可 | MIT（PuTTY Licence） |
| 许可全文 | 见 `tools/win/bin/plink-LICENCE.txt`（含版权声明） |
| 用途 | `tools/win/scan_ip.ps1 -Cred` 的 SSH 后端（扫描主机并查询其 BMC 地址；无 Python 环境也能用） |
| 修改 | 无 |
| 下载驱动 | Windows 侧工具，不进入 Linux 采集镜像；不带进任何打包产物 |

PuTTY 许可要求在其副本中保留版权声明与许可声明——该声明以
`tools/win/bin/plink-LICENCE.txt` 原样随文件存放。
