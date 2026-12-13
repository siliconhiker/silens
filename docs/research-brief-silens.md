---
project: SiLens
chinese_name: 硅鉴 / 芯镜
document_type: Market Research, Empirical Hardware Notes & Product Strategy Brief
intended_audience: Product/Engineering AI Agents & Human Maintainers
created_date: 2026-12-13
hardware_testbed: Apple M1 MacBook Air (MacBookAir10,1, 4P+4E, 7-core GPU, 16 GB LPDDR4X, macOS 27.2.1 Build 26B131) + Reference Apple M5 MacBook Air
status: Naming Finalized / Pre-MVP Strategy
---

# SiLens — 市场调研、底层实测经验与产品落地建议

> **One-liner (EN):** *SiLens — Silent Apple Silicon power & bottleneck diagnostics. Find what's quietly draining your Mac, what's actually bottlenecking your workload, and whether you really need to upgrade.*
> **一句话定位 (ZH)：** *SiLens（硅鉴 / 芯镜）— 极低开销的 Apple Silicon 静默诊断工具：揪出察觉不到的长/短期暗耗、定位真实算力/带宽瓶颈、用本机实测回答你该不该换电脑。*

---

## 1. 产品核心命题与定位边界

### 1.1 要解决的真实问题
用户对系统监控类工具存在一个普遍反直觉的事实：**绝大多数用户不会天天盯着监控面板看，且监控软件本身绝不能成为新的耗电大户。**

因此 SiLens 的定位不是「又一个画满实时曲线的仪表盘（Telemetry Dashboard）」，而是一个 **「静默低开销的诊断与结论引擎（Silent Diagnosis & Advice Engine）」**：

1. **V1 当前核心价值（隐形暗耗诊断 + 省电处方）**
   - 正常跑重任务时的瞬时大功率耗电是不可避免的，无需过度打扰；
   - 真正破坏续航体验的，是**用户察觉不到、却在长期或短期里持续偷电的「暗耗」**（系统 UI 特效合成、隐藏标签页 GPU 泄漏、后台 P 核频繁唤醒、无线待机机制、睡眠 Dark Wake、面板驱动等）；
   - 不仅告诉用户“谁费电”，还要基于本机硬件实测给出**可执行、可量化收益（能多省几瓦 / 多用几小时）的省电建议**。
2. **V2 长期扩展价值（性能瓶颈画像 + 选机/换机指南）**
   - 复用同一套低开销后台历史库，统计用户真实日常工作流的硬件瓶颈（算力饱和 vs 内存容量/Swap 瓶颈 vs 内存带宽瓶颈 vs 热降频）；
   - 用几周的真实数据客观回答：**“我当前任务到底用了机器多大算力？我是计算瓶颈还是存储带宽瓶颈？我需不需要换电脑？下次该加内存、上 Pro 主动散热，还是升 Max？”**

### 1.2 品牌与资产核查结论（2026-12-13 实查）

已通过 `gh api`、官方 RDAP/WHOIS 与 Homebrew API 核查所有候选名：

| 候选名 | GitHub 独立 Org | GitHub 全站重名情况 | Homebrew (`formula` / `cask`) | 域名占用 (`.com/.dev/.app/.io/.sh`) | 结论 |
|---|---|---|---|---|---|
| **`silens`** *(已定)* | `github.com/silens` 已占（0 粉个人号）；`siliconhiker/silens` 可用 | 79 仓，最高仅 **★3**（Apple Silicon 领域零竞品） | 可用 / 可用 | `.com/.dev/.app/.io/.org` 已占；**`silens.sh`、`silens.tools`、`silens.run` 可用** | **最终选定**：兼顾 **Si**licon + **Lens** + **Silen**t 三重语义，极客/开源辨识度最佳 |
| `headroom` | 已占 | 1066 仓，头牌 **★81,992**（`headroomlabs-ai/headroom`）及多个 macOS AI 额度菜单栏工具 | 可用 / 已占 | 全占 | **放弃**（严重撞车） |
| `sidiag` | 未注册 | 13 仓，最高 ★0 | 可用 / 可用 | `.dev/.app/.io/.sh` 全可用 | 备选（偏运维风） |
| `siprobe` | 未注册 | 4 仓，最高 ★0 | 可用 / 可用 | `.dev/.app/.io/.sh` 全可用 | 备选（偏探针风） |

