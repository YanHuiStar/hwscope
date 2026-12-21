# AGENTS.md — HwScope 项目指南

HwScope (Hardware Scope) — 服务器硬件一键巡检采集系统。逐件、逐槽、逐端口采集物理组件信息，每命令一个日志。

## 项目概述

- Shell (bash) 编写的硬件巡检工具，Apache 2.0
- 支持 x86/ARM，SXM/PCIe/传统服务器自动识别
- 目标用户：AI 基础设施工程师（HGX B200/B300、GB300、IB 网络）
- 仓库: https://github.com/YanHuiStar/hwscope

## 目录结构

- `hwscope.sh` — 主入口：参数解析、平台检测、串行/并行执行、汇总、归档
- `lib/common.sh` — 公共函数：run_and_log / run_and_log_parallel / write_manifest / check_cmd / module_start / WARN 计数
- `lib/platform.sh` — 平台检测：detect_machine_id / detect_platform / ipmi_preheat
- `lib/nvlink.sh` — NVLink 拓扑解析库（纯解析，不执行命令；供 nvlink_verify.sh / report.sh 调用）
- `modules/*.sh` — 18 个采集模块（01_motherboard … 17_gpufw，99_os），每个一物理组件；
  其中 `17_gpufw.sh` **默认关闭**（nvflash 读 GPU/NVSwitch/PEX 固件需停 GPU 服务卸驱动，见 docs/REPORT.md 1c）
- `modules/gpu/` — 显卡多厂商适配器框架（`lib.sh` 统一接口 + 10 个 `adapter_<vendor>.sh`：nvidia / amd / intel / ascend / cambricon / metax / moorethreads / iluvatar / biren / generic）；由 `04_gpu.sh` 按 `detect_gpu_vendors` 结果 source，**非独立采集模块**（不在 MODULES 注册表，`--modules gpu` 走 04_gpu.sh）
- `report/` — **报告模块（交付物本体，v1.35.0 自 tools/report.sh 拆分）**：`report.sh` 薄入口 + `lib/`（report_common 解析辅助 / gpu_spec 显存规格库 / md2html.awk）+ `sections/`（数据解析×9，source 顺序=原行序勿乱）+ `gen/`（生成器×7）+ `tools/`（batch_compare 多机对比 / report_server 在线预览）
- `conf/hwscope.conf` — 模块开关、BMC 凭据、输出目录配置
- `conf/fw_required.txt` — 固件推荐版本基线（15_firmware 模块判定 合规/落后 用，按厂商验收手册维护；全部注释 = 判未知不误报）
- `test/` — 硬件压测（**⚠️ 状态：占位——未完成、未经检验**：测试项目未定稿、未在真机验证，**勿据此下验收结论**）（聚合与实现解耦，v1.41.3）：`test_all.sh` 纯聚合入口（菜单/--all）+ `test/<组件>/` 单工具脚本（可独立执行，如 `test/cpu/cpu_stress_ng.sh`）+ `test/lib/test_common.sh` 公共库（落盘 `logs/test/<SN>/`）；只测不改
- `tools/` — 运维操作脚本（BMC/网卡/安装），会修改系统
- `tools/agent/` — **开发协作工具（agent/开发者用，agent 流程调用）**：`git_push.sh`/`.bat`（一键推送）、`agent_sync.sh`（多机/多会话状态同步）、`report_regression.sh`（报告解析回归 + 基线比对）、`regen_reports.sh`（批量重生成报告）、`repo_realign.sh`（历史重写后的仓库体检/对齐）、`sn_check.sh`（提交前 SN/MAC 自检）；**说明见 `tools/agent/README.md`**；Launch-DeepSeekHarness 属用户手动启动，留 `tools/win/`
- `tools/win/` — Windows 配套工具（.ps1/.bat）
- `fixcrlf.sh` — Windows→Linux CRLF 换行符修复
- `output/` — 采集结果（gitignored），`logs/` — 压缩归档（gitignored）

## 常用命令

- 全量采集: `sudo bash hwscope.sh`（默认双层并行，旋转动画 + 完成计数；串行用 `--serial`；禁模块内并行用 `--no-parallel`）
- 只采部分: `sudo bash hwscope.sh --modules gpu,cpu`
- 跳光模块: `sudo bash hwscope.sh --no-module`
- 单模块: `bash modules/04_gpu.sh /path/output`
- CRLF 修复: `bash fixcrlf.sh`
- 语法检查: `bash -n <script.sh>`

## 版本号规则

格式 `v主.中.补`（Semantic Versioning），改动前先与用户确认升哪级：

| 层级 | 触发条件 | 示例 |
|------|---------|------|
| 主版本 | 输出结构不兼容、核心重构、删模块 | `1.2.0 → 2.0.0` |
| 中版本 | 新模块、新数据维度、新执行模式 | `1.1.1 → 1.2.0` |
| 补丁 | Bug 修复、小优化、文档 | `1.1.0 → 1.1.1` |

**规则：每次任务完成若有修改或新增文件，必须按上表升级版本号（补丁/中/主）。** 版本号唯一权威来源：`hwscope.sh` 的 `HWSCOPE_VERSION`。升版本只需改 hwscope.sh 一处，然后跑 `bash tools/sync_version.sh` 自动同步 README.md 徽章。当前惯例：功能改动与版本升级合并一条 commit，格式 `<type>: <摘要>; release vX.Y.Z`。

## README 更新规则

- README 与功能同步：新模块/新参数/新目录结构出现后，README 必须当天更新
- 快速开始保持可复制粘贴，命令必须真实可跑
- 模块总览表在 `docs/USAGE.md`「采集」章节（v1.43.11 起，README 精简化后落点），逐项对应 `modules/*.sh`，新增模块必加一行
- 版本升级时同步更新头部 `**Version:**` 与示例输出
- **README 保持精简（~70 行）**：详细内容放 `docs/`（QUICKSTART/USAGE/REPORT/ARCHITECTURE/TOOLS），README 只放简介/特性/快速开始/文档导航；新功能文档优先写入 docs/ 对应文件，README 仅当核心特性变化时更新
- **工具文档同步铁律（v1.34.20 立规）**：`tools/`、`test/`、`tools/win/` 下**任何工具新增/改名/参数变化/输出变化**，必须同步更新：① 所在目录的详细文档（`tools/README.md` / `test/README.md`）② 概览索引 `docs/TOOLS.md` / `docs/WIN_TOOLS.md` ③ 若影响用法则 `docs/USAGE.md`——三处缺一不可（曾因 remote_collect 输出结构变化漏更 tools/README 致文档与实现不符）

## Git 提交规范

提交信息格式: `<type>: <摘要>`，摘要用英文，动词开头，一句话说清改动。

| type | 用途 | 示例 |
|------|------|------|
| `feat` | 新功能/新模块 | `feat: add memory_test.sh` |
| `fix` | Bug 修复 | `fix: platform detection fallback to lspci` |
| `docs` | 文档 | `docs: update README quick start` |
| `refactor` | 重构（行为不变） | `refactor: rename fix.sh to fixcrlf.sh` |
| `perf` | 性能优化 | `perf: skip module queries with --no-module` |
| `release` | 版本发布 | `release: v1.2.0 — add test/tools modules` |

规则：
- **改动完成立即 `git commit` 到本地**，不等待、不批量攒
- **不主动 `git push`** — 只有用户明确说"提交到远程/推送"才 push，且**必须走 `git_push.sh`**（已内置防死循环：4s 网络预检 + 3 败熔断冷却 + `[PAUSE]` 失败纪律，见协作规则章节；裸 `git push` 禁用）
- 当前惯例：功能改动与版本升级合并一条 commit，格式 `<type>: <摘要>; release vX.Y.Z`
- CRLF 等纯换行修复：`refactor` 或并入同主题 commit
- **正文三段式（v1.54.0 立规）**：摘要之外必须写清 **① 为什么改**（原来的问题/触发场景）**② 实测证据**（哪台机/哪个样本/什么数据支撑判断，无实测就明说"未实测"）**③ 怎么验证**（跑了什么命令、看到什么结果）。只写"改了什么"的信息半年后无法回溯决策，也无法判断改动是否还有效——参考 v1.53.37（用 8×MI300X 的 255 条 AER 日志论证漏报）、v1.53.45（写明密码通道三个分支各自的验证结果）的写法。

## 多机器/多 Agent 协作规则（v1.37.2 立规）

> 同一仓库可能被**多台机器、多个 Agent 会话**（DeepSeek Harness / Hermes 等）先后修改提交推送。
> 各会话凭记忆操作会导致版本号回退/跳号、推送交叉。规则目标：**一切状态以远程 origin/main 为真相**，杜绝凭记忆。

- **开工前必跑** `bash tools/agent/agent_sync.sh`（fetch + 显示 远程/本地 HEAD、版本、未推送数、版本对比；自动刷新本地状态文件）——每个会话一次，约几十 token
  - **fetch 失败会显式报警（v1.52.8）**：打印退出码，把远程值标注为「本地缓存，不代表真实状态」，并提示 ahead/behind 可能失真。**看到该警告即不可据结果判断「已同步」**——先恢复网络/代理再重跑（实测曾因 fetch 静默失败，把实际落后的 2 个提交当成「三方一致」）。fetch 成功时输出与旧版一致，无额外噪音。
- **版本号只升不降**：升版本前先看 agent_sync 显示的**远程版本**，在远程版本基础上升（不要凭本地记忆）；`git_push.sh` 会硬拦截"本地版本 < 远程版本"的推送
- **推送一律走** `bash tools/agent/git_push.sh -y`（默认 fetch + 落后 rebase + 版本单调检查），推送成功后跑 `bash tools/agent/agent_sync.sh --clear`
- **推送预检已降级为「提示」而非「判决」（v1.48.92）**：`git_push.sh` 的网络预检探的是 `https://github.com`（**首页**），而 git push 走 `/<owner>/<repo>.git` 的 **git 端点**——**不是同一条路径**（首页 curl 还被 schannel 的 `server closed abruptly` 拖累）。实测**连续两次**同一时刻：预检判「直连+代理均不可达」，紧接着手工 `git push` 20s 内成功。故预检失败**不再直接放弃推送**，而是记为 `pre_degraded` 并继续：只试 **1 次**直连（不盲试 3 次，省 ~42s）→ 失败转代理兜底 → 仍失败才按真实失败上报。熔断（连续 3 次失败 → 5 分钟冷却）保留，防真断网空转。**判断依据**：`[WARN] 网络预检未通过` 后若出现 `[OK] 推送成功` 即为该情形；若真实推送也失败，再看 `[FAIL]/[PAUSE]` 按 v1.45.9 纪律上报用户。超时仍可调：`GIT_PUSH_PRECHECK_TIMEOUT`（默认 15s）。
- **推送失败处理纪律（v1.45.9 立规，防浪费 token/积分）**：git_push 输出 `[PAUSE]` 指令后**禁止自动重试**——网络不通是用户侧问题（代理节点/网络状态），盲目重试每轮空转烧 token。失败后：① 停止推送尝试 ② 把失败原因**上报用户**（"推送失败，请检查代理节点/网络，确认后我再推"）③ 等用户明确说『推送/重试』或确认网络恢复后才重新运行。git_push 已内置 4s 网络预检 + 连续 3 次失败 5 分钟熔断冷却（冷却期内调用秒败）
- **提交后**跑 `bash tools/agent/agent_sync.sh --mark`（本地状态文件 AGENT_STATE.md 标记未推送提交；该文件 gitignore，仅单机多会话协调用，不承担跨机器——跨机器以 fetch 为准）
- **多机器提示**：换机器开工同样先 agent_sync（fetch 到该机最新）；禁止"我以为远程是 vX"——以 agent_sync 输出为准
- **历史重写后同步（v1.48.28 立规，SN 泄漏清除等 force-push 重写历史场景）**：**v1.48.75 起首选脚本 `bash tools/agent/repo_realign.sh`**（体检 / `--sync` 纯同步机 / `--protect[ --auto]` 有本地提交自动备份+逐提交扫 SN 再搬回）；手动流程如下（排障参考）。远程历史被重写后，所有旧 clone 本地历史分叉——`git pull`/`git push`/git_push 的 rebase 全部失败（报"不会快进"/分叉）。
  - **无本地独特未推提交（以同步远程为主）**：统一一次性处理
    ```bash
    git fetch --force origin && git reset --hard origin/main && git log --oneline -1
    ```
    重置后文件内容与远程一致（重写只改 commit hash 不变内容）。
  - **本地有未推提交/未提交改动（笔记本等开发机）**：先保护现场再对齐，逐提交检查 SN：
    ```bash
    git branch backup-$(date +%s)        # ① 备份当前分支（含本地提交）
    git stash push -u                    # ② 暂存未提交改动（含未跟踪）
    git fetch --force origin
    git reset --hard origin/main         # ③ 对齐新远程
    # ④ 逐提交搬回（先查是否触及 SN 相关文件/内容，有则先清理再搬）
    git show <未推提交> --stat | grep -iE "<SN 模式，如厂商前缀+数字>|baseline"   # 检查
    git cherry-pick <未推提交>
    git stash pop                        # ⑤ 恢复未提交改动
    ```
    **禁忌**：不要直接 `git rebase origin/main` 盲目搬——rebase 重放可能重新引入旧历史中的 SN 文件名/内容（本地提交若改过基线/ROADMAP 等）。
- 提交前 `git status` 审查只 add 本会话文件（禁 add -A，见安全约定）

## 环境故障止损纪律（v1.45.11 立规，Windows/git-bash 实测教训）

> 2026-08-26/27 实录：Agent 在环境故障上反复重试消耗大量 token/积分后总结。核心原则：**环境类故障一次尝试失败即停，上报用户等指示**——重试不解决网络/杀软/系统问题，只烧积分。**具体症状与对策（MSYS 管道吞缓冲输出、未引号 heredoc 吃反斜杠致条件静默失效、PowerShell `$x = & cmd` 缓冲输出、curl HEAD 经代理误判断网、filter-repo 不改 commit message 等）见 `docs/AGENT_ENV.md`。**

