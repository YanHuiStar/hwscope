# HwScope — Server Hardware Inspection & Data Collection System

![Version](https://img.shields.io/badge/Version-1.67.42-blue.svg) ![Platform](https://img.shields.io/badge/Platform-Linux%20x86__64%20%7C%20aarch64-lightgrey.svg) ![License](https://img.shields.io/badge/License-Apache%202.0-green.svg) ![GitHub](https://img.shields.io/badge/GitHub-YanHuiStar%2Fhwscope-181717.svg?logo=github)

面向 AI 基础设施运维与交付场景的**服务器硬件巡检系统**。适用于 NVIDIA HGX 平台、PCIe GPU 服务器、AMD Instinct、华为昇腾及无 GPU 机头。

服务器交付前的硬件核对通常靠人工逐台跑命令、抄录、比对配置单——一台机耗时半小时以上，且容易漏项。HwScope 把这件事收敛成一条命令：按组件粒度采集、自动生成结构化报告、按平台能力给出验收判定，全程只读，不改动任何硬件配置。

## 快速开始

```bash
# 一条命令完成采集 + 报告（未安装的工具，对应模块自动跳过）
sudo bash hwscope.sh
```

报告落在 `output/<机器ID>/`，浏览器直接打开 `hwscope_report.html` 即为交付版。

```bash
# 已有采集目录，只重新生成报告（只读，不重采）
bash report/report.sh output/<机器ID>

# 远程采集，目标机无需安装
bash tools/remote_collect.sh -H root@<target-IP>
```

模块选择、BMC 带外采集、Windows 运维机用法见 [docs/QUICKSTART.md](docs/QUICKSTART.md)。

## 能力概览

| 能力 | 说明 |
|------|------|
| 组件级采集 | 主板 / CPU / 内存 / GPU / NVSwitch / PCIe / 网络 / 存储 / 电源 / 风扇 / BMC / 固件 / 能耗 / OS，每类组件独立成模块 |
| 平台自动识别 | SXM 模组 / OAM / PCIe 卡 / 无 GPU 机头 / 通用服务器，按平台形态裁剪采集项 |
| 报告四件套 | JSON + Markdown + TXT + HTML，零依赖生成 |
| 配置表导出 | `hwscope_hwinfo.{md,html,csv}` —— 纯数据版配置表 + 逐件 SN，CSV 直接进 Excel / 台账 |
| 验收清单 | 按平台能力裁剪判定项；平台固有 N/A 折叠表尾且不计入「数据不足」；硬件概览自动生成配置单 |
| GPU 规格校验 | 内置显存额定规格库，覆盖 NVIDIA / AMD / Intel / 昇腾 / 国产加速卡；检测值与额定值交叉验证，疑似魔改或伪装标注 `⚠️` |
| 远程采集 | tar 推送执行回拉，Linux / WSL 与 Windows 原生运维机均支持（交互式密码，不落盘） |
| 配套运维 | 批次对比、时序基线、能耗采样、固件基线、批量运维、硬件压测（`test/`） |

## 帮助文档

| 文档 | 内容 |
|------|------|
| [docs/QUICKSTART.md](docs/QUICKSTART.md) | 快速开始：采集 / 报告 / 远程采集 |
| [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md) | 依赖环境安装：全景依赖表 / 厂商工具 / 发行版差异 |
| [docs/USAGE.md](docs/USAGE.md) | 使用指南：全部参数 / 运维工具 / 压测 |
| [docs/REPORT.md](docs/REPORT.md) | 报告与验收体系：四件套 / 判定项 / 条件驱动 N/A |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 架构：目录结构 / 模块 / 平台兼容 / 安全约定 |
| [docs/TOOLS.md](docs/TOOLS.md) | 配套工具（test/ 与 tools/，Linux/WSL） |
| [docs/WIN_TOOLS.md](docs/WIN_TOOLS.md) | Windows 运维机工具（tools/win/） |
| [docs/ROADMAP.md](docs/ROADMAP.md) | 路线图与版本归档 |

## 平台支持

- **采集**：Linux x86_64 / aarch64（root 或 sudo）
- **运维机工具**：Linux / WSL / Windows（`tools/win/`，零新依赖）
- **虚拟机**：除物理机外，VMware / KVM 等虚拟化环境可采集（无硬件的项自动 N/A）

## 依赖与许可证

| 工具 | 用途 | 必需/可选 |
|------|------|----------|
| `dmidecode` · `lspci` · `ipmitool` | 主板 / CPU / 内存 / PCIe / BMC 基础采集 | 必需（核心数据）|
| `nvidia-smi` · `nvswitch-audit` | GPU / NVSwitch 采集（`nvswitch-audit` 随 `nvidia-fabricmanager` 提供）| GPU 机器必需 |
| `smartctl` · `ethtool` · `ibstat` 等 | 存储 / 网络 / 光模块增强 | 可选，缺失自动跳过 |

> 工具未安装时，其对应模块以 `[SKIP]` 跳过，不影响整体采集；安装方法见 [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)（全景依赖表与厂商工具步骤）。
> **合规**：hwscope 以进程调用方式使用上述工具，不修改、不捆绑、不分发；各工具版权归其作者。

[Apache License 2.0](LICENSE)