> 注：RDAP 返回 404 代表未注册，购买 `silens.sh` / `silens.tools` 前需在注册商（Cloudflare Registrar / Porkbun）确认非溢价续费价格。

---

## 2. 竞品全景调研（2025–2026）

### 2.1 竞品能力矩阵

| 项目 | 形态 / 协议 | 极低开销静默后台 | 整机物理功耗拆解（含屏/无线/系统） | 抓隐形暗耗 + 量化省电建议 | 计算 vs 带宽瓶颈判定 | 长期画像 → 选机/换机指南 |
|---|---|:---:|:---:|:---:|:---:|:---:|
| **`SiliconScope`** (`kennss/SiliconScope`) | 原生 SwiftUI 菜单栏+大屏，MIT，免 sudo | ❌（实时驾驶舱） | △（偏 SoC，少外设） | ❌ | **✅**（内存带宽拆分 + 本地 AI 实时瓶颈判定） | ❌ |
| **`openmacbattery`** (`MuratDugan/openmacbattery`) | 原生审计器，开源，免 sudo | **✅**（60s 采样写 SQLite） | ❌（仅进程 CPU） | △（睡眠/进程异常检测，无系统级处方） | ❌ | ❌ |
| **`MacBookBatteryMonitor`** / **`App Tamer`** | 商业原生菜单栏 App | △ | △（单 App 瓦数估算） | △（手动限制 App CPU / 强制 E 核） | ❌ | ❌ |
| **`Juicy`** / **`AlDente`** / **`powerflow`** | 商业/开源电池管理 | △ | △（充放电/电源流） | △（充电上限、高耗电提醒） | ❌ | ❌ |
| **`macmon`** / **`macpow`** / **`jolt`** | Rust/TUI 极客工具，免 sudo | △（`jolt` 有 daemon） | **✅**（`macpow` 分层标明实测/模型） | ❌（纯 Telemetry） | ❌ | ❌ |
| **`mac-perf-dashboard`** *(本地原型仓)* | Python+C+Web 看板，开源，免 sudo | ❌（5s 高频采集） | **✅**（SMC 轨 + 屏幕标定 + PMP） | △（需人工读表） | **✅**（PMU Top-Down + IPC + 内存实测） | ❌ |
| **macOS 原生** (`Activity Monitor` / `Instruments` / `pmset`) | 系统自带 | ❌ | ❌ | ❌（极粗略） | △（Instruments 过于重型） | ❌ |

### 2.2 三个最值得重点对标的“做了一半”的工具
1. **`SiliconScope`**（最接近「硬件瓶颈诊断」那一半）：
   - 亮点：免 `sudo` 读取 ANE、Media Engine、CPU/GPU/Media 内存带宽，且具备本地 LLM 负载的实时瓶颈判定（`bandwidth-bound` / `compute-bound` / `thermal-throttled` / `memory-pressured`）。
   - 盲区：重实时监控视图，不做系统级隐形功耗拆解（屏幕/无线/UI 合成），也不做跨周归因和换机决策。
2. **`openmacbattery`**（最接近「低开销静默审计」那一半）：
   - 亮点：直击“合盖/后台掉电找不到凶手”，60 秒低频 `proc_pid_rusage` 免 `sudo` 写本地 SQLite、做基线异常对比、零网络外发。
   - 盲区：纯进程 CPU 视角，看不到非进程级的硬件/图形合成/外设暗耗，不给系统设置级省电方案，也不做性能瓶颈分析。
3. **`macpow` & `mac-perf-dashboard`**（最接近「硬件实测真相引擎」）：
   - 亮点：严格区分「硬件实测传感器」与「芯片内部模型估算」；`mac-perf-dashboard` 已经将 SMC 物理电源轨、屏幕标定、PMU Top-Down（计算 vs 访存停顿）、每进程 IPC 与内存实测整合在一起。
   - 盲区：仍属于高刷新率极客调试工具，尚未转化为低开销常驻守护进程与自动化“体检结论/行动建议”产品。

