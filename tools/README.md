# HwScope 运维工具库（tools/）

> 服务器运维脚本集。**部分脚本会修改系统配置**，使用前请确认「危险度」标注与各脚本的二次确认项。
> 工具定位：运维机 / 服务器侧操作，不参与采集流程；采集由 `hwscope.sh` 与 `modules/` 完成。
>
> 索引与分类速查见 [docs/TOOLS.md](../docs/TOOLS.md)；Windows 侧工具见 [docs/WIN_TOOLS.md](../docs/WIN_TOOLS.md)；
> Agent 协作工具见 [tools/agent/README.md](agent/README.md)。

## 通用约定

| 约定 | 说明 |
|------|------|
| 帮助 | 各脚本支持 `-h` / `--help`（打印脚本头部注释块）。v1.60.1：`show_script_help` 修好「头部有 `# shellcheck` 或其它前置注释时，`-h` 只输出那一行就结束」（实测 `nic_tool.sh` / `cable_map.sh` 曾把 `# shellcheck disable=SC2010` 当用法打印）；`redfish_fw_list.sh` 现也支持 `-h`（仍接受两个位置参数供 `modules/12_bmc.sh` 内部调用） |
| 带值参数 | 缺参即报错退出（v1.49.21）。旧写法 `shift 2` 在只剩一个参数时是静默 no-op，`while` 永不前进，会卡死且零输出 |
| 危险度 | 🟢 只读 / 🟡 仅远程只读采集 / 🔴 修改系统配置。写入类均有二次确认提示 |
| 凭据 | 远程连接一律交互式输入密码；不使用 `sshpass` 等明文密码方式，密码不落盘、不进进程列表 |
| 报告体系 | 报告生成 / 验收清单 / 在线预览 / 多机对比自 v1.35.0 迁至 `report/` 模块，`tools/` 下不再保留同名文件（v1.35.3 移除兼容 wrapper），详见 [report/README](../report/README.md) |
| 时间戳 | 输出目录与归档包时间戳统一 `date '+%Y%m%d%H%M%S'`（14 位连写） |

## 分类速查

| 类别 | 脚本 | 危险度 |
|------|------|--------|
| 诊断 / 只读 | `nvlink_verify` · `firmware_check` · `sel_monitor` · `cable_map` · `sync_version` · `power_monitor` · `cleanup` · `redfish_fw_list` | 🟢 只读（`cleanup` 删除输出目录，需 yes 确认；`cable_map` 断口联动验证需确认） |
| 写入操作 | `bmc_tool` · `nic_tool` · `net_dhcp` · `dhcp_server` · `install_tool` · `install_ai` · `fw_baseline_import` · `sync_time` | 🔴 修改系统或设备配置 |
| 远程 | `remote_collect` · `remote_run` | 🟡 远程执行（采集 / 命令，本身只读） |
| Agent 协作 | `agent/agent_sync` · `agent/git_push` · `agent/report_regression` · `agent/regen_reports` · `agent/repo_realign` · `agent/sn_check` · `agent/bmc_pass_smoke` · `agent/lib_proxy` | 🟢 只读或仅操作 git / 报告（`git_push` 推送，`repo_realign --sync/--protect` 改动本地仓库） |
| 报告体系 | → `report/` 模块（`report.sh` · `batch_compare.sh` · `report_server.sh` · `md2html.awk`） | 🟢 只读 |

---

## 🟢 诊断 / 只读类

### `nvlink_verify.sh` — NVLink 完整性校验

```bash
bash tools/nvlink_verify.sh
```

| 检查项 | 判据 |
|--------|------|
| 拓扑 | 解析 `nvidia-smi topo -m`，标出非 NVLink 的降级链路 |
| 链路 | `nvidia-smi nvlink --status` 查 CRC 错误与链路 down |
| 结论 | 输出健康判断（解析逻辑在 `lib/nvlink.sh`，与 `report/report.sh` 共用） |

依赖：`nvidia-smi`。无参数。

### `firmware_check.sh` — 固件版本核对

```bash
sudo bash tools/firmware_check.sh                  # 采集当前版本
sudo bash tools/firmware_check.sh --save-baseline  # 存为验收基线
sudo bash tools/firmware_check.sh --diff           # 与基线对比
```

| 参数 | 说明 |
|------|------|
| `--save-baseline` | 将本次清单存为基线；已有基线时提示覆盖，并备份为 `fw_baseline.txt.bak-<时间戳>` |
| `--diff` | 与基线逐行对比，标出变化；无基线时提示先存基线 |

汇总项：GPU VBIOS / BMC FW / NIC FW（CX5–CX8）/ NVSwitch FW。
输出：`logs/fw_check/fw_now_<时间戳>.txt`，基线 `logs/fw_check/fw_baseline.txt`。依赖 root。

### `sel_monitor.sh` — SEL 事件增量巡检

```bash
sudo bash tools/sel_monitor.sh          # 只报新增事件
sudo bash tools/sel_monitor.sh --reset  # 重建基线（忽略历史）
```

按事件 ID 单调递增判定新增（较整行匹配可靠），严重事件与 PCIe 事件分类高亮。
v1.49.21 起严重事件计数排除 `Deasserted` 自愈行：旧匹配模式含 `assert`，是 `Deasserted` 的子串。
输出：`logs/sel_monitor/`（基线 `sel_baseline.txt`、`sel_last.txt`、本次报告 `sel_report_<时间戳>.txt`）。
依赖：`ipmitool`。

### `cable_map.sh` — 线缆拓扑