- **推送失败 = 用户侧问题**：网络不通（代理节点/断网）时重试每轮空转 ~90s+ 大量 token。git_push 已内置 4s 预检 + 3 败熔断；输出 `[PAUSE]` 后禁止再碰，上报原因即止（详见上节 v1.45.9 纪律）
- **MSYS bash fork 崩溃识别**（git-bash 特有）：特征 = 命令**静默 exit 1 且零输出**（连开头的 echo 都不执行）或 stderr 报 `dofork: child died ... 0xC0000142` / `Resource temporarily unavailable`。规律：`ls`/`cat`/`grep` 等直接 exec 的命令正常，**fork 类全崩**（子 bash、`$( )` 密集脚本、git 复杂操作）。应对：**立即停全部操作上报用户**（多为杀软实时扫描锁定 DLL，通常分钟级自愈；曾实测 60s 后恢复）——静默失败时最容易犯的错误是以为代码有 bug 反复排查重跑，实际是环境
- **环境不稳期间禁做写 git 元数据的操作**：`git stash`/`git reset` 撞上 fork 崩溃会损坏仓库（实录：refs/ 目录丢失 + .pack 文件消失 → "not a git repository"）。环境异常时：改动用 `git commit` 固化或 `cp` 备份文件到仓库外，**不用 stash**；只用只读 git 命令（log/diff/status）
- **仓库损坏恢复路径**（万一发生）：源码文件不受 .git 损坏影响（工作区零丢失）——① `mkdir -p .git/refs/heads .git/refs/tags` ② `git -c http.proxy=http://127.0.0.1:<端口> fetch origin`（走系统代理，端口见 Windows Internet 选项）③ `git update-ref refs/heads/main <远程HEAD>` ④ `rm -f .git/index && git reset`（重建 index，不动工作区）⑤ 重新 commit
- **Windows 杀软是环境故障首要嫌疑**：.pack 被隔离 + DLL 锁定（fork 崩溃）同时发生基本可断定。建议用户把项目目录与 Git 安装目录加入杀软白名单（根治）；`echo > /dev/tcp/127.0.0.1/<port>` 可探测代理端口（常见 7890/7897/10809/1080）
- **MSYS 下 native 命令的空设备陷阱（v1.48.67 立规）**：git-bash 里把 `/dev/null` **作为参数**传给 native 程序（如 `curl -o /dev/null`）会被路径转换导致写入失败，curl 退出码 **23（CURLE_WRITE_ERROR）**；叠加 `set -o pipefail`，`curl ... | grep -q` **整条判定为失败**——症状是 **HTTP 200 却永远"网络预检失败"**（`git_push.sh` 长期误报断网的真根因，实测同命令手工跑退出码 23 被忽略、只看状态码就误判"可用"）。**规则**：① 传参用 `NUL`（Windows）/`/dev/null`（Linux），按环境变量区分（非参数位置的 `>/dev/null` 由 bash 处理，安全）② 排查网络类"预检失败"时**必须同时看 HTTP 状态码和退出码**，两者矛盾即命中此类陷阱 ③ 同一命令在 git-bash 与 PowerShell 行为不同时（本机实测 HEAD 请求 git-bash 000 / PowerShell 200），优先信 PowerShell 的结果，别在 MSYS 行为差异上反复试
- **长任务前先说风险**：执行含大量 fork 的脚本（report.sh 等含数百个 `$( )`）前，告知用户"Windows 下有 fork 崩溃风险，失败即停"；失败一次后不重试，改用静态验证（`bash -n` 语法 + 抽取核心 awk/grep 逻辑单独验证）交付结论
- **计算网卡 / DPU 归类判据 = 物理直连，不是协议模式（v1.48.85 立规，用户口径）**：配置单里「计算网卡」的定义是 **GPU 直连的网卡**（`nvidia-smi topo -m` 的 `PIX` = 与 GPU 同 PCIe switch），**不是「当前跑 IB 模式的口」**——协议模式（IB/ETH）随时可配，物理直连是固定的。归类顺序：① **DPU 优先**（BlueField 系列，它可能同时 GPU 直连，先判避免两桶重复计数）② **GPU直连** → 计算网卡 ③ 其余 → 网卡&端口。**数量单位用「口」**：`NIC_DETAILS` 每行是一个网络端口，双口卡占两行。
  - 教训：旧实现按接口名 `^ib` 归类（v1.43.10 起）。实测 B200-sample-c 上 **18 口真 GPU 直连网卡全跑 ETH 模式**，被划入「以太」；而**唯一跑 IB 的 CX-7**（PCIe 仅 x2、物理位置 M2_1、不在 GPU 域）反被当成计算网卡——判据反了。
  - **GPU 直连 = `PIX` 或 `PXB`（v1.48.86 放宽）**：NVIDIA 拓扑距离分级里，`PIX`（同一 PCIe switch）与 `PXB`（跨多个 switch 但同处一个 PCIe 域、不经 CPU）**都属「本地」连接**，是 GPUDirect RDMA 的可用形态；`PHB`/`NODE`/`SYS` 才经 CPU。**只认 `PIX` 会漏判老 HGX 平台**：实测 A100 HGX（A100-sample-a）4 口 CX-6 计算网卡全为 `PXB`（经 PLX switch 上连），无一条 `PIX`，导致「GPU直连」整列隐藏、计算网卡行消失。**且必须叠加卡型过滤**（`ConnectX-6/7/8`、`BlueField`）——`PXB` 会把同 PCIe 域的非计算卡一并纳入（实测该机 `MCX556A-ECAT`（CX-5）也是 `PXB`）。
    **必须保留「无 topo 时按接口名回退」分支**（`GPU_TOPO_AVAIL != 1` 且接口名 `^ib`）：**AMD / 昇腾平台没有 `nvidia-smi topo`**，`GPU_DIRECT_NIC` 恒为空，若不回退会把这类平台的计算网卡整批丢进「网卡&端口」——实测 AMD MI300X（AMD-sample-a）8 口 CX-7 400G 计算网卡因此全部消失。分工：**有 topo → 用物理直连（准确）；无 topo → 用 IB 协议口兜底（可用）**。
  - **topo 尾部的 `NIC<n>: mlx5_<m>` 对照表是权威映射**，**禁止假设「NIC 列序 = 网卡 BDF 升序」**——topo 只列出具备 RDMA 能力的口，列数与网卡口数不等时按序硬对必然错位（实测 18 列 vs 26 口，导致 X710 管理口被误标 GPU直连、部分 MCX 反而漏标）。老版本无对照表时降级走旧逻辑。
  - **BlueField 识别走 lspci 型号串**：`ibstat` 的 `CA type` 是 SoC 编号（MT41692），**不含 BlueField 字样**；lspci 写作 `MT43244 BlueField-3 integrated ConnectX-7`（**裸文本、无方括号**——正则不能要求方括号）。且型号提取必须**对所有接口生效**，不能锁在 `ibp*/ibs*` 分支里（BlueField 的接口名是 `ens*`）。
- **`--acceptance` 只生成验收清单，不含报告四件套（v1.48.91 立规）**：`report.sh <dir>` 与 `report.sh <dir> --acceptance` 是**两个独立分支**（`case "$FORMAT"` 里 `--acceptance) gen_acceptance ;;`），**批量重生成必须调用两次**，否则只刷新 `hwscope_acceptance.{md,html}`，而 `hwscope_report.{json,md,txt,html}` 仍是采集时那一份——表现是「验收判定变了、报告内容没变」，极易误判为"改动没生效"。**判断方法**：看报告头部 `**报告生成器:** vX.Y.Z` 是否等于当前版本，以及文件 mtime 是否更新。参考实现见 `tools/agent/regen_reports.sh`（两次调用）。
- **IPMI 超时统一为可配置的三级 `IPMI_TIMEOUT*`（v1.48.91 立规，v1.49.8/.9 分为三级；**代码现值：中 90s、FAST 30s、SLOW 240s**，本节早期写的"默认 30s"已过时）**：此前各模块硬编码 `timeout 10`（10_psu/11_fan/12_bmc/16_power），对 BMC 响应慢的平台不够——实测技嘉 B200 五台机上各有 **10~13 个 IPMI 命令在 10s 内全部超时**（`ipmi_sensors`/`sdr`/`fan_*`/`psu_*`/`sensors_temp` 全线 `exit=124`），导致风扇/温度/PSU 冗余三项落成「采集失败」，其中一台因此 N/A 达 4 项、跨过「≥4 项 = 数据不足」阈值而无法验收。**规则**：统一由 `lib/common.sh` 提供：`IPMI_TIMEOUT`（默认 90，sel/fru 类）、`IPMI_TIMEOUT_FAST`（默认 30，chassis/lan/mc info 类）、`IPMI_TIMEOUT_SLOW`（默认 240，`sensor list`/`sdr list` 逐条读 SDR 的慢命令）；模块内写 `timeout ${IPMI_TIMEOUT:-90}` 之类保留兜底（独立跑模块时不 source common.sh 也安全）；新增 IPMI 命令一律引用该变量，禁止再写死数值。**配套（v1.49.20）**：单模块超时 `MODULE_TIMEOUT` 默认由 300 提到 600——`sensor list`+`sdr list` 两份共享快照在慢 BMC 上本身就要 240+240s，300s 必然把模块杀在中途。**调大默认值的代价可控**：`timeout` 只对**卡住的命令**生效，正常命令 1s 内返回就不会等满 30s，所以对健康 BMC 的采集耗时几乎无影响，只让慢 BMC 有机会把数据取回来。
- **NVMe 错误必须按 `status_field` 分类，不能只数「非零错误」（v1.48.96 立规，验收误报事故）**：`nvme error-log` 里两类错误性质完全不同，混在一起数会误报。**实测**：B300（B300-sample-a）`nvme0n1`/`nvme1n1` 各有 1~2 条 `0x6002 Invalid Field in Command`，被渲染成「⚠️ 2 块盘有非零错误」，像盘要坏；但细看字段 `opcode=0`、`lba=0xffffffffffffffff`、`parm_err_loc=0x28`——**没有任何读写失败**，是主机侧发了固件不支持的管理命令（典型成因：nvme-cli/libnvme 比盘固件新）。**分类规则**（`status_field` 低 12 位，`0x6x` 前两位是固定前缀，后 3 位为 status code）：① **通用类 `0x0xx`**（Invalid Field/Opcode/Namespace）→ **主机侧命令不兼容 → 仅提示，不计 WARN**；② **介质/掉电类 `0x28x`**（Unsafe Shutdown / Write Fault / Unrecovered Read / Data Protection）→ **盘自身或供电问题 → 报 ⚠️ WARN**，且文案要区分：「非正常掉电（建议排查供电/拔盘历史）」vs「介质错误（建议复查该盘）」；③ **无法归类 → 保守按介质类**（宁可报，不可漏）。**验证要求**：改分类逻辑后必须**构造 4 类用例**（纯命令 / 掉电 / 介质 / 混合）确认「真故障仍会报、假故障不报」——分类过头即漏报，是更严重的错。
- **判 NVSwitch 是否存在，别用 `lspci` 默认域、也别用 `/dev/nvidia-nvswitch*` 计数（v1.67.11 立规，误判事故）**：
  实测一台 HGX B200（技嘉）被两轮分析先后判成「两颗 NVSwitch 掉出 PCIe / 按硬件报修」，
  证据全都不成立：① `lspci -nn | grep -i nvswitch` 空 —— **该平台 NVSwitch 焊在 GPU 基板上、
  不经主机 PCIe，本来就不该出现**（同机 12-05 完整套 21 项全 PASS 时 FLD 的 `inventory.log` 里
  `NVSWITCHNum` 也是 0，`lspci` 的 domain 列表只有 `0000`，FLD 报的 `009b:` 那个 domain 本就不存在 ——
  FLD 的 `nvpex2.log` 打不开 `/sys/bus/pci/devices/009b:.../config` 是它按 PCI 设备去开一个不在该层的节点）；
  ② `/dev/nvidia-nvswitch*` 只有 1 个是**正常形态**（ctl 控制节点），不是"少建了节点"。
  **正确判据**：`nvidia-fabricmanager` 是否 active + HMC Redfish 是否有 `HGX_FW_NVSwitch_*` +
  `nvidia-smi nvlink -s` 是否全 OK（+ FLD `fieldiag.jso` 里是否有 `NvSwitch N ... [QM3]`）。
  采集端已在 `17_gpufw.sh` 的审计日志里把该计数标了口径说明；报告端 NVSwitch 段写明"主机侧看不到、
  但确实存在，固件见 HMC/Redfish"。
- **跑 FLD/one-diag 期间不要并发跑采集，否则双方互相踩（v1.67.11 立规，实测）**：FLD 会加载自己的
  诊断驱动 `mods.ko`（dmesg `*** WARNING: DIAGNOSTIC DRIVER LOADED ***`）并接管 GPU，此时
  `lspci` 有 8 张、`nvidia-smi` 空；而 HwScope 的 `mst start`/`mst status`/`mlxconfig`/`mlxlink`
  会占住 `/dev/mst`，使 FLD 的 `mst restart --with_lpcdev` 报 `mst_pciconf module is in use` →
  `Unable to start MST`（实测一次 02:23:02 起采、02:23:22 就撞上）。**规则**：采集前先探诊断态
  （`/proc/modules` 有 `mods`，或存在 `fieldiag|one-diag|nvdebug` 进程）→ 让路：跳过 MST 相关采集、
  报告标注「诊断态」、GPU 数量不判 FAIL；FLD 跑前要有干净重启（残留 `mods`/`/dev/mst`/udev 会让下一轮失败）。

  **补充（v1.67.13 复核时间戳）**：① 上一轮 FLD 的 `Unable to start MST` 在 `raw_statuses.log` 里**只有 1 条、时间 02:23:22**，
  而 HwScope 那轮采集 02:23:02 起跑 —— 时间窗重叠 20 秒，是并发争用 `/dev/mst` 所致（不是 gpufw 的残留；
  gpufw 早在 02:00 就结束且审计通过）。② **"只有 gpufw 非只读"这个说法不成立**：`07_network.sh` 的
  `mst start` 会加载 `mst_pciconf`、创建 `/dev/mst/*`，同样改变系统状态 —— 这也是必须"诊断期间让路"的原因。
  ③ `--gpu-fw` 采完（停了 fabricmanager、`rmmod nvidia`）**紧接着要跑 FLD/one-diag 的话先重启**；
  `17_gpufw.sh` 的审计日志现在会把 `/dev/mst` 节点数与 `mst_pciconf` 加载状态一并写出，并直接给出该结论。