### 2.3 核心市场空白（SiLens 的真正差异化机会）
现有工具 **95% 都在卷「画更多实时曲线（Telemetry）」**，而真正的空白在于三个连贯的能力闭环：
1. **非进程型「系统级隐形暗耗」的自动归因与省电量量化**：填补所有只看 CPU 进程排行的电池 App 的盲区。
2. **反监控的「静默哨兵 + 体检周报」交互范式**：平时不刷存在感、自身功耗极低，只在出现持续异常或用户体检时输出 3 条可执行结论。
3. **基于多周真实工作流的「换机/选机指南」**：全网目前几乎 100% 空白，是极佳的社区传播钩子与 V2 护城河。

---

## 3. Apple Silicon 底层实测真相备忘（给下游工程 Agent 的关键避坑指南）

以下均为在 **Apple M1 (`MacBookAir10,1`, macOS 27.2.1)** 与 **Apple M5** 上实测验证的一手硬件结论，后续设计 SiLens 采集器时可直接复用并避免踩坑：

### 3.1 macOS 27 免 `sudo` 遥测数据源可用性
- **已失效 / 勿依赖**：`IOReport` 的 `"Energy Model"` 组在 macOS 27 上即使使用 `sudo` 计数器也处于冻结状态（需苹果私有 entitlement）。
- **可用（物理传感器，免 `sudo`）**：
  - **AppleSMC 功率键**：总功率（`PSTR` / `PPBR` / `PDTR`）、主电源轨（`PMVC`，3.8 V）、各路 Buck/LDO 轨（`PP?b`/`PP?l`/`PR?b`/`PR?l`）。
  - **严重机型差异坑（务必按芯片适配）**：
    - M1 上 `PPBR` 与 `Pb0f` 存在约 **1.5–2.5 W 零点偏置**（接电源且电池电流 0 mA 时仍报 2.48 W），必须统一采用 **`PSTR`**（电池模式下与 `AppleSmartBattery` `V×I` 及 `SystemLoad` 误差 `< 0.07 W`，接电源下与 `PDTR` 吻合）。
    - 内存电源轨跨代不同：M1 无 `PP4b`，实测为 **`PR4b` (LPDDR4X VDD2 1.05 V) + `PP2b` + `PP9b`**；M5 为 `PP4b + PP2b + PP9b`。
    - M1 上 **`PR6b`（2.59 V）为独立 SSD NAND VCC 轨**（空闲恒 0.00 W，2.6–3.0 GB/s 持续读写时 1.02–1.12 W；SSD 控制器及转换损耗另约 1.8 W 落在 `PMVC − sum(rails)` 中）。
- **可用（芯片模型，免 `sudo`，仅作对照/辅域拆解，不混入实测树）**：
  - **AppleCLPC 隐藏能耗通道**：需按芯片驱动 `CFBundleIdentifier` + macOS 大版本匹配逆向通道号（如 M1 `AppleT8103CLPCv3`、M5 `AppleT8142CLPC`），输出 `cpu / gpu / ane / dram / dcs / pkg`。实测 M1 上 `PMVC ≈ 0.40 W + 1.18 × m_pkg`（`n = 1508` 回归），而 `PP1b` 与 `CLPC gpu` 存在固定线性比例（`RMSE = 0.053 W`）。
  - **`PMP / Energy Counters`（M1 免 `sudo` 实时更新！）**：26 通道中 22 个实时跳动，可直接读出无独立 SMC 传感器的片上常驻模块：`SOC_REST + SOC_AON`（~0.28 W）、`DISP`（SoC 显示引擎 ~0.11 W）、`GPU SRAM`（~0.05 W）、媒体引擎 `AVE/VDEC/ISP/MSR`（~0.04 W）。注意调用 `IOReportCopyChannelsInGroup` 时需判断返回字典的 `IOReportChannels` 数组是否为空（部分机型返回空字典而非 `NULL`）。