```bash
sudo bash tools/cable_map.sh
```

| 步骤 | 内容 |
|------|------|
| 1 | BDF ↔ mlx5 ↔ netdev 映射（以 sysfs 为权威） |
| 2 | 线缆配对：两端 EEPROM serial 相同即物理相连 |
| 3 | 输出物理连线表，无需拔线 |

**v1.67.38 三处修正**（判据与报告端 v1.67.37 一致）：

- 读模块 EEPROM 必须带 `mlxlink -d <dev> -p <n> -m`——**不带 `-m` 的普通状态输出没有 Serial 行**，
  旧实现因此在实测机上把 20/20 个口都判成"读不出 serial"，配对结果恒空；
- 端口不再只读 P1：双口卡读 P1/P2，标识写成 `dev/Pn`；
- **同一 serial 恰好 2 个口才是一根线**；≥3 个口共享 → 判为批次号（AOC/光模块常见，如实测某机型
  4 组「×4」）并单独列出，不产出假配对；只有一份的 serial 视为单端。

新增 `--sn-only`：只做只读的 SN 分组，**跳过断口联动**（交付机/带业务时用这个）。

断口联动验证（`UNREADABLE` 非空时可选）：逐个端口 down 再恢复，依据对端是否联动判断连接关系；
每口约 3–5 s，会中断生产 IB 网流量，必须显式确认，中断时按原状态恢复（不会强行拉起运维主动禁用的端口）。
依赖：`mlxlink`（MFT）。

### `power_monitor.sh` — 能耗持续采样

```bash
bash tools/power_monitor.sh start --interval 60 --duration 0
bash tools/power_monitor.sh status
bash tools/power_monitor.sh stop
```

| 参数 | 说明 |
|------|------|
| `start` / `stop` / `status` | 启动后台采样 / 停止并输出聚合 / 查看运行状态 |
| `--interval N` | 采样间隔秒数（默认 60，需正整数） |
| `--duration N` | 采样时长秒数（默认 0 = 持续，由 `stop` 结束） |
| `--output <dir>` | 输出目录（默认 `logs/power_monitor/`） |
| `--redfish` | 同时采集 Redfish `PowerConsumedWatts`（需 `conf` 中配置 BMC） |

取数路径：DCMI 优先，Redfish 兜底。产物：`power_samples.csv`（时间序列）、`power_aggregate.txt`
（小时 / 日聚合 + 梯形积分累计 kWh）、`power_monitor.pid`、`power_monitor.log`。

### `nvflash_extract.sh` — 从 FLD 包提取 nvflash（本地缓存，不入库）

nvflash 是 NVIDIA 专有工具（单版本 11–16 MB，许可不允许随项目再分发），且**版本与芯片代际绑定**：
实测各 FLD 包自带版本不同（A100→5.815 / H100→5.80x / B200 hgx-8-gpu→5.866 / B300 NVL8→5.871）。
新版本向后兼容老卡（5.871 在 A100 机上能正常枚举 8×A100 + 4×PEX + 6×NVSwitch），老版本未必认识新卡。
所以做成**本地缓存**：二进制放 `tools/bin/nvflash/<版本>/nvflash`（`.gitignore` 已忽略），
模块 `17_gpufw` 自动取缓存里**版本最高**的一个。

```bash
bash tools/nvflash_extract.sh --list                            # 看已缓存哪些版本（含来源包/SKU/sha256）
bash tools/nvflash_extract.sh --from-fld <FLD包目录或 .tgz>      # 提取（自动识别版本号）
bash tools/nvflash_extract.sh --verify [版本]                    # 校验 sha256
```

- 缓存目录：`tools/bin/nvflash/<版本>/nvflash`，登记表 `tools/bin/nvflash/MANIFEST.tsv`（版本｜来源包｜SKU｜sha256｜大小｜提取时间）
- 探测优先级（`17_gpufw` 内，v1.66.1）：`NVFLASH_BIN`（推送时设置）> `tools/bin/nvflash/<版本>/nvflash`（版本最高）> 跳过
- 现场机器一般已有配对版本的 FLD 包副本，本工具主要给**开发机/运维机**预置用

### `gpu_driver_recover.sh` — FLD 卡死后的驱动修复助手

FLD（fieldiag）跑卡住后重启，NVIDIA 驱动常处于坏状态（`nvidia-smi` 失败、`/dev/nvidia*` 缺失）。
现场既有做法是**再跑一次同一个 FLD 包（不看 PASS/FAIL）然后重启**即恢复。本工具把这套动作固化，
并把每一步写成日志，便于事后追溯。

```bash
sudo bash tools/gpu_driver_recover.sh --check                      # 只看现状，不改任何东西
sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --yes          # 跑一次 FLD（默认整包 run）
sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --mode setup --yes   # 只跑「卸驱动+环境准备」阶段（更快）
sudo bash tools/gpu_driver_recover.sh -p <FLD包目录> --yes --reboot      # 跑完自动重启
```

- 包定位：`-p` 指定，或自动探测 `/tools/nvidia/*`、`/opt/nvidia/*`（兼容 `fdmain.sh` / `run-fld.sh` / `fieldiag.sh` 三种入口）
- 防重复：检测到已有 `fieldiag` / `fdmain` 进程在跑则拒绝执行（避免两个实例抢设备）
- 超时：默认 2400s，超时中止并标注「这就是 FLD 卡住的情形」（`exit=124`）
- 日志：`logs/driver_recover/<时间戳>/{before.txt,fld_run.log,after.txt,summary.txt,fld/}`
- 结束时提示重启（`--reboot` 才自动重启）