- **报告只给「读数 + 口径」，不倒采集中间量（v1.48.97 立规，客户展示事故）**：采集端为算出某个值而取的**中间读数是给机器看的，不是给客户看的**——**实测**：RAPL 段原样输出 `package-0: 172.1 W (E1=219240499839 uJ, E2=219760644869 uJ, 间隔 3.0 s)`，`E1/E2/间隔` 是两次能量计采样，客户不需要（原始值留在 `rapl_power.log` 可追溯即可）。**规则**：报告里只保留**结论值**（功率/温度/速率），中间量、原始计数器、采样间隔一律不进报告。
- **口径不同的数值不得并排展示（v1.48.97 立规）**：**实测**：DCMI 段把 `Instantaneous`（瞬时）与 `Min/Max/Average`（**BMC 内部采样窗口**内统计）并排成 `当前 X · 最小 Y · 最大 Z · 平均 W`，出现 `当前 4410W · 平均 58W`（窗口 14810s ≈ 4h，平均值被大量空闲拉低）这种**自相矛盾**的展示，客户会当成数据坏了或电源超载。**规则**：并排前先确认**同一口径/同一时间基准**；口径不同就分段（`瞬时 X ｜ 窗口内 …`）**并把分母条件写明**（如"BMC 内部 5s 采样窗口"）。
- **采集命令里的管道 grep 必须加 `--line-buffered`（v1.48.98 立规，实测丢数据事故）**：`timeout N cmd | grep pat` 形式下，**grep 在管道里是块缓冲（默认 4KB）**——命令被 `timeout` kill 时缓冲区尚未 flush，**整份输出全丢**（连已匹配到的行也丢）。**实测**：B300（B300-sample-a，22.224）`ipmitool sensor list` 超时 30s，`bmc/ipmi_sensors.log`（直接重定向到文件，行缓冲）**保留 100 行含 15 行风扇**，而 `fan/ipmi_fan_sensors.log`（`… | grep -iE FAN\|RPM`）**0 行**——报告因此写「风扇 数量 N/A（未取到数据）」，**同一份数据就在隔壁文件里**。**规则**：所有 `ipmitool/… | grep` 的采集命令一律 `grep --line-buffered`（全项目已统一，目标机为 Ubuntu 的 GNU grep）；仅"输出到文件"而无管道时不需要。
- **报告端的兜底路径假设「目录内文件同属一次采集」（v1.48.98 立规）**：给报告加兜底（如「`fan/` 空就读 `bmc/ipmi_sensors.log`」）前，先确认**数据源目录真的是干净的一次采集**。**本地采集**有 `rm -rf` 清目录，假设成立；**远程回拉**曾因纯覆盖式解包不成立（**v1.48.99 已修为「逐机器精准替换」**：清空旧目录+归档校验+目录名护栏）。**旧版本产生过、新版本不再产生的文件会残留**（实证：`remote_output/*/nvswitch/nvswitch_smi_*.log`），兜底会把这些**旧批次文件当本次数据渲染**。加兜底时要么先保证目录干净，要么在兜底处校验批次。
- **`date -d` 的「- N unit」是**加**不是减（实测反向判定，v1.48.99 立规）**：`date -d "2026-09-18 09:02:56 - 1 hour"` **得到 19:02:56（比原时刻还晚 10 小时）**。**规则**：要算"某时刻 ± 偏移"时**先取 epoch 再算术相减**（`t=$(date -d "$TS" +%s); cut=$((t-3600))`），或写 `"$TS 1 hour ago"`；**别写 `"$TS - 1 hour"`**。这类错误**静默反向**：把正常数据判成异常、真异常放过，**不报任何错**。
- **`summary.txt` 的 `Timestamp` 是远端机器本地时间，不能拿来与本机时间比较**：远端若为 UTC 机器（实测 22.224 是），本机 +0800 上同一时刻显示差 8 小时（summary 写 09:02:56，文件 mtime 是 17:02:56，实为同一时刻）。跨机比较前必须先把时区归一（而本机通常不知道远端时区）——**能只用相对量（如"总时长"）就别用绝对时刻**。
- **解析日志必须排除 `^#` 头行——否则命令头会自匹配（v1.48.95 立规，验收误报事故）**：HwScope 每个日志文件头部写入 `# Command : <原始命令行> | grep -iE '<模式>' ...`，**该行本身就含被搜索的关键词**。报告端若直接 `grep "Xid" $log`（不排除头行），就会匹配到自己的采集命令行，**凭空报出「检出 GPU XID 错误」**——实测 B300（B300-sample-a）：`journal_xid.log` 正文仅 1 条驱动加载日志（`NVRM: loading NVIDIA ... 580.105.08`），却因命令头含 `grep -iE 'Xid|NVRM'` 被判 WARN，客户看到"GPU XID 错误历史"以为显卡有故障史；`journal_mce.log` 同理（正文全是 `EDAC MC: Ver: 3.0.0` 等驱动初始化，命令头含 `MCE|machine check` → 误报 CPU MCE）。**规则**：① 报告端读任何带 HwScope 头的日志，**先 `grep -vE "^#"` 再去匹配**；② 采集端 grep 模式**避免用宽泛词**——`NVRM`（只是"NVIDIA 内核模块"前缀，正常加载也打）、`EDAC`（纠错驱动初始化也含）、裸 `MCE` 都会把正常启动日志当成故障；③ 模式要锚定**真实错误格式**（XID 用 `Xid *(PCI|NVRM: *Xid`，MCE 用 `machine check|Hardware Error|mce:|MCA: `）。**通用教训**：任何「从日志里 grep 关键词判故障」的实现，都要先问「这个文件名/命令头里会不会出现同一个词」。
- **故障历史必须来自持久化日志，不能只靠 dmesg（v1.48.90 立规）**：`dmesg` 是**环形缓冲，重启即丢**，而 GPU XID（79 掉卡/48 双bit ECC/13·31 显存）、CPU MCE 这类「曾经出过事」的证据，往往正是重启之后才需要回溯。**规则**：`journalctl -k --since "7 days ago"` 采持久化内核日志（限 /-k + 时间窗 + tail，避免 journal 巨大拖慢采集），dmesg 仅作本次开机的补充；报告端按journal → dmesg 的优先级取第一个命中的来源并**标注来源**。
- **验收项只在检出时追加，不改变默认项数（v1.48.90 立规）**：新增「故障历史」类验收项（XID/MCE/BBU）时用「仅检出才 add_item」的写法，保证无故障机器的验收项数与既有基线一致——否则每台机的项数都会漂移，回归基线与横向对比全部失效。
- **数据源分层兜底：能用 OS 侧就别只认 BMC（v1.48.89 立规）**：风扇/温度/功耗这类信息往往有**多路来源**，只认一路会在该路故障时误报「无数据」。**实例**：风扇此前只读 `ipmi_fan_sensors.log`，而采集端其实还采了 lm-sensors（`sensors_fan.log`）、hwmon sysfs（`hwmon_*/fan_values.log`）、ACPI、以及全量 dmidecode（Type 27 Cooling Device）——**采了却没用**，BMC 一慢就显示「风扇数量 0」。**规则**：BMC/IPMI 优先（带状态与冗余语义），其后依次回退 OS 侧，并按「信息量」排序（有转速的 lm-sensors/hwmon 优于只有 Type/Status 的 SMBIOS Type 27）；**报告必须标注数据来源**，客户才能判断可信度。同理：dmidecode 采集直接上**裸 `dmidecode`（全量）**，单条命令覆盖全部 type（27 风扇/29 电流/26 电压/28 温度/11 OEM Strings/38 IPMI…），比逐个 `-t` 补全成本更低且不会遗漏。
- **SMBIOS 里的「Not Specified」记录要识别并友好渲染（v1.48.94 立规）**：BIOS 填 SMBIOS 时如果**没读到**某个部件的 FRU，会把该条记录的字段留成 `Not Specified`——这不是采集失败，也不是部件故障，但**原样渲染会难看且误导**。**实例**：Gigabyte B200 NVL8（B200-sample-a）12 条 Type 39 中恰有 1 条字段全空，报告按「厂商+Name+Rev+Revision」拼接后输出 `Not Specified Not Specified Rev Not Specified`，客户会以为采集坏了；而同机 IPMI 侧 `PS1..PS12_Status` 全为 `ok`，另 4 台同 BIOS/BMC（F11 / 13.06）的机器均无此空记录 → 属**该颗 PSU 的 FRU 读取失败**（BIOS 经 PMBus 读，BMC 另走一路，故 BMC 能读到）。**规则**：判据 = 关键字段（Name/厂商/SN）**全部**为 `Not Specified` 或空 → 渲染为「（FRU 未读到——BIOS 未填充该条记录…）」而非堆叠 `Not Specified`；**但同一记录里的真实字段必须保留**（该空记录仍带 `Max Power Capacity: 3000 W`，容量是真数据，不能因"这行是空的"一并丢弃）；同时在平台限制标注里说明「N 颗在位，其中 M 条记录 FRU 未填充」，让数字对得上。**注意两条代码路径都要改**：段落间的 `Handle` 分支与文件尾的"最后一段"分支。
- **报告不下未经证实的口径断言（v1.48.88 立规）**：`DCMI 整机功耗（主板侧，不含 GPU）` 这个标注（v1.48.24 加）**没有依据**——DCMI 规范里 `dcmi power reading` 定义是**平台总功耗**，但各厂 BMC 实现不一（有的只报主板域）。报告替客户断言口径，一旦对方用别的工具交叉验证对不上，就是信任问题。**规则**：读数只如实写「值 + 字段来源」（如 `DCMI 平台功耗读数（ipmitool dcmi power reading）`），口径交由客户判断；确有分口径需求时，先确认平台实际行为再写死结论。
- **SEL 判定按「告警终态」，不是「是否出现过 Critical 字样」（v1.48.86 立规）**：SEL 的 `Asserted`/`Deasserted` 是**同一事件的进入/解除两态**——同「传感器 + 事件类型」出现 `Deasserted` 即表示已恢复正常。旧实现 `grep -ciE "critical|fatal"` 数行数，**连 Deasserted 行也计入**（其事件描述里同样含 "Critical"），把已自愈的历史事件报成当前故障。**判定口径**：`SEL_CRIT_UNRESOLVED > 0` → FAIL（当前仍告警）；`SEL_CRIT_RECOVERED > 0` → **WARN**（曾告警已自愈，文案带自愈日期，告知但不卡交付）；其余 → PASS。**累积型事件**（Uncorrectable ECC 等）没有 Deassert 配对，会自动落到 UNRESOLVED，规则自洽，**不需额外按告警级别分级**。教训：实测 A100 机 2022 年风扇瞬停 19 秒后自愈（2 Asserted + 2 Deasserted），被报成"2 条 Critical"→ 整个验收判 FAIL。
- **禁把本机用户名/路径写进脚本（v1.48.87 立规）**：`tools/agent/regen_reports.sh` 曾把桌面路径写死成 `/mnt/c/Users/yanhu/Desktop`，换账号（本机实为 `15707`）后样本发现静默返回空，直接报「无有效样本目录」。**跨机器复用的脚本不得硬编码任何本机路径/用户名**——同类检查：脚本里出现具体用户名（`yanhu`/`15707` 等）即为违规。**桌面类路径按三级探测**：① `DESKTOP_OVERRIDE` 显式指定 ② `USERPROFILE` 推导（git-bash 下已设，反斜杠转斜杠再转 MSYS 风格）③ 扫 `/mnt/c/Users/*/Desktop`（跳过 `Public`/`Default`/`All Users`）。
- **网络报告里「芯片」「PSID」的判据看驱动名，不看接口名（v1.48.88 立规）**：Mellanox 卡跑**以太模式**时接口名是 `ens*`（不含 ib/mlx 字样），而 `ibstat`/`ethtool -i` 的数据**照样存在**。两处旧实现都按接口名 `ib*|*mlx*|*ConnectX*` 判定，把以太模式的卡整批漏掉：① **芯片列**恒为 `—`（`CA_MODEL` 取值锁在 `ibp*/ibs*` 分支内）；② **PSID** 取不到权威来源（`ethtool -i` 固件串括号值），只能靠 mstflint 兜——兜到就有、兜不到就 N/A，同型号两张卡结果还不一致。**两处判据统一改为驱动名**（`mlx5_core`/`mlx4_core`，一次 `ethtool -i` 即可取到 `driver:`）。
  - **PSID 必须让 `ethtool -i` 覆盖而非仅兜底**：实测 `mlxfwmanager` 查询失败时（`-E- Failed to query 0000:b6:00.0 device, error : FwInit has failed!`）会把**他卡的 PSID** 配过来——`b6:00.0`（`ens10f0np0`，MCX755106AS，真值 `MT_0000000834`）被写成 `MT_0000000884`，而后者实际属于 `ens1f0np0`（BlueField-3）。即 AGENTS 记过的「MST 设备↔BDF 误配读到他卡 PSID」，`ethtool -i` 由内核按 netdev 提供、不会错配。
  - **报告端同步回捞**：旧采集数据的 `nic_inventory` 里这些值已是 N/A/错值，但 `ethtool_<dev>_driver.log` 已落盘 → 报告端直接读该日志修正，**无需重采**。
- **「0 条」不等于「没有」——采集失败必须与平台固有形态区分（v1.48.88 立规）**：报告里凡由日志计数得出的「数量」，都可能是**命令超时后日志为空**算出的 0，直接渲染成「0/无」会把**数据缺口伪装成平台特性**，还让验收放过它。**风扇实例**：Giga B200（B200-sample-c）上 `ipmitool sensor list`（不带参数的裸命令最慢）10s 超时 → 日志空 → 报告写「风扇数量 **0**，无风扇（平台配置形态）」，而该机是 8×B200 整机、风扇必然存在；验收项也因此**不计入数据不足**。**修法**：加 `FAN_DATA_OK`（日志有非注释数据行才为 1），三种情形分开渲染——① 采集失败（`FAN_DATA_OK=0`）→ `N/A（未取到数据）` + 提示复核 BMC 响应，验收项**如实计入数据不足**；② 有数据但无风扇项 → 「平台风扇不经标准 IPMI 传感器暴露」；③ 有风扇明细 → 正常显示。**推广**：任何「计数为 0」的字段都应先确认日志是否真有数据。
- **报告重生成的默认范围 = 用户当前在看的那份数据 + `C:\Users\15707\Desktop\hwscope-samples-info`（v1.54.52 立规，v1.62.41 修订）**：
  修好问题后**只重生成两处** —— ① 用户当前盯着看的那份采集/交付数据 ② `Desktop\hwscope-samples-info`（21 份样本，覆盖 DPU / 阵列卡 / AMD / 7-8 卡边界 / 假 SN 等不同情况，用来验证通用性）。
  其它历史归档（含 `交付日记`、`remote_output` 里的存量 90+ 份）**不动**，只有用户明确说「全部/所有报告」时才全量重跑。
  原因：全量一轮十几分钟且用户全程在等；而绝大多数改动只影响特定数据形态，用样本目录就能覆盖验证。
- **报告解析回归纪律（v1.48.4 立规，v1.48.14 迁移 tools/agent + 触发规则细化）**：改动 `report/sections/`、`report/gen/`、`report/lib/`（解析/渲染逻辑）或采集模块输出格式后，**提交前必须跑** `bash tools/agent/report_regression.sh <采集目录>`（或 `--all` 全量；`--samples SN1,SN2` 选跑受影响样本省时间——GPU 改动跑 GPU 样本等）——与基线有差异时人工确认是预期改动还是回归，确认预期后 `--update` 刷新基线。**触发规则：解析/渲染/输出格式相关改动必跑；纯文档、版本号、非报告逻辑改动不跑**（避免每次提交空等 ~5 分钟）。历史教训：AMD 多卡明细全显示 card0、内存通道数算成插槽数、表格列错位、1T9 容量误判，均由 Agent 改解析代码引入且人工 review 漏检；脚本纯 bash/awk 实现，**需 Linux 环境**（git-bash 下 report.sh 的 fork 密集会触发 MSYS 崩溃——实测整个 shell 被杀，且管道会吞掉缓冲输出造成"脚本无输出"的假象，诊断应重定向到文件而非管道）。**同源判定（v1.48.74）**：基线按机型语义名命名，同型号多台机器（如桌面 3 台 B300）共用一个基线文件——比对前先查"机器指纹"（GPU/网卡/内存/盘/PSU/PCIe 计数，来自报告指标、不含 SN 与机器标识）：指纹不符 → 输出 `[SKIP] 不同源`（差异属机器固有，**不判为回归**）；指纹一致才报 `[DIFF]`。全团队**每个机型以一份权威样本**为基线源（选采集版本最高、配置最全的那台），刷新用 `--all --update`。**基线机制/同型号多机处理/仓库对齐的完整说明见 `tools/agent/README.md`** **判据分两类（v1.52.14）**：`json_bytes`/`html_bytes` 是**长度指标**（同语义换机器/换次采集本就浮动 0.2%~0.3%），**差异 <5% 时降级为 `[NOTE]` 不判回归**；真回归信号是其余 **32 项结构指标**（行数/列数/字段名/值格式/硬件概览），不一致才报 `[DIFF]`。基线另记 `source_fp_hash`（来源样本哈希，不记 SN）便于确认基线出自哪台机器。

## 报告与归档

- 采集完成自动调用 `report/report.sh`（报告体系为独立模块，见 `report/` 目录）：从各模块日志提取关键字段，生成 `hwscope_report.{json,md,txt,html}` 四件套（含明细表：内存每槽/GPU每卡(含VBIOS)/CPU每颗/存储每盘/网络每端口/PSU/SEL事件/风扇/RAID(虚拟盘级)/HBA；内存明细含 Rank，PSU 明细含实时输入功率 + DCMI/整机功耗独立行，网卡明细含 GPU直连 标记 + chip 列 + **物理位置列**（v1.48.53，SMBIOS 槽位表+PCIe 上溯，GPU 直连卡显示 SXM*_GPU*）+ **PSID 来源**（v1.48.56：`ethtool -i` 固件字符串括号值（权威——内核按 netdev 提供、每卡每口都有）→ mstflint → mlxfwmanager → 报告端 devlink 兜底；多口卡同 BDF 前缀共享——MST 只注册 function 0）+ 报告末尾术语表；HBA 直通卡章节有卡才显示；**v1.62 新增**：网卡卡级表「部件号(VPD)」（`lspci -vv` 的 `[PN]`）+「EC」两列、端口表列名改 `MAC / GUID`（IB 口填端口 GUID）、主板段「主板 P/N」（BMC FRU `Board Part Number`）与「整机 P/N」（FRU `Product Part Number`，须该段 `Product Serial` 与系统 SN 一致才算，否则 N/A）；**v1.29.0 新增**：固件合规段（15_firmware 输出，对照 fw_required.txt 判 合规/落后/较新/未知）、能耗台账段（16_power 输出，累计 kWh + 功耗快照）、BMC 数据一致性校验段（OS vs BMC 交叉校验，零新采集，不一致 WARN 并排显示两边值）、压测归档段（--test-dir 关联 test/ 目录，test_common.sh 写 manifest 解耦））
- **硬件信息清单（v1.63.0 新增第 5 件产出物）**：`hwscope_hwinfo.{md,html,csv}` —— 面向复制的纯数据版：
  硬件预览只写「型号 + 数量」（**不带括号解释**，与验收清单「硬件概览」刻意分开）、逐类配件 SN/PN/MAC/PSID，
  CSV = 全机 SN 总表（UTF-8 BOM + CRLF，Excel 直接打开）。默认随报告生成，也可 `report.sh <dir> --hwinfo` 单独生成。