- **可用（性能瓶颈与系统状态，免 `sudo`）**：
  - 内存带宽：`PMP / Bandwidth`（M1 暴露 `DCS RD/WR`，30 GB/s 分桶上限）或 `PMP / DCS BW`（M5）；
  - 进程级资源与指令/周期：`proc_pid_rusage` + Mach 计数器（可算每进程 CPU、P/E 核唤醒、IPC）；
  - 电池与外设供电：`AppleSmartBattery`（`Voltage × InstantAmperage`、`PowerTelemetryData`、`PowerOutDetails` USB-C 外供功率、`AvgTimeToEmpty`——注意唤醒瞬间可能出现异常大值，需滤除 `>= 3600` 分钟的脏值）；
  - 热压力与调频：`OSThermalNotification` + `IOReport` 频率驻留档位（注意 M1 设备树 `voltage-states*-sram` 单位为 **Hz**，M5 为 **kHz**）。

### 3.2 实测验证的「用户察觉不到的隐形暗耗」清单（可直接转化为 V1 诊断规则）

| 暗耗类型 | M1 实测功耗影响 | 为什么普通监控抓不到 | 可执行省电处方 |
|---|---|---|---|
| **1. macOS 27 Liquid Glass 半透明合成** | 静止仅 +0.11 W，但 60 fps 滚动穿过默认 Regular 玻璃层使主轨暴涨 **+2.67 W**（GPU 轨 +1.24 W，GPU 内存带宽 +3.6 GB/s）；将系统设置 → 外观 → Liquid Glass 拉到最右不透明后立刻省 **~1.0–1.5 W** | 记在 `WindowServer` 头上且只在滑动/动画时触发，普通 CPU 排行看不出是视觉材质导致的 GPU 功耗 | 引导用户在系统设置 → 外观调高 Liquid Glass 不透明度（注意：纯 CLI `defaults write NSGlassTintAmount` 不会通知 `WindowServer` 实时切换管线，必须走系统设置 UI 或系统通知） |
| **2. 隐藏 WebKit / Electron GPU 合成泄漏** | 哪怕用户没看视频，单个隐藏网页标签（`WebKit.GPU`）可长期拉着 GPU 跑在 ~40% / 1.1 GHz，导致 `PP1b` 常驻 **1.5–1.9 W** + 对应 VRM/辅域损耗 **~1.2–1.5 W**，合计平白吃掉 **~3 W**（续航直接腰斩） | CPU 占用不高（10–15%），用户以为电脑在空闲 | 检测“低交互/后台时段 GPU 轨持续 > 0.8 W”，精准点名对应浏览器/Electron 进程或标签页 |
| **3. 面板驱动（TCON）vs 背光发光** | 0% 亮度仅关背光，面板驱动 IC 仍以 60 Hz 刷像素，常驻 **~0.8–1.0 W**；真正熄屏（`displaysleepnow`）才断电至 ≈ 0 W（整机降至 **0.83 W**） | 用户常误以为把亮度调最低就能省掉屏幕全部电 | 提示缩短电池模式下的自动熄屏时间，而非仅靠调暗亮度；亮屏区间给出当前亮度的边际瓦数 |
| **4. 无线复合芯片待机机制（M1 `BCM4378`）** | M1 上 Wi-Fi + 蓝牙复合芯片走主轨之外：双关 `0 W`、仅蓝牙 `+0.27 W`、仅 Wi-Fi `+0.56 W`、双开 `+0.60 W`、活跃下载 `+0.88 W` | 很多省电教程让用户在开 Wi-Fi 时顺手关蓝牙，但复合芯片底座共用，**开着 Wi-Fi 单关蓝牙只省 ~0.04 W** | 不给无效建议；只在离线阅读/飞行场景下建议双关无线（省 ~0.60 W） |
| **5. P 核高频唤醒（Wakeups）与合盖 Dark Wake** | 后台常驻代理/同步工具每秒数百次 P 核唤醒导致整个 P 簇降不下频；Power Nap / Dark Wake 导致合盖整夜掉电 | 瞬时 CPU% 极低，只在长时间统计下暴露 | 追踪每 App P 核唤醒频率与睡眠区间电量变化，结合 `pmset -g assertions` 与唤醒原因归因 |