### `sync_version.sh` — 版本号同步

```bash
bash tools/sync_version.sh
```

以 `hwscope.sh` 的 `HWSCOPE_VERSION` 为唯一权威来源，同步至 `hwscope.sh` 头部注释与
`README.md` 的 Version 徽章（三处一致）；写入前自动备份。无参数。

### `cleanup.sh` — 清理采集输出

```bash
bash tools/cleanup.sh           # 显示体积后输入 yes 确认
bash tools/cleanup.sh --force   # 跳过确认
```

| 参数 | 说明 |
|------|------|
| `--force` | 跳过 yes 确认 |
| `-h` / `--help` | 显示帮助 |

删除 `output/` 与 `logs/`（先显示各自体积与文件数），不触碰源码。v1.50.5 起未知参数明确报错退出；
- **Windows 远程采集认证流程（v1.67.4）**：统一走 `scp 推送 → ssh 执行 → scp 回拉`；原先的
  「单次认证模式」（项目包经 ssh stdin 灌入、一条连接完成）已删除 —— 实测在 OpenSSH for Windows 上
  会挂死（远端 `tar xzf -` 空转、目标目录为空、本机堆多个 ssh.exe）。密码仍只输一次（SSH_ASKPASS）。

此前仅识别 `--force`，其余参数被静默忽略后仍进入清理流程。Windows 版：`tools/win/cleanup.ps1` / `.bat`。

---

## 🟡 远程类

### `remote_collect.sh` — SSH 远程采集

```bash
bash tools/remote_collect.sh -H root@<host>
bash tools/remote_collect.sh -H root@<host> --modules gpu,cpu -o ./out
bash tools/remote_collect.sh -H root@<host> --install 1,2
bash tools/remote_collect.sh -H root@<host> --bmc-ip <BMC-IP> --bmc-user <user>
bash tools/remote_collect.sh -H root@<host> --bmc-ip <BMC-IP> --bmc-user admin --bmc-pass 'xxx'   # 密码走参数，免交互
```

| 参数 | 说明 |
|------|------|
| `-H user@host` | 目标机（必填） |
| `--no-sudo` | 目标机以当前用户直接执行（默认 `sudo bash hwscope.sh`；`root@` 自动免 sudo） |
| `-o <目录>` | 本地回拉目录（默认 `<项目>/output`） |
| `--install <1,2,...>` | 推送后先远端非交互安装依赖（`install_tool.sh -c <列表> -y`）再采集；安装失败则中止，不再采集 |
| `--bmc-ip <IP>` | 目标机 BMC 地址（透传 `hwscope.sh`；不给则不采带外） |
| `--bmc-user <user>` | BMC 用户名（默认 `admin`；**省略时从带内 `user list` 自动挑**「IPMI Msg 开 + ADMINISTRATOR」的账户，优先 `admin`/ID2）|
| `--bmc-pass <pass>` | BMC 密码**明文参数**（给了就不再交互提示；官方 `ipmitool -P` 同样不隐藏）|
| `-h` / `--help`（Windows `--help` / `-h` / 无参数）| 打印完整用法并退出（含参数表、示例、产物位置）|
| Windows 密码参数别名 | `-BmcPassword` 亦可用 `-BmcPasswd` / `-BmcPwd`（现场易拼错）；HGX 侧同（`-HgxBmcPasswd` / `-HgxBmcPwd`）|
| `HWSCOPE_BMC_PASSWORD`（env）| 远端 hwscope.sh 读的密码环境变量（等价 `--bmc-pass`，但不进 argv）|
| `--hgx-bmc-pass <pass>` | HGX 基板 BMC 密码（明文参数）|
| `--hgx-bmc-ip <IP>` | HGX 基板 BMC 地址 |
| `--hgx-bmc-user <user>` | HGX 基板 BMC 用户名 |
| `--interactive` | 保留兼容（默认已为交互式密码，无需该参数） |
| `-h` / `--help` | 帮助 |

其余参数原样透传远端 `hwscope.sh`（`--modules` / `--serial` / `--quiet` / `--skip` / `--no-module` 等）。

实现约束：

- **流程**：tar 推送项目（排除 `output` / `logs` / `.git`）→ 远端执行 → 结果回拉 → 清理远端。执行后远端零残留。
- **凭据**：交互式密码，SSH ControlMaster 复用（只输一次）；普通用户自动分配 `-t` 供 sudo 交互。
  不使用 `sshpass` 明文密码；SSH key 免密仅建议受信内网使用。
- **BMC 参数**（v1.53.45 新增，v1.54.3 修复）：`BMC_IP` / `BMC_USER` / `BMC_PASS` / `HGX_BMC_*` 由
  `hwscope.sh` 统一 export。模块在独立 bash 子进程执行且会 `source conf/hwscope.conf`，未 export 时
  被子进程重新置空，表现为「给了 `--bmc-ip` 却只采带内、日志无 `-H/-I lanplus`」。
- **BMC 密码通道**：root 目标机在本地提示输入，经 stdin 送远端 `read` 并 export（不落盘、不进命令行）；
  普通用户目标机由远端 `hwscope.sh` 自行提示（`-t` 已分配终端）。主机 BMC 与 HGX 基板 BMC 分别提示，
  只对实际给出的 IP 读取对应变量（v1.54.0：旧实现无条件 `read BMC_PASS`，仅给 `--hgx-bmc-ip` 时
  密码进入用不上的变量，HGX 带外静默失败）。
