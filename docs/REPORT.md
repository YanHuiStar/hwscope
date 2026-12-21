# 报告与验收体系

> [← 返回 README](../README.md) · 使用入口见 [QUICKSTART.md](QUICKSTART.md) / [USAGE.md](USAGE.md)
>
> 报告是 HwScope 的交付物本体，实现为独立模块 `report/`：入口 `report/report.sh`，目录划分与装配方式见 [report/README](../report/README.md)。报告只读解析采集日志，不重新采集，可对同一份采集目录反复生成。

## 1. 报告四件套

对采集目录生成以下四个文件（默认一次全出；`--json` / `--md` / `--txt` / `--both` 可限定格式，其中 `--md` 会同时生成 HTML）：

| 文件 | 内容 | 用途 |
|------|------|------|
| `hwscope_report.json` | 结构化数据，保留全部字段（不随展示裁剪） | 程序消费、批量对比、归档 |
| `hwscope_report.md` | 完整报告，含全部明细表与附录 | 归档、评审、变更记录 |
| `hwscope_report.txt` | 纯文本版，字段按标签对齐 | 终端查看、邮件正文 |
| `hwscope_report.html` | 卡片分区、状态着色、侧栏目录、打印友好，零外部依赖 | 浏览器交付、交接 |

**HTML 渲染约定**（`report/lib/md2html.awk`，MD/JSON 结构不受影响）：

**HTML 文档标题与章节名（v1.60.7）**：`md2html.awk` 的 `<title>` 取 Markdown 首个 H1
（预读文件，不看 `<head>` 输出时机），因此 `hwscope_report.html` 与 `hwscope_acceptance.html`
的浏览器标签/打印页眉各自不同，不会再都叫「HwScope 硬件巡检报告」。验收清单的一级章节名
同步精简为「硬件概览」——原「硬件概览（配置单，自动生成自检测数据）」里的括号属实现自述，
交付文档不需要。


| 元素 | 规则 |
|------|------|
| 状态着色 | 仅当单元格**以状态词开头**（`FAIL`/`WARN`/`PASS`/`N/A` 及对应图标）时着色；首列（行标签）不参与着色。避免「判定规则」等说明性文字被误染为失败态 |
| 引用块（`>`） | 三档语义：裸 `>` 为提示（中性灰蓝）、`> ⚠️` 为注意（琥珀）、`> ❌` 为异常（红）。据此区分「正常现象说明」与「待处理告警」 |
| 代码块 | 固定 11.5 px 等宽、浅色底、横向滚动，用于 XID 原始行等长文本，避免默认字号撑破版式 |

验收清单（`hwscope_acceptance.{md,html}`）是**独立分支**，需另以 `--acceptance` 生成，详见 §7。

### 1.1 HTML 版式

- **响应式断点**：≥1201 px 侧栏（130 px）与正文并排；≤1200 px 侧栏收窄至 120 px；≤1024 px 侧栏转为**顶部横向吸附条**（导航不再消失），并相应加大锚点留白（130 px，避免目标标题被吸附条遮挡）；≤760 px 收紧内边距与表格字号。
- **表格适配**：≤5 列窄表在容器宽度内自动换行，序号列与状态列不换行；≥6 列宽表放入 `.tw` 容器，并在 ≤1400 px 断点启用**横向滚动**（列宽保持自然，不使用 `table{display:block}` 压缩布局）；宽屏下容器可容纳，不触发滚动。
- **侧栏目录**：由 `##` 章节自动生成，使用统一短名（最长 4 字），`PCIe 链路明细（附录）` 之前插入附录分隔；完整标题见悬停 `title`。已映射的短名包括：`链路`（PCIe 拓扑与链路）、`链路明细`（PCIe 链路明细（附录））、`板载`（板载与外部接口）、`电源`（电源 PSU）、`RAID`（RAID 控制器）、`交换域`（NVSwitch 域（Fabric））、`HBA 明细`（主机总线适配器明细（HBA））。验收清单的短名为 `硬件概览` / `验收信息` / `验收项目` / `验收结论`。
- **锚点跳转**：章节 `id` 挂在 `section` 上，配合 `scroll-margin-top`，跳转后卡片停在距视口顶部 16 px。
- **打印 / PDF 版式**：`@page` 设为 **A4**；打印时隐藏侧栏与「↑ 顶部」按钮，复位屏幕态的侧栏让位与窄屏补偿；卡片改用 `#a0aec0` 实线边框，表头深色底以 `print-color-adjust: exact` 强制输出，表格复位为 `display: table`，卡片与表格行防跨页断开。上述规则**仅作用于 Ctrl+P / 打印预览**，不影响屏幕显示，也不改动 MD/JSON/TXT 内容。
- **不提供 `--pdf` 自动生成**：HTML 转 PDF 受卡片防跨页约束，长报告分页不连贯，暂不实现；需要 PDF 时由浏览器打印生成。

## 1b. 硬件信息清单（`hwscope_hwinfo.*`，v1.63.0）

交付件之一，**面向复制**：把配置与各配件序列号整理成可直接粘进配置单 / 资产台账 / 验收单的纯数据表。

| 文件 | 用途 |
|------|------|
| `hwscope_hwinfo.md` | 人读/复制的主件：硬件预览 + 逐类配件 SN 清单 |
| `hwscope_hwinfo.html` | 同上，浏览器查看（md2html 转换） |
| `hwscope_hwinfo.csv` | **全机 SN 总表**，UTF-8 带 BOM + CRLF，Excel 双击不乱码；列：`类别,位置/序号,型号/名称,SN,补充信息` |

生成：
```bash
bash report/report.sh <采集目录>            # 默认随报告一起生成（推荐）
bash report/report.sh <采集目录> --hwinfo   # 只生成硬件信息清单
```

**与验收清单「硬件概览」的区别（刻意分开，勿合并）**

| | 验收购清单 · 硬件概览 | 硬件信息清单 · 硬件预览 |
|---|---|---|
| 括号解释 | 有（额定/实际、合计容量、来源说明） | **无**，只写「型号 + 数量」 |
| 判定线索 | 有（未接管、口径差异等） | **无**（属判定，见验收项与报告正文） |
| GPU 数量 | 物理实装（PCI 枚举） | 物理实装（PCI 枚举），未接管的那张单列一行占位 |
| 用途 | 横向核对 + 判定 | 复制进配置单 / 台账 |

内容：硬件预览（准系统/CPU/内存/GPU/计算网卡/网卡/硬盘/电源/风扇）、整机与主板（SN/P/N/UUID/BIOS/BMC IP+MAC）、
CPU 逐颗、内存逐条、GPU 逐卡（含板号、PCI ID、BDF、VBIOS）、网卡逐口（含 MAC、PSID、固件、位置）、
硬盘逐块、电源逐颗、风扇逐组。空值统一 `—`；零新采集，全部取自既有解析结果。

预览行的**电源规格**：平台有 PSU FRU 时为「型号 + 额定容量」，无 FRU（只有传感器容量）时只显示额定容量（如 `3210W`）；仅当型号不止一种时才在每种后面带 `×N`，单一型号不写（数量已有独立列）。

## 1b-2. 模组底板 SN / HMC 小卡 SN（v1.67.0；结构拆分 v1.67.7）

**报告结构（v1.67.7 起）**：CPU 所在的主板与 GPU 所在的模组底板是**两张不同的物理板卡**，不再混在一张表里：