---

## 4. 产品落地架构与分阶段路线图

### 4.1 四条硬性工程原则
1. **极低自身开销（首要红线）**：
   - 后台守护进程（`silensd`）用编译型语言（C / Rust / Swift）实现，**严禁 Electron / 常驻 Python 解释器 / 高频 Web 轮询**；
   - **两级自适应采样**：常态每 **30–60 秒** 一次轻量快照（写入本地 SQLite，目标平均自身功耗 **< 30–50 mW**，CPU < 0.2%）；仅当检测到持续异常（如亮屏低 CPU 时整机持续偏高、GPU 轨持续 > 1 W、内存压力转黄/红、热降频触发）时，临时切入 5 秒精采窗口取证 30 秒，随后恢复低频休眠。
2. **诚实的口径分层**：沿用 `mac-perf-dashboard` 的好习惯，明确区分 `实测传感器`、`实测差值`、`芯片模型`、`本机标定`，绝不拿虚构公式硬凑单 App 瓦数。
3. **结论优先，图表折叠**：默认界面只展示「当前健康度 + Top 3 隐形暗耗及预计省电时长」；硬核电源树、逐轨读数、PMU 明细全部收进二级详情或 CLI 命令里。
4. **100% 本地隐私**：零账号、零遥测上传，数据全部存在本地 SQLite（例如 `~/Library/Application Support/SiLens/silens.db`）。

### 4.2 分阶段里程碑（MVP → V2 → V3）

#### V1（MVP）：静默暗耗哨兵 + 省电体检报告
- **交付形态**：轻量后台守护进程 `silensd` + CLI（`silens watch / drain / report`）+ 可选的极简本地 HTML 体检报告或轻量菜单栏摘要卡片。
- **核心功能**：
  1. 免 `sudo` 采集 SMC 整机/主轨/核心轨、电池状态、亮度、磁盘/网络 IO、`proc_pid_rusage`（每进程 CPU/唤醒/IPC）、热压力、睡眠区间掉电，以及 M1 等支持机型的 `PMP / Energy Counters`。
  2. **自动基线学习（无需用户手动跑 4 分钟亮度扫描）**：利用静默积累的历史数据，按“接电源/用电池 × 亮度分桶 × 轻负载”自动拟合本机功耗基线，识别偏离基线的异常时段。
  3. **暗耗诊断规则引擎（Rule Engine）**：将第 3.2 节的 5 类暗耗做成结构化规则，输出类似诊断：
     - *“过去 7 天轻负载亮屏均耗 6.2 W（预计续航 6.1 h），比同机型健康基线高 2.1 W。”*
     - *“① 发现 38% 轻载时间 GPU 持续 > 1.4 W（主要由 `WindowServer` / `WebKit.GPU` 驱动）→ 建议关闭半透明高开销材质 / 检查常驻网页标签，预计省 1.2–1.8 W（+2.0 h）。”*
     - *“② 昨晚睡眠 8 小时掉电 14%，期间触发 11 次 Dark Wake（原因：`com.apple.alarm` / 网络同步）。”*

#### V2：工作流瓶颈画像 + 「该不该换电脑」选机指南（`silens upgrade`）
- **交付形态**：复用 V1 同一份本地 SQLite 数据库，增加瓶颈统计视图与一键生成《本机 14 天/30 天算力体检与选机报告》。
- **核心采样增量**（同样极低频，不拖慢系统）：
  - 内存压力等级分布、Swap 写入量与压缩器占比；
  - P/E 簇满载时长比例与热压力降频时长（识别无风扇 Air 是否撞热墙）；
  - 系统级 PMU Top-Down 比例（计算发射 vs 访存停顿）与 `DCS` 内存带宽峰值分布；
  - GPU / ANE / 媒体引擎真实活跃占比。