- **回拉**（v1.51.0）：解包到 `output/remote_output/`，逐机器**清空重建** `output/remote_output/<机器ID>/`，
  与本地采集的 `rm -rf` 语义一致。旧实现保留目录并检测残留，实测归档常被人工移走而落入「不删」分支，
  旧文件（本次未采的模块、已拔掉的外设日志）被报告端按文件名当本次数据读取，且从报告外观看不出来。
  历史留存由 `logs/remote_logs/` 的归档承担。
- **完成信息**（v1.53.6；v1.68.41 报告行改印「报告归档包」完整路径 `logs/remote_logs/report/<机器ID>-<时间戳>-report.tar.gz`，对应下面的日志归档包）：打印本次采集目录、报告归档包与归档包的完整路径。v1.53.19 起按本轮实际写入的机器
  目录（`_REPLACED`）定位：原实现用 `find … hwscope_report.json | head -1`，多台并发采集时会印成另一台。
- **输出**：`output/remote_output/<机器ID>/`（对标本地 `output/<SN>/`）；日志归档包 `logs/remote_logs/<机器ID>-<时间戳>.tar.gz`；报告归档包 `logs/remote_logs/report/<机器ID>-<时间戳>-report.tar.gz`。
- **Windows 版**：`tools/win/remote_collect.ps1` / `.bat`，长参数命名与 Linux 版一致（`--BmcIp` / `--BmcUser` / `--HgxBmcIp` / `--HgxBmcUser`；单横线 `-BmcIp` 等价可用）。

#### 远程推送包含 `tools/bin`（v1.66.5）

推送用 tar 打包整个项目，**与 `.gitignore` 无关** —— `tools/bin/nvflash/<版本>/` 会一起到目标机，
深度固件模块"项目里有就用"（多版本取最高）。当前 4 个版本合计约 24MB。

### `remote_run.sh` — 多机远程执行

```bash
bash tools/remote_run.sh -H "root@<h1> root@<h2>" -c 'nvidia-smi -L'
bash tools/remote_run.sh -H root@<h1> --push ./local.txt /tmp/local.txt
bash tools/remote_run.sh -H root@<h1> --script ./diag.sh --pull-logs /tmp/diag
```

| 参数 | 说明 |
|------|------|
| `-H host` | 目标机（可多次，或空格分隔列表） |
| `-c 'cmd'` | 远程执行命令（原样传给远端 shell） |
| `--push <本地> <远端>` | scp 推送文件到各机 |
| `--script <本地脚本>` | 推送并远程执行本地脚本（v1.43.0） |
| `--pull-logs <远端路径>` | 执行后把远端日志目录 / 文件拉回 `<outdir>/<host>_logs/`（tar over ssh）；逐机先清空再解包并校验归档可读性 |
| `-o <dir>` | 输出目录（默认 `./run_output`，已加入 `.gitignore`） |
| `--interactive` | 保留兼容（默认已为交互式密码） |
| `-h` / `--help` | 帮助 |

v1.43.0 由 `remote_batch.sh` 改名；凭据同 `remote_collect.sh`（交互式密码，不使用 `sshpass`）。

### `gpu_baseboard_probe.sh` — GPU 模组底板 SN 探测（v1.67.7，只读）

```bash
sudo bash tools/gpu_baseboard_probe.sh --bmc-ip <IP> --bmc-pass '<pw>' [--expect <SN>]
```

把「哪条接口能读到 GPU 模组底板序列号」一次问清：A) HMC Redfish（`/Chassis` 成员 + `Assembly`/`Links`/`Oem`
子资源、`/Systems`、`/Managers`）；B) IPMI FRU（已枚举设备 + **未枚举 FRU id 的 RAW 直读** 0..254，
带时间预算与连续未命中早退）；C) NVIDIA 侧（`nvsm inventory`、`nvidia-smi -q` 的 board 字段、
fabricmanager 日志）。最后汇总所有 13–17 位候选并与 `--expect` 比对。
**只读**：不停服务、不卸驱动、不写硬件。原始响应落在 `logs/gpu_baseboard_probe/<时间戳>/`。

### `redfish_system_get.sh` — 取主机 System JSON（v1.68.38，只读）

```bash
bash tools/redfish_system_get.sh <BMC_IP> <NETRC_FILE>
```

各厂 `/Systems` 成员名不同：Dell/AMI 是 `System.Embedded.1`、ASRockRack AMD OAM 是 `System_0` + `UBB`、NVIDIA DGX 是 `Self`。原 `12_bmc.sh` 写死 `/Systems/System.Embedded.1`，在 ASRockRack 与 DGX BMC 上返回 404（`redfish_system.log` 成错误体，报告 BMC 一致性校验拿不到 BIOS/内存/CPU）。本脚本枚举 `/Systems` 的 **Members 数组**（只取 Members，不把 `CollectionCapabilities` 的 `Capabilities`/`ResourceZones` 当成员），优先选有非空 `BiosVersion` 的成员（避开 `UBB`），枚举失败才退回旧路径 `/Systems/System.Embedded.1`。stdout 输出选中成员原始 JSON（供 `12_bmc.sh` 落 `redfish_system.log`）。

### `redfish_discover.sh` — 查 BMC 支持哪些 Redfish 资源（v1.67.19，只读）

```bash
bash tools/redfish_discover.sh <BMC_IP> <NETRC_FILE> [--out DIR]
```

Redfish 自带"接口清单"，本工具一次抓三份权威来源：