- **HTML 件**：`hwscope_report.html` 由 `report/lib/md2html.awk`（纯 awk 转换器，内嵌 CSS，零依赖）从 MD 转换生成——卡片分区/状态着色（PASS绿/WARN橙/FAIL红/N/A灰）/斑马纹表格/打印友好；验收清单同理生成 `hwscope_acceptance.html`；改 MD 模板后须回归 HTML 闭合（python HTMLParser 或浏览器验证）
- **HTML 侧边目录（v1.53.12）**：报告与验收清单的 HTML 左侧固定一个目录栏（点章节名跳转）+ 右下角「↑ 顶部」回顶；`@media print` 下目录/回顶自动隐藏、版式回退单栏（打印与转 PDF 不受影响）。实现是 `md2html.awk` **两遍扫描**：`BEGIN` 里 `ARGV[ARGC++]=ARGV[1]` 让 awk 读同一文件两次、`FNR==1` 计 pass，第一遍只收 `##` 段标题，第二遍输出正文并给每节加 `id='sec-N'`，目录项 `href='#sec-N'` 按**下标一一对应**（不用中文锚点，规避转义）。**MD/TXT/JSON 结构不变**，仅 HTML 多出导航标记；`html_bytes` 回归指标会随之变大（b300 +4.3%、h200 +6.7%，结构指标全同）
- **HTML 布局必须按断点验证，不能只看宽屏（v1.53.32 立规）**：`md2html.awk` 的 HTML 里有一段 JS 按 `innerHeight` 给侧栏设高（宽屏让目录栏撑满视口）。**该 JS 必须感知断点**——窄屏（≤1024）目录改为顶部横向条，JS 若仍按视口高度设高，会把横条撑到 ~746px、正文整块被压到屏幕外（笔记本半屏实测）。规则：① 改布局先想清楚三档（宽屏并排 / 中屏收窄 / 窄屏横条）各自该长什么样；② **禁止用 `zoom` 做等比缩放**（Firefox 不支持、字体一并缩小）；③ 宽表格用滚动容器（`.tw`）而不是 `table{display:block}`；④ 验证必须用真实浏览器按 1920/1366/1024/960/683/480 多档测量（`Emulation.setDeviceMetricsOverride` + `scrollWidth>clientWidth`、目录条高度、正文起始 Y），并模拟 resize 跨断点来回切；⑤ **`file://` 打开会被缓存**，改完 CSS 必须 `Network.setCacheDisabled` + 带时间戳参数强刷，否则会误判「改了没生效」。
- **侧栏标签统一短名（v1.53.13/14/15）**：目录项不再照搬正文标题——`md2html.awk` 的 `toc_short()` 把已知章节映射为**统一短名，最长 4 字**（`硬件概览（配置单，自动生成自检测数据）`→`硬件概览`、`PCIe 拓扑与链路`→`链路`、`PCIe 链路明细（附录）`→`链路明细`、`板载与外部接口`→`板载`、`电源 PSU`→`电源`、`RAID 控制器`→`RAID`、`NVSwitch 域（Fabric）`→`交换域`；验收清单 `验收项`→`验收项目`、`结论`→`验收结论`，四标签齐为 4 字：硬件概览/验收信息/验收项目/验收结论），侧栏不再折行；完整标题放 `title=` 悬停可见。**正文 `<h2>` 标题与 MD/TXT/JSON 一律不变**。附录类（`PCIe 链路明细（附录）`、`术语说明`）前自动插一条 `附录` 分隔线（`<li class='sep'>`，仅侧栏）。**新增章节要短名就在 `toc_short()` 加一行**，未命中的按原样显示（不做正则猜词/截断，避免多字节处理风险）
- **GPU 额定显存规格库**：report.sh 内置 60+ 型号→额定容量映射（检测值交叉验证：GB 十进制/GiB 双口径 3% 容差自动匹配，多版本型号如 A100 40|80 自动选近者）；**匹配顺序=正确性**（长型号优先防子串误配：GH200 在 H200 前、L20 在 L2 前、A2 兜底防配 A2000、T4 兜底防配 T400）；检测与额定不符 → `⚠️ 疑似显存魔改或伪装`；新增型号加映射时注意 case 模式含空格须引号（`*"RTX 6000"*`）
- **动态列隐藏**：明细表整列全为占位符（—/N/A）时隐藏该列并附注说明（如"寿命%、健康 列因旧采集无 SMART 数据而隐藏"），有任一真实值即显示；JSON 始终保留全字段（程序消费稳定，不受隐藏影响）
- **验收清单**：`bash report/report.sh <out> --acceptance` 生成 `hwscope_acceptance.{md,html}`（硬件概览配置单表 + **逐项 PASS/FAIL/WARN/N/A** + 结论判定），交付时作为交接单；判定项 = GPU PCIe/NVLink/DCGM/VBIOS/内存速率/磁盘寿命/SMART/**电源状态**（v1.49.17 由「电源冗余」更名；无独立「IB 线缆」项，线缆信息在线缆章节与 NIC 明细）/温度/SEL+ **固件版本合规**（15_firmware 输出：落后=FAIL、无基线判未知=N/A 不误报、较新不算落后）+ **OS-BMC 口径一致**（零新采集交叉校验：不一致=FAIL、仅单侧数据=WARN；**无 BMC 机器判 N/A 不计入数据不足**——IPMI 日志全错误=平台无 BMC 属固有形态，无任何 IPMI 日志=ipmitool 未装/模块关则如实计入数据不足）+ **PCIe 链路完整**（v1.41.0：06_pcie 采 pcie_full 全量，PEX Fabric Switch 枚举 + LnkCap/LnkSta 满速/降速判定——交付核对扩展板卡通路与模组接口链路；空闲 Gen1 x16 与 x0 未连接端口不算降速；旧采集无 pcie_full 判 N/A 不计数）+ **CPU 配置一致/内存容量一致/内存 ECC**（v1.48.40 类A 自洽校验：多颗 CPU 型号/Stepping/核数混插=FAIL、内存空槽排除后容量混插=WARN、ECC 类型——Single-bit 也 PASS 注明、无 ECC 服务器 WARN 消费正常）；**内存运行速率判定按 DPC 而非"是否插满"（v1.48.69 用户口径）**：超过 1DPC（已插槽位 > 总槽位/2，即至少部分通道插 2 条）时内存控制器必须降频，属平台规范 → PASS；典型如 24 根插 32 槽（8 通道 2DPC + 8 通道 1DPC）降速完全正常，旧实现只在"插满"时才 PASS 会把这类正常配置误报 WARN。仅 ≤1DPC（每通道 1 条）仍降速才 WARN（建议核查 BIOS 设置/混插兼容性）。实现：`10_env_mb_cpu.sh` 算 `MEM_OVER_1DPC`（`POPULATED*2 > SLOTS`）与 `MEM_FULL`，`gen_acceptance.sh` 两项任一成立即 PASS；配置单（准系统/CPU/内存/GPU模组/计算网卡/网卡&端口/存储/电源模块/系统管理）自动生成自检测数据，可对照采购配置单核对；判定规则：有 FAIL=不合格、有 WARN=有条件通过、N/A 计数≥4=数据不足；**条件驱动 N/A 计数**（v1.33.7-8，非一刀切）：场景/平台固有 N/A 不计入（无 GPU 机头、无 IB 卡或链路未接线、无数据盘、固件无基线、OS-BMC 未启用/无 BMC），真缺数据计入（已接线 Active 但无线缆数据、有盘无 SMART、有基线无固件数据、启用后采集失败）；**无 GPU 机头**的 GPU 相关 4 项（PCIe/NVLink/DCGM/VBIOS）判 N/A 且不计入"数据不足"（无 GPU 是平台固有形态，非数据缺失）；**AMD 平台**（v1.46.x：GPU_PLATFORM=amd）NVLink/DCGM 判 N/A 不计入（AMD 无 NVLink/DCGM，xGMI 互联 + ROCm 诊断 rocminfo/amd-smi ras）；**消费级 NVIDIA**（v1.48.40 能力感知：nvlink --capabilities 无 Link 行/型号 GeForce·RTX·GTX）NVLink/DCGM 判 N/A（无该能力/DCGM 面向数据中心卡，不再假 PASS/WARN"驱动异常"）；**无 BMC 平台**的 IPMI 依赖项（电源状态/整机温度）同样判"平台无 BMC"N/A 不计入（v1.40.7：IPMI 日志存在但全错误=平台无 BMC 属固有形态；无任何 IPMI 日志=ipmitool 未装/模块关则如实计数）
- 报告**只读日志、不重新采集**，可对同一份数据反复生成；日志缺失字段显示 N/A
- 双压缩包：`logs/<SN>-<ARCHIVE_TS>.tar.gz`（详细分级日志）+ `logs/report/<SN>-<ARCHIVE_TS>-report.tar.gz`（报告四件套），共用同一 `ARCHIVE_TS` 变量（勿各自调 date，时间戳必须一致）
- **时间戳格式统一约定**：全项目文件名时间戳一律 `date '+%Y%m%d%H%M%S'` **连写、无下划线、14 位纯数字**（如 `20260818001530`），输出目录后缀/归档包/test 目录/运维工具等全部一致（v1.33.1 复核 10 处无例外）。**依赖此格式的解析**：`report_server.sh` 的 SN 提取 `sed 's/-[0-9]\{14\}-report$//'`——若改时间戳格式（加下划线/分隔符），必须同步该正则与 README 输出目录示例（v1.33.1 教训：代码已改连写，README 示例漏同步仍写 `20260730_090000` 带下划线）
- 多机横向对比：`report/tools/batch_compare.sh <dir1> <dir2> ...` 读各机 hwscope_report.json 生成同字段对比表（差异 ⚠️ 标注），批次一致性抽检用
- 报告基线对比：`bash report/report.sh <cur> --baseline <prev>` 生成时序差异章节——标量（BIOS/CPU/内存/GPU数/VBIOS/BMC固件）变化 + SN 集合（GPU/盘/网卡）新增移除 + 固件版本逐项变化；**注意**：JSON 单行对象必须用 index() 定位键再取值（贪心 sub 会取行尾字段），含空格 key 必须 while read 逐行（for 会单词拆分）
- SSH 远程采集：`tools/remote_collect.sh -H user@host [hwscope 参数]`——**tar 暂存模式**（流式 bash -s 无法满足多文件 source 结构，v1.29.0 实测结论）：tar 临时推送项目 → 远端执行 → 结果回拉 → 清理；默认交互式密码（不落盘）+ ControlMaster 复用（输一次密码），禁 sshpass 明文密码；**`--install <1,2,...>`**（v1.42.0）：推送后先远端非交互装依赖（`install_tool.sh -c <列表> -y`——install_tool 的 -c/-y 非交互参数即为此扩展）再采集，远程冷启动一条龙；普通用户时安装+采集合并一条 `-t` 命令（同 tty 内 sudo 密码缓存只输一次），安装失败 `&&` 短路中止不采集；**认证重试**（ps1 每步认证失败自动重试最多 3 次，Linux 依赖 ssh 原生 3 次提示）；**首次连接免交互**（v1.48.47 全部远程工具加 `-o StrictHostKeyChecking=accept-new -o LogLevel=ERROR`——新主机免 yes/no 确认、抑制 "Permanently added" stderr 噪音，已记录 key 变更仍拒绝=安全）；**root 免 sudo**（root@* 自动去 sudo），普通用户 + sudo 步骤带 `-t`（sudo 交互输密码）；**输出结构对标本地**：远端不传 --output（hwscope.sh 默认输出 output/<MACHINE_ID>/），回拉 tar `-C` 切换打包（output 内容 + logs）→ 本地落 `output/remote_output/<机器ID>/`（固定 remote_output 层 + SN 层），归档包 → `logs/remote_logs/`（与本地采集日志区分）；**Windows 版 `tools/win/remote_collect.ps1/.bat`**（v1.34.0+）功能等价（ssh/scp/tar 系统自带），**`-InstallItems <1,2,...>`**（v1.42.1，等价 Linux `--install`：先远端非交互装依赖再采集，安装+采集合并一条 ssh 命令），**无 ControlMaster**（Windows OpenSSH 不支持，v1.34.2 实测 getsockname failed），3 次密码分步输入，ps1 须 UTF-8 BOM（PS5.1 无 BOM 中文注释乱码致语法错误）；远程采集输出目录命名由远端 detect_machine_id 保证非空（无 SN → UUID → 时间戳兜底）
- **v1.31.0 新增工具**：`fw_baseline_import.sh` 固件基线自动导入（基准机采集目录/表格 → fw_required.txt，--diff 预览/--apply 写入+自动 .bak 备份）；`power_monitor.sh` 能耗持续采样（后台循环 DCMI/Redfish → CSV，stop 输出小时/日聚合 + 梯形积分 kWh；子进程模式 = `bash $0 __sampler` 重跑本脚本，避免 export -f 依赖）；`report_server.sh` 报告在线预览（解包 logs/report/ 到 web/ + index.html + python3 http.server，零新依赖）；`remote_run.sh` 远程执行（v1.43.0 由 remote_batch.sh 改名：-H 列表 + -c 命令/--push 推送/--script 脚本执行/--pull-logs 日志回拉，逐机 .out + <host>_logs/ 落盘，默认交互式密码 + ControlMaster 复用；Windows 版 tools/win/remote_run.ps1/.bat 同更名）；`dhcp_server.sh` 扩展 `leases-export <csv>` + `reconcile <目录...>`（租约↔报告 JSON BMC IP/MAC 交叉核对；`--lease-file` 自定义租约路径；**主脚本顶层禁用 local**——非函数上下文报错）；`cleanup.sh`（v1.34.7，Windows 版 tools/win/cleanup.ps1/.bat）清理 output/ + logs/——显示大小/文件数 + 输入 yes 确认（--force 跳过），不碰源码
- 修改 report.sh 后必须用真实采集数据回归验证（桌面有 HGX B200 / B300 两份样例数据）

## 安全约定

- **BMC 密码：命令行明文参数可用（用户 v1.62.7 明确特例），但采集命令内部禁止 `-P` 内嵌**
  - **允许**：`hwscope.sh --bmc-pass '<密码>'`、`remote_collect.sh --bmc-pass '<密码>'`、Windows `-BmcPassword '<密码>'` —— 跟随命令行参数传递，现场批量采集/脚本化调用免交互（与官方 `ipmitool -P` 不隐藏密码的用法一致）
  - **禁止**：① 密码进入**任何日志 / 报告 / 归档 / JSON**（采集完成后自检：`grep -r '<密码>' output/<SN>/` 与归档目录必须为空）；② 采集命令里直接写 `ipmitool ... -P <密码>` —— 一律 `export IPMI_PASSWORD` 后 `ipmitool -E`，避免密码出现在日志 header 与 `ps`
  - **默认行为不变**：不给 `--bmc-pass` 仍走运行时交互输入（不落盘）；`conf/hwscope.conf` 的 `BMC_PASS` 备份到 `config_backup.conf` 时已 `***REDACTED***`
  - 实现位置：`hwscope.sh` 参数解析（`--bmc-pass`/`--hgx-bmc-pass`）、`tools/remote_collect.sh`（`_shq` 单引号转义后透传）、`tools/win/remote_collect.ps1`（`-BmcPassword`/`-HgxBmcPassword` + `ConvertTo-ShQuoted`）；给了密码时不再走 stdin 管道分支
- `HGX_BMC_IP` 默认留空（防非 HGX 机器白连 192.168.1.1 浪费 24s+ 产生 WARN），SXM 平台自行填写
- 采集只读无害：不写硬件、不改配置；DCGM 仅 Level 1
- **隐私数据红线**：真实采集数据（服务器/机箱/GPU/内存 SN、MAC 地址、BMC IP 与凭据、SEL 日志等）**禁止进入 git 索引，更禁止 push 到远程**：
  - `output/`、`logs/` 已被 .gitignore 排除，**禁用 `git add -A` / `git add .`** 强制添加
  - 提交前必须 `git status` 审查；默认 `git add <指定文件>` 逐文件确认
  - push 前复查 `git ls-files`，确认无 `bmc/`、`gpu/`、`memory/` 等采集日志目录混入
  - 误提交已 push：立即在远程删除并重写历史（filter-repo），同时轮换受影响凭据
- **提交前自检（v1.48.77，把规矩做成钩子）**：`bash tools/agent/sn_check.sh --install-hook` 安装 pre-commit + commit-msg 钩子（仅本机生效）；提交时自动扫**暂存改动 + 提交信息**里的疑似 SN/MAC/**内网 IP**，命中即拦下。手动体检用 `--all-history`。**开工跑 `agent_sync.sh` 时会自动检测钩子是否安装并提醒**（未装则给出安装命令）；`git_push.sh` 推送前另有一道 sn_check 兜底。判定 = 宽模式 + **长度门限**（真实 SN ≥10 字符、纯数字 9–13 位；产品型号如 B300/A2000/MI300X/GA100 短于此，天然放行）+ 非敏感白名单（PSID 值、网卡部件号、芯片型号、占位序列号、Windows 错误码、换算常数、版本号、日期戳、FAKE 示例）。**提交正文禁用真实样本标识**——写 "real B200 run" 即可，勿附真 SN/MAC
- **上下文压缩后必须回源重读，不得凭摘要行动（v1.49.5 立规）**：agent（Hermes 等）上下文接近上限时会自动压缩历史，**摘要是有损的**——可能丢资产记忆、把口径改走、把"已完成"记成"待做"、或漏掉**其他会话刚做的改动**。**规则**：一旦察觉自己刚经历上下文压缩（对话里出现摘要/交接块），**动手前先回源**：① 读本项目 `PROJECT_STATE.md`（状态/资产/待办）② 读工作区级与本目录 `AGENTS.md`（规则）③ `ls` 项目目录（压缩会丢"工作区有哪些文件"的记忆）。**原因**：同一仓库可能被多台机器、多个 agent 会话先后修改，摘要不反映他人改动；凭摘要行动是做重复劳动与无用功的常见来源（曾把"已完成的双架构编译"当成没做过）。
- **真实标识零容忍范围 = 文档 + 注释 + 提交信息 + 文件名（v1.49.5 立规）**：**提交信息也要扫**——一次事故正是把 SN 写进了**提交信息**（只装 pre-commit 不够，要 `--commit-msg` 钩子才拦得住）。**改用语义名**：`B300-sample-a` / `A100-sample-a` / `B200-sample-a~c` / `AMD-sample-a`，测试机 IP 写 `<test-host>`。**"我的机器 ID 不是 SN" 不是理由**——客户机器序列号对第三方同样敏感。
- **钩子靠自觉不可靠——推送关口必须有兜底检查（v1.49.5 立规）**：`.git/hooks/` **不进仓库**，换机器/新 clone 就没有；历史多次泄漏都发生在"以为装了钩子"或"钩子没装"的时刻。故 `git_push.sh` 推送前除版本单调检查外，还调 `sn_check.sh` 兜底（推送是进公开仓库的**唯一必经关口**，放这里不依赖任何人的自觉）。临时绕过：`SKIP_SN_CHECK=1`。
- **跨 shell 重写 git 历史（filter-branch / filter-repo）先看两件事（实测 23 分钟才跑完的教训）**：
  - **① 两侧 `core.autocrlf` 可能不一致** —— 同一仓库在 git-bash（`autocrlf=true`）与 WSL（未设=false）下，`.ps1` 这类不受 `.gitattributes` 约束的文件会一边干净一边报 `Cannot rewrite branches: You have unstaged changes.`。**修法**：给命令临时传 `git -c core.autocrlf=true filter-branch ...`（不改永久配置、不动文件）。
  - **② 仓库在 `/mnt/*`（Windows 盘）时极慢** —— 走 9p 跨 VM 文件系统比原生盘慢 5~20 倍（实测 1002 个对象跑 23 分钟）。**做法**：先把仓库复制到 WSL 原生盘（`/tmp`、`~/`）再重写，完事拷回。**另**：`git log` 在重写期间报 `not a git repository` 是正常现象（refs 被临时移动）。
- **`SLOT_BY_BUS` 必须处理「多槽位共享同一 bus」（v1.49.6 立规，DGX A100 网卡位置串成硬盘槽）**：`dmidecode` Type 9 的 `Bus Address` **并不唯一**——实测某 DGX A100 上 29 个槽位里 `NIC3`(`51:10.0`) 与 `U.2_NVMe2`(`51:00.0`) 同为 bus 51、`NIC7`(`bf:10.0`) 与 `U.2_NVMe6`(`bf:04.0`) 同为 bus bf、`U.2_NVMe0/3/4/7` 四个全是 `ff:00.0`、`M.2_0/1` 与 `OCulink` 都是 `20:03.x`。原实现 `SLOT_BY_BUS[$bus]=$name` 是**一对多压成一对一、后写覆盖先写**，导致网卡「物理位置」列显示成 `U.2_NVMe2`（硬盘槽）。**修法**：解析时连 **`Type` 字段**一起读，按优先级取优——真扩展槽（Type 含 `PCI Express` 且名字不像存储）> 中立（Proprietary 等）> 存储槽（`SFF-8639` / `M.2` / `SATA` / `SAS` / 名字含 `U.2`·`NVMe`·`M.2`·`OCulink`）。**用 SMBIOS 客观 Type + 命名双判据，不靠单一名猜**。
- 允许提交**脱敏示例数据**（SN/IP 替换为 FAKE 值，如 `FAKESN123`），禁止真实值
- **report_server 必须 `--bind 127.0.0.1`**：`python3 -m http.server` 默认监听 `0.0.0.0`，会把含 SN/MAC/BMC IP 的报告无鉴权暴露到局域网（v1.33.1 安全修复）；改动时勿移除 bind 参数，提示 URL 固定 127.0.0.1
- **模拟/测试环境警示**（防重蹈覆辙）：开发/调试用的 mock 脚本、测试数据、辅助工具**可以用真实数据进行本地测试**，但**必须加入 `.gitignore`，禁止提交到仓库**；如需提交示例数据，必须用 FAKE 值（SN/IP 替换为 `FAKESN123` 等）
- **真实采集数据目录只读铁律**（v1.26.33 事故教训）：**禁止在真实采集数据目录上重跑采集模块**——`bash modules/07_network.sh <真实目录>` 会把 nic_inventory.csv 等覆盖成**当前环境**的数据（WSL 重跑 = WSL 空网卡覆盖真实 8 卡数据，MAC/SN 永久丢失且日志无备份）。规则：
  1. 验证采集/回退逻辑 → 先 `cp -r` 副本到 `/tmp/`，在副本上跑，**目录名带测试标记**（如 `/tmp/hwtest_<SN>_<用途>`）
  2. report.sh 是只读生成器（不改原始日志），可以直接在真实目录跑；**采集模块（modules/*.sh）必须副本测试**
  3. 覆盖前 `ls -la` 检查目标文件时间戳/大小，确认是预期目标而非真实数据
  4. 真实数据唯一恢复途径是**真机重采**（MAC/SN 等无日志备份），破坏前先确认有无备份
- **删除走回收站（防误删）**：删除**未跟踪文件**（测试数据/临时脚本/本地产物）时，优先移入回收站而非直接 `rm`/`Remove-Item`，给恢复留后路：
  - Windows/pwsh：`Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path,'OnlyErrorDialogs','SendToRecycleBin')`（文件）或 `DeleteDirectory(...,'SendToRecycleBin')`（目录）
  - Linux/WSL：装 `trash-cli` 用 `trash <路径>`（未装则删除前 `cp -r` 到 `/tmp/` 备份）
  - **git 托管文件**由版本历史兜底（`git rm` + commit 可恢复），无需走回收站；但删除前仍先 `git status` 确认范围
  - 例外：采集输出/日志等**已 gitignore 的批量产物**（output/logs）用 `tools/cleanup.sh` 统一清理（有确认环节），不逐文件回收站

## Windows 配套工具（tools/win/）约定

- 定位：笔记本/运维机侧 PowerShell 工具（直连找 BMC/配网/DHCP/远程电源/批量运维），不参与服务器采集，改 Linux 侧代码无需动这里
- **编码（必须遵守，否则中文乱码/解析错）**：
  - `.ps1` 用 UTF-8 **带 BOM**（PowerShell 5.1 无 BOM 会把中文当 ANSI 解析乱码）
  - `.bat` **必须纯 ASCII（注释/echo/title 全英文）**——cmd 按系统代码页解析 bat，UTF-8 中文注释字节会破坏 rem 行解析报 "xxx is not recognized"（v1.43.2 实测教训：即使 chcp 65001 也不可靠）；如确有中文需求，用 ps1 实现（ps1 有 BOM 支持中文）
  - 每个 .ps1 在 param 块后加 `[Console]::OutputEncoding = [System.Text.Encoding]::UTF8`（管道/重定向中文不乱码）
- 新增/修改 .ps1 后必须 PowerShell 语法校验：
  `powershell -NoProfile -Command "[System.Management.Automation.Language.Parser]::ParseFile('<path>',[ref]$null,[ref]$e) > $null; $e.Count"`（输出 0 = 无错误）
- **native 输出必须流式（v1.48.53 立规，输出时机回归教训）**：ps1 中调用 native 命令（ssh/scp/tar）**禁止 `$x = & $cmd` 形式先把输出整体捕获到变量再处理**——PowerShell 会**消费完 native 全部输出才赋值**，把"逐行实时"变成"命令结束才一次性显示"；远程采集场景表现为**长时间无输出 → 用户误判卡死**（v1.48.51 修 stderr 红字噪音时误引入，v1.48.53 修复）。需过滤/累积输出时**保持管道流式**：
  `& { $ErrorActionPreference = "Continue"; & $Action 2>&1 } | ForEach-Object { $out += "$_"; if ($_ -isnot [System.Management.Automation.ErrorRecord]) { $_ } } | Out-Host`
  **验证铁律**：改输出相关代码后必须验证**输出的时机**（逐行实时到达），不能只验"最终有没有输出"——v1.48.51 的 mock 只验了后者，漏掉了实时性回归，真机才暴露
- 交互式脚本尽量零依赖（纯 .NET/PowerShell 内置）；需要管理员权限的操作在脚本内自检并提示提升方式
- 每个工具提供同名 .bat 启动器（chcp 65001 + ExecutionPolicy Bypass + 管理员提升/参数透传）

## 新增模块流程

1. 创建 `modules/<NN>_<name>.sh`，定义 `run_<name>()` 函数
2. 加入 `hwscope.sh` 的 MODULES 注册表 + MODULE_SWITCH 开关
3. `conf/hwscope.conf` 加对应开关变量
4. 所有采集命令必须走 `run_and_log "cmd" "path.log"`（自动记录命令+退出码）；独立命令可用 `run_and_log_parallel N "cmd1" "log1" "cmd2" "log2" ...` 并行采集
5. 每个模块末尾调 `write_manifest "${dir}/manifest.txt" "key1" "file1" ...` 声明输出文件（report.sh 读 manifest 解耦）
6. 工具不存在用 `check_cmd` 检测后 `[SKIP]`，不中断
7. 版本号：主=输出不兼容，中=新模块/新功能，补=修复/文档
8. **采集命令必须实机验证（v1.48.62 立规——四处同源 bug 教训）**：新增或修改任何采集命令，必须在目标平台**实跑一次**，确认 ①输出非空且语义正确 ②退出码符合预期 ③子命令/参数形式正确；**禁止凭文档、记忆或"看起来对"确定命令写法**。工具版本差异（选项不存在、子命令顺序、子系统缺失）只有真机才暴露，而失败会被 `run_and_log` 静默成 `no match`（`[~]`），可长期无人察觉。教训：`dcgmi stats -v`（缺必需参数，stats 须带 `{pid|enable|jstart|...}`）、`mlxconfig query -d <dev>`（子命令须排在 `-d` 之后 → `mlxconfig -d <dev> q`）、`nvidia-smi nvswitch`（该驱动版本无此子命令）、`nvidia-smi nvlink --error_count`（正确选项为 `-e`）——**四处均从未成功采集过**，其中三处还配套写了报告端解析（永久空转）。配套检查：`timeout N cmd | grep ...` **只包住 cmd**，超时码会被管道末端的 grep 吞成 1（=no match），需 `timeout N bash -c "cmd | grep ..."` 才能让超时可见

**新增 test/ 测试脚本规范（v1.38.0）**：`test_init "<名称>"` 后必须紧跟一行
`bash "${SCRIPT_DIR}/test/test_server_info.sh" --append "$REPORT_LOG" --out "$REPORT_DIR" 2>/dev/null || true`
（保证测试日志自包含服务器身份——机器 ID/型号/CPU/内存/GPU/OS，参考厂商 FLD 日志做法）

## 设计约束（勿违反）

- 只读无害：采集命令不写硬件、不改配置；DCGM 仅 Level 1 纯获取，无 GPU 压测负载
- **采集数据完整性（禁止截断，v1.41.1 全量兜底原则）**：**全量采集是兜底，专项提取不冲突——每类数据必须有全量落盘，同时可保留指定获取某项信息的精准命令，两者并存，提取时按需从全量或专项取**。采集命令禁止 head/tail 行数截断（v1.25.5 踩坑：`head -80/100/200` 在 B300 高密度平台切断 PSU9/PCIe 链路信息，导致报告数据缺失且无法回溯）。**v1.41.1 全量整改**（用户明确要求"每个模块必须都有全量采集，否则后面信息不全都不知道怎么改进"）：dmesg 全量 `dmesg_full.log` + grep 专项并存（原仅 tail-200 专项）、systemctl status 全量（原 head-40）、storcli show event 全量（原 tail-100）、redfish API 响应全量（原 head-100）、每网卡 lspci -vv 全量 `nic_<dev>_pcie.log` + inventory 提取并存（原仅提取字段落盘）。报告端按需截取展示，不丢原始数据
- 模块零耦合：每模块可独立执行，不依赖其他模块；模块通过 `write_manifest` 声明输出文件，report.sh 读 manifest 解耦（不硬编码文件名）
- 不用 eval（已踩坑：awk 变量展开 bug，统一用 bash -c）
- **run_and_log 转义层数**：cmd 字符串经 bash -c 双层解析，awk 内 `$` 变量写 `\$`（单反斜杠），**禁止 `\\$`（双反斜杠）**——会在第一层被 bash 展开成位置参数，set -u 下直接崩溃（v1.5.1 真机踩坑）
- locale 切换仅进程内，不修改系统环境
- 输出目录按 SN 命名，多机隔离；WARN 计数进 summary.txt；**v1.45.6 覆盖语义**：重复采集默认覆盖 `output/<SN>/`（采集=当前状态快照，机器可换配件；历史数据每次采集自动归档 logs/），`--stamp` 加时间戳后缀保留多版本（换配件前后对比）

## 验证方式

- WSL 或真机运行 `sudo bash hwscope.sh`，检查 exit=0、日志生成
- 模块单独跑: `bash modules/04_gpu.sh /tmp/out`，对比日志完整性
- 平台检测验证: `bash hwscope.sh | grep Platform`，应为 xx_SXM/xx_PCIe/xx_none；SXM 四重检测（nvswitch CLI → lspci NVSwitch → nv-fabricmanager 进程 + NVLink 交叉验证）
- 变更后跑 `bash -n` 全量语法校验
- **WSL 真机测试**：`wsl -d Ubuntu` 同步项目到 `/opt/hwscope` 后 `bash hwscope.sh`（本机 StarMachine，RTX 5070，lspci/BMC 缺失属 WSL 预期）
- **HGX mock 模拟**：桌面数据 mock 命令（nvidia-smi/lspci/dmidecode 等）放 `/tmp/hwscope_mock/bin` 前置 PATH，可复现 HGX 场景（8×B200/B300、SXM 识别、24/32 槽内存）

## 常见陷阱

- **`date +%s` 算耗时遇上时钟跳变会得出荒唐值（实测记录，暂不修）**：某样本报告显示「采集耗时 1456072s」（=16.85 天），根因是**采集进行中有人在 SSH 上手工改了系统时间**（该机时间不对，属现场操作）——墙钟从 09-22 跳到 10-09，于是 `mlxconfig` 的耗时报成 1456009s、总时长报成 16.85 天，**实际采集只有几分钟**。识别标志：**同一轮采集内命令的时间戳相差多天**（实测 `mlx5_0~6` 记 `09-22 19:03:11`、`mlx5_9` 记 `10-09 15:30:00`）——同一轮里时间戳跨天只可能是时钟被改。触发概率低（需人为在采集中改时间），**暂不修**；真要根治就把耗时统计从墙钟换成单调钟（`/proc/uptime` 首字段，改时间不影响）。**注意与「`07_network.sh` 缺 timeout 导致命令挂起」是两回事**（后者会让总时长同样异常，但根因与修法都不同），勿混淆。
- **CRLF**: 从 Windows 拷贝后所有 .sh 会带 \r，bash 报 $'\r' 错误 → 先跑 fixcrlf.sh
- **grep exit=1** = 无匹配，不是错误（终端显示 [~]，不记 WARN）——**但仅当该命令里真的调用了 grep**；命令自身以 exit=1 失败时算 WARN（v1.52.3 收紧，见下方条目）
- **locale**: 非 UTF-8 环境脚本自动尝试切换，日志头记录实际编码
- 并行模式模块输出走临时文件，完成后按注册表顺序拼接，勿直接写共享日志
- **模块头部注释编号必须与文件名一致**（07/08 曾漏修导致注释错位）
- **WSL 环境**：无 lspci → pcie 模块 SKIP 落盘 `00_skip_lspci.log`；虚拟盘不支持 SMART → storage 自动跳过，避免误报 WARN
- **WSL sudo 重置 PATH**：`sudo bash hwscope.sh` 会因 secure_path 不含 `/usr/lib/wsl/lib` 而检测不到 nvidia-smi → GPU 误判 0；common.sh 已内置 `/usr/lib/wsl/lib` 路径兜底，改 GPU 检测逻辑勿移除
- **函数内 herestring 空读（MSYS bash quirk）**：`gen_json/gen_md/gen_txt` 等函数内 `while read ... done <<< "$VAR"` 在 MSYS/Git-Bash 下会空读（循环体不执行、明细数组全空）；统一用 `done < <(printf '%s\n' "$VAR")` 进程替换替代 herestring（v1.28.17 已全部替换，勿改回）
- **命令替换剥尾换行**：`VAR=$(cmd)` 会剥离输出末尾换行，直接 `while read ... <<< "$VAR"`/`printf '%s' "$VAR"` 会导致最后一行 read 返回非零、循环体不执行（丢最后一条明细）；进程替换必须用 `printf '%s\n'` 补尾换行
- **启发式型号表未命中必须回退从严，禁止按数字段猜代际（v1.56.6 立规，代码审查中-1）**：
  `cpu_mem_limit()` 原先把 `空格+6xxx` 一律当 Sapphire Rapids（4800），但 Emerald Rapids 的
  Gold 65xx 也是 6xxx —— Intel ARK 上 Gold 6526Y 是 **DDR5-5200**，被低估 400 MT/s 后，
  「DIMM 5600 只跑 5200」的机器会被判成「已到 CPU 上限，属正常」，**把真降速洗白（漏报方向）**。
  规则：① 型号族必须能区分代际才写进表（65xx=5200 / 6[0-4]xx=4800 / 8[5-9]xx=5600 / 8[0-4]xx=4800 /
  6xxxP=6400 / 6xxxE=5600）；② **未命中一律返回空**，让调用方回退到旧判据（按额定比、判 WARN），
  宁可多报也不猜；③ 注释里写明"只收能确认的族"，与实际实现一致。
- **SMBIOS Type 9 不完整时不能据「无槽位声明」判板载（v1.56.6 立规，代码审查中-2）**：
  板载低速位判定的前提是槽位表完整。白牌/ODM 机 Type 9 常只声明部分槽位，真插槽卡会因"无声明"
  被归进板载、从 `PCIE_SLOW_COUNT` 剔除（**漏报方向**，最危险）。规则：**声明槽位 < 2 条 → 视为不可靠，
  不启用板载判定**（清空 `PCIE_SLOT_BUSES`，回退为按插槽卡从严判）；报告端「板载低速位」说明附前提，
  提醒白牌机人工复核。实测：把 25 条槽位截成 1 条后，同一台 Dell 由「降速 0 + 板载 1」变为「降速 1」。
- **帮助与启动横幅默认英文，中文可选（v1.57.0 立规，防终端乱码）**：Windows cmd/PowerShell 默认代码页、
  `LC_ALL=C`、部分跳板机审计终端都不是 UTF-8，中文帮助会显示成乱码，而帮助是使用者的第一手信息。
  规则：① 面向用户的**帮助与横幅默认英文**（纯 ASCII），中文用 **`-h zh`**（推荐，等价 `--help zh` / `--help=zh`），整轮切换用 `--lang zh` 或 `HWSCOPE_LANG=zh`；
  ② 语言判定与设置收敛到 `lib/common.sh` 的 `hw_lang()` / `hw_set_lang()` / `hw_t "中文" "English"`，禁止各脚本自写一份（不 source common.sh 的脚本如 `tools/remote_collect.sh` 需自带最小兜底）；
  ③ 走 `show_script_help` 的脚本，英文块写在头注释里并以 `#EN: ` 前缀标注（默认英文模式只打印该块，
  未标注的脚本自动回退中文，保证 `--help` 不空白）；有自有 `usage()` 的脚本（`tools/remote_collect.sh`）在函数开头按 `hw_lang` 分支；
  ④ **采集过程的运行日志语言不在该开关范围内**——模块内提示仍是中文，改动它们属大范围重构，需单独立项。
- **无 BMC 平台不能被「带外地址补录」打断（v1.56.5 立规）**：BMC 自动探测的交互补录分支原先只判
  `[ -r /dev/tty ]`，于是**没有 BMC 的机器**（甚至 `ipmitool` 未装）也会弹一次「请手输带外 BMC IP」，
  20 秒超时才跳过——用户会以为"必须有 BMC 才能用"。规则：判据用**硬件存在性**（`/dev/ipmi*` 或
  `/sys/class/ipmi` 非空）而不是 tty；没有就不问，只打一行 `[INFO] 未检测到本机 BMC 硬件…跳过带外，只采带内`。
  **注意区分两种情形**：有 BMC 但 KCS 无响应（`ipmitool mc info` 失败）**仍应询问**，因为用户可能知道带外 IP。
  另：无 BMC 的机器采集照常进行，BMC/IPMI 相关验收项按「平台固有 N/A」处理、不计入数据不足——
  「没有 BMC 就用不了」是误解，核心采集（主板/CPU/内存/GPU/存储/网络/风扇/电源）全都不依赖 BMC。
- **Windows 远程采集禁止把项目包从 ssh stdin 灌入（v1.67.4 立规，真挂死）**：`tar czf - | ssh host 'tar xzf -'`
  这种"一条连接塞包"在小包（<1 MB）上能用，包一变大就挂死 —— **实测 24 MB 包**：界面停在提示行不动，
  远端 `tar xzf -` 空转数分钟、目标目录始终为空，本机残留多个 `ssh.exe`（每次重试各一个），
  即 stdin 与 stderr 管道互等（OpenSSH for Windows 特有；Linux 版同写法没这问题）。**规则**：
  ① Windows 侧一律 `scp 推送 → ssh 执行 → scp 回拉`，密码只输一次靠 `SSH_ASKPASS`，与"几条连接"无关；
  ② **改动推送包内容（如把 `tools/bin/nvflash` 加回去）＝改了数据量，必须在该平台上实跑一次全链路**，
  不能只看打包成功、`bash -n`/ParseFile 通过；
  ③ 判断"输出被吞"还是"真挂死"的取证顺序：本机 `tasklist | grep ssh.exe` 是否有残留 + 远端
  `ps -eo pid,etime,cmd | grep hwscope_remote` 与目标目录是否为空 —— 目录空+进程在转＝没推上去，不是排版问题。

- **Windows 自带的是 bsdtar，不认 GNU tar 的选项（v1.56.4 立规，真实事故）**：`tools/win/*.ps1` 里本地打包走
  `tar.exe`（`C:\Windows\System32\tar.exe`，libarchive/bsdtar），**不支持** `--warning=no-timestamp` 这类
  GNU 扩展——加了会打印 `Option --warning=no-timestamp is not supported` + usage 并直接让打包失败
  （实测：`[ERROR] 本地打包失败`，一个字节都没推上去）。**规则**：① 本地（Windows）侧的 tar 只用
  `czf -C --exclude .` 这套两边都认的参数；② 需要 GNU 专有选项（`--warning`、`--transform` 等）只能写在
  **远端 Linux 命令**里；③ 改 `tools/win/` 的 native 调用必须在本机用 `C:\Windows\System32\tar.exe`
  实跑一遍（退出码 + 产物大小 + stderr），别只跑 PowerShell 语法校验——语法校验查不出"参数不被支持"。
- **`set -u` 下的新分支必须实跑一次，变量名写错就是「整机采集中断」（v1.56.2 立规，真机事故）**：
  `hwscope.sh` 顶部是 `set -uo pipefail`，任何 `$未定义变量` 都会立刻 exit 1 导致采集中断——实测
  BMC 地址自动探测里写了 `${BMC_AUTO_CH}` / `${BMC_AUTO_IP}`（真名是 `BMC_AUTO_CHANNEL` / `BMC_IP`），
  只有「通道 1 无有效地址、后续通道命中」这一分支才会走到，而该分支改完当天从未跑过 → 远程采集
  直接失败。**规则**：① 新增/修改带变量的分支，**构造证据把这条分支跑通一次**（如用假 `ipmitool`
  让 ch1=0.0.0.0、ch8=真实 IP，`PATH=mock:$PATH bash hwscope.sh --modules os` 验退出码）；
  ② 提交前用 `grep -o '\${[A-Z_]*}'` 对照赋值处粗筛「用了没定义」的大写变量（多赋值同行的要人工确认）；
  ③ 失败信息若被 `tar` 的 `time stamp ... in the future` 刷屏顶掉，先滤噪音再挑关键字行（见 `tools/win/remote_collect.ps1`）。
- **CPU「频率策略被限频」不能只看 `scaling_max_freq < cpuinfo_max_freq`（v1.56.1 立规，AMD 误报）**：
  AMD EPYC 走 `acpi-cpufreq` 时，`scaling_max_freq` 取的是 ACPI `_PSS` **最高档 = 基频**，睿频由
  CPB/CPPC 在 P-state 表之外实现——所以「policy 上限 < cpuinfo 上限」在 AMD 上是**常态，不是限频**。
  实测 EPYC 7763（2450 vs 3530，boost 启用）被报「⚠️ 被限制」，而同批 EPYC 9575F（3300 vs 3300）
  报「未被限制」，两台同驱动同 governor，仅因内核是否把睿频值折进 `cpuinfo_max_freq` 就一台报一台不报。
  **规则**：① boost **明确关闭**（`cpufreq/boost=0` / `cpb_boost=0` / `no_turbo=1`）→ 判限频（真限制）；
  ② 驱动为 `acpi-cpufreq` 且 boost 未关闭 → **只陈述数值**（上限=基频/_PSS 最高档、硬件睿频、boost 状态），
  不判限频，并提示压测时用 `turbostat`/`cpupower monitor` 看实测频率；③ 其他驱动（`intel_pstate` 等）
  保留原比较。**采集端** `02_cpu.sh` 的 `cpufreq_policy.log` 必须补采 `boost`/`cpb_boost`/`no_turbo`/
  `energy_performance_preference`（一层依据），末尾加 `; true` 保证「三个文件都不存在」时退出码仍为 0
  （否则每次采集都记 exit=1 的 WARN）。
- **内存「降速」要先问是不是 CPU 上限，PCIe「降速」要先问有没有槽位（v1.56.0 立规，7 台 Dell 误报）**：
  两个最容易误报的判据，共同点是**拿部件的额定值当基准，而平台根本没那个能力**。
  **① 内存速率**：基准必须是 `min(DIMM 额定, CPU 内存控制器上限)`——实测 Dell XE9680 + Xeon Platinum 8580
  （官方 DDR5-5600）插 6400 条跑 5600，旧判据按 DIMM 额定比 → 7 台同型号机全部误报「建议核查 BIOS」，
  而 BIOS 根本调不上去。CPU 上限表在 `report/lib/report_common.sh` 的 `cpu_mem_limit()`（只收已确认型号，
  未命中回退旧行为，禁止臆测）。
  **② PCIe 降速**：判据 = **该 bus 在 SMBIOS Type 9 里有没有槽位声明**——有声明才是插槽卡（降级要报）；
  无声明是板载设备（BOSS/内置 NVMe、板载 LOM、板载 BMC/控制器），宽度由**主板走线**决定，
  单列「板载低速位」不计异常。实测同批 7 台 XE9680 全部因 `01:00.0`(Marvell 88NR2241 BOSS) x8→x4、
  `02:00.x`(BCM5720 千兆 LOM) x2→x1 报 WARN，而这几条 bus 在 SMBIOS 里都没有槽位。
  **③ 配套修掉的真 bug**：`devbus` 原来用 `sub(/^[0-9a-f]+:/,"")` 无条件剥第一段，对 2 段式 BDF
  （`01:00.0`）会把 **bus 本身**删掉（只剩 `.0`）→ 上游能力表 `UPM` 与槽位表全部查不到，
  "上游端口天花板"逻辑（v1.51.8）对这类日志**完全没生效**。改按段数取：3 段取第 2 段、2 段取第 1 段。
- **「厂商填了值」也不等于「值有意义」——占位 SN 必须过滤（v1.67.6 立规，客户展示事故）**：
  **实测 Gigabyte B200**：Redfish 的模组底板（`HGX_Chassis_0`，ChassisType=Zone）SN 与 P/N 都是
  **25 个 `0`**，IPMI FRU01 的 Board/Chassis/Product 三个 Serial 都是 `01234567890123456789AB`——
  原样渲染进「硬件概览」后，客户看到的序列号就是一串 0。判据（三处实现同口径）：
  全 0 / 连号 `0123456789…` / 全同一字符(≥6 位) / `Not Specified` / `To Be Filled …` / `Default string`
  → 判「未填充」，**不写进客户向表格**，只在明细表里标「未填充」并附注。
  **配套两条**：① 同一部件的多条 Redfish Chassis 记录不一定同 SN——实测 B300 的 8 个
  `HGX_ConnectX_0..7`、B200 的 2 个 `HGX_NVSwitch_0/1` **BMC 填的是同一个整卡 SN**，
  按 SN 去重会把多端口并成 1 行（丢数据），去重只能针对「同一模块被列两遍」的 GPU
  （`HGX_GPU_0..7` 与 `HGX_GPU_SXM_1..8`）；② 底板/HMC 的序列号**两条来源都要查**：
  ASUS 平台的 HMC 在 IPMI FRU（`HMC_FRU`），Gigabyte 平台只在 Redfish（`HGX_BMC_0`），
  老平台（DGX A100）反过来——底板在 FRU（`GB_FRU`）、没有 Chassis 明细。
- **「字段存在」不等于「内容有效」——FRU 未编程 EEPROM 会把乱码灌进报告（v1.67.3 立规，真事故）**：
  实测 B300 的 `GPU_MB_FRU`（ID 193）是**未编程 EEPROM**，`ipmitool fru` 把每个字节输出成 `0xFF`；
  报告端原判据「段内出现任意 `字段: 值` 行即算可读」→ 把 0xFF 填充当有效值渲染，`hwscope_report.md`
  因此含**非法 UTF-8 字节**（`grep` 判成 binary、HTML 乱码），而该段里 `Chassis Type` 是正常 ASCII，
  于是同一台机同时出现「FRU 完整性：全部可读」与「FRU 设备：1 个异常」两行**互相矛盾**。
  **规则**：① 判「可读」要校验值本身（出现 `0xFF`/`0xFE` 填充或 `U+FFFD` 即 `内容无效`），
  **不要放宽到"所有高位字节"**——OEM 的 Product Name 可能写中文（合法 UTF-8），放宽会误判；
  ② 同一判据若有**多处实现**（本例：`fru_devices.awk` / `fru_table.awk` / 40 段内联统计），必须逐处同步并各自验证；
  ③ awk 做字节判据时调用处加 `LC_ALL=C`；④ 无效值**不渲染进正文**（宁缺勿烂），摘要行如实计数。
- **判 PCIe 降速：先看 `LnkCap` 还是 `LnkSta`，再用内核的 `limited by … link at <BDF>` 定位瓶颈端（v1.55.2 立规）**：
  `LnkSta` 低于 `LnkCap` 才是**真降速**；两者相等（如 ConnectX-7 多 function 卡各 `16GT/s x2`）是**该设备能力本身如此**，
  不算问题——报告端按 `cap==sta` 判满速是对的，别为了让数字"好看"把这类算成降级。
  真正的定位手段是内核 dmesg 里这一行：
  `pci 0000:ee:00.0: 252.056 Gb/s available PCIe bandwidth, limited by 32.0 GT/s PCIe x8 link at 0000:ec:01.0
  (capable of 504.112 Gb/s with 32.0 GT/s PCIe x16 link)` —— **`at <BDF>` 就是瓶颈所在的上游端口**（多为
  PEX 交换机的下行端口），据此可直接把"卡 / 槽 / riser / switch 端口"四者分开：两侧能力都 x16、实际 x8 且
  无 AER 记录 → 优先查物理连接（未插到底、金手指脏、riser 只有 x8 走线），而不是先怀疑卡坏。
  **影响评估要算带宽**：Gen5 x8 = 252 GB/s，400G IB 只需 ~50 GB/s，故对 IB 与 GPUDirect RDMA 吞吐无实际影响，
  属"交付前应查清但不阻断交付"的项。
- **XID 必须按码分档，Fabric 类事件不判警告（v1.55.1 立规，验收结论误判事故）**：XID 149 =
  `NETIR_MFDE_EVENT`，是 **NVSwitch/NVLink Fabric 管理事件**（Nonfatal），不涉及卡与显存——实测
  一台 8×A100 测试项全过、该事件记录 56 条，报告却按 WARN 计，整机结论从「合格」被拉成「有条件通过」。
  **规则**：① 硬件类（48 双bit ECC / 62 页退役 / 63 行重映射 / 74 NVLink 错 / 79 掉总线 / 13·31 非法访问）
  → WARN 或 FAIL，计入结论；② Fabric 与已纠正类（149 / 119 / 120 / 94 / 95 / 38）→ 新增状态
  **「提示」(ℹ️)**，**列出但不计入 WARN**，结论仍可为「合格」；③ 未知码 → 保守按 WARN（不错放）。
  实现：`report/lib/report_common.sh` 的 `xid_level()`；验收端 `add_item … INFO`，渲染端 ℹ️/⚠️ 图标自动切换。
- **HTML 状态着色只认「单元格开头」的状态词，且首列（标签）不着色（v1.54.51 立规，客户展示事故）**：
  `md2html.awk` 的 `cell_class()` 原先对单元格**全文**搜 `FAIL|不合格|❌`——验收清单新增的「判定规则」行
  正文就是「有『失败』判不合格；…否则合格」，于是**一条规则说明被渲染成红色 FAIL**，客户会以为该项不通过；
  「N/A 说明」这个**行标签**也被当成状态值染灰。规则：① 状态词必须锚定在单元格开头（`^(FAIL|❌|不合格)` 等）；
  ② **首列是标签，一律不参与状态着色**；③ 新增含状态词字样的说明文案时，先确认它不会被当成状态。
- **状态着色/标签类改动要拿「有 WARN/FAIL 的样本」验证**（本机多数样本全 PASS，只看一份会以为"改好了"）：
  实测漏验的正是这种——干净样本上改前改后都是 0 个 warn 单元，看不出差异。
- **模块内的 `[INFO]` 必须受 `--quiet` 约束，且不复述实现细节（v1.54.49 立规）**：实测 `--quiet`
  下仍会刷出「DCMI 功耗读数复用 psu/ipmi_dcmi_power.log（复用同一采样值…）」这类内部提示——静默语义
  被破坏；且该句"复用"重复出现两次，属自述实现。规则：① 模块内任何面向使用者的提示都要 `[ "${QUIET:-0}" -eq 1 ] || echo …`；
  ② 提示只讲**结论/口径**（"DCMI 读数取自 psu/…（与 PSU 共用同一次采样）"），不复述"为避免两个瞬时值不一致"
  这类实现缘由（缘由写进源码注释即可）。
- **验收清单「验收信息」按「形态 / 范围 / N-A / 规则」分四行，不许塞一行（v1.54.47 立规）**：
  原实现把「形态标签 + 形态判定依据 + 固有 N/A 计数 + 判定项数」压在一行里，三层括号嵌套，
  且"判定依据不足"落在"验收口径"行——客户第一眼会怀疑验收结论是否可靠；同时**只报了固有 N/A、
  没报待启用/待配置 N/A**（表尾又列着后者），读起来像两套账。规则：① 平台形态（依据不足时在
  行尾附「依据 X；缺失项」）；② 验收范围（判定项数 + 含条件项）；③ N/A 说明（**两类 N/A 一并给出**）；
  ④ 判定规则（失败→不合格 / 警告→有条件通过 / 无数据≥4→数据不足 / 否则合格）。
- **采集端「跳过」文案必须按平台形态分流，并让汇总表说真话（v1.54.45 立规）**：旧实现一句话
  「无 GPU（无 3D controller/加速卡设备）」覆盖四种完全不同的情形——SXM/OAM 模组机未装/未上电/采集过早
  是「未识别到」（state=unknown），PCIe 机型槽上无卡要提示复核插装（unknown），GPU 机头是「本机不含 GPU」
  （absent），传统服务器/虚拟机才真的是「无加速卡」（absent）。**规则**：① `PLATFORM` 由父进程
  `export`（此前未导出，模块里恒为空）；② 04_gpu 按 `*_SXM/_OAM/_PCIe/_head/_none` 分流文案，并写
  `gpu/gpu_module_state.txt`（`state=` / `reason=`）供报告端优先读取；③ 模块整模块跳过一律走 `module_skip`，
  父进程据 `.${id}_skip` 在汇总表显示 `SKIP`——旧实现只按 WARN 数判定，模块被跳却显示 `OK`（实测机头
  04/05/14 三项全错）；④ 阈值文案与判据数字必须一致（曾同时出现「不足 3 分钟」「≥2 分钟」，而代码是 180 秒）。
- **`ethtool -m` 失败要按内容区分「不支持」与「真故障」（v1.54.45 立规）**：Intel X710（`i40e`）与
  Broadcom（`bnxt_en`）不支持读取模块 EEPROM，`ethtool -m` 必然 exit=1。旧实现 `2>/dev/null` 把原因丢掉，
  只剩「空日志 + exit=1」，只能一律记 WARN（实测同一批机器里 07_network 时 WARN 时 OK，同型号不一致）。
  **规则**：采集端用 `2>&1` 保留 stderr，`_rc_content_known_benign` 里按固定文案豁免为良性——
  「同时含 EEPROM 与 not supported」或「`netlink error: Input/output error`」（后者实测于 8×A100 的
  ixgbe 板载口：铜缆/背板形态无模块 EEPROM）；空输出/超时**不**豁免（避免放过真故障）。
- **`nvidia-smi -p 1` 可清 aggregate ECC 计数（v1.54.44 记录）**：实测 B200 + 驱动 580.65.06 上 `nvidia-smi -i <id> -p 1`（`reset-ecc-errors=AGGREGATE`）**确实生效**，把累计可纠正错误清成 0；此前「Ampere+ 数据中心卡不支持清 aggregate」的说法是错的。**清零属常规交付动作**（交付前把历史计数归零、报告呈现干净基线），项目不做限制，报告端也不检测它。两条注意：① 清零后 `aggregate=0` **不能推断**「这颗卡一直没出过错」——追溯历史以归档旧报告（`logs/report/<SN>-<TS>-report.tar.gz`）或厂商 FT 记录为准；② 判定「当前是否健康」仍只看 `volatile`。
- **形态判定必须先看「模组形态/多卡」强信号，缺工具时只降级结论、不改事实（v1.54.41 立规）**：实测 Supermicro B200 SXM6×8 整机被 `classify_machine` 判成「工作站（服务器版）」——两个诱因叠加：① BIOS 把 SMBIOS Chassis Type 填成 `Other`（非 Rack Mount）；② 该机未装 `ipmitool` → 无任何 BMC 数据。chassis/BMC 两个信号同时不可用后，旧逻辑落到「ECC=1 → 工作站」那条。**规则**：`PLATFORM` 后缀为 `_SXM`/`_OAM` 或加速卡 ≥4 张时，直接判 GPU 服务器，**先于** chassis/BMC 判定，不因采集环境缺工具而降级；证据不足时内部仍计算 `MACHINE_CLASS_NOTE` 供排障，但**不在报告「设备形态」行、验收「平台形态」行及「机箱类型」括号里展示推断/依据说明**（v1.68.40 用户口径：这些推断不用显示）——**不许把「证据不足」当结论交付，也不许因缺工具把服务器说成工作站**。
- **`mlxlink -d mlx5_X` 失败先按 BDF 回退，再判「工具限制」（v1.54.39 立规）**：实测 B200/B300/Dell 三台不同厂商机器上失败恒为 `mlx5_5`/`mlx5_6`，`mlxlink` 与 `-m` 同时失败（`-E- ... ME_ICMD_BAD_PARAM`），同机其余 10 个 CA 正常 —— 跨厂商同名失败 = **工具侧别名解析不到设备**，不是某台机缺模块。规则：`07_network.sh` 遇到失败先用 `/sys/class/infiniband/<ca>/device` 取 BDF，查 `mst status -v` 得 `/dev/mst/<dev>` 重试一次，成功则覆盖原日志；仍失败汇总进 `network/mlxlink_failures.log`（报告正文不展示，JSON `network.cable_module` 留计数）。**别再把「读不到模块」当告警**——验收环境通常不插模块与线缆。
- **报告解析**：report.sh 通过 manifest 解耦文件名（模块声明输出，report 读 manifest），但 grep/awk 提取仍依赖工具输出格式（如新版 nvidia-smi 的 `[Deprecated]` 提示、dmidecode 字段顺序），改解析逻辑必回归
- **perftest 模式判定**：`ib_write_bw/ib_read_bw` **无地址参数 = server 模式，带地址 = client 模式**；`-S` 是 `--sl`（服务等级）不是 server 标志——server 端勿加 `-S`（v1.33.4 教训：第三方工具参数建议必须查 man/help 核验后再采纳）
- **awk 数值守卫须先 trim**：nvidia-smi CSV 值带前导空格（` 700.00 W`），`^[0-9.]+$` 守卫会全拒 → 功耗/温度全 N/A；须先 `gsub(/^ +| +$/, "", v)` 再校验（v1.33.5 回归修复）
- **Mellanox 网卡勿用 ethtool -m 读光模块（v1.48.84 立规）**：mlx5_core 驱动的网卡执行 `ethtool -m` 会在部分固件/驱动组合下触发**内核报错刷屏**（`mlx5_cmd_out_err` / `QUERY_MCIA_REG status 0x3` / `mlx5_query_module_eeprom_by_page failed:0xffffffff`），后果不只是屏幕刷屏——这些是 **printk（内核日志）**，`2>/dev/null` **挡不住**，会一并污染 `dmesg_full.log`（实测 47 行噪音）与报告 dmesg 段落。**规则**：`07_network.sh` 对 `/sys/class/net/<dev>/device/driver` 为 `mlx5_core` 的口**跳过 `ethtool -m`**——光模块信息已由 `mlxlink -d <dev> -m` 采集，不丢数据；非 mlx5 网卡（ixgbe/rndis 等，只有 ethtool 能读光模块）照旧保留。**判断驱动必须读 sysfs 而非 `ethtool -i` 的输出格式**（后者各驱动不一致）。
- **smartctl Transport protocol 值判断**：SATA 盘输出也有 `Transport protocol: SATA` 行，判 SAS 必须匹配值（`Transport protocol:.*SAS`）而非仅匹配行名（v1.33.4 修正）
- **ps1/bat 编辑陷阱（v1.43.1 教训，真机测试暴露）**：write/edit 工具重写会**剥掉 .ps1 的 UTF-8 BOM**（PowerShell 5.1 按 ANSI 读中文乱码致语法解析崩）且把 .bat 写成 **LF 行尾**（cmd 解析含中文的 LF 批处理崩溃）；改完必须：① ps1 补 BOM（`[System.Text.UTF8Encoding]::new($true)` 重写）② 用 **`powershell`（5.1）** 而非 pwsh7 做 ParseFile 校验（pwsh7 默认 UTF-8 查不出 BOM 问题）③ bat 转 CRLF（`-replace "`n","`r`n"`）；仓库侧 git autocrlf 提交时 .bat 归一为 LF、.ps1 保留 BOM 字节

- **GPU 枚举按 PCI class，不按厂商名（v1.52.3 立规）**：`lspci -D | grep 'NVIDIA'` 把「厂商串」当判据，而厂商串随型号/驱动变化（ConnectX 在 lspci 里写作 `Mellanox Technologies`，但收购后的新型号可能改成 NVIDIA），且它靠 `grep -v NVSwitch` 挡交换芯片——那只对名字里**真含 NVSwitch** 的型号有效。判据改为 **class**：GPU 是 `0302`（3D controller，HGX 模组与多数 AI 卡）或 `0300`（VGA，桌面卡）；**`0300` 必须排除 BMC 显卡**（`ASPEED|Matrox|Graphics Family`）——服务器主板标配的 BMC 显卡也是 0300，不排除就会多算一块 GPU。现网样本上两种写法结果一致（验证时别被「没差异」骗到，要构造厂商串为 NVIDIA 的网卡才能暴露）。
- **`exit=1` 只在命令里真调了 grep 时才算「无匹配」（v1.52.3 立规）**：`run_and_log` 原先把 exit=1 一律豁免，于是**命令自身失败**（smartctl/ipmitool 等返回 1）被渲染成 `[~]`（no match），既不计 WARN 也不进 summary.txt——故障被静默。判据改为看命令文本是否含 grep 调用；并行路径把「该退出码是否豁免」一并落盘，保证父子进程口径一致。
- **BusyBox 的 `date +%s%N` 不报错，直接输出带字面 N 的串（v1.52.3 立规）**：`date +%s%N 2>/dev/null || date +%s` 这种兜底**不会触发**（命令是成功返回的），拿到的是 `1695432000N`；后续按长度判「纳秒」分支 → awk 拿到带字母的值 → 耗时变成与真实值无关的数字。**规则**：取值后必须校验纯数字（`case "$v" in ''|*[!0-9]*) 退回整秒 ;; esac`）。
- **`timeout` 只对直接子进程发信号，杀不到孙进程（v1.52.3 立规）**：`timeout N bash -c "$cmd"` 里被杀的只是 bash，`$cmd` 派生的进程（如 ipmitool）会变成孤儿继续占着设备/连接，多模块并发时累积。**做法**：① 加 `-k` 让卡住的子进程再吃一刀 SIGKILL；② 用 `setsid` 让 bash 与其派生进程同属新会话，便于整组回收（`setsid` 缺失时退回原行为，功能不受影响）。
- **串行与并行两条执行分支的输出必须同步（v1.52.3 立规）**：`hwscope.sh` 的两个分支各写一遍汇总逻辑——并行分支有「按模块序号」汇总表，串行分支**只收集不打印**，`--serial` 下永远看不到汇总；且 `SUMMARY_TABLE` 在串行侧从未初始化，`set -u` 下直接 unbound 崩溃。**改任一分支的输出/统计逻辑时，必须同时检查另一分支**（改完用 `bash hwscope.sh --serial --modules os` 在隔离副本上实跑验证最省事）。
- **manifest 必须与实际产出对齐（v1.52.4 立规）**：`write_manifest` 只写 `key=path`、**不校验文件是否存在**，注册一个常态不产出的文件不会有任何报错；报告端 `load_manifest` 有默认名兜底，问题会被长期掩盖。**实例**：AMD 适配器注册的 `gpu_amd_pci_only.log` 只在「有卡但无 ROCm 工具」分支生成，而那条分支在写 manifest **之前**就 `return` 了，任何路径下都指不到真实文件；同时 6 个常态落盘的全量日志却漏注册。**规矩**：新增/改动采集命令时同步核对 manifest 两侧（声明→产出、产出→声明）。
- **sas3ircu/sas2ircu 的控制器计数别用行首锚定（v1.52.3 立规）**：`sas3ircu list` 的表头是「   Index  Adapter Type ...」、数据行是「   0   SAS3008 ...」——**都带前导空格**，`^Index` / `^[0-9]+\.` 一个都匹配不上，计数恒为 0、per-HBA 明细静默全丢。判据用「行首（可带空白）+ 索引数字 + 空白 + 型号字母」。
- **改「判定/渲染/豁免」逻辑前，先 `grep -n` 列出该判据的**全部**调用点，逐个确认并逐路径验证（v1.52.22 立规 —— 同一模式已踩两次，且两次都是 Agent 自己犯的）**：同一判据在代码里往往有**多条路径**，「改一处漏一处」是本项目最反复的失误。
  - **实例 1（v1.52.17）**：PSU FRU 友好渲染有两条路径（`Handle` 分支 + 文件尾「最后一条记录」分支）。只改了前者 —— 而 `v1.48.94` 的注释里**明明写着「注意两条代码路径都要改」**。症状：同一台机上 PSU1 已友好渲染、PSU2 仍在堆叠 `To Be Filled By O.E.M.`（PSU2 恰是最后一条 Type 39 记录）。
  - **实例 2（v1.52.21 → v1.52.22）**：给 `run_and_log` 加「内容级豁免」（3 处：WARN 计数 + 静默显示 + 非静默显示），**漏了 `run_and_log_parallel` 里重算 WARN 的两处**（串行降级分支 + 并行子 shell 的 `b_${idx}`）。后果更隐蔽：`run_and_log` 内部计数在**子 shell 中不回流**，父进程按 `b_${idx}` 重新计数 —— 于是该豁免对**并行执行的命令完全无效**，而它的目标场景 `mlxconfig` 恰恰走并行路径，**等于白改**。四路径实测才暴露。
  - **硬动作**：① 改之前 `grep -n "<判据函数名/变量名>" <文件>`，把全部出现位置列出来逐个判断；② 改完**用真实或构造样本验证每一条路径**（不能只看 diff、不能只测一条）；③ 见到「同一判据在某条路径生效、另一条绕过」即为 bug，不存在「部分生效」这种可接受状态。
  - **配套检查**：凡改动涉及 `lib/common.sh`（被所有模块 source 的公共层），必须同时检查**串行・并行・降级**三条执行路径的等价性 —— 它们的判据分散在不同位置，且并行路径的判定发生在**父进程**（子 shell 的计数不回流）。
  - **第三次踩坑（v1.52.25，外部审查发现）→ 规则表述据此扩展**：PSU 容量注明的后处理守卫写成 `NF>=5`，而 **FRU 路径产出的行只有 4 列**（`PSU#|型号|PN|SN`，只有 Pin 功耗传感器或 Type 39 匹配才 pad 到 5/6 列）—— 漏的这次**不是「调用点」而是「输入形态」**。**扩展后的规则**：改判据前除 grep 全部调用点外，还要**枚举该判据处理的输入的每一种形态**（行/列数、字段可选性、空值表示法），并为**每种形态**构造用例验证。**推论**：验证脚本"无输出"时，先怀疑**被测代码报错**，而不是 grep 模式不对 —— 本次首版即因下文的反引号问题导致输出全空，我误判为 grep 转义问题、白查了两轮。
  - **单引号包裹的 awk/脚本片段里不得出现单引号（v1.52.25，实跑才暴露）**：`awk 'BEGIN{...} { ... IFS='|' ... }'` 这种写法中，**注释或字符串里的单引号会提前闭合整个程序**，后续文本被当 shell 代码执行（实测报 `line 769:  read` 兼容。`，并把 `$( )` 的结果整个赋成空 → 报告该段显示"无数据"，看着像采集问题）。**`bash -n` 查不出来**（bash 层的引号是配对的），**只有实跑才暴露**。写 awk 注释时用「竖线」「竖线分隔」等表述代替带引号的 shell 写法。
- **命令替换里的「内层 `case … esac ;;`」在 bash 5.1 上会解析失败（v1.54.14 立规，真机实测）**：`$( … | while … done )` 内若出现 `case … in …) continue ;; esac ;;` 这种「内层 case 再跟一个 `;;`」的写法，**bash 5.1.16（Ubuntu 22.04 / DGX A100 上的 bash）报 `syntax error near unexpected token ';;'`，而 bash 5.2（开发机 WSL）解析正常** —— 于是整份被 source 的段文件（实测 `report/sections/80_fw_power_bmc_verify.sh`）**静默整段失效**：固件合规 / 能耗台账 / BMC 一致性校验 / 压测归档四段在这类机器生成的报告里全部消失，而本地回归（5.2）完全看不出来（报告章节从 18 掉到 17，只有对比才发现）。**规则**：① 命令替换内按类型分支用 `if … elif`，不要用内层 `case` 收尾再跟 `;;`；② 验证 bash 解析差异**必须在目标机的 bash 版本上跑**（`bash -n` 逐文件扫一遍，别只用开发机）；③ 报告端 `report/sections/*.sh` 被 source，任何一份解析失败都只影响它自己的段落、不报错到 stdout，属"静默缺章节"，改完务必核对章节数。
- **父进程解析出的变量必须 `export`，否则模块子进程根本看不到（v1.54.3 立规，真机实测）**：`hwscope.sh` 的模块全部在**独立 bash 子进程**执行（只拿位置参数=输出目录），而各模块还会 `source conf/hwscope.conf`，那里写的是 `BMC_IP="${BMC_IP:-}"` 这种"沿用已有值"的形式——父进程变量没 export 时，子进程看到的是空，conf 于是把它重新置空。**实例**：v1.53.45 新增的 `--bmc-ip` 解析明明是成功的（`bash -x` 可见 `BMC_IP=...`），但 `12_bmc.sh` 里始终为空 → 只采带内（KCS）、带外一次都没跑过，日志里查不到 `-H/-I lanplus`；从报告表面完全看不出来（带内数据照样齐）。**规则**：① 新增"父进程解析、子进程使用"的变量，必须加进 `hwscope.sh` 的 export 组（现有 `QUIET/MODULE_PARALLEL/NO_MODULE/OUTPUT_BASE/BMC_*` 一带）；② 验证"参数是否生效"不能只看变量被赋值，要**看子进程产出的日志里的命令行本身**（`grep '^# Command'` 里有没有 `-H`），或在一个**没有带内设备**的环境里跑（如 WSL：无 `/dev/ipmi0`，只有带外能出数据）；③ conf 里 `VAR="${VAR:-}"` 的写法对子进程是"沿用"，对未 export 的父进程变量则是"清空"——排查空变量先想 export，别先怀疑 conf。
- **读不到 GPU ≠ 没装模组；平台形态 ≠ 模组在位（v1.53.41/.42 立规）**：`GPU_COUNT=0` 是**采集事实**，不是平台结论。三态 `GPU_MODULE_STATE`：`present`（有卡）/ `unknown`（① 采集时 `/proc/uptime` < 3 分钟 ② PCI 有加速卡但管理工具取不到数据）/ `absent`（开机够久且 PCI 无加速卡）。**`unknown` 时 GPU 各项 N/A 必须计入数据不足**，只有 `absent` 才按「平台固有」折叠。文案只许陈述**未识别到**（附原因 + 下一步），**禁两种写法**：①「无模组 / 平台无 GPU」（替客户下结论）②「无法判定机头是否装有模组（未装／未上电／…）」（会被读成"可能装着"，用户明确反对）。同理 `PLATFORM=x86_64_head` 只表示「无本地 GPU + 存在 PCIe Fabric 交换机」这一**形态**，不得在文案里暗示模组在位。
- **「未启用就不显示」的段，不许被「有数据就显示」覆盖（v1.53.43 立规，实犯）**：`固件合规` 段原按 `FW_COMPLIANCE_ACTIVE` 门禁——未录 `conf/fw_required.txt` 基线时整段不出。v1.53.38 为了"让固件可见"把门禁改成「有清单就输出」，结果**每台未录基线的机器都多出一张全是「未知（无基线）」的表**，等于把用户定的默认隐藏规则改回去了。**规则**：改任何段落的显示条件前，先用 `git log -S"<门禁变量>"` 查清它当初为什么这么门禁；用户说"数据看不到"要的是**采集/落盘**，不等于要在正文里显示。段落位置也属口径：`固件合规` 固定在**能耗台账之后、健康检查之前**。
- **报告里不得出现厂商专属的形态措辞（v1.53.40/.44 立规）**：机头文案与 PEX 交换机说明一律厂商中立——`HGX 机头` → `GPU 机头（PCIe Fabric 接模组，模组单独采集）`；`PEX890xx（HGX 模组互联通道）` → `（模组互联通道，NVIDIA HGX 或 AMD OAM 通用）`。同一批 PEX89xxx 在 AMD 八卡机上就是 OAM 互联芯片，写 HGX 等于告诉 AMD 客户"你这是 NVIDIA 机器"。

- **gawk 的 `/re/i` 不是"忽略大小写"，而是恒匹配（v1.62.20 立规，实测误伤）**：写惯了 PCRE 会顺手写 `$1 !~ /^na$/i`，gawk 5.4 把结尾的 `i` 当作**后续变量**而不是标志位 —— 实测对 `400`、`392` 这类完全不相关的值也判为「匹配」，于是 10 颗电源的功率读数只剩 2 颗被采纳。**规则**：awk 里要大小写不敏感一律 `tolower($1) ~ /.../` 显式转换；`bash -n` 查不出这类问题，只有拿真实数据看输出条数才发现。
- **awk 程序不要内联在 `$( )` 里，独立成 `report/lib/*.awk` 再用 `awk -f` 调用（v1.62.20 立规，三次栽在同一处）**：内联程序要穿过「agent 编辑工具 → python 写入 → shell 双引号 → 单引号 awk」四层转义，任一层把 `\n` 折成真换行、`\1` 留下双反斜杠、或多带一个 `}`，awk 就**语法出错**——而调用处通常带 `2>/dev/null`，于是**静默产出空结果**（表现是「报告里这一行永远是 N/A/未取到」，看着像采集问题）。实测三种症状：① `printf "%s|%s
"` 的 `
实测三种症状：① awk 的 `printf` 格式串里那个「反斜杠 + n」被折成真换行 → awk 字符串跨行 → 语法错；② sed 替换里的分组反向引用写成双反斜杠 → 不生效，编号永远不归一；③ 注释被拆行后后半句以 `——` 开头被 bash 当命令执行 → 远程日志报 `gen_json.sh: line 123: ——: command not found`。**规则**：超过 5 行的 awk 一律落成独立文件（`report/lib/*.awk`），注释里不要出现反斜杠转义示例（要说明时用文字描述），并把「输入行样例」写进文件头。
- **SMBIOS 与 BMC 的 PSU 编号基底不同，必须归一后再合并（v1.62.20 立规，实测一台机多出一行）**：SMBIOS Type 39 的 `Location:` 常是 **0 基**（`PSU0..PSU9`），而 BMC 的 FRU 设备名与功率传感器是 **1 基**（`PSU1_FRU..PSU10_FRU`、`Pwr_PSU1_In..Pwr_PSU10_In`）。不归一 → 同一颗电源在表里出现两次（PSU0 + PSU1）、首颗功耗恒空、末颗读数无处安放，且型号/SN 与 SMBIOS 记录**错位一位**（比缺数据更难发现，因为每行看着都有值）。**做法**：探测 dmidecode 是否出现 `Location: …PSU0` → 为真则 FRU 编号整体 −1；功耗映射按「行 k ← 传感器 k+1」对齐（实现见 `report/lib/psu_power_align.awk`，只在「明细最小号=0、传感器最小号=1、两边数量相同」时移位，否则原样输出，不做猜测）。
- **「平台未暴露某传感器」这类断言必须用数据反证（v1.62.20 立规，报告自相矛盾事故）**：报告曾写「该平台 BMC 未暴露任何 PSU 功率传感器…整列为空属平台限制」，而**同一张表的 9 行里就写着 400W**。根因是判据正则只认 `_pin|_pout|total_power`，该平台写作 `Pwr_PSU1_In`，于是「有数据却说没有」。**规则**：① 判「无数据」前先 grep 一遍**并打印实际行名**，命名覆盖不到就补正则而不是下结论；② 文案与数值要同源——「整列为空」只能在**确实一行都没有值**时出现（由计数变量控制，不写死）；③ 同理，`fru print` / `mst status` 这类「服务是否启动」的判定，要读**该命令自己的输出**（`mst status` 明写 `MST PCI module loaded` 就算在跑），不能拿「某张卡读取失败」反推「服务没启动」——实测因此误报「MST 未启动、SN/PSID 未读到」，而 PSID 实际已由 `mlxfwmanager`/`ethtool` 取得。

- **日志「有没有数据」不能用 `[ -s 文件 ]` 判断（v1.62.23 立规，实测丢字段）**：HwScope 每个日志都带命令头（`# Command : …` + `# --- exit code: 124 ---`），`ipmitool fru print` 超时的那份仍有 ~366 字节，`-s` 判定为"非空"，于是任何「空就回退」的分支**永不触发**。实测某机全量 `ipmi_fru_all.log` 只有命令头（0 行数据）、而 `ipmi_fru_summary.log` 有 25 行完整字段（整机/主板/机箱），报告却判「未取到 FRU 数据」、机箱 P/N 显示 N/A。**判据**：`grep -qvE '^[[:space:]]*(#|$)' "$f"`（有无非注释内容）。**推广**：所有「日志为空 → 回退另一路 / 判 N/A」的分支都要用内容判空；`-s`、`wc -l`（含注释行）都会给出假阳性。
- **GNU grep 的 `-E` 不认 `\s`（v1.62.23 记录）**：`grep -qE "^\s*(Product|Board)"` 永远匹配不到（GNU grep 只支持 `[[:space:]]`、`\w`、`\b`），而条件恒假的表现是"分支静默不生效"，与上文同类。写正则时一律用 POSIX 类。

- **每个面向用户的脚本必须有帮助，默认英文、可切中文（v1.62.24 立规）**：统一实现是 `lib/help.sh`（`hw_lang` / `hw_set_lang` / `show_script_help` / `parse_help`，`lib/common.sh` 也 source 它，全项目只有一份）。脚本要做三件事：① 头部在两条 `# ====` 之间写两段帮助——英文块每行以 `#EN: ` 开头（`-h` 的默认输出，防非 UTF-8 终端乱码），中文块紧随其后；② 参数解析最前面加 `parse_help "$@"`；③ 不要另写 `usage()` 函数（帮助文本只存在于头部一处，避免两处漂移）。用户调用：`-h`（英文）、`-h zh` / `--help=zh` / `HWSCOPE_LANG=zh`（中文）。**写帮助时必须对照代码逐项核实**参数与默认值——帮助里写错参数比没有帮助更糟（会让人照着错的用）。