- **决策输出示例**：
  - 明确判定用户的主要瓶颈类型：**`无明显硬件瓶颈（不建议换机）`** / **`内存容量瓶颈（优先升 RAM）`** / **`持续算力与热墙瓶颈（Air → Pro 主动散热或升 Pro 芯片）`** / **`内存带宽或 GPU 瓶颈（升 Pro / Max）`**，并给出具体数据支撑（而非营销话术）。

#### V3（生态与商业化可选方向）
- 原生 SwiftUI 菜单栏 App（极简设计，不与 `iStat Menus` / `SiliconScope` 拼图表数量）；
- 社区共建的 **Apple Silicon 硬件配置表（M1 / M2 / M3 / M4 / M5+）**（记录各代 SMC 键映射、总功率传感器选型、`PMP` 通道支持情况与健康功耗基线）；
- 面向重度用户的可选增强能力（如自动生成配置对比报告、低开销一键降频/提醒策略）。

---

## 5. 开源与 Homebrew 分发路线

1. **V0.1 – V1.0（冷启动，零成本、无需审核）**：
   - 建立仓库 `github.com/siliconhiker/silens` 与个人 Tap `github.com/siliconhiker/homebrew-tap`；
   - 通过 GitHub Actions 在打 Tag 时自动编译 `arm64` 二进制并更新 Tap；
   - 用户安装：`brew install siliconhiker/tap/silens`。
2. **进 Homebrew 官方主库（`brew install silens`）**：
   - **知名度门槛**：第三方提交需 **75+ Stars**（或 30+ Forks/Watchers）；作者自提需 **225+ Stars**（或 90+ Forks/Watchers）。
   - **CLI / 守护进程走 `homebrew-core`（Formula）**：无需购买 Apple 开发者账号（免 USD 99/年），源码在官方 CI 编译打包。**技术要点**：私有框架（如 `DisplayServices`）建议使用 `dlopen` 运行时加载，确保官方 CI 编译不报错且无需 `sudo` / 关闭 SIP。
   - **原生 `.app` 走 `homebrew-cask`（Cask）**：官方强制要求通过 Gatekeeper，必须使用 **Apple Developer Program（USD 99/年）** 完成 `Developer ID Application` 签名 + Hardened Runtime + `xcrun notarytool` 公证 + `xcrun stapler` 装订。
3. **官网与域名**：首选 **`silens.sh`**（已核查当前未注册，最契合硬核开源 CLI/Mac 工具气质）。

---

## 6. 留给下游 Agent / 下一步推进的待定决策

如果由后续 Agent 接手起草 PRD 或技术规格（Spec），建议优先与项目负责人确认以下 4 项决策：

1. **技术栈选型**：
   - 方案 A：**Swift（核心 App + 原生系统接口）+ 少量 C（SMC/IOReport 桥接）** — 最适合最终做原生 macOS 菜单栏 App 与系统集成；
   - 方案 B：**Rust + C 守护进程（`silensd` / CLI）+ 可选 SwiftUI 轻量壳** — 极客/开源社区（HN/GitHub）最受青睐，内存占用极小，且容易走 `homebrew-core` 零成本分发。
2. **V1 首批支持的芯片范围**：
   - 优先保证 **M1 / M2 / M3 / M4 / M5** 的基础共性指标（`AppleSmartBattery`、`PSTR`/`PMVC`、`proc_pid_rusage`、热压力、内存压力）100% 稳定降级运行，把各代私有 SMC 键（如 `PR4b` vs `PP4b`、`PR6b`）做成声明式机型档案表（`chip_profiles`），避免硬编码炸在新芯片上。
3. **V1 交互形态**：
   - 是先以 **CLI + 一键生成本地 HTML 体检报告** 最快发布验证需求，还是首版就带 **极简 macOS 菜单栏 Popover**？
4. **“自动基线学习”算法细节**：
   - 在不强迫新用户跑 4 分钟屏幕亮度标定的前提下，如何通过前 24–72 小时后台数据自动分桶（电池/电源 × 亮度区间 × 轻/重负载）建立可靠的个人耗电基线，减少误报。