| 来源 | 内容 | 实测（B200 / A100） |
|---|---|---|
| `/redfish/v1/`（Service Root） | 顶层资源列表 + 每项 HTTP 码与成员数 | 20 / 16 个资源 |
| `/$metadata`（CSDL） | 全量资源类型与属性定义 | 125 KB / 78 KB |
| `/JsonSchemas` + `/Registries` | JSON 架构与消息注册表 | 50+19 / 17+14 |

并逐项标注 **已采集 / 未采集 / 内置**，用来区分「平台不支持（404）」与「我们没采」。
实测差异举例：B200 有 `Fabrics`(9)、`ComponentIntegrity`(13)、`TelemetryService`(7)；
A100 的 `Fabrics` 直接 404、但多出 `Oem/Ami/InventoryData`、`DynamicExtension`。
输出行格式：`[Root] <资源名>|<URL>|HTTP <code>|members=<n>|<覆盖状态>`；原始响应存 `--out` 目录。

### `redfish_extra_list.sh` — 补采通用 Redfish 资源（v1.67.10 起，v1.67.14 扩到全量）

```bash
bash tools/redfish_extra_list.sh <BMC_IP> <NETRC_FILE>
```

抓 `redfish_chassis_list.sh` / `redfish_fw_list.sh` 之外的所有通用资源（只读）：

| 段 | 内容 |
|---|---|
| `[Systems]` | 成员 + SerialNumber / PartNumber / Model（HMC 把底板当独立 System 暴露时能取到） |
| `[Managers]` / `[NetworkProtocol]` | HMC 固件/型号 + HTTPS/SSH/IPMI 是否启用 |
| `[UpdateService]` / `[UpdateService/Oem]` / `[SoftwareInventory]` | 固件镜像名/版本、驱动版本清单 |
| `[Assembly]` | **每个 chassis 的装配件逐条配对** `chassis\|memberId\|model\|pn\|sn` —— **GPU 模组底板 SN 就在这里** |
| `[PCIeDevices]` / `[NetworkAdapters]` / `[Drives]` | 顶部 chassis 的下钻（BMC 视角的 PCIe 卡/网卡/硬盘清单，可与 lspci/ibstat/smartctl 对账） |
| `[Processors]` / `[Memory]` / `[Storage]` / `[EthernetInterfaces]` | 主机侧 System 的下钻（CPU/DIMM/存储/网口） |
| `[Fabrics]` | NVLink/PCIe Fabric 拓扑名 |
| `[TelemetryService]` / `[TelemetryService_MetricDefinitions]` | 带外遥测口径：指标定义条数、报告定义/报告/触发器数量 + 指标明细（类型/单位/名称）**(v1.67.20)** |
| `[ComponentIntegrity]` | SPDM 组件完整性度量（逐 GPU / NVSwitch / HMC 的 ERoT），用于判断固件是否被篡改 **(v1.67.20)** |

**限流**：只对"顶部 chassis"下钻；单集合封顶（`RFX_CAP_*`，PCIeDevices/NetworkAdapters 16、Memory 24）；
整轮时间预算 `RFX_BUDGET`（默认 480s，详细优先）；便宜的段（Fabrics / Systems 下钻）先跑，重的设备类集合最后跑，
预算耗尽时只丢重的、不丢关键项。实测一台 HGX B200 上 88s / 103 行。v1.68.38 修：`[Members]` 只解析 Members 数组（不再把 CollectionCapabilities 的 Capabilities/ResourceZones 当 Systems 成员）；`[Assembly]` 循环补尾换行（单条记录/最后一条不再被 read 丢掉）。

报告端：BMC 段显示「带外清单（Redfish）」计数行，JSON 落 `bmc.redfish_extra_counts`。

### `redfish_chassis_list.sh` — Redfish Chassis 清单（v1.67.0）

**v1.67.34 变更**：`/Chassis` 集合里没有 BMC/HMC 成员时，会依次直查 `/redfish/v1/Chassis/HGX_BMC_0`、`HGX_BMC_1`、`HMC_0`、`MGX_BMC_0`，并用 `UpdateService/FirmwareInventory` 是否含 `HGX_FW_BMC_0` 判定「HMC 在位」。每次尝试以 `# hmc-probe: … http=NNN` 注释行写入日志（`grep -v '^#'` 的解析方不受影响）。起因：实测 Supermicro HGX H100 的集合只有机箱/NVMe 背板/`UBB_1`，HMC 只在固件清单里出现。

```bash
bash tools/redfish_chassis_list.sh <BMC_IP> <NETRC_FILE>
```

逐行输出 `Id|类型|型号|P/N|SN`。用途：**取 HGX 整机的「模组底板」序列号**——底板不在主机 PCIe 上，
其 IPMI FRU（`GPU_MB_FRU`）在部分机器上是 256 字节全 0 的空 EEPROM（实测 B300 报
`Unknown FRU header version 0x00`），唯一持有该 SN 的是 HMC 的 Redfish Chassis 树：
底板 = `ChassisType:Zone`（如 `HGX_Chassis_0`），GPU 模组 / ConnectX / HMC 本体 = `Component`。
模块 `12_bmc.sh` 采集该清单到 `bmc/redfish_chassis.log`，报告端渲染「HMC 底板与模组清单」表并给出
「模组底板 SN」行。密码同样经 netrc 文件传入，命令行与 `ps` 中不出现。