| 位置 | 内容 |
|------|------|
| `## 主板` 段 | 整机型号/SN/P/N + **主机基板型号 / 主机基板 SN / 主机基板 P/N**（SMBIOS Type 2 / FRU Builtin） |
| `## GPU 模组` 段（GPU 段之后） | 模组底板（型号/SN/P/N/**来源**）、HMC 小卡（型号/SN/来源）、GPU 模组与 NVSwitch/ConnectX 逐件清单（Redfish Chassis） |
| `## BMC` 段 | 只保留主机侧 FRU 表（PSU/PDB/FCB/IO 板等），加一行指针指向上面那段 |

采集来源（**人工录入 > IPMI FRU > Redfish**）：

| 目标 | 来源 A | 来源 B | 来源 C |
|------|--------|--------|--------|
| 模组底板 SN/P/N | `--gpu-baseboard-sn` / `conf` 人工录入 | IPMI FRU `GB_FRU`(DGX A100) / `GPU_MB_FRU`(B200/B300) / `HGX_Board*` | Redfish Chassis `ChassisType:Zone`；或 AMI BMC Web API `gpubaseboard_info`（v1.68.25，仅型号/PN、无 SN；实测 ASUS ESC N8-E11） |
| HMC（HGX 管理控制器） | Redfish Chassis Assembly `HGX_BMC_*` / Chassis 直查 `HGX_BMC_0` / IPMI FRU `HMC_FRU` / `--hmc-sn` 人工录入。三态呈现：有 SN ｜ 在位但 SN 未暴露（固件清单有 `HGX_FW_BMC_0`）｜ 未发现（列出已尝试路径） |
| HMC 小卡 SN | IPMI FRU `HMC_FRU`（ASUS） | Redfish Chassis `HGX_BMC_*`（Gigabyte B200 只有这条） | — |

**占位值过滤**：全 0、连号 `0123456789…`、全同字符（≥6 位）、`Not Specified` / `To Be Filled …` /
`Default string` 一律判「未填充」（实测某 B200 底板 SN/P/N 都是 25 个 0、FRU01 三字段都是
`01234567890123456789AB`）。占位值不写进概览，段内标「未填充」并附注说明；
JSON `hgx_board_sn_placeholder=true`。

> **Redfish 能力快照（v1.68.39）**：采集时顺手存三份只读快照——`bmc/redfish_service_root.log`（`/redfish/v1/`，顶层接口/服务清单）、`bmc/redfish_jsonschemas.log`（`/redfish/v1/JsonSchemas`，支持的 schema 清单）、`bmc/redfish_metadata.log`（`/redfish/v1/$metadata`，CSDL 架构定义，78~112KB）。均为单次 GET（4 台 BMC 实测每项 0.2~5s），与其它 Redfish 采集并行执行；用于事后判定某台机器发布/支持哪些 Redfish 接口与字段，不参与报告渲染。

> **带外清单（Redfish，v1.67.14）**：BMC 段新增一行「PCIe 设备 / 网卡 / 内存条 / 存储控制器 / Fabric / 软件组件」
> 的**条数**（来自 `bmc/redfish_extra.log`），用于和带内清单（lspci / ibstat / dmidecode / smartctl）对账；
> JSON 落 `bmc.redfish_extra_counts`。目前只给计数与逐件原始记录，交叉校验结论留待后续版本。

**验收清单**：HGX 平台（GPU ≥4 且 SXM/OAM 形态）追加一项 `GPU 模组底板 SN`——
取到 → PASS（带来源）；BMC 给占位值 → ℹ️ 提示（需向厂商索取）；查过但没取到 → ℹ️ 提示
（建议 `--gpu-baseboard-sn` 人工录入）；旧采集未含 Chassis 明细 → ℹ️ 提示（重采）。
该项**不计入「数据不足」**，非 HGX 平台不出现。


## 1c. 深度固件段（`--gpu-fw`，v1.64.0）

常规采集拿不到的三类版本，只有用 nvflash 直接读 ROM 才有：**NVSwitch 固件、PEX 交换机固件、GPU InfoROM/构建批次**。

- **采集顺序**：`17_gpufw` 是**尾部模块** —— 无论并行（默认）还是 `--serial`，都固定等其它模块全部采完后才执行；
  因为它停 GPU 服务、卸驱动，与 04_gpu / 05_nvswitch / 14_dcgm 并行会让后者采集失败。
- 采集：`sudo bash hwscope.sh --gpu-fw`（或 `MODULE_GPUFW=1`）——**默认关闭**，因为 nvflash 读 ROM 前必须卸载 NVIDIA 驱动，
  模块会停 `nvidia-dcgm / nvidia-fabricmanager / nvidia-persistenced` 并 `rmmod`，期间 GPU 不可用（耗时随平台与驱动版本变化），
  采完自动恢复并校验「GPU 张数 / NVSwitch 节点数 / 三服务状态」。
- 何时用：**可选采集器**，按需开启 —— 验收、交付、刷固件前后对比都可用；唯一代价是执行期间 GPU 不可用。
- ⚠️ **采完若要接着跑 FLD / one-diag 等 NVIDIA 诊断工具，请先重启**：本模块停了 fabricmanager 并
  `rmmod nvidia`，虽然会自动恢复并校验「GPU 张数 / NVSwitch 节点数 / 服务状态」，但 MST 层
  （`mst_pciconf`/`/dev/mst`）不在校验范围内；实测不重启直接跑 FLD，FLD 的 `mst restart --with_lpcdev`
  会报 `mst_pciconf module is in use` → `Unable to start MST` → connectivity 失败；重启后同一台机、
  同一个 FLD 包全部 OK。审计日志（`gpufw/nvflash_audit.log`）现在会把 `/dev/mst` 节点数与
  `mst_pciconf` 加载状态一并打印，并直接给出这条结论。
- **nvflash 选择**（v1.66.1）：只认**项目里**的那份 —— `NVFLASH_BIN`（推送时设置）与 `tools/bin/nvflash/<版本>/nvflash`
  （多版本按版本号从高到低取）；**项目里没有就跳过**（写 `00_skip_gpufw_no_nvflash.log`），不再扫描 PATH 与 `/tools`、`/opt`。
  远程采集同理：把 nvflash 放进目标机的项目目录（`tools/bin/nvflash/<版本>/`）就能采；没放就跳过并留日志。
- 产出：`gpufw/nvflash_devices.csv`（v1.65.7 起；旧采集在 `firmware/` 下，报告端两种都能读）（逐设备）、`nvswitch_fw.csv`、`pex_fw.csv`、`nvflash_consistency.txt`、
  `nvflash_list.log` / `nvflash_lspci.log`（全量兜底）、`nvflash_audit.log`（停机起止与恢复结果）。
- **集成式平台（B200/B300）的 NVSwitch 与 HGX 底板组件（v1.66.12/.13）**：这类平台把 NVSwitch 集成在模组/基板上，
  **主机侧看不到**（`lspci` 无 NVSwitch 设备、`nvswitch-audit` 报 no supported NVSwitch、`nvflash --list` 只列 GPU），
  版本只能从 **HMC 的固件清单（Redfish `UpdateService/FirmwareInventory`）**取，日志落在 `bmc/redfish_fw_versions.log`：
  - `HGX_FW_NVSwitch_*` / `HGX_FW_ERoT_NVSwitch_*` → 报告渲染「**NVSwitch 固件（HMC / Redfish）**」表（替代 nvflash 表）；
  - 其余 `HGX_FW_*`（HMC 本体 `BMC_0`、`ConnectX_*`、`SXM_SMA_*`、`FPGA_*`、`ERoT_*`、`NVLinkManagementNIC_*`）
    → 「**HGX 底板组件固件（HMC / Redfish）**」表，同前缀同版本合并成 `ConnectX_0..7` 一行（`report/lib/hgx_fw_table.awk`）；
  - JSON：`deep_firmware.nvswitch_redfish[]` 与 `deep_firmware.hgx_components[]`（逐条不合并，便于程序消费）；
  - 判定文案里的 NVSwitch 版本同步改用该来源，避免显示「NVSwitch 固件 —（0 种版本）」。
  - **AMI BMC Web API 兜底（v1.68.25）**：部分 AMI BMC（实测 ASUS ESC N8-E11）的 Redfish 不暴露 HGX 资源，
    采集端改读 `tools/ami_bmc_api.sh` 落盘的 `bmc/ami_fw_versions.log`（`/api/host_inventory/deltanext_fw_info`，
    HMC 数据源）—— NVSwitch / HMC(`HGX_FW_BMC_0`)/ ERoT / Retimer 版本照样出「HGX 固件（HMC，附录）」段，
    **不依赖 `--gpu-fw`**（未开深度采集也能显示）。段落标题按来源自动区分：nvflash 数据在 → `深度固件（nvflash，附录）`，
    仅 BMC 侧 HGX 清单 → `HGX 固件（HMC，附录）`。
- **nvflash 可读字段已全取（v1.67.2）**：`gpufw/nvflash_devices.csv` 追加 4 列 —— `board_id`（NVIDIA 板号）、`project`（工程代号，与 InfoROM 系列对应）、`chip_sku`、`modify_date`（与 `build_date` 不同）；JSON `deep_firmware.gpu[]` 同步多出这 4 个字段（旧采集为空串）。报告表格仍只显示 BDF/VBIOS/InfoROM/构建日期，不再加宽。
- JSON：`deep_firmware` 块（v1.66.7）—— `active`/`verdict`/`detail` + `gpu[]`/`nvswitch[]`/`pex[]`，字段与 CSV 同源
- 报告：有数据才出「深度固件（nvflash）」段（GPU / NVSwitch / PEX 三张表）；
  **同机 GPU VBIOS 或 InfoROM 不一致 → ⚠️ WARN**（实测案例：8 张 A100 中 1 张 VBIOS 92.00.45.00.03、其余 92.00.81.00.01）。
  验收清单对应项「GPU 固件一致」，**无深度数据时不加该项**（不把 N/A 计入数据不足）。

### FRU 内容有效性（v1.67.3）

"字段存在"不等于"内容有效"。实测 B300 的 `GPU_MB_FRU`（ID 193）读到的是**未编程 EEPROM**：
ipmitool 把每个字节输出成 `0xFF`，报告渲染后 `.md` 里出现非法 UTF-8 字节（`grep` 直接判成 binary，
HTML 也乱码），而「Chassis Type」等字段仍是正常 ASCII —— 于是同一台机出现「FRU 完整性：全部可读」
与「FRU 设备：1 个异常」两行互相矛盾。

判定与处置：
- **判据**：字段值里出现 `0xFF` / `0xFE` 填充字节或被映成 `U+FFFD`（EF BF BD）→ 该设备 `内容无效`；
  **不**放宽到"所有高位字节"——部分 OEM 的 Product Name 写中文（合法 UTF-8），放宽会误判正常部件。
- **三处实现必须同一口径**：`report/lib/fru_devices.awk`（设备状态）、`report/lib/fru_table.awk`（明细表取值）、
  `report/sections/40_network_bmc.sh` 内联的「FRU 完整性」统计；awk 均以 `LC_ALL=C` 运行才按字节匹配。
- **报告表现**：内容无效的设备**不进**「FRU 部件清单」表（避免乱码进正文），
  「FRU 完整性」与「FRU 设备」两行都如实列出（`ℹ️ 1 个内容为空或无效（GPU_MB_FRU(ID 193)）`）；
  该部件的序列号改由 HMC Redfish 提供（见上节「模组底板 SN」）。
- **grep 类标量提取仍用清洗副本**（`iconv -f UTF-8 -t UTF-8 -c`），原始日志保持不动可回溯。

## 1d. FRU 部件清单（v1.66.8）

BMC 段新增「FRU 部件清单」表（ID / 部件 / 型号 / 部件号 / SN），数据来自 `bmc/ipmi_fru_all.log` 全量：
HMC 卡、PDB、FCB、HDDBP、PCIe 交换板、IOEL/IOER、GPU_MB、M.2、SW、PSU 等逐块 SN。
硬件信息清单的 CSV 同步追加 `FRU部件` 行。**HMC 的 SN 取决于平台**：B200/B300 的 BMC 通过 FRU ID 192
提供（如 `P2312-C00 / 699-22312-0123-500`），A100 这类老平台 FRU 列表里没有 HMC 条目。

## 2. 章节结构

Markdown 报告的章节顺序如下（`##` 级标题即 HTML 卡片与侧栏目录项）：

| 章节 | 主要内容 | 出现条件 |
|------|---------|---------|
| 环境 | 设备形态、OS、内核、驱动、CUDA、Compute Mode、ECC Mode、采集耗时 | 始终 |

> **判定依据**：设备形态由 `classify_machine` 综合 chassis 类型、内存 ECC、BMC 是否存在、加速卡数量与模组形态判定。模组形态（`_SXM` / `_OAM`）或加速卡 ≥4 张属强信号，先于 chassis 与 BMC 生效——因此采集环境缺 `ipmitool`、或 BIOS 把 Chassis Type 填成 `Other` 时，不会把 GPU 服务器降级判成工作站；证据不足时该行末会附「判定依据不足：…」，说明结论主要由哪条信号得出。
| 主板 | **识别信息**：制造商、整机型号、整机 SN/P/N、主板型号、主板 SN/P/N、机箱类型/SN/P/N、UUID、资产标签（+ PCIe Fabric Switch，仅无本地 GPU 时展示）<br>**固件与安全**：BIOS 版本、BIOS 发布日期、BIOS 厂商（含 Revision）、SMBIOS 版本、TPM | 始终 |
| PCIe 拓扑与链路 | Fabric Switch 型号与端口数、链路统计、降速/降宽异常表 | 始终（无 `pcie_full` 数据时给 N/A 说明） |
| CPU | 型号、插槽数、核心数、Stepping、频率、频率策略、处理器明细 | 始终 |
| 内存 | 总量、插槽（已插/总数）、类型、速率、DIMM 明细 | 始终 |
| GPU | 数量（驱动可用数）、数量差异（PCI 枚举数与可用数不一致时出现）、型号、显存总量、额定功耗、功耗上限、VBIOS、ECC/RAS、退役行、温度、NVLink、xGMI、XID | 有 GPU 数据或有 GPU PCI 存在性 |
| NVSwitch | 逐颗状态、温度、活动/总端口 | 有 NVSwitch 数据 |
| NVSwitch 域（Fabric） | Fabric Manager 域配置与状态；机头形态说明「平台固有」 | 有 Fabric Manager / NVSwitch 数据（AMD、昇腾等平台无此数据） |
| 存储 | 盘数、总容量、盘型号、系统盘（含型号/容量/传输类型）、盘明细、RAID 虚拟盘明细 | 始终 |
| RAID 控制器 | 控制器、型号、SN、固件、虚拟盘；软 RAID 明细；降级说明 | 有 RAID 卡、软 RAID 或 VMD |
| 主机总线适配器明细（HBA） | 控制器、型号、固件、SN、状态、SAS 地址、端口 | 有 HBA 数据 |
| 网络 | 端口总览、协议分布、速率、计算网卡、SR-IOV、线缆、卡级与端口级明细 | 始终（明细随数据裁剪） |
| BMC | 型号、固件、Redfish 固件明细、IP（含来源）、MAC、SEL 事件与告警明细 | 始终 |
| 板载与外部接口 | VGA / USB 控制器 / 板载网口 / BMC 管理口、USB 已接设备 | 始终（表体随接口数据） |
| 风扇 | 数量、转速、温度、数据来源、冗余、风扇明细 | 始终（无数据时给采集说明） |
| 电源 PSU | PSU 明细、电源冗余、在位/槽位、功耗读数 | 始终 |
| 能耗台账 | 当前/最小/最大/平均功耗、累计能耗与来源 | 有功耗数据 |
| 固件合规 | 组件、设备、当前版本、推荐版本、状态、说明 | `conf/fw_required.txt` 已录基线 |
| 健康检查 | 见 §5 | 始终 |
| 压测归档 | 测试项、结果、耗时、详情文件 | 指定 `--test-dir` |
| FLD 诊断参考 | 见 §9 | 指定 `--fld-dir` |
| 基线对比 | 项、状态、当前、基线 | 指定 `--baseline` |
| PCIe 链路明细（附录） | 全量链路：BDF、设备、LnkCap、LnkSta、判定 | 有全量链路数据 |
| 术语说明 | 术语表、网卡 MT 编号对照 | 始终 |

字段顺序（近期调整，便于交付核对时按固定位置取值）：

- **环境**：`设备形态` 置首行，其后为 OS、内核、驱动。
- **主板**：按「整机 → 主板 → 机箱 → 固件」分组——`整机 SN`/`整机 P/N` → `主板 SN`/`主板 P/N` → `机箱 SN`/`机箱 P/N`/`机箱类型` → `BIOS`（v1.62.20 起；旧版是 `SN` 单独一行、`BIOS` 前置）。
- **CPU**：`插槽数` 紧随 `型号`。
- **内存**：`总量` → `插槽` → `类型` → `速率`。
- **GPU**：`数量` → `型号` → `显存总量` → `额定功耗` → `功耗上限`（仅检出时）→ `VBIOS` → `ECC`/`RAS` → `退役行` → `温度` → `NVLink` → `xGMI` → `XID`。

## 3. 明细表与字段口径

### 3.1 明细表清单

| 表 | 位置 | 口径要点 |
|----|------|---------|
| 内存模块明细（DIMM） | 内存 | 每槽一行（插槽、容量、厂商、SN、部件号、额定/当前速率、Rank、位宽）；空槽同样列出，容量列显示 `空槽` |
| 处理器明细（CPU） | CPU | 每颗一行；末列 `标识（DMI）` |
| 图形处理器明细（GPU） | GPU | 每卡一行；显存与功耗按「检测/额定」双值；含 BDF、设备 ID、VBIOS、Inforom |
| 存储盘明细 | 存储 | 每盘一行；寿命%、额定、健康为动态列 |
| RAID 虚拟盘明细（VD） | 存储 | 虚拟盘级（设备、RAID 卡、容量、SN/LUN） |
| 软 RAID 明细（mdadm） | RAID 控制器 | 设备、级别、状态、成员盘、阵列健康、容量、条带 |
| 网络适配器明细（卡级） | 网络 | 每张卡一行：型号、口数、**SN**、BDF、芯片、固件、PSID、物理位置。SN 取该卡首口序列号；**13 位纯数字**（部分 CX-7/CX-8 固件回的是占位值，且同型多卡相同）与空/N/A 一律回退到 **ibstat Node GUID**（每卡唯一，显示为 `GUID:0x…`）；Intel/Broadcom 等以 MAC 派生的标 `(MAC)`；整列都拿不到有效身份时才隐藏该列并附注 |
| 网络适配器明细（NIC） | 网络 | 每端口一行：接口、BDF、端口序号、MAC、SN、型号、芯片、固件、PCIe(协商)、PSID、Link 状态、物理位置 |
| IB 链路质量（每 CA） | 网络 | 逐 CA 的 Raw Physical BER；只呈现数值，不设阈值、不进验收 |
| 端口模式（每端口） | 网络 | 由 `mlxconfig` 的 `LINK_TYPE_P1/P2` 逐口给出 ETH / IB / 未配置 |
| PSU 明细 | 电源 PSU | 描述、型号、部件号、序列号、额定容量、当前功耗 |
| 功耗读数 | 电源 PSU | 按口径分行：BMC 总功率、各 PSU 输入合计、DCMI 瞬时、DCMI 窗口、CPU RAPL；平台暴露时另有电源冗余行 |
| SEL 告警事件 | BMC | 最近 20 条告警级事件（日期、时间、类型、描述） |
| 散热风扇明细 | 风扇 | 风扇名、转速、状态 |
| HBA 明细 | 主机总线适配器 | 控制器、型号、固件、SN、状态、SAS 地址、端口 |

**动态列规则**：整列全为占位符时隐藏该列并附注说明（如位宽、寿命%、健康、Inforom、GPU 直连列）；JSON 始终保留全字段，不因展示裁剪而丢值。

### 3.2 关键口径

- **内存空槽**：明细列出空槽行并显示 `空槽`，用于回答「已插 24/32 槽，空的是哪几个槽」；数据层内部标记为 `EMPTY_SLOT`，统计端显式排除（否则会被当作一种容量而误报容量混插），JSON 字段仍为 `EMPTY_SLOT`。
- **CPU `标识（DMI）`**：取自 SMBIOS Type 4 的 `Serial Number`（`dmidecode -t processor`，由 BIOS 提供）。三层含义：① 该值跟随物理 CPU，可用于配件流转与换件核对；② 它不是厂商印在 CPU 上的序列号（Intel 服务器 CPU 不印 SN，唯一硬件号是 PPIN，且需 BIOS 开启），不可用于与原厂 SN 或跨品牌机器对账；③ 因此只作资产标识，机器身份仍以系统 SN / 主板 SN / 系统 UUID 为准。整列全为 `Not Specified` / `UNKNOWN` 时隐藏该列；JSON 字段名保持 `serial`。
- **GPU 显存与功耗**：按「检测/额定」双值展示（如 `140.4 GiB/141 GB`），检测值为采集时刻实际可见值，额定值取自规格库；差异来自 ECC 保留与厂商标称口径。
- **GPU 明细 PCIe 列**：列名恒为 `PCIe(协商)`，取值来自 `nvidia-smi -q` 的 `GPU Link Info`（`PCIe Generation` / `Link Width`）。SXM 模组上它同样是 PCIe 通路（模组到 host / NVSwitch 的 PCIe 链路），与 NVLink 无关；NVLink 带宽见 NVLink 章节与 `nvlink -s`。满速只显当前值，降速时追加 `(能力 …)`。
- **GPU 明细新增列**：`PCIe 地址(BDF)`（与 dmesg/XID 的 `PCI:0000:xx:00` 对号）、`设备 ID`（Vendor:Device，对应 BMC GPU 清单字段）、`Inforom`（Image Version，与 VBIOS 并列供固件一致性核对）。三者同步输出到 MD 表格、TXT 标签（`BDF:` / `ID:` / `Inforom:`）与 JSON（`bdf` / `pci_id` / `inforom`）。
  - BDF 规范化：采集端 `gpu_inventory.csv` 为 8 位域（`00000000:18:00.0`），报告端统一为 4 位域（`0000:18:00.0`），与 lspci/dmesg 一致。
  - 字段追加纪律：新增列一律追加在 `GPU_DETAILS` 行尾；中间插入会让按字段位置取值的 awk 整体错位。
  - 设备 ID 查表键统一小写（`lspci` 小写，`nvidia-smi` 可能大写）。
- **多厂商 GPU**：统一由 `gpu_inventory.csv`（18 列对齐 nvidia-smi schema）驱动，NVIDIA / AMD / 昇腾 / Intel / 国产卡同表渲染；显存魔改检测与验收 GPU PCIe 项跨厂商生效。NVIDIA 专属项（`Inforom` 列、NVSwitch 域章节、DCGM 行）在非 NVIDIA 平台整列或整段不输出。
- **设备形态**：报告头部按 chassis / ECC / BMC / GPU 信号自动分类（笔记本、一体机、台式机、工作站（消费版·服务器版）、传统服务器、NVIDIA / AMD / 其他 GPU 服务器、GB300 机架、GPU 机头），JSON 同步输出 `machine_class` 与 `machine_class_label`。
- **Compute Mode / ECC Mode 行**：取自 `dcgm/dcgmi_config.log`（`dcgmi config -g 0 --get`）表格行的 Current 列；出现 `Non-homogenous settings across group` 时追加说明「`-g 0` 为整个 GPU 组汇总，组内不一致时显示共识值」。旧采集（该文件为 `--list` 参数报错输出）显示「未取到（该机采集版本早于 v1.48.59，dcgmi config --list 语法错）」，不显示为 N/A；无 DCGM 数据（AMD 平台、未装 DCGM）则两行都不输出。
- **SXM 平台判定**（采集端，`lib/platform.sh`）：四路取或 —— `nvswitch` CLI、`lspci` 见 NVSwitch/SXM Bridge、`nv-fabricmanager` 进程且 `nvlink --status` 可用、`/dev/nvidia-nvswitchctl` 存在或 dmesg 出现 `Nvlink Core is being initialized`。第四路不依赖 NVLink 是否 up，避免 NVLink 域建不起来的机器被误判为 `PCIe` 而把模组故障伪装成平台形态。该修复只对新采集生效，归档数据沿用采集时写入的 `Platform` 值。

### 3.3 网卡 SN 与 PSID 来源

- **SN 取值链**：① sysfs `/sys/class/net/<dev>/device/serial` ② `lspci -vv` 的 `Serial Number` ③ `mstflint -d <dev> q`（MST 路径，新平台常不可用）④ **BMC FRU** ⑤ `ibstat` Node GUID。
  - 第 ④ 路读取 `bmc/ipmi_fru_all.log` 中 `PCIE_NIC*` FRU 块的 Part / Serial，属带外读取，不依赖 OS 驱动或 MST，是 CX8（sysfs 只给占位值、`mstflint` 报不支持）这类平台的最后一路来源。
  - 保守策略：仅当某个 PN 在 FRU 中恰好 1 条时才采用（多条无法确定对应哪张卡，宁可留白也不配错）；匹配用报告中的 PN（已去型号后缀）。
  - 该兜底须在 IB / 非 IB 分支之前完成，否则以太口（如 `enp112s0np0`）不会被覆盖。
- **PSID 取值**：`ethtool -i` 固件字符串括号值为权威来源（如 `40.46.5500 (NVD…)`），有值即覆盖；其次按 BDF 从 `nic_inventory` / `mlxfwmanager` 回查；旧采集由 `devlink`（`versions.fixed.fw.psid`）兜底。MST 路径在新平台及多口卡上常残缺，且存在 MST 设备与 BDF 误配读到其他卡 PSID 的风险。
- **Link 状态列**：IB 口取 `ibstat` State（多口状态不一致时聚合显示，如 `Active,Down`），以太口取 `ethtool` Link detected，全报告统一。
- **端口列与物理位置列**：端口列按 BDF 总线聚合显示「第 N 口/共 M 口」；物理位置由主板 SMBIOS 槽位表（Type 9）结合 PCIe 上游桥链上溯得到，`SXM<n>_GPU<m>` 为该网卡所在模组位（板级物理位置名，不是 nvidia-smi 逻辑编号），`SLOTn` / `LAN` / `M2_x` 为标准槽位名。

### 3.4 v1.62 新增字段与口径

| 位置 | 字段 / 列 | 来源 | 说明 |
|---|---|---|---|
| 网卡卡级表 | **部件号(VPD)** | `pcie_full.log` 的 `lspci -vv` → `[PN] Part number` | 厂商声明的 IEEE 部件号，可直接对采购单；Mellanox 与型号同名，Broadcom 等板载控制器也能给（无 VPD 显示 —）|
| 网卡卡级表 | **EC** | 同上 → `[EC] Engineering changes` | 工程变更级别（如 `AB`/`A9`），同型号不同 EC 意味着批次不同 |
| 网卡端口表 | 列名 **MAC / GUID** | `nic_inventory.csv` 第 3 列 | 以太口填 MAC；InfiniBand 口没有 MAC，填的是**端口 GUID**（8 组十六进制），可据此与厂商出货清单对账 |
| 网卡 SN 列 | SN 回退链 | 网卡采集 → VPD `[SN]` → 卡内 Node GUID | 无真 SN 时显示 `GUID:0x…`，并在表下按证据说明原因：① 固件未烧写逐卡 SN（`mlxfwmanager` 无 Serial 字段、PN 为通用 `P####_A`）② `mstflint` 无法访问该型号 ③ MFT 未起 |
| 主板段 | **主板 SN**（规范化）、**主板 P/N**、**整机 P/N** | 主板 SN：dmidecode baseboard（Dell 复合串取 FRU Board Serial）；P/N：BMC FRU `Board Part Number` / `Product Part Number` | 整机 P/N 只在 FRU 的 Product 段且该段 `Product Serial == 系统 SN` 时采用（防止把电源型号当整机 P/N）；主板 P/N 先按 dmidecode 主板型号匹配 FRU，匹配不到退到「唯一不像子板的板卡」，仍无则 N/A——宁缺勿错 |
| 存储段 | 寿命回捞链 | `smart_*.log` | `Available Spare` → `100 - Percentage Used` → `Wear_Leveling_Count / Media_Wearout_Indicator` 归一化值；USB 桥接盘采集端改走 `smartctl -d sat`，0B 虚拟介质直接跳过 |
| NVSwitch 段 | 无数据也出段 | — | 无 nvswitch/可达性数据时输出「本次未采集到 NVSwitch 信息 + 常见原因」，不再整段消失 |
| JSON | `motherboard.board_serial`（**已规范化**，与 MD 一致）/ `board_serial_raw`（dmidecode 原始复合串）/ `board_pn` / `board_sn_fru` / `product_pn`；`network.nics[].pn_vpd` / `sn_vpd` / `ec_vpd`；`gpu.ecc_ce_max_aggregate` / `ecc_ce_max_card` / `ecc_ce_level` | 同上 | 供程序消费；`board_serial` 与报告口径统一，原始串保留在 `*_raw` 便于追溯 |
| 主板段 | 占位 P/N 清洗 | BMC FRU | FRU 里出现全 0 / `123456789AB` 这类占位串（BIOS 未填）时显示 N/A，并在表下注明「部件号为占位值」，避免客户拿占位号对采购单 |
| 主板段顺序 | 按「整机 → 主板 → 机箱 → 固件」分组 | — | 整机 SN/P/N、主板 SN/P/N、机箱 SN/P/N/类型、BIOS 依次排列；同一类信息不再被整机 P/N 隔开 |
| CPU 明细·最大频率 | `4600*` 带星号 | SMBIOS `Max Speed` 不可信时回落 `lscpu` 的 `CPU max MHz` | 个别 BIOS 把 Max Speed 填成 25500 MHz（该机实测），旧实现直接显示 `—` 像没采集到；星号含义写在表下 |
| 网络·MST 提示 | `ℹ️ 提示`（MST 已在运行）/ `⚠️ 提示`（确实未启动） | `mst_status.log` 实测模块与 `/dev/mst` 设备 | 旧实现按「某张卡 mstflint 读失败」推断 MST 未启动，实测 MST 已加载却报「未启动、SN/PSID 未读到」，而 PSID 实际取自 mlxfwmanager/ethtool |
| 电源·编号与功耗 | 明细编号与传感器归一后逐颗对齐 | SMBIOS Type 39（0 基 PSU0..N）↔ BMC（1 基 PSU1..N+1）↔ 传感器 | 不归一会出现「多一行 + 首颗恒 —」；对齐逻辑见 `report/lib/psu_power_align.awk`、`psu_sensor_map.awk` |
| 电源·注解级别 | 说明来源用「注：」；真实缺数据才用 ⚠️ | `PSU_PLATFORM_NOTE_LEVEL=info` | 「型号/SN 取自 FRU、容量取自 SMBIOS」属口径说明，标成警告会让人以为电源异常 |
| 电源·传感器命名 | 认 `PS<N>_Status`、`PWR_PSU<N>`（DGX）、`PWR_PSU_<L\|R><N>_POUT`（无 FRU 平台，左右各 6 路共 12 路） | BMC `sensor list` | 无 PSU FRU 的机（如华勤 MI355X）只有传感器有读数：`POUT` 作「当前功耗」、UNC 列作「额定容量」，型号/PN/SN 留空并在表下注明 |
| 主板段 | **机箱 P/N**、机箱 SN（FRU Chassis 区） | BMC FRU `Chassis Part Number / Serial` | 与 dmidecode 的机箱 SN 交叉：不一致时并排显示（`机箱 SN | X（FRU: Y）`）；部分平台（如 Dell）FRU 不提供 Chassis 区 → N/A |
| BMC 段 | FRU **摘要回退** | `bmc/ipmi_fru_all.log` → `ipmi_fru.log` → `ipmi_fru_summary.log` | 旧采集常出现「全量 fru 日志超时为空、摘要成功」：此时整机/主板/机箱字段仍从摘要取，「FRU 完整性」标 `ℹ️ 仅摘要可用`（不计数据不足）；判空按**是否有非注释内容**，不看文件字节数 |
| BMC 段 | **FRU 设备** 一行 | `ipmi_fru_all.log` 的 `FRU Device Description` 段 | 逐设备可读性：`N 个设备全部可读` / `N 个设备，其中异常: GPU_MB_FRU(ID 193,内容为空)`；判定口径与「FRU 完整性」一致（可读/内容为空/读不出/设备未装）|
| JSON | `bmc.chassis_pn` / `chassis_sn_fru` / `chassis_type` / `fru_devices[]{id,name,status}` | 同上 | FRU 的 ID 因厂商而异（Dell 0/1-6/9/17、华硕 0/2/3/6-8/12/16/88-90/192/193/224-233），报告不硬编码 ID，按段名+字段名解析 |
| 存储采集 | 健康摘要按传输类型选 `-d` | `lsblk TRAN` | USB 桥接盘用 `-d sat`；内置 SAS/SATA 保持裸 `smartctl -a`（初版无条件 `-d sat` 会让 SAS 盘摘要为空）|

> 报告主表只放**值**，采集口径与缺失原因一律写在表下注释里（客户不应在主表里读实现细节）。

> **采集侧（v1.62.19）**：`ipmitool fru print` 已纳入共享快照（与 `sensor list` / `sdr list` 同一机制），
> 一次采集**只真正执行一次**；`ipmi_fru_summary` 与 `psu/ipmi_psu_fru` 均由该快照本地派生。
> 实测某 Dell 机上 `ipmi_fru_summary` 原耗时 27s（重复查 3 次），psu 模块 54s → 23s。

## 4. 网络段

> **线缆配对判据（v1.67.39）**：两端模块 EEPROM 序列号相同即同一根线；同一物理卡的多 PF 先按 BDF 去 function 折叠，
> 再按「恰好两张卡共享同一 SN」配对；≥3 张卡共享同一 SN 则判批次号并如实说明（不产出配对）。
> 实测校验：与断口联动法（`tools/cable_map.sh`）在同一台机上结果 4/4 一致。

网络段首部为概况表，逐行口径如下：

| 行 | 口径 | 数据源 |
|----|------|--------|
| 端口总览 | `N 口｜Up x / Down y`，有未插线缆时追加 `（未插线缆 z）`；按端口行统计，无端口级数据时回退为 `N 个 CA（无端口级数据）` | `NIC_DETAILS` 端口行 |
| 协议分布 | `N 口 IB · M 口 ETH · K 口其他`，并标注「按网卡固件统计，与上面接口数不同源」 | `mlxconfig` 的 `LINK_TYPE_P1/P2` |
| 速率 | `额定 <speed>`（卡能力，无需接线）+ `协商 <分布>`（IB 模式 Active 口的速率分布） | `mlxlink` 的 `Enabled Link Speed` 位图 / `ibstat` |
| IB 固件一致性 | 同型号 + 同 PSID 分组内固件版本多于 1 种时提示，措辞为「建议核对」，不进验收判定 | `nic_inventory.csv` |
| 计算网卡（GPU 直连） | `N 张 / M 口`，标注「与硬件概览同源口径」；**topo 拿不到 NIC 列时先按可核对证据推断**：Mellanox 芯片 + PCIe ≥x8/≥16GT/s + **张数恰好等于 GPU 张数** → 报 `N 张 / M 口`；张数对不上则报 `未判定`（不硬凑）。**判据只留在源码注释里，不进交付文档**——报告只写读数 + 一句口径（「按设备配置推定；本次采集未包含 GPU↔网卡拓扑信息」），把 ≥x8、16GT/s、张数一致这类工程依据印在配置单里被客户当成数量读（实测被指出「以为 17 张卡」）；无计算网卡时不显示本行 | `report/sections/65_nic_accounting.sh` |
| SR-IOV | `启用（N 张卡，最大 VF=k）` / `部分启用（…）` / `关闭（N 张卡，VF=0）` | `mlxconfig` 的 `SRIOV_EN` / `NUM_OF_VFS` |
| 模块信息 | 仅在 `mlxlink` 命令本身失败时出现的中性提示：`N 个设备中 M 个 mlxlink 读取失败（<dev>）——这几项无模块数据；未插线缆属常态，如本次要核对线缆请复采` | `mlxlink_*_module.log` 的 `-E-` 行或非零退出码 |
| 线缆类型 / 线缆配对 | 有数据才显示（DAC / Optical / 原始串；同一 EEPROM serial 视为同一根线两端） | `mlxlink_*_module.log` |
| 提示 / PSID | 有数据才显示：采集端 MST 未启动说明、PSID 缺失说明 | `network/mst_notice.log`、`nic_inventory.csv` |

**三档结论（v1.61.4）**：① 按证据能算出数 → `N 张 / M 口`；② 高速计算卡型张数 **< GPU 张数一半（含 0）** → 明确写 **`无（本机网卡均为通用 PCIe 网卡）`**，不再用「未判定 / 不推定」这类口语化说法；③ 介于两者之间（可能部分直连或配置不全）→ `待确认（…）` 并注明缺哪类信息。

要点说明：

- **协议分布与接口数不同源**：接口数来自端口行（每个协议口一行），协议分布来自网卡固件的 `LINK_TYPE` 配置；前者是操作系统可见端口，后者是固件声明的模式，两者计数不必相等，故在行内显式标注。
- **计算网卡与硬件概览同源**：归类统计集中在 `report/sections/65_nic_accounting.sh`，验收清单「硬件概览」与报告「网络」段共用同一结果，避免同一台机出现两个答案。判定顺序为 DPU（BlueField）→ GPU 直连（`nvidia-smi topo -m` 的 `PIX` / `PXB`，并限定 ConnectX-6/7/8、BlueField 卡型）→ 其余；无 topo 数据的平台（AMD / 昇腾）回退按 IB 协议口判定。数量单位为「张」（按物理卡计数，同卡多口只算一张），口数放括号内。
- **线缆缺失不作为缺陷**：出厂与验收通常不插光模块与线缆，因此「读不到模块」不告警；只有 `mlxlink` 命令失败（日志含 `-E-` 或 `exit code ≠ 0`）才提示，且为中性文案、不使用告警色。
- **IB 设备口径**：按 `ibdev2netdev` 映射到 `ibp*` / `ibs*` 接口的 CA 计数；以太模式 CA（如 CX5 双口以太）不计入 IB 设备数与 IB Link Down。IB 活动口与速率分布均只统计 `Link layer: InfiniBand` 且 `State: Active` 的端口，计数与速率同源。
- **额定与协商语义不同**：`额定` 取自 `mlxlink` 的 `Enabled Link Speed` 位图（卡能力，无需接线），`协商` 取自 `ibstat`（取决于对端与线缆）；额定 800G 的卡跑以太 100G 属配置选择，不是数据异常。

## 5. 健康检查段

健康检查表按检出情况逐行输出，避免满表 N/A：

| 行 | 判定与说明 | 出现条件 |
|----|-----------|---------|
| 内存 ECC | 取 EDAC 内存控制器计数：UE > 0 判 `❌`（需立即处理），CE > 0 判 `⚠️`（建议复查该内存条），全 0 显示 `✓ 无错误` | 平台暴露 EDAC 计数 |
| GPU PCIe 链路 | 有降速/降宽时列出；无 GPU 时按「未识别到 GPU 模组 / 机头 / 无 GPU」分别措辞 | 始终 |
| NVLink | 全互联正常 / 存在降级链路（含 CRC 非零标注） | 有 NVLink 数据 |
| DCGM 诊断 | 通过 / 配置项 Fail（软件类）/ 硬件 Fail；非 NVIDIA 平台不输出本行 | NVIDIA 平台 |
| GPU XID 错误 | 检出类别数与来源，明细见 GPU 段 | 检出时 |
| CPU MCE | 检出条数与来源；只认 `Machine Check` / `Hardware Error` / `MCA: ` 等真标志，排除内核启动与驱动初始化噪音 | 检出时 |
| PCIe AER | 不可纠正 → `❌`，仅可纠正 → `⚠️`，附来源与主要 BDF | 检出时 |
| IB 链路误码 | 非零性能计数器；无 IB 口时不出现；日志存在但无计数器行时如实报「未取到端口计数器」 | 有 IB 口 |
| NVMe 介质错误 / 非正常掉电 / 命令兼容性 | 介质类与掉电类报 `⚠️`；纯命令类（Invalid Field）作提示，不算盘故障 | 检出时 |
| RAID 缓存电池 / 写缓存策略 | 电池异常时同看写缓存策略（WriteBack + 电池失效为掉电丢数据风险） | 有 RAID 卡数据 |
| 电源状态 | 平台暴露冗余传感器时显示冗余状态（如 `✅ 正常（REDUNDANCY_PSU 0x01）`）；未暴露则显示 `N 颗在位（该平台无冗余状态传感器）`，N 按 PSU 明细行数 | 始终（无 PSU 数据时整行不出现） |
| 风扇 | `N 个（转速范围，数据源）`；有冗余传感器时行尾追加 `；冗余 …`（`0x00` 视为「未定义」而非「有冗余」） | 有风扇计数 |
| SEL PCIe 错误 | 记录条数 + 时间跨度；若该批记录最新一天比 SEL 最新事件早 90 天以上，标注为历史记录、非当前链路故障 | 始终 |
| 启动介质 | 系统运行于外置介质（USB / SD / 网络盘）时提示迁移建议，属正常形态、不判告警 | 条件（仅外置介质） |

## 6. GPU 额定显存规格库

内置 60 余款主流 NVIDIA 型号与 AMD Instinct（MI300X / MI325X / MI250X / MI355X 等）的额定容量映射，用检测值交叉验证（GB/GiB 双口径、3% 容差）自动匹配：

- 多版本型号（如 A100 40/80 GB）取最接近者。
- 检测值与额定值不符时输出 `⚠️ 疑似显存魔改或伪装`（PCIe 魔改卡识别；NVIDIA / AMD 统一走 `verify_gpu_mem`）。
- 无厂商 SMI 的降级场景（generic 适配器）检测显存为 N/A、不触发魔改判定，但型号已知时仍给出额定值（如「检测 N/A / 额定 1504 GB」），避免整列空白。
- 型号文本取自 lspci 厂商行括号内的短型号（如 `AMD Instinct MI300X`、`NVIDIA B200`），去掉 `[AMD/ATI]` 类噪音后匹配更稳定。
- AMD 平台固件版本按厂商语义表述为「固件版本」，不使用 VBIOS 字样（AMD 无 VBIOS 概念）。

## 7. 验收清单

### 7.1 生成方式

```bash
bash report/report.sh <采集目录> --acceptance     # 生成 hwscope_acceptance.{md,html}
```

`--acceptance` 与四件套是两个独立分支，批量重生成时须各调一次；只跑四件套时验收清单会停留在上一次的生成结果。`report.sh` 在不含 `--acceptance` 时会打印该提示，参考实现见 `tools/agent/regen_reports.sh`。

验收清单章节为 `硬件概览` / `验收信息` / `验收项目` / `结论`，对应侧栏短名 `硬件概览` / `验收信息` / `验收项目` / `验收结论`。

### 7.2 硬件概览（配置单）

由检测数据自动生成，可直接对照采购配置单核对，行序为：准系统（系统 SN / 机箱 SN / BIOS）、CPU、内存、GPU、计算网卡、其它网卡、硬盘、电源、风扇（v1.61.0 起项目名统一；原「GPU模组 / 网卡&端口 / 存储 / 电源模块」已改，「系统管理」行已去掉——BMC 信息见报告 BMC 段与验收「OS-BMC 口径一致」项）

**配置单项目名（v1.61.0 起）**：`准系统 · CPU · 内存 · GPU · 计算网卡 · 其它网卡 · 硬盘 · 电源 · 风扇`。原 `GPU模组`（缺空格）、`网卡&端口`（`&` 不正式，且「端口」是数量后缀不是项目名）、`存储`、`电源模块` 已统一；**`系统管理` 行已去掉**——采购配置单不含 BMC（主板集成），BMC 固件与管理地址仍在报告「BMC」段与验收「OS-BMC 口径一致」项可查。

**电源口径（v1.61.2 / v1.61.3）**：多规格电源按「型号（容量）×N」分组列出。**不同规格通常是按供电域分开设计（模组侧 / 主板侧），不是「混插」**——实测 P9000G7 为 6 颗 3300W 供 GPU 模组（BMC 侧 `B_PSU0..5`）＋2 颗 2000W 供主板（`PS6/PS7`），两域各自有独立冗余；报告按传感器实际存在的域数说明，不套用「N+N 需同规格」这类判断。同一台机若「SMBIOS/FRU 条数」「槽位字段」「IPMI 状态覆盖」三者不一致，以 SMBIOS/FRU 为实装数，其余只作来源说明并建议现场核对，不再输出自相矛盾的「X / Y 在位」。

**USB / 外置介质不计入「硬盘」（v1.61.0）**：判据为 `lsblk` 的 `TRAN=usb`（采集端已写入 `disk_inventory.csv` 的 type，旧采集用 lsblk 行内 `usb` 兜底），其次 `/sys/block/<dev>/removable=1`。外置介质**不进**盘数/总容量/型号/寿命统计，在报告存储段单列「外置/USB 介质」一行如实呈现；无内置盘时配置单写「无内置硬盘——系统运行于外置介质（…）」，两项存储验收按「平台固有 N/A」不计入数据不足。

- **计算网卡**：按「GPU 直连」归类（`PIX` / `PXB` + 卡型过滤），判的是物理直连而非当前运行协议；DPU（BlueField 系列）单列一行，判定顺序 DPU → GPU 直连 → 其余。数量单位为「张」（按物理卡计数，同卡多口只算一张），口数放括号内，如 `3（单口×1 + 双口×1，共 3 口）`。
- **topo 三态**（v1.59.1 起）：有 NIC 列 → 按 PIX/PXB 权威映射；**有 topo 但无 NIC 列 → 判「无法判定」并写 N/A + 原因，不回退到接口名**（实测两台同型号 P9000G7，一台 topo 列出 8 个 NIC 列得 8 张/8 口，另一台无 NIC 列时按接口名回退把 x2 的 CX-7 四口也算进计算网卡，得出 9 张/12 口）；完全没有 topo 文件（AMD/昇腾/无 nvidia-smi）→ 才用接口名 `^ib` 兜底。
- **存储**：按「型号 + 接口类型 + 单盘额定容量」分组计数渲染，如 `型号（NVMe 3.84TB）×8（共 28672 GiB）`，多组以 ` + ` 连接。三条口径：① 型号串已含容量时括号内不重复；② RAID 卡伪盘（`MR9xxx` / `PERC` / `MegaRAID` / `Smart Array` / `Adaptec`）与 16 进制伪「额定」值不计入分组；③ 分组数与块设备数不一致时数量列注明 `N（其中物理盘 M）`。无明细时回退为「首个型号 + 总容量」；本机仅有 USB / 虚拟盘时显示「无本地数据盘」，与「未采集到」区分。
- **GPU 模组**：有卡给型号与数量；仅有 PCI 存在性时给检测数量；未识别到时写「未识别到（原因）」，单位与数量留空。
- **BMC**：v1.61.0 起**不再进配置单**（采购配置单不含 BMC，属主板集成）；固件与管理地址（含 DHCP/静态来源）见报告「BMC」段

### 7.3 验收信息

七行表格，各项独立成行：

| 行 | 内容 |
|----|------|
| 平台形态 | 设备形态标签（v1.68.40 起不展示判定依据/缺失项附注；报告「设备形态」行的尾注与「机箱类型」的推断说明也一并去掉） |
| 验收范围 | 实际判定项数，并注明「含仅在检出时才出现的条件项」 |
| N/A 说明 | 平台固有 N/A 与待启用/待配置 N/A 的项数及项目名，两类均不计入「数据不足」 |
| 判定规则 | 失败→不合格；警告→有条件通过；无数据 ≥4 项→数据不足；否则合格。「提示」为已确认非故障的事件，不影响结论 |
| 生成时间 | 本份验收清单的生成时刻 |
| 采集版本 | 采集端 `HWSCOPE_VERSION` |
| 报告版本 | 渲染本份清单的生成器版本 |

采集版本与报告版本分列，用于判断报告由哪一版生成器渲染（两者不一致属正常：旧采集可用新生成器重新出报告）。

### 7.4 验收项目与排序

默认判定项共 17 项，渲染行数随平台能力裁剪（被折叠为平台固有 N/A 的项不占序号，B300 样本渲染 14 行）；另有 6 项条件项仅在检出时追加，不改变无该问题机器的项数。

| 检查项 | 性质 | 判定要点 |
|--------|------|---------|
| GPU PCIe 链路完整 | 默认 | 任一卡降速/降宽即 FAIL；无 GPU 判 N/A；有 PCI 卡但无管理工具数据判 WARN |
| NVLink 互联 | 默认 | 存在降级链路 FAIL；无 NVLink 能力（消费级/无桥）判 N/A |
| DCGM 诊断 | 默认 | 通过 PASS；配置项 Fail 判 WARN；硬件 Fail 判 FAIL；消费级判 N/A |
| GPU VBIOS 版本一致 | 默认 | 混插固件判 WARN |
| 内存运行速率 | 默认 | 见 §8.1 |
| 磁盘寿命 | 默认 | < 90% WARN，< 50% FAIL；无 SMART 数据判 N/A 且计入数据不足 |
| SMART 健康状态 | 默认 | FAILED 判 FAIL；有警告判 WARN |
| 电源状态 | 默认 | `PS*_Status` 非 `0x1` 判 FAIL；无状态传感器时按 SMBIOS 在位数量兜底 |
| 整机温度正常 | 默认 | BMC 聚合值优先，其次 OS 侧 lm-sensors；无 BMC 判 N/A |
| SEL 事件 | 默认 | **严重级别以事件描述为准**：`Transition to Critical from less severe`、`Upper/Lower Critical` 才算 Critical；**`Transition to Non-critical from OK` 不计数**（它是「从 OK 降到非严重」，描述里含 critical 字样但级别属非严重——曾把两台 P9000G7 的 BMC 时间同步失败与插槽链路降级误判为「2 条 Critical 未解除」致整机不合格）；未解除 Critical 判 FAIL（全部落在断电时刻的判 WARN）；已自愈判 WARN；`BMC 时间同步失败`（无 NTP 属常态）与 `插槽/连接器链路状态降级` 单列说明、不参与判定；**`Management Subsys Health / FRU failure`（warning 级）判 WARN** 并点明读不出的部件——它不含 critical 字样，旧的 Critical 计数看不到它（实测一台 P9000G7 全部 SEL 只有这 2 条 warning，机器亮红灯而报告判合格）；PCIe 记录按可纠正/不可纠正分级 |
| 掉电/重启统计 | 默认（BMC 段，随 SEL） | 从 SEL 汇总 AC 断电 / 关机 / 重启 / 硬件变更记录次数；AC 断电 ≥3 次时附注「多为验收过程反复上下电，非硬件故障」——215 条 SEL 里 31 条 AC lost 这类信息原本埋在事件列表里 |
| FRU 完整性 | 默认（有 BMC 数据时） | **两档判定**：① FRU 读不出且 BMC 同时报 `FRU failure` → **WARN**（与前面板红灯对应，交付前必须处理）；② FRU 内容为空但 BMC 未报 `FRU failure` → **ℹ️ 提示**（多为 OEM GPU 基板本就不带 FRU，不计入 WARN，交付前向厂商核对）。BMC 侧逐个 FRU 读取：块内无任何 SN/PN 字段且未标 `Device not present` → 该 FRU 读不出（日志里表现为 `Unknown FRU header version 0x00`）→ **WARN** 并列出部件（主板 FRU / FCB 风扇控制板 / M.2 背板 / U.2 背板 / riser / PCIe 交换板）；FRU 仅存资产信息，不影响开机与计算，但 BMC 会置 `Management Subsys Health / FRU failure` 并**点亮前面板故障灯**，交付后也无法从 BMC 追溯该板 SN/PN——交付前应处理 |
| 固件版本合规 | 默认 | 落后判 FAIL；格式无法比较判 WARN；未录基线判 N/A（不计入数据不足） |
| OS-BMC 口径一致 | 默认 | 仅 `--bmc-verify` 启用后判定；未启用判 N/A 且不计入数据不足 |
| PCIe 链路完整 | 默认 | 端点 LnkSta 低于 min(设备, 上游) 判降速并判 WARN；无 SMBIOS 槽位声明的板载设备单列「板载低速位」不计异常（见 §8.13）；无链路数据判 N/A |
| CPU 配置一致 | 默认 | 多颗 CPU 型号/Stepping/核数不一致判 FAIL；单颗判 N/A |
| 内存容量一致 | 默认 | 容量混插判 WARN（空槽不参与统计） |
| 内存 ECC | 默认 | 有 ECC 纠错 PASS；无 ECC / 类型未知判 WARN |
| GPU ECC | 默认 | 分性质+时机判定：本次(volatile)不可纠正>0 → FAIL；累计(aggregate)不可纠正>0 → **FAIL（v1.62.36 起，原 WARN）**；本次可纠正>0 → WARN；**单卡累计可纠正 ≥ 10 → WARN**（v1.62.35 起门槛，原为 10 万；逐卡点名）｜**单卡累计可纠正 1~9 → ℹ️ 提示**（逐卡标注，不影响结论）；**退役行（remapped rows，永久记录、重启不清零）并入判定**：`Remapping Failure Occurred=Yes` → FAIL（厂商 RMA 条件）、`pending=Yes` → WARN（重启后复查）、UE>0 或 CE≥8 → WARN（曾发生并已遮蔽，记录并观察）；全 0 → PASS；ECC 被关闭(Mode=Disabled) → WARN（计数恒 0，无法反映显存健康）|
| GPU 功耗上限 | 条件 | Current ≠ Default 时 WARN（见 §8.7） |
| PCIe AER 错误 | 条件 | 可纠正 WARN，不可纠正 FAIL |
| GPU XID 错误历史 | 条件 | 按码分档：硬件类（48/62/63/74/79/13/31）判 WARN；Fabric 与已纠正类（149/119/120/94/95/38）判「提示」，列出但不计入结论（见 §8.12） |
| CPU MCE | 条件 | 检出即 WARN |
| RAID 缓存电池 | 条件 | 电池异常 WARN（与写缓存策略同看） |

**渲染顺序按报告章节排列**（`report/gen/gen_acceptance.sh` 的 `_acc_rank()`），而非代码执行顺序。排序键如下，未命中的项排最后并保持插入顺序：

| 分组 | 排序键 | 项 |
|------|--------|----|
| ① 平台通路 | 20 / 21 | PCIe 链路完整；PCIe AER 错误 |
| ② 部件 | 30 / 31 | CPU 配置一致；CPU MCE |
| ② 部件 | 40 / 41 / 42 | 内存容量一致；内存运行速率；内存 ECC |
| ② 部件 | 50–56 | GPU VBIOS 版本一致；GPU 功耗上限；GPU ECC；GPU PCIe 链路完整；GPU XID 错误历史；NVLink 互联；DCGM 诊断 |
| ② 部件 | 60 / 61 / 62 | 磁盘寿命；SMART 健康状态；RAID 缓存电池 |
| ② 部件 | 70 / 80 | 电源状态；整机温度正常 |
| ③ 合规与一致性 | 90 / 91 | 固件版本合规；OS-BMC 口径一致 |
| ④ 平台事件汇总 | 95 | SEL 事件 |

说明文本处理：说明中的 `|` 统一替换为全角 `／`，避免撑破表格；WARN / FAIL 项的「——」断为两行（结论与解释/建议分行），PASS / N/A 不分行。

### 7.5 判定规则

| 结果 | 条件 |
|------|------|
| ✅ 合格 | 无 FAIL、无 WARN、无计入的 N/A |
| ❌ 不合格 | 任一 FAIL |
| ⚠️ 有条件通过 | 有 WARN，无 FAIL |
| ⚠️ 数据不足 | 无 FAIL / WARN，计入的 N/A ≥ 4 项 |
| ✅ 基本通过 | 无 FAIL / WARN，计入的 N/A 为 1–3 项 |

判定即上表优先级：FAIL > WARN > N/A 计数，三项统计互斥累加。

### 7.6 条件驱动 N/A 计数

N/A 是否计入「数据不足」按成因区分，不按同一标准一刀切。平台固有项与待启用项折叠为表尾汇总（不渲染行、不占序号）：

| 场景 | 是否计入 | 说明 |
|------|---------|------|
| 无 GPU（`absent`：开机时间正常且 PCI 无加速卡） | 不计 | 平台固有 |
| GPU 机头（模组单独采集） | 不计 | 平台形态 |
| **未识别到 GPU 模组（`unknown`）** | **计** | PCI 有加速卡但管理工具无数据（驱动未装/异常），无法判定 |
| GPU 无 NVLink 能力（消费级 / 无桥 PCIe） | 不计 | 硬件形态 |
| AMD / 昇腾平台 NVLink、DCGM | 不计 | 平台无对应技术 |
| 无 topo 数据（旧采集）导致的 NVLink N/A | **计** | 数据缺失 |
| DCGM 未安装或已禁用（数据中心卡） | **计** | 数据缺失 |
| PCIe 链路无全量数据（旧采集无 `pcie_full`） | 不计 | 采集版本形态 |
| 无数据盘 | 不计 | 配置形态 |
| **有盘但无 SMART（寿命 / 健康）** | **计** | 真缺数据 |
| 单颗 CPU（无对称性可判） | 不计 | 配置形态 |
| 平台未暴露电源状态传感器 | 不计 | 平台固有 |
| 无 BMC（IPMI 日志为错误输出） | 不计 | 平台固有 |
| **启用 `--bmc-verify` 后采集失败 / 无对比数据** | **计** | 真缺数据 |
| 固件合规未录基线（`conf/fw_required.txt` 全注释） | 不计（且整段不显示） | 待启用项 |
| **已录基线但无固件数据** | **计** | 采集缺失 |
| 本机无可判定固件项（无 VBIOS / 未匹配基线） | 不计 | 平台固有 |
| OS-BMC 未启用 | 不计 | 待启用项 |
| GPU ECC：NVIDIA 未生成 `gpu_ecc_inventory.csv` | **计** | 采集缺失 |
| GPU ECC：AMD 未取到 RAS 数据 | 不计 | ROCm 工具链限制 |

表尾分别汇总「本平台固有/宽容 N/A」与「本机待启用/待配置 N/A」两组，后者不与前者混列：读者据此可分辨「这台机本来没有」与「这台机有条件但未开启或未录基线」。

### 7.7 输出片段示例

以下为格式示意（数值为示例，非某台机器结论）：

```
| # | 检查项 | 结果 | 说明 |
| 1 | PCIe 链路完整 | ✅ PASS | 128 条链路满速（无降速/降宽） |
| 2 | CPU 配置一致 | ✅ PASS | 2 颗 CPU 型号/Stepping/核数一致 |
| 3 | 内存容量一致 | ✅ PASS | 已插 24 条同容量（64 GB） |
| 4 | 内存运行速率 | ✅ PASS | 降速运行（现速 5200 MT/s，额定 6400 MT/s；已插 24/32 槽属 >1DPC 配置，降速为平台规范正常现象） |
| 5 | GPU VBIOS 版本一致 | ✅ PASS | 97.10.64.00.0C |
| 6 | GPU ECC | ✅ PASS | 本次与累计均无错误（volatile 0 / aggregate 0） |
| 7 | GPU PCIe 链路完整 | ✅ PASS | 全部 GPU 处于最高 PCIe 速率 |
| 8 | NVLink 互联 | ✅ PASS | 全互联无降级链路 |
| 9 | DCGM 诊断 | ⚠️ WARN | 配置项 Fail（Persistence Mode 未开启，非硬件故障） |
| 10 | SEL 事件 | ✅ PASS | 12 条 SEL，无 Critical/PCIe 错误（有历史事件） |

判定: 有条件通过（1 项 WARN，建议记录后交付）
```

交付时验收清单作为交接单使用；FAIL / WARN 项均附具体说明，可直接转发客户。

## 8. 专项判定口径

### 8.1 内存运行速率

**问题**：`MEM_NOM` 曾用 `extract "Speed:"` 只取第一条内存的额定速率。混插机型（同一厂商、三种部件号）实测 16 条内存分属 4800 MT/s 与 6400 MT/s 两档，控制器只能按最低档 4800 训练，由此得出的「额定 6400、现速 4800、≤1DPC 仍降速，建议核查 BIOS」结论是错的 —— 4800 就是该配置的最低额定，与 BIOS 无关。

```
2R 模块 × 7    额定 4800 MT/s
1R 模块 × 7    额定 6400 MT/s
2R 模块 × 2    额定 6400 MT/s
（同一厂商、三种不同部件号）
→ 控制器只能按最低档 4800 训练，16 条全部跑 4800（Configured Memory Speed 一致）
```

**修正**：

1. 额定改取整机**最低**额定（遍历在位内存的 `Speed:` 取最小值）。
2. 新增混插检测：部件号、额定档、Rank 三种维度去重计数，任一大于 1 即判定为混插。
3. 验收按交付口径分档，顺序不可颠倒：

| 优先级 | 情形 | 判定 | 文案口径 |
|--------|------|------|---------|
| ⓪ | 运行速率等于 **CPU 内存控制器上限**（DIMM 额定高于该上限） | PASS | 标注「运行在 CPU 内存控制器上限」，并给出 CPU 官方上限值与 DIMM 额定值 |
| ① | >1DPC（含插满）降速 | PASS | 属平台规范，与是否混插无关，优先于混插判定 |
| ② | 规格混插（额定速率或 Rank 不同） | WARN | 控制器只能按最低档训练，如实陈述，不写「建议统一型号」 |
| ③ | 仅料号不同（额定与 Rank 一致） | PASS | 不提示：市场批次完全统一不现实，规格一致即属良好 |
| ④ | 不混插 + ≤1DPC 仍降速 | WARN | 真问题，建议核查 BIOS |

**注**：JEDEC SPD 的 `Module Revision Code` 可区分修订批次，但 `dmidecode` 不输出该字段，因此只能表述为「N 种不同料号」，不得臆断为「仅修订版本差异」。

**空槽不参与取值**：`dmidecode` 会为每个空槽输出一段 `Memory Device`（`Size: No Module Installed`，且 `Speed` /
`Configured Memory Speed` 为 `Unknown`）。速率与额定均**只在位内存条**取值，否则空槽在前时会把 `Unknown` 当成现速，
与额定值不等 → 误报「降速，建议核查 BIOS」。实测 DGX A100（16/32 槽在位）16 条全部 3200/3200，即因该原因误报。

**CPU 内存控制器上限（优先级 ⓪ 的依据）**：内存控制器位于 CPU 封装内（AMD Zen 在 I/O Die、Intel Xeon 在片内），
因此 DDR 速率天花板是 CPU 规格属性，而非内存条属性。判定基准取 `min(DIMM 额定, CPU 上限)`：达到该基准即判 PASS。

| CPU 型号族 | 官方上限（1DPC） | 说明 |
|---|---|---|
| Intel 6 代至强 `6xxxP`（Granite Rapids） | 6400 | — |
| Intel 6 代能效核 `6xxxE`（Sierra Forest） | 5600 | — |
| Intel 5 代 Platinum `85xx–89xx`（Emerald Rapids） | 5600 | 实测 Xeon Platinum 8580 |
| Intel 5 代 Gold `65xx`（Emerald Rapids） | **5200** | Intel ARK：Gold 6526Y 为 DDR5-5200 |
| Intel 4 代 Platinum `80xx–84xx`（Sapphire Rapids） | 4800 | 含 `84xx+` |
| Intel 4 代 Gold `63xx/64xx`、Gold `5xxx`、Silver `4xxx`、Bronze `3xxx` | 4800 | — |
| AMD EPYC 9005（Turin） | 6000 | — |
| AMD EPYC 9004（Genoa / Bergamo） | 4800 | — |
| AMD EPYC 7003/7002（Milan / Rome） | 3200 | — |

**未收录型号不回退猜测**：`cpu_mem_limit()` 返回空时，本判定整体不启用，退回「按 DIMM 额定比对」的原始口径（从严，可能多报 WARN）。
该取舍的原则是：宁可多报可复核的 WARN，不可把真实降速解释为「正常」。型号字符串处理会归一化大小写、`-`/`_` 与多余空格。

### 8.2 PCIe 降速判定基准

| 缩写 | 全称 | 含义 |
|------|------|------|
| `LnkCap` | Link Capabilities Register | 该链路支持的上限（最高速率 + 最大宽度） |
| `LnkSta` | Link Status Register | 该链路当前协商结果 |
| Upstream / Downstream Port | — | 位置概念（上行/下行端口），与上述两个属性是两个维度 |

端点的 `LnkCap` 报的是**芯片自身能力**，而 Root Port / Switch 端口的 `LnkCap` 才描述「它到下游设备这条链路」的上限。判定公式：

```
本链路可达上限 = min(设备 LnkCap, 上游父桥 LnkCap)     # 速率、宽度分别取 min
实际           = 设备 LnkSta
实际 == 上限 → 满速        实际 < 上限 → 降速 / 降宽
```

两种错误基准：

- **只用设备自身 `LnkCap`**：芯片能力强于端口时误报。HGX B200 板载 ConnectX-7 芯片 `Gen4 x2`、上游 root port 仅 `Gen3 x2`，实际 `Gen3 x2` 已跑满端口天花板，却被判「降速」并拉低验收结论。
- **只用上游 `LnkCap`**：反向误报。Gen4 卡插 Gen5 槽跑 Gen4 属正常，只比上游会把正常链路判成降速。

**兜底**：找不到父桥映射时退回「设备自身 `LnkCap`」基准，保持原有行为不劣化。

**判定范围**：只判 endpoint 设备（网卡 / GPU / RAID 卡）。bridge 端口降速属下游能力协商（x16 口接 x8 卡为正常），标注「协商（下游能力）」不计异常；管理芯片（ASPEED / Matrox / VGA）标注「管理芯片固有」；USB 主控、串行总线、音频、信号处理等非关键通路外设标注「外设固有」，单列计数，不计链路异常。

### 8.3 PCIe 链路解析：BDF 的两种格式

`lspci -vvv`（`pcie_full.log`）的 BDF 前缀有两种形式，解析须同时兼容：

| 格式 | 样例 | 出现场合 |
|------|------|---------|
| 两位域 | `00:1f.0`（bus:dev.func） | 单 PCI 域平台（多数） |
| 四位域 | `0000:00:1f.0`（domain:bus:dev.func） | 多 PCI 域平台，lspci 自动带域名 |

正确写法为「域名作可选前缀」：`^([0-9a-f]+:)?[0-9a-f]{2}:[0-9a-f]{2}\.[0-9]`。

两种错法都会**静默失效**（不报错，而是链路表恒空，报告写成「旧采集无 `pcie_full` 全量日志」，把解析失败伪装成采集失败）：

- 只认两位域（`^[0-9a-f]{2}:`）→ 多域平台整份解析不出；
- 要求三段（早期写法）→ 漏掉多数单域平台。

排查手法：报告出现「N/A（旧采集无 XXX）」时，先确认原始日志存在且非空，再核对解析正则。

### 8.4 物理位置反查：剔除占位 Bus Address

网卡「物理位置」列 = 设备 BDF → 沿 PCIe 桥链逐级上溯 → 命中 SMBIOS 槽位表（Type 9）的 Bus Address。

SMBIOS 中存在地址未填充的槽位记录时，BIOS 写 `0000:00:00.0`，剥掉域名后 bus 为 `00`，而 bus 00 是根总线（host bridge），任何设备上溯到顶都会经过它，于是所有上溯到根总线的设备都会误命中该槽位名。

修法：构建槽位映射时剔除占位地址 —— `0000:00:00.0`（未填充）、`ff:00.0`（占位），并对 bus `00` 再设一道保险；反查不到时如实留空（`—`），不猜槽位。判据：槽位记录的 Bus Address 若为 `xx:00.0` 形式或 bus 落在 `00` / `ff`，视为无效，不参与反查。

### 8.5 SEL 告警终态

`Asserted` / `Deasserted` 是同一事件的状态机两态，判定须**按事件键取最后一次出现的状态**：末次为 `Asserted` 才算未解除。仅判断「该键是否出现过 `Deasserted`」会漏判反复告警（`A→D→A→D→A` 这类序列只要曾解除过一次就会被当成已自愈）。

- 统计口径为唯一「传感器 | 事件」键数，`SEL_CRIT_UNRESOLVED` 与 `SEL_CRIT_RECOVERED` 互补，两者之和等于告警键数。
- **断电豁免**：统计时同时收集断电类事件（`Power Supply` / `Power Unit` 的 `AC lost` / `Power off-down`）的时间戳；未解除告警若全部落在这些时刻，判 WARN（掉电瞬间传感器读数触发，BMC 恢复后不补 `Deassert`）；只要存在与断电无关的未解除告警，仍判 FAIL。
- 部分 BMC 在传感器恢复后不补发 `Deassert`，这类「末次 Asserted 但硬件已恢复」的记录需结合当前传感器读数人工判读，报告如实呈现数字，不代为断言。

### 8.6 GPU 模组状态与采集时机

`GPU_COUNT=0` 是采集事实，不能直接推出「未装模组」。报告按三态决定措辞与验收计数：

| 状态 | 判据 | 报告措辞 | 验收 |
|------|------|---------|------|
| `present` | 有 GPU 数据 | 正常输出明细 | 正常判定 |
| `unknown` | PCI 有加速卡但管理工具无数据（驱动未装/异常） | 「⚠️ 未识别到 GPU 模组：本次采集未枚举到任何加速卡（原因）」+ 复采建议 | GPU PCIe / NVLink / DCGM 判 N/A，**计入数据不足** |
| `absent` | PCI 无加速卡（PCI 枚举在 BIOS POST 完成，与开机时长无关） | 「⚠️ 未识别到 GPU 模组：本次采集 PCI 未枚举到任何加速卡（采集时系统已运行 N 分钟）」 | 按平台固有折叠，不计 |

**文案纪律**：只陈述「未识别到」。不写「无模组 / 平台无 GPU」（替客户下结论），也不写「无法判定是否装有模组」（会被读成可能装着）。

**平台标签与模组状态分离**：`PLATFORM=x86_64_head` 只表达「无本地 GPU + 存在 PCIe Fabric 交换机」这一形态，不代表模组在位；模组是否识别到由 GPU 段的「状态」行单独说明。

**不再按开机时长判「采集过早」（v1.58.1 起）**：PCI 枚举在 BIOS POST 阶段完成，系统已运行 2 分钟时 PCI 上有什么就是有什么——按 uptime 判「GPU 结论无效」会让同批同型号机器里开机时间短的那台多出一项 WARN，凭空产生差异（实测三台 AMD 机头 `state` 全是 `absent`，只有开机 2 分钟那台多一项）。现在只把 uptime 作为事实写进 GPU 段（「采集时系统已运行 N 分钟」），**不再有「采集时机」验收项、不再据此判 GPU 结论无效**；`unknown` 只由「PCI 有加速卡但管理工具无数据」触发。采集端仅在开机 <60 秒且未识别到 GPU 时打印一行提示（不阻止采集），不影响报告判定。

### 8.7 GPU 功耗上限被改

`nvidia-smi -pl` 调整功耗上限后，功耗列仍显示「功耗(检测/额定)」，表面看不出上限被改。报告因此增加一行，仅在 `Current Power Limit ≠ Default Power Limit` 时出现，并按限值归组：

```
| ⚠️ 功耗上限 | 被改过：GPU0/1/4 → 800W（默认 1000W）；满载时这些卡只有相应比例的功耗预算（掉频、各卡算力不均）；若非刻意设置，执行 sudo nvidia-smi -pl 1000 恢复后复测 |
```

验收清单同步追加条件项 `GPU 功耗上限 → WARN`（仅检出时出现）。数据源为既有 `gpu/gpu_full.log` 的 `Current Power Limit` / `Default Power Limit`，旧采集同样生效，无需重采。另自 v1.54.25 起采集端补采裸 `nvidia-smi`（`gpu/gpu_smi.log`），提供现场最常看的 `Pwr:Usage/Cap`、显存占用、利用率一屏形态。

### 8.8 GPU ECC

数据源为 `gpu/gpu_ecc_inventory.csv`（`nvidia-smi --query-gpu=ecc.errors.*`，零新增采集）。判定分两个维度，不把四类计数混加：

- **性质**：`可纠正`（HBM 常态自愈，不卡交付）与 `不可纠正`（数据损坏，必须处理）。
- **时机**：`volatile`（本次驱动加载以来，正在发生的才算问题）与 `aggregate`（终身计数，含出厂老化测试，是 NVIDIA RMA/保修判定依据，Ampere 及以后不支持清零）。

| 条件 | 判定 |
|------|------|
| **`ECC Mode = Disabled`** | **WARN（优先于下述各档）**：关闭后计数恒为 0，不可作为健康依据；数据中心卡应开启 ECC。恢复方式：`nvidia-smi -i <卡号> -e 1` 后重启并复采 |
| `volatile 不可纠正 > 0` | FAIL（需报修） |
| `volatile 可纠正 > 0` | WARN |
| `aggregate 不可纠正 > 0`（历史累计） | **FAIL（v1.62.36 起，原 WARN）**——显存曾发生不可纠正错误，即使当前 volatile 已归零或计数被重置，也需报修确认；报告与验收均标 ❌ |
| **`aggregate 可纠正 ≥ 10`（单卡）** | **WARN（v1.62.35 起门槛，原 v1.62.0 为 10 万）**——累计可纠正错误已达需确认量级，报告逐卡点名（如「GPU2 累计约 1.9 亿条」）。**可纠正错误虽已被 ECC 纠正、不直接损坏数据，但数量级远超正常机（0~数百），说明该卡 HBM 长期在纠错**；1000~99999 仅在说明里标注、不改变结论（避免正常老化被当故障） |
| **退役行 `Remapping Failure Occurred = Yes`** | **FAIL**——显存行无法被遮蔽，属 NVIDIA 厂商 RMA 条件 |
| **退役行 `pending = Yes`** | **WARN**——待处理的页/行重映射，重启后复查是否已处理；持续 pending 需报修 |
| **退役行 `UE > 0` 或 `CE ≥ 8`** | **WARN**——当前计数虽已归零，但历史上有行因不可纠正/大量可纠正错误被永久重映射（记录并观察，不卡交付） |
| 全 0（含退役行全 0） | PASS |

混加会造成两种误导：分不清性质（可纠正与不可纠正同权）与分不清时机（历史累计被当作当前故障）。判定顺序为「ECC 是否开启 → 性质 → 时机」：ECC 关闭时四类计数恒为 0，若仍按「全 0 判 PASS」，
等同于以「无计数」证明「无错误」，逻辑不成立，故该项独立判 WARN。**`aggregate` 归零的含义**：该计数正常只增不减，同一台机器两次采集间归零说明换过卡或换过模组，此时旧记录不应作为当前状态依据，验收记录应留一句「模组已更换」的说明。

行重映射（`Remapped Rows`）数据源 `gpu/gpu_remapped_rows.csv`（`nvidia-smi --query-remapped-rows`，逐卡一行）。**语义与 ECC 计数不同**：它是**永久记录**——行被重映射后重启、重置驱动都不会清零，所以「volatile 全 0」不能证明「从没出过错」。报告在 GPU 段单列「退役行」一行，任一卡非零时加 ⚠️ 并**逐卡点名**（如 `GPU6 CE 0/UE 1`）；旧实现把 `pending`/`failure` 两列（值是 No/Yes）当数字求和，导致 `Remapping Failure Occurred=Yes` 在报告里恒显示 `fail:0`（v1.59.0 修正）。Bank 余量细节仍可在 `gpu_N_ecc.log` / `gpu_N_detail.log` 中查，

**AMD 口径（v1.68.26 ROCm 7 / 10 兼容；v1.68.35 实测 7.0.2 / 7.2.4 / 10.1.0）**：AMD 不生成 `gpu_ecc_inventory.csv`，采集端把 RAS 计数写入 `gpu/gpu_amd_ras.log`（ROCm 10：新版 `amd-smi metric` 的 `ecc.total_*` 经 `lib/amd_schema.sh` 转换；ROCm 7：`amd-smi metric -e -P` 表格的 `TOTAL_CORRECTABLE_COUNT` / `TOTAL_UNCORRECTABLE_COUNT` / `REPLAY_COUNT`；老格式 `SINGLE_ECC` / `DOUBLE_ECC` / `rocm-smi --showrasinfo` / `--query-ecc` 仍兼容）。解析按优先级匹配并**统计命中数**——一个计数都没匹配到就只写「已采集（N 行）」，不再把未匹配当 0（旧实现 grep 区分大小写 + awk sum 恒出 0，ROCm 7 表格格式下 CE/UE 恒为假零）。温度列取**热点（junction/hotspot）**，无则 edge → 最后 memory（旧实现贪心匹配取到最后一个温度键，恒取显存温度，且两代工具键序不同结果不一致）。其它两代共用口径：SN/VBIOS 取 `gpu_amd_full.log`（ROCm 10 由 `ifwi.part_number` 转换，ROCm 7 由 `vbios.part_number` 转换或 rocm-smi 原值）、最大功耗 `limit.ppt0.max_power_limit` / `limit.max_power`、xGMI 拓扑 `gpu_amd_topo.log`（ROCm 10 由 `amd-smi topology --json` 采，ROCm 7 由 `rocm-smi --showtopo`）。**xGMI 互联健康按拓扑实测判定（v1.68.31）**：ROCm 10 要求有向 XGMI 链路数 = N×(N−1) 且全部 ENABLED；ROCm 7 要求 C(N,2) 对均为 XGMI 且 hops=1；不满足 → 摘要带 ⚠️ 且验收出「AMD xGMI 互联」WARN。**AMD 显存坏页（`gpu_amd_badpages.log`，bad-pages 的 retired/pending/un-res）单独一行呈现**——语义对应 NVIDIA 退役行，**不是** RAS 计数；RAS 的 CE(可纠正=单比特)/UE(不可纠正=双比特) 对应 NVIDIA ECC，两者不混算；坏页非空时 GPU ECC 判 WARN。
**ROCm 三版本采集兼容（v1.68.35）**：MI355X 实测三台——ROCm 7.0.2（amd-smi 26.0.2：static 用 `vbios` + `limit.max_power`，有 rocm-smi）、ROCm 7.2.4（amd-smi 26.2.2：`ifwi` + `limit.ppt0.max_power_limit`，有 rocm-smi，但 `asic.market_name` 报泛称「AMD Radeon Graphics」）、ROCm 10.1.0（amd-smi 27.1.0：同 7.2.4 schema，无 rocm-smi）。`lib/amd_schema.sh` 两种 schema 都认；market_name 为泛称/N/A 时回退 `board.product_name`（MI355 AC OAM），`gpu_spec` 增 `*MI355*` 兜底额定 288GB；ROCm 7 主数据走 rocm-smi 平铺 JSON、RAS 用 `amd-smi metric -e -P` 表格。三版本报告结构一致（GPU 型号/显存/功耗/VBIOS/ECC/坏页/xGMI 均一致，xGMI 文案分别为 ROCm 7 的 28 对 hops=1 与 ROCm 10 的 56 条 ENABLED）。

**AMD 采集全量兜底（v1.68.36）**：ROCm 7.x（rocm-smi 主路径）与 ROCm 10.x（仅新版 amd-smi 路径）均把两套工具的原始输出全量落盘（全部走 `run_and_log(_parallel)`，带 `# Command` 命令头与退出码，写 manifest）：
- rocm-smi：`--showallinfo`（full）、`--showproductname --showuniqueid --showmeminfo vram --showtemp --showpower --showuse --showclocks --showpids`（inventory）、`--showmeminfo all`、`--showtemp`、`--showpower`、`--showuse`、`--showclocks`、`--showfwinfo`、`--showrasinfo`、`--showtopo`、每卡 `-d N --showallinfo`（`gpu_amd_N_detail.json`，v1.68.36 修了卡数判据 `unique_id|uniqueid` 恒不匹配致明细从未生成的 bug），补 `--showdriverversion` / `--showpagesinfo` / `--showxgmierr` / `--showcomputepartition` / `--showmemorypartition` / `--showmetrics` / `--showenergycounter`（按 `--help` 探测支持才采）。
- amd-smi（新版）：`static`、`metric`、`bad-pages`、`process`、`list -e`、`xgmi`、`partition`、`metric -e`；ROCm 10 路径另以 `topology`/`firmware` 为主文件，ROCm 7 路径另存 `*_amdsmi.log`（不覆盖 rocm-smi 主口径）。`gpu_amd_new_schema.log` 由 `gpu_amd_static.log`+`gpu_amd_metric.log` 去头后拼成（报告端 converter 仍认原格式）。
- v1.68.37 按 `--help` 再补齐：amd-smi `node`（ROCm 7.2.4+/10：节点电源 + UBB 底板温度/gtt）与 `fabric`（ROCm 10：UALoE/UALink）按 help 命令列表精确探测后采集；rocm-smi 补 `--showhw`（纯文本表格：node/DID/GUID/GFX ver/RAS 使能/VBIOS/BUS/分区）与合并的 `gpu_amd_rocm_misc.log`（`--showvbios/--showid/--showbw/--showgpuclocks/--showprofile/--showmaxpower/--showmemoverdrive/--showoverdrive/--showperflevel/--showclkvolt/--showclkfrq/--showmemuse/--showvoltage/--showreplaycount/--showvc/--shownodesbw`，按 help 探测存在才加入）。
- 不采：`amd-smi event` / `rocm-smi --showevents`（监听/阻塞，实测 timeout）、`rocm-smi --showtempgraph`（图形交互）、`rocm-smi --showhw --json`（官方 `NOT_SUPPORTED: Cannot print JSON/CSV output for concise hardware output` → 仅存文本）、`amd-smi ras --cper`（7.x 不带 `--folder` 只打 warning 无数据，带 `--folder` 会向外写 CPER 文件，不符合只读采集口径）、`amd-smi set/reset/monitor`（写操作/持续监控）。
- 兜底层级：主数据（rocm-smi 平铺 JSON / amd-smi 转换）→ `new_schema` 转换兜底（型号/VBIOS/最大功耗/RAS）→ RAS 三级（showrasinfo → `metric -e -P` → new_schema ecc）→ 坏页（amd-smi bad-pages；rocm-smi pages 留档）→ xGMI（topology 两种格式 + xgmi 原始留档）→ 无工具时 lspci PCI 清单降级。

另按 AMD Instinct 验收指南（Basic system health checks）增加两项 AMD 专属验收（仅 AMD 平台且对应采集日志存在时追加，旧采集不出现）：
`AMD 启动参数`（校验 `os/cmdline.log`：**必需** pci=realloc=off / pci=bfsort / iommu=pt，Intel 主机另加 intel_iommu=on；
**可选（optional）** numa_balancing=disable / modprobe.blacklist=amdgpu——缺必需项 → ℹ️ 提示（v1.68.30：现阶段采集为主，不计 WARN、不影响结论；压测/性能验收前应按指南配置），仅缺可选 → PASS 附注）、`AMD 驱动错误`（扫 `os/dmesg_amd.log` + `os/journal_amd_err.log`；
已知良性提示不计错误：`RAS early init service failure! ret:-95`（EOPNOTSUPP，ROCm 10 启动每卡一条）、`WARN: GPU is throttled, expect performance decrease`（GPU 负载/功耗管理下的正常降频提示，实测 8×MI355X 跑 rvs 时出现 4 条且温度 49~64°C、ECC/坏页全 0，空载机 0 条）——其它 amdgpu 错误 → WARN）；
GPU PCIe 链路项并入 `DevSta` 的 `FatalErr+` 检查（命中 → 该卡记降级/FAIL）。

**AMD 模组段（v1.68.32）**：AMD OAM 平台没有 HMC（HMC 是 NVIDIA HGX 模组的带外管理控制器）——报告里不显示该行；「## 模组」段列出每张 GPU 模组（OAM 卡）的板级 FRU——取自 `amd-smi static --json` 的 `board` 段（`product_name` / `model_number` / `fru_id` / `product_serial`；后者即 GPU 明细 SN）。模组**底板（UBB）**FRU 序列号在 ASRockRack 8U8M-TURIN2 等平台带内未暴露（IPMI FRU 仅 Builtin ID 0、SDR 只有 `TEMP_UBB_*` 温度/功耗传感器、amd-smi 无 UBB 字段），**v1.68.33 起由 BMC Redfish 读取**：`/redfish/v1/Chassis/UBB`（ChassisType=Enclosure，实测型号 `AMD Instinct MI355 AC UBB`，含 SN/P/N/来源）→ 报告「模组底板（UBB）」表；同时把 `Chassis/OAM_0..7`（Card）的 SN 与 amd-smi `board.product_serial` 逐卡核对（一致时注明「核对一致」）。未配 `--bmc-ip` 时只显示 OAM 卡 FRU 并提示该项需 BMC 带外。

**AMD 口径**：AMD 不生成 `gpu_ecc_inventory.csv`，采集端把 RAS 计数写入 `gpu/gpu_amd_ras.log`（`rocm-smi --showrasinfo` / `amd-smi metric -e` / `rocm-smi --query-ecc` 三级兜底）。报告端有数据即真判（单比特→可纠正、双比特→不可纠正；AMD 无 volatile/aggregate 之分，统一映射到 volatile），取不到数据判「平台固有 N/A」不计数。

### 8.8.1 GPU 清单解析与掉卡识别

`gpu_inventory.csv` 由 `nvidia-smi --query-gpu ...` 生成，采集层统一以 `bash -c "$cmd" >> log 2>&1` 落盘（stderr 一并保留，便于排障）。
当某张卡不可用时，`nvidia-smi` 会把 `Unable to determine the device handle for GPUn: <BDF>: Unknown Error` 写到 stderr，
该行位于 CSV 首行会把表头挤到第二行，按「首行是表头」解析即整体错位（实测某 8 卡机 1 张卡掉总线后出现
数量 8（实为 7）、型号串混入表头字段 `name`、温度 N/A）。

两条防线：

1. **采集层**：两张 `query-gpu` 清单命令屏蔽 stderr（`2>/dev/null`）；错误文本在 `gpu_smi.log` / `gpu_full.log` 中仍可查。
2. **报告层**：CSV 取数统一走 `_gpu_csv_body()`，只接受形如 `^[0-9]+,` 的数据行，跳过注释、表头与错误文本——历史数据同样受益。

**掉卡识别**：`GPU 数量` 取驱动可用卡数（数据行数）；当 PCI 枚举数（`lspci` 3D controller）大于可用数时，
GPU 段追加一行 `⚠️ 数量差异`，写明「PCI 枚举 N 张，驱动可用 M 张，差额 K 张未接管」，并与 XID / dmesg 交叉定位。
不以「数量」隐去差额——否则读者会误认为该平台就是该卡数。

### 8.9 固件合规段

- **门禁** `FW_COMPLIANCE_ACTIVE`：`conf/fw_required.txt` 未录入基线（全注释）时整段不出现（MD/TXT 同口径）；录入基线后自动显示，含 合规 / 落后 / 较新 判定，无基线条目仅作记录。
- **位置**：`电源 PSU → 能耗台账 → 固件合规 → 健康检查 → PCIe 链路明细（附录） → 术语说明`。
- **数据可见性**：固件版本数据仍在 `firmware/fw_versions.log`、`firmware/fw_compliance.csv` 与报告 JSON（`firmware` 字段，未启用时 `items` 为空）中可查。「数据不可见」的诉求由采集与落盘满足，不等于要在正文显示。
- 报告端对旧采集的过滤：非 NVIDIA 平台丢弃 `NVSWITCH` 行（旧实现会把工具版本当固件版本），丢弃 USB 存储与 USB 网卡行。

### 8.10 PCIe AER 错误统计

只比对 `LnkCap` / `LnkSta` 会漏掉持续纠错但速率正常的链路。报告按 BDF 统计 AER：源取 `journalctl -k` 与 `dmesg` 中命中较多的一路，逐 BDF 计数并区分可纠正（`RxErr` / `BadTLP` / `BadDLLP` / `Timeout`）与不可纠正（`Fatal` / `Unsupported Request`）。

- 健康检查单独成行，不被「链路 PASS」掩盖；验收清单在检出时追加条件项。
- SEL 侧 PCIe 记录分三级：不可纠正 → FAIL；可纠正 → WARN；历史（该批记录最新一天比 SEL 最新事件早 90 天以上）→ WARN 并标注时间跨度。
- 排查提示：可纠正错误集中在某个下游端口时，通常指向该端口下的卡 / riser / 槽位；空闲状态仍持续报错时优先检查交换机端口层。
- AER 计数是内核已记录的历史，不随本次采集产生；判断是否与本次采集相关，看最早一条的时间戳是否早于采集开始时间。

### 8.11 机头与 Fabric 交换机文案（厂商中立）

| 位置 | 文案 |
|------|------|
| 平台行 / 设备形态 | `GPU 机头（PCIe Fabric 接模组，模组单独采集）` |
| 硬件概览 GPU 模组行 | `未识别到（…）`；有卡时给实际数量 |
| PCIe Fabric Switch | `PEX890xx（模组互联通道，NVIDIA HGX 或 AMD OAM 通用）` |

同一批 PEX89xxx 在 AMD OAM 整机上属于模组互联芯片，文案不得写死厂商，否则等于告诉 AMD 客户「这是 NVIDIA 机器」。

### 8.12 GPU XID 分档

XID 为 NVIDIA 官方故障码，不同码的处置方式不同，不可一概判为告警。

| 档位 | 典型码 | 判定 | 处理建议（摘要） |
|------|--------|------|------------------|
| 硬件类 | 48 双比特 ECC、62 页退役、63 行重映射、74 NVLink 错误、79 掉出总线、13/31 非法访问 | WARN / FAIL | 按硬件故障方向处置 |
| Fabric 与已纠正类 | 149 NVSwitch/NVLink 管理事件、119/120、94/95/38 已纠正 | **提示** | 列出留痕，不计入结论 |
| 未收录码 | 其他 | WARN | 对照官方说明逐条核对（从严） |

**依据**：XID 149（`NETIR_MFDE_EVENT`）属 Fabric 管理事件、标记 `Nonfatal`，不与显卡或显存故障关联；实测一台 8×A100 机器该事件记录 56 条而全部测试项通过，若按 WARN 计，整机结论会由「合格」降为「有条件通过」。

**多码并存**：处置建议按码逐条拼装（硬件类置顶、同码去重），不再只输出数值最小码的建议。

### 8.13 PCIe 板载低速位

判据：**该 bus 在 SMBIOS Type 9 中是否存在槽位声明**。

- 有槽位声明 → 视为可插拔卡，`LnkSta` 低于 `min(设备能力, 上游端口能力)` 时判降速并计入 WARN。
- 无槽位声明 → 视为板载设备（BOSS/内置 NVMe、板载 LOM、板载 BMC 及桥片），链路宽度由主板走线决定，单列「板载低速位」，不计链路异常。

**可靠性前提**：SMBIOS Type 9 **声明槽位少于 2 条**时视为槽位表不可靠，本判定整体不启用，退回「全部按可插拔卡从严判定」。
该前提针对白牌/ODM 机型槽位表不完整的情形——若不设此回退，真实插槽卡降速会被误归为板载而漏报。
报告在「板载低速位」说明中同步标注该前提，便于验收方自行复核。

### 8.14 CPU 频率策略

判据：`scaling_max_freq`（cpufreq policy 上限）与 `cpuinfo_max_freq`（内核报告的硬件上限）比对，并叠加 **boost 状态**。

| 情形 | 判定 | 说明 |
|------|------|------|
| boost 明确关闭（`cpufreq/boost=0` / `cpb_boost=0` / `no_turbo=1`） | 被限制 | 硬件睿频被禁用，实际最高频率受 policy 上限约束 |
| 驱动为 `acpi-cpufreq` 且 boost 未关闭 | **不判限频** | 该驱动的 policy 上限取自 ACPI `_PSS` 最高档，AMD 平台该项通常为基频；睿频经 CPB/CPPC 在 P-state 表之外实现，故该读数不反映睿频能力 |
| 其他驱动（`intel_pstate` 等） | 沿用上限比对 | policy 上限在该路径下反映实际约束 |

**取值来源**：采集端将 `scaling_driver` / `scaling_governor` / `scaling_{max,min}_freq` / `cpuinfo_{max,min}_freq` / `energy_performance_preference` 与 `boost` / `cpb_boost` / `no_turbo` 一并落盘（`cpu/cpufreq_policy.log`）；旧采集缺 boost 字段时回退读取 `lscpu` 的 `Frequency boost` 行。

**实测反例**：EPYC 7763 报 policy 上限 2450 MHz、硬件上限 3530 MHz 且 boost 启用，按旧口径判「被限制」；同批 EPYC 9575F 因内核对 `cpuinfo_max_freq` 的取值方式不同而判「未被限制」。两台驱动与 governor 相同，结论取决于内核取值方式而非实际能力，故须引入 boost 状态。
空闲态读数不代表睿频能力，压测时应以 `turbostat` 或 `cpupower monitor` 的实测频率为准。

## 9. FLD 诊断参考（`--fld-dir`）

关联 NVIDIA DGX Field Diagnostic 日志目录（`logs-<TS>/`），报告新增「FLD 诊断参考」段：

- **概览**：诊断版本、基础版本、产品、SN、总耗时与最终结果（PASS / FAIL）。
- **测试矩阵**：逐测试项的 PASS / 跳过 / FAIL 与组件数（解析 `run.log` 的 `Testing <test> OK/SKIPPED` 进度行与 `MODS-... | test | ... | component | OK` 矩阵行，纯文本解析，零新依赖）。
- **非通过项明细**：FAIL / 跳过逐组件列出。
- 适用场景：HGX / Dell 交付中把厂商出厂诊断结果并入 HwScope 报告，与自有采集交叉引用。

```bash
bash report/report.sh <采集目录> --fld-dir /path/to/logs-20251026-145655
```

## 10. 归档

采集结束生成两个压缩包，共用同一 14 位时间戳：

```
logs/<SN>-<ARCHIVE_TS>.tar.gz               # 详细分级日志
logs/report/<SN>-<ARCHIVE_TS>-report.tar.gz # 报告四件套
logs/remote_logs/                           # 远程采集归档（独立）
```

## 11. 术语说明

报告末尾附术语表（IB、额定/实际速率、GPU 直连、NVLink、NVSwitch、DCGM、SEL、SXM、PSID、退役行、CE/UE、volatile/aggregate、标识（DMI）、2DPC），存在 Mellanox 网卡时另附 MT 编号与型号对照表；未确认的型号编号不猜，避免误标。


**电源「空槽」口径（v1.62.37）**：部分平台（实测 Supermicro 8U，6 个电源位机箱）的 SMBIOS Type 39 会给
**未装电源的槽位**留一条记录——型号不同、`Max Power Capacity: 0 W`、对应 IPMI 传感器报 `Not Readable / ns`。
这类记录：① 明细表「额定容量」列显示 `—（空槽）`；② 不参与「实际在位颗数」；③ 不计入电源状态异常。
`PS*_Status` 只有明确 `0x0`（或 `fail/error/cr`）才判异常；`Not Readable / na / ns` 表示该位没有电源或读不到，
不是故障。


**GPU 数量两层口径（v1.62.38）**：`lspci` 看到的是「物理在不在 PCI 总线」，`nvidia-smi` 看到的是「驱动有没有接管」，
两者之差能直接分出故障类型：

| PCI 枚举 | 驱动接管 | 结论 | 报告表现 |
|---|---|---|---|
| = 驱动 = 机型应配 | 全部 | 正常 | 只显示「驱动可用 N / PCI 枚举 N」 |
| > 驱动 | 少 | **掉卡/驱动初始化失败** | ⚠️ 未接管行点名 BDF + dmesg 线索；验收「GPU 数量完整」判 FAIL |
| = 驱动 < 应配 | 少 | 物理缺卡/未插好/未上电 | 仅显示数量，不猜结论（需配置单或机型基线） |
| 0 = 0 | 0 | 平台无卡 | 不出现该行 |

实测反例：一台 8×H100 SXM5 机 PCI 枚举 8、驱动只接管 7（缺 `9a:00.0`，dmesg `RmInitAdapter failed! (0x62:0x55:2130)`），
修复前该机所有 GPU 项 PASS、整机仅因两条历史事件判「有条件通过」——**掉一张卡不进结论**。

## 附录 A 近期变更要点

| 版本 | 变更 |
|------|------|
| v1.51.8–v1.51.10 | PCIe 降速基准改为 min(设备, 上游)；内存额定取整机最低并检测混插，验收按 DPC 与混插分档 |
| v1.52.9 | GPU 明细新增 BDF / 设备 ID / Inforom 列；SXM 判定补第四路（不依赖 NVLink 健康） |
| v1.52.12–v1.52.16 | 软 RAID 明细表；SEL 改按告警终态判定；温度接入 OS 侧兜底；GPU PCIe 列名固定为 `PCIe(协商)` |
| v1.52.20 | SEL 未解除告警的断电豁免 |
| v1.52.24–v1.52.25 | PSU 容量缺失按成因注明（JSON 与验收剥离说明部分） |
| v1.53.16–v1.53.18 | 硬件概览「存储」行改为按型号 + 接口 + 单盘容量分组计数 |
| v1.53.20 | PCIe 链路新增「外设固有」判定（USB 主控等不计异常） |
| v1.53.32 | HTML 改三档响应式断点，取消等比 `zoom`；宽表由容器横向滚动 |
| v1.53.34–v1.53.36 | 非 NVIDIA 平台不再误判机头；NVSwitch 域 / DCGM 行 / Inforom 列不输出；SEL PCIe 记录区分历史与当前 |
| v1.53.37 | 新增 PCIe AER 统计与验收条件项 |
| v1.53.38–v1.53.43 | 固件合规段恢复「未录基线不显示」门禁，位置固定在能耗台账之后 |
| v1.53.40 | 新增采集时机告警（开机 < 3 分钟且无 GPU），三处呈现 |
| v1.53.41–v1.53.42 | GPU 模组三态措辞定稿：只陈述「未识别到」 |
| v1.54.25 | 新增 GPU 功耗上限被改检测；补采裸 `nvidia-smi` |
| v1.54.26–v1.54.30 | 新增 SR-IOV、网卡协议模式展示；BMC 管理地址来源（DHCP / 静态）；电源冗余、风扇冗余进入健康检查 |
| v1.54.27 | 验收项按报告章节顺序排列；说明列支持结论/建议分行 |
| v1.54.28 | ≤5 列窄表自动换行，≥6 列宽表保留横向滚动 |
| v1.54.32 | 内存 ECC（EDAC）进入健康检查；网卡归类统计抽为 `65_nic_accounting.sh` 三端共用 |
| v1.54.33 | 内存空槽显示 `空槽`（JSON 仍为 `EMPTY_SLOT`） |
| v1.54.34 | 仅 WARN / FAIL 说明按「——」分行 |
| v1.54.35 | 模块信息改为仅在 `mlxlink` 命令失败时提示 |
| v1.55–v1.61 | 见 `git log`（XID 分档、PCIe 限速定位、内存速率取 CPU 上限、网卡 SN 列与占位判据等）|
| v1.62.0 | GPU ECC 新增「单卡累计可纠正 ≥ 100000 → WARN 并点名卡」；计算网卡型号列列全多型号；IB 链路误码 N/A 按「以太模式 / 无活动链路 / perfquery 超时」三态分述 |
| v1.62.1 | 网卡卡级表新增「部件号(VPD)」「EC」列；主板段新增「主板 P/N」（BMC FRU）；SMART 寿命回捞；NVSwitch 无数据时给说明段；FRU 失败带原因 |
| v1.62.2 | 网卡 SN 退化为 GUID 时的说明按证据分流（固件未烧 SN / mstflint 无法访问 / MFT 未起）|
| v1.62.3 | 主板段新增「整机 P/N」（BMC FRU `Product Part Number`）|
| v1.62.6 | 主板 SN / 主板 P/N / 整机 P/N 改为**按 FRU 段**解析（整机 P/N 需 Product Serial 与系统 SN 一致；主板 P/N 需与 dmidecode 主板型号匹配），避免取到电源/背板的 PN；主表只留值，口径移到表下注释 |
| v1.62.19 | FRU 机箱区进报告（机箱 P/N、机箱 SN 并与 dmidecode 交叉）；JSON 增 `bmc.chassis_*` 与 `bmc.fru_devices[]`（逐设备可读性）；`ipmitool fru print` 并入共享快照，一次采集只执行一次 |
| v1.62.20 | 主板段按「整机/主板/机箱/固件」重排并加机箱类型；CPU 明细最大频率在 SMBIOS 值不可信时回落 `lscpu`（标 `*`）；电源编号 0 基/1 基归一 + 逐颗功耗对齐；MST 提示按实测状态分级（`ℹ️`/`⚠️`）|
| v1.62.23 | FRU 读取增加摘要回退（全量日志为空时用 `ipmi_fru_summary.log`，机箱 P/N、主板/整机字段不再丢）；判空改为「有非注释内容」而非文件大小 |
| v1.62.29 | 主板段拆「识别信息 / 固件与安全」两段：新增**主板型号**（Baseboard Product Name，此前只显示整机产品名）、BIOS 发布日期/厂商/Revision、SMBIOS 版本、UUID、资产标签、TPM；JSON `motherboard` 同步新增对应字段 |
| v1.62.32 | HTML 状态着色补 `ℹ️ 提示`（蓝）一档，判定格「有条件通过」（橙）/「基本通过」（灰）也着色；`cell_class` 先剥离 Markdown 加粗标记——此前判定格因 `**` 前缀永不着色 |
| v1.62.33 | **可纠正错误（CE）在正文凸显**：ECC 行按级别加 ⚠️/ℹ️ 图标；GPU 段新增「逐卡 ECC 明细」小表（只列有计数的卡，≥10 万或 UE>0 标 ⚠️，少量 CE 用中性「注：」），HTML 侧随之着色 |
| v1.62.34 | **只要有 CE 就标出来**：验收「GPU ECC」对任意 aggregate CE>0 给 `ℹ️ 提示`（蓝，计入提示数），≥10 万仍为 `⚠️ WARN`；报告逐卡 ECC 表的 CE 单元格一律带图标（≥10 万/UE→⚠️，其余→ℹ️） |
| v1.62.35 | 单卡累计可纠正（aggregate CE）门槛由 **10 万** 下调为 **10**（用户口径）：≥10 → ⚠️ WARN（进「有条件通过」）；1~9 → ℹ️ 提示（蓝，不影响结论）；同机内逐卡可分别落档 |
| v1.62.36 | **历史累计不可纠正（aggregate UE > 0）由 WARN 改为 FAIL**（用户口径）：验收判 FAIL、报告 ECC 行与逐卡 UE 列标 ❌；逐卡表 CE/UE 分列标注，UE>0 不再误标在 CE 列 |
| v1.62.37 | **空电源位不再误判为故障**：`PS*_Status = Not Readable / na / ns` 归为「未装/不可读」（只有 `0x0` 才算坏）；SMBIOS Type 39 中容量 `0 W` 的记录在明细里标「—（空槽）」，平台注改为「共 N 条记录，实际在位 M 颗」 |
| v1.62.38 | **GPU 数量分两层看**：报告 GPU 段常显「驱动可用 N / PCI 枚举 M」，不等时新增「⚠️ 未接管」行（**点名缺失 BDF** + 该 BDF 的 dmesg 线索）；验收新增条件项「GPU 数量完整」（仅 PCI>驱动 时出现，判 FAIL）；JSON 加 `pci_present / nvml_present / missing_bdf / missing_cause` |
| v1.62.39 | 报告整理：GPU 段「数量」与「数量差异」合并为一行 `驱动可用 X / PCI 枚举 Y`（附未接管 BDF）；显存总量标注「N 张可用卡」并改口径说明（不再给 GiB↔GB 换算系数）；GPU 段内 XID 行去掉自指（「→ 处置见 GPU 段」）；验收「硬件概览」加**内存厂商**（如 `SK Hynix×32`）、GPU 行注明 PCI 枚举与未接管、电源数量改**实际在位**并注明空置电源位 |

## 附录 B 验证状态

- **NVIDIA / AMD**：已由真机样本回归（B200 / B300 / A100 / MI300X 等）。
- **昇腾 / Intel / 国产加速卡**：代码路径与工具探测已实现，尚无真机样本，型号识别与输出解析标注「待真机校准」；无工具时回落 lspci 通用兜底，加速卡不会从报告中丢失。

---

**数据源优先级（v1.67.45 立规）**：**系统侧（OS）为基，BMC / Redfish 为兜底与校验**，有需要时才作为主源。

| 指标 | 主源（系统侧） | 兜底 / 校验 |
|---|---|---|
| 整机 / 主机基板 / 机箱 SN | SMBIOS（dmidecode） | IPMI FRU、Redfish Chassis |
| 电源颗数 | SMBIOS Type 39 **有效记录**（全占位记录不计） | IPMI PS*_Status 传感器 |
| 风扇数量 / 转速 | lm-sensors → hwmon sysfs | IPMI 传感器（OS 无数据时）、SMBIOS Type 27 |
| CPU 温度 | lm-sensors（coretemp/k10temp） | IPMI CPU_TEMP 传感器（两者并列展示、互为校验） |
| 进风 / 内存 / PCH 温度 | — | IPMI 传感器（OS 侧通常不暴露） |
| 内存 / 磁盘 / 网卡 / GPU | dmidecode、smartctl、lspci/ethtool、nvidia-smi | Redfish、DCGM |
| 模组底板 SN / HMC | —（OS 侧不可见） | Redfish Chassis/Assembly、IPMI FRU、`--gpu-baseboard-sn` |
| 固件版本 | nvidia-smi VBIOS / nvflash（InfoROM、构建日期） | Redfish FirmwareInventory |

**原则**：任何「实物数量」都必须两侧对账；某侧缺数据不得推断为「没有」。
**没采带外（无 `--bmc-ip`）时**报告会显式写明「本次未采集带外（Redfish）」，而不是写「未发现 / 未取到」。

**概览/预览条目顺序（v1.67.54）**：「硬件信息清单 → 预览」与「验收清单 → 硬件概览」统一为
`准系统 → CPU → 内存 → GPU → 计算网卡 → 其它网卡 → 阵列卡 → HBA(直通卡) → 硬盘 → 电源 → 风扇`
—— 计算 → 网络 → 存储（控制器在前、盘在后）→ 供电 → 散热；某类部件不存在时该行不出现。