**AMD OAM 平台（ASRockRack 等 AMI Redfish，v1.68.33）**：`/Chassis` 集合里同样有 `UBB`（`ChassisType=Enclosure`，
模组底板，带 SN/P/N/Model）与 `OAM_0..7`（`Card`，GPU 模组，SN=GPU SN）——本脚本逐成员照常输出，
报告端 AMD「模组」段据此给出「模组底板（UBB）」表并与 amd-smi `board.product_serial` 逐卡核对。

### `redfish_fw_list.sh` — Redfish 固件版本收集（v1.54.22）

```bash
bash tools/redfish_fw_list.sh <BMC_IP> <NETRC_FILE>
```

| 位置参数 | 说明 |
|----------|------|
| `<BMC_IP>` | 目标 BMC 地址 |
| `<NETRC_FILE>` | 密码经 netrc 文件传入（调用方以 `mktemp` 创建、权限 600）；命令行与 `ps` 中不出现密码 |

输出：每行 `名字=版本`（如 `BMC Firmware=0.18.3`、`System BIOS=1.13`），供报告 BMC 段「Redfish 固件明细」；
全部取不到则输出空，报告端据此隐藏该行。由 `modules/12_bmc.sh` 调用，同一次采集内完成，不额外开 BMC 连接。
**无 `-h`**：参数不足时打印用法并 `exit 1`。

分层取数原因：各厂 Redfish 暴露固件的路径不同 —— Dell / AMI 有 `/UpdateService/FirmwareInventory`
集合（可枚举 BIOS / BMC / CPLD / PSU）；**NVIDIA DGX 实测该集合 404**，版本在 `/Managers/*` 的
`FirmwareVersion`（完整号，较 `ipmitool mc info` 更全）与 `/Systems/*` 的 `BiosVersion`。脚本按
FirmwareInventory → Managers → Systems → Chassis.Power 依次尝试，能取到哪个就取哪个。

### `ami_bmc_api.sh` — AMI BMC Web API 的 HGX 固件 / 模组底板信息（v1.68.25）

```bash
bash tools/ami_bmc_api.sh <BMC_IP> <NETRC_FILE> <OUT_DIR>
```

部分 AMI MegaRAC BMC（实测 ASUS ESC N8-E11）的 **Redfish 不暴露 HGX 资源**（`/Chassis` 只有 Self，
`FirmwareInventory` 只有 BIOS/BMCImage1/BMCImage2/CPLD），但 BMC 网页后端 API 有：

- `GET /api/host_inventory/deltanext_fw_info` → `HGX_FW_BMC_0`（HMC）/ `HGX_FW_NVSwitch_*` / `HGX_FW_GPU_SXM_*` / `HGX_FW_ERoT_*` / `HGX_FW_PCIeRetimer_*` / `HGX_InfoROM_*`
- `GET /api/host_inventory/gpubaseboard_info` → 模组底板 FRU Assembly 型号（如 `NVIDIA HGX H100 8-GPU` / `P5612-B00`）

登录 `POST /api/session`（form 表单）返回 cookie + `CSRFToken`，后续 GET 必须带 `X-CSRFTOKEN` 头（缺头 → `Invalid Authentication`）。
输出（仅在有数据时写）：`ami_fw_versions.log`（`NAME=Version`）、`ami_gpubaseboard.log`（`Name|ModelName`）与原始 JSON。
由 `modules/12_bmc.sh` 在带外采集时调用（密码经 netrc 文件传入；非 AMI BMC 快速退出，不影响其它采集）。**只读**：只建/删会话与 GET。

---

## 🔴 写入操作类（均有二次确认）

### `bmc_tool.sh` — BMC 运维菜单

```bash
sudo bash tools/bmc_tool.sh
```

| 序号 | 操作 | 类型 |
|------|------|------|
| 1 | 查看 FRU | 只读 |
| 2 | 查看传感器 | 只读 |
| 3 | 查看 SEL | 只读 |
| 4 | 清空 SEL | 写入 |
| 5 | 查看 BMC 信息 | 只读 |
| 6 | 重启 BMC（`mc reset cold`） | 写入 |
| 7 | 修改密码（User ID 2） | 写入 |
| 8 | 查看网络（`lan print`） | 只读 |

可逗号多选（如 `1,2,3`）。带内模式走本机 IPMI；设置 `BMC_IP` 后改走 `-I lanplus` 远程 BMC。
密码经环境变量 `IPMI_PASSWORD` 传给 `ipmitool`，不出现在命令行 / 日志。

密码来源：`conf/hwscope.conf` 的 `BMC_PASS` → 环境变量 `BMC_PASS` → 交互终端提示输入（不回显）。
**自 v1.54.38 起不再静默回退 `admin`**：本工具含写操作（清 SEL / 重启 BMC / 改密码），用默认口令
在已改密现场会触发账户锁定，未改密现场等于无确认使用默认凭据。非交互场景（无 tty）会打印告警并继续，
由操作者决定是否先 `export BMC_PASS=...`。 / `ps`。
输出：`output/bmc_tool_<时间戳>/`。

### `nic_tool.sh` — 网卡运维菜单

```bash
sudo bash tools/nic_tool.sh
```

| 序号 | 操作 | 类型 |
|------|------|------|
| 1 | 查看设备状态（`mlxlink`） | 只读 |
| 2 | 查看光模块信息（`mlxlink -m`） | 只读 |
| 3 | 查询固件版本（`mlxfwmanager --query`） | 只读 |
| 4 | 查看配置（`mlxconfig -d <dev> query`） | 只读 |
| 5 | 端口复位（`mlxlink -r`） | 写入 |
| 6 | 设置 MTU 9000 | 写入 |
| 7 | 切换端口模式（IB↔ETH） | 写入 |

v1.49.21 修正 `mlxconfig` 命令形式：原写作 `query -d <dev>`，选项 4 与模式切换实际未生效。
依赖：MFT（`mlxlink` / `mlxfwmanager`）。

### `net_dhcp.sh` — 网口 DHCP 配置

```bash
sudo bash tools/net_dhcp.sh            # 交互识别网口
sudo bash tools/net_dhcp.sh <接口名>    # 直接指定
```

自动识别物理网口（排除 `lo` / `docker` / `veth` / `br-` 等虚拟接口），优先选「已插线 + 板载」网口，
无法判定时列出候选供选择。写入独立文件 `99-hwscope-dhcp.yaml` 并 `netplan apply`；操作前备份全部
netplan 配置，`generate` 失败自动回滚。

### `dhcp_server.sh` — DHCP 服务器（dnsmasq 封装）

```bash
sudo bash tools/dhcp_server.sh install
sudo bash tools/dhcp_server.sh config --subnet 192.168.50 --start 100 --end 200
sudo bash tools/dhcp_server.sh start
sudo bash tools/dhcp_server.sh leases
sudo bash tools/dhcp_server.sh leases-export logs/leases.csv
sudo bash tools/dhcp_server.sh reconcile output/<SN1> output/<SN2>
```

| 动作 | 说明 |
|------|------|
| `install` | 安装 dnsmasq（apt / dnf / yum 自动识别） |
| `config` | 生成 `/etc/dnsmasq.d/hwscope-dhcp.conf`（原子写 + `.bak` 备份） |
| `start` / `stop` / `restart` | 服务控制（systemctl / service 自动识别） |
| `status` | 服务状态 + 当前配置 + 租约数 |
| `leases` | 租约表（到期时间 / MAC / IP / 主机名） |
| `leases-export [csv]` | 导出 CSV（默认 `logs/leases.csv`），供 `reconcile` 与采集台账联动 |
| `reconcile <采集目录...>` | 租约 ↔ 报告 BMC IP / MAC 交叉核对，输出匹配 / 未匹配 / 孤儿租约 |

| 选项 | 说明 |
|------|------|
| `--interface <网卡>` | 监听网卡（默认 `eth0`） |
| `--subnet <前三段>` | 网段（默认 `192.168.50`） |
| `--start` / `--end <末段>` | 地址池范围（默认 100–200） |
| `--gateway <末段>` | 网关末段（默认 1；0 = 不下发网关） |
| `--lease <时长>` | 租约时长（默认 `12h`） |
| `--lease-file <路径>` | 自定义租约文件（默认识别 Debian / RHEL 两处标准路径） |
| `--dry-run` | 仅打印将生成的配置，不落盘 |
| `-h` / `--help` | 帮助 |

### `fw_baseline_import.sh` — 固件基线导入

```bash
bash tools/fw_baseline_import.sh <基准机采集目录>            # 预览差异（默认）
bash tools/fw_baseline_import.sh <基准机采集目录> --apply    # 写入基线
bash tools/fw_baseline_import.sh --file baseline.tsv --diff
```

| 参数 | 说明 |
|------|------|
| `<基准机采集目录>` | 读取其 `firmware/fw_compliance.csv` |
| `--file <tsv>` | 改用表格文件（`组件\|型号模式\|版本\|备注`，`#` 为注释） |
| `--diff` | 仅显示将生成 / 变化的条目（默认） |
| `--apply` | 写入 `conf/fw_required.txt`，自动备份 `.bak` |
| `-h` / `--help` | 帮助 |

用途：批量交付时先采一台「标准机」（厂商验收通过），把其固件版本固化为基线，其余机器由
`modules/15_firmware.sh` 对照该基线判定合规 / 落后。

### `install_tool.sh` — 采集 / 压测依赖安装

```bash
sudo bash tools/install_tool.sh             # 交互菜单
sudo bash tools/install_tool.sh -c 1,2 -y   # 非交互（远程自动安装用）
```

| 参数 | 说明 |
|------|------|
| `-c <1,2,...>` | 直接指定安装项（逗号分隔，跳过菜单） |
| `-y` | 跳过每项确认（配合 `-c` 用于 `remote_collect --install`） |
| `-h` / `--help` | 帮助 |

| 序号 | 安装项 | 方式 |
|------|--------|------|
| 1 | 基础采集工具（dmidecode / pciutils / ipmitool / smartmontools / lm-sensors） | 包管理器 |
| 2 | 压测工具（stress-ng / sysbench / fio / iperf3 / mtr） | 包管理器 |
| 3 | IB 诊断（infiniband-diags / perftest / rdma-core） | 包管理器 |
| 4 | NVIDIA DCGM | 指引 |
| 5 | Mellanox MFT | 指引 |
| 6 | 推理引擎（Triton / TensorRT-LLM） | 指引 |
| 7 | DCGM 自动安装（实验） | 代码默认注释态 |
| 8 | MFT 自动安装（实验） | 代码默认注释态 |
| 9 | 厂商 RAID 工具（实验，storcli / sas3ircu） | 代码默认注释态 |

任一安装项失败即以非零退出（v1.49.21），使 `remote_collect --install` 的「安装失败则不采集」成立。
需 root。RHEL 系安装项 1–3 依赖 EPEL。

### `install_ai.sh` — AI 推理引擎安装

```bash
bash tools/install_ai.sh
```

交互菜单选择引擎：vLLM / SGLang / TensorRT-LLM / Ollama / llama.cpp。基于 `uv` 为每个引擎建立独立
虚拟环境（环境根目录默认 `/opt/Projects`，可交互修改），避免依赖冲突；TensorRT-LLM 走容器化指引。

### `sync_time.sh` — SSH 时间同步（OS / RTC / BMC）

```bash
bash tools/sync_time.sh root@<host>
bash tools/sync_time.sh --dry-run root@<host>
bash tools/sync_time.sh --no-bmc root@<host1> root@<host2>
```

| 参数 | 说明 |
|------|------|
| `-h` / `--help` | 显示帮助（v1.50.5 起先于主机名解析；此前 `-h` 会被当作目标机执行 `ssh -h`） |
| `--dry-run` | 只显示目标机三处当前值与偏差、探测工具可用性，不做修改 |
| `--bmc` | 强制同步 BMC 时间 |
| `--no-bmc` | 跳过 BMC（默认 `auto`：目标机有 `ipmitool` 与 `/dev/ipmi0` 才执行） |
| `<user@host> [...]` | 一至多台目标机 |

功能：以运维机时间为基准，同步目标机 **① OS 系统时间 ② RTC 硬件时钟 ③ BMC 时间（可选）**。
BMC 时间是 SEL 时间轴的依据（XID / ECC / PCIe / 电源事件均按其对齐）。

- **成败判据**（v1.53.0）：**只有 OS 系统时间决定成败**，RTC / BMC 失败各输出 `[WARN]`。旧实现在
  `date -s && hwclock -w` 上取合并退出码，而 Ubuntu 24.04 基础包不含 `hwclock`（在 `util-linux-extra`
  内），退出码 127 会把已成功的 OS 同步渲染为 `[ERROR] 同步失败`，运维据此反复重试且无效。
- **RTC 三级兜底**：`hwclock -w` → `python3` 直写 `/dev/rtc0`（`RTC_SET_TIME = 0x4024700a`，必须写 UTC，
  目标机通常为 `RTC in local TZ: no`）→ 均不可用则 `[WARN]`「重启后会丢」。
- **NTP 还原**：先记原值（`timedatectl show -p NTP --value`），设置后无条件还原。旧实现只停不还原，
  会把机器留在 NTP off。
- **BMC**：使用**目标机本地** `ipmitool`（带内，无需 BMC 凭据与网络）；`sel time set` 需 12 小时制
  AM/PM（ipmitool 1.8.19 不识别 24 小时制），失败回退 `raw 0x0a 0x49`（4 字节小端 epoch）。
- **实现要点**：epoch 秒传递（无时区歧义）；远程脚本经 base64 传参（`echo <b64> | base64 -d | bash`），
  参数中只有 base64 字符，不会被引号 / 括号破坏；交互式密码 + ControlMaster 复用。
- **依赖**：运维机 `ssh` / `date` / `base64`；目标机 `date` / `base64` +（可选）`timedatectl` /
  `hwclock` / `python3` / `ipmitool`。
- **Windows 对应**：`tools/win/sync_time.ps1` / `.bat`（同样支持 `-Help` / `--help` / `-h` 与无参数显示用法）。

---

## 开发 / Agent 协作

完整说明（回归基线机制、仓库对齐、SN 自检规则）见 [tools/agent/README.md](agent/README.md)。

| 脚本 | 用途 |
|------|------|
| `agent/agent_sync.sh` | 开工同步：fetch + 远程/本地 HEAD、版本、ahead/behind 对比 |
| `agent/git_push.sh` | 一键推送：逐提交摘要 + 版本单调检查 + 版本三处一致 + SN 兜底 + 代理兜底 |
| `agent/report_regression.sh` | 报告解析回归测试（改解析 / 渲染后必跑） |
| `agent/regen_reports.sh` | 批量重生成报告（agent 专用） |
| `agent/repo_realign.sh` | 仓库对齐（历史重写后修复分叉） |
| `agent/sn_check.sh` | 提交前 SN / MAC 自检 |
| `agent/bmc_pass_smoke.sh` | BMC 密码通道冒烟测试 |
| `agent/lib_proxy.sh` | 代理探测公共库 |

推送失败时按 AGENTS.md「推送失败处理纪律」执行：停止自动重试，上报用户并等待指令。

---

## 参数解析约定（v1.49.21）

- **带值参数缺参必须明确报错退出**。`shift 2` 在只剩一个参数时是静默 no-op，会使 `while` 永不前进，
  实测在 `install_tool.sh -c`、`regen_reports.sh --samples`、`report_regression.sh --samples`、
  `test/report.sh --channels/--speed`、`test_server_info.sh --append/--out` 处导致卡死且零输出。
  现统一为 `[ $# -ge 2 ] || { echo "[ERROR] … 需要参数" >&2; exit 1; }`。
- **`-h` / `--help` 作为首个参数也应可用**。`power_monitor.sh` / `dhcp_server.sh` 原先把 `-h` 当动作名
  （输出「未知动作: -h」后 `exit 1`），仅「动作 + `-h`」能出帮助；已修。

## 其他

- `md2html.awk` — Markdown→HTML 转换器（已迁至 `report/lib/md2html.awk`）：
  `awk -f report/lib/md2html.awk 报告.md > 报告.html`
- `fixcrlf.sh`（项目根）— Windows → Linux CRLF 换行修复：`bash fixcrlf.sh`
- Windows 配套工具见 `tools/win/`（PowerShell 运维工具，笔记本 / 运维机侧使用），说明见
  [docs/WIN_TOOLS.md](../docs/WIN_TOOLS.md)
