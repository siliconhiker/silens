# AGENTS.md

本文件面向参与 **SiLens（硅鉴）** 开发的编程 Agent（Claude 与 Gemini），规定多 Agent 协作机制、项目安全红线、分层边界、物理与统计口径及验证方式。动手前请先通读本文件。

## 1. 项目定位

SiLens 是一个运行在 Apple Silicon（macOS 14+）上的常驻菜单栏功耗诊断工具：在后台低开销地记录电源轨与进程能耗，找出**用电池时用户察觉不到、却持续耗电的来源**，并给出可执行的处理建议与预计可省续航。

## 2. 多 Agent 协作规范（Claude 执行 + Gemini 审阅）

本项目采用 **Claude 主控执行、Gemini 独立审阅** 的分工，通过仓库根目录下的**本地文件信箱 `.collab/`** 交换上下文（已加入 `.gitignore`），**不使用**屏幕操作（Computer Use）或跨 Agent 同步嵌套 MCP 调用。

### 2.1 角色与权限边界

- **Claude（主控与唯一执行者）**：
  - 用户下达需求的主入口；负责起草修改方案（复杂方案可调用 Fable 5.2 制定、Opus 落地实现）、修改代码/文档/测试、运行构建与验证，以及根据审阅意见返工。
  - 执行中遇到**没有唯一标准答案、需要人来抉择**的问题（产品范围取舍、交互与提示策略、开销与精度权衡、破坏性变更等），**必须停下来交给用户判定**（列清背景、可选方案与各自利弊），禁止自行猜测拍板。
- **Gemini（Antigravity，独立审阅者）**：
  - **只审不改项目代码**：负责审阅修改方案与审阅执行结果，对照源码事实与下方工程红线独立核查；**严禁直接修改业务源码、测试或项目文档**（只允许读写 `.collab/` 下的信箱文件，必要时做无副作用的只读核验）。
  - 审阅报告必须严格区分：
    - **【必须改】**：会导致实现返工、物理/统计口径或结论错误、破坏守恒或安全红线、遗漏关键边界、验证用例测不出错的硬伤。
    - **【建议改】**：实现或后续可顺手处理的工程护栏与细节。
  - 报告末尾必须给出明确结论：**`结论：通过`** 或 **`结论：不通过`**。只要存在任一条“必须改”即为不通过；通过后，“建议改”由 Claude 顺手落实。

### 2.2 `.collab/` 本地文件信箱协议

信箱目录 `.collab/` 包含三个文件：
- `.collab/request.md`：Claude 写入提请 Gemini 审阅的任务、问题、方案或待审改动说明。
- `.collab/response.md`：Gemini 审阅完成后写回完整结论。
- `.collab/done`：Gemini 在 `response.md` **完整写盘之后**才写入的完成标记（内容写对应的请求编号/时间戳），防止读到半截文件或上一轮旧结果。

单轮交互顺序：
1. **Claude 投递请求**：先删除旧的 `.collab/done`，再写入 `.collab/request.md`，写明：
   - 请求编号（如 `Round 1 - 方案审阅` 或 `Round 2 - 代码终审`）与需求背景；
   - 待审方案路径，或本次改动涉及的文件列表、`git diff` 范围；
   - 已执行的验证命令与结果（如 `swift test`、`siprobe` 输出）；
   - 希望 Gemini 重点核对的风险点。
2. **触发 Gemini 处理（二选一）**：
   - **半自动（默认推荐，最稳、不空转）**：Claude 写好 `.collab/request.md` 后停下提示用户；用户在 Antigravity 对 Gemini 发一句“处理 `.collab/request.md`”；Gemini 处理完提示用户后，再让 Claude 读取 `.collab/response.md`。
   - **全自动（按需开启）**：在 Antigravity 中用 `/schedule` 定时检查 `.collab/request.md`（当 `request.md` 存在且无 `.collab/done`，或 `request.md` 修改时间晚于 `.collab/done` 时自动执行）；Claude 等待 `.collab/done` 出现后直接读取 `.collab/response.md`。
3. **Gemini 回写结论**：Gemini 读取 `.collab/request.md` 并核对仓库源码与 `git diff`，将完整审阅意见写入 `.collab/response.md`（首行回显请求编号），**最后创建/更新 `.collab/done`**。
4. **Claude 归档留痕**：Claude 读完 `response.md` 后，把本轮的请求和结论一起存档为 `.collab/request-roundN.md`、`.collab/response-roundN.md`（N 为轮次，跨任务累加时可加前缀，如 `plan03-round2`），再开始下一轮。存档文件只增不改，`request.md` / `response.md` 始终是当前这一轮。

### 2.3 任务闭环流转

1. **方案审阅**（涉及架构、物理/分摊口径、SQLite 表结构或跨模块改动时）：Claude 先出方案并投递 `.collab/request.md` → Gemini 审阅 → 若 `不通过`，Claude 修订方案重审，直至 `通过` 后再动手改代码。（边界清晰的单点小改动可直接执行后走结果审阅。）
2. **执行与自测**：Claude 完成代码与单测修改并跑通本地验证；途中遇无标准答案的取舍即停下请用户裁决。
3. **结果审阅与返工**：Claude 将改动与自测结果投递 `.collab/request.md` → Gemini 终审 → 若 `不通过`，Claude 按意见修改后再次投递审阅，循环直至 Gemini 给出 `结论：通过`，任务方告完成。

## 3. 安全与运行红线（不可违反）

- **不用 `root` / `sudo`**：所有采集、归因、标定与测试必须在普通用户权限下工作。
- **不开 App Sandbox**：沙盒进程无法打开 `AppleSMC`，会导致所有功率键读不到数据；应用通过 DMG 分发（`scripts/build_dmg.sh`）。
- **零第三方依赖**：只使用 macOS 系统框架与系统自带库（`IOKit`、`CoreFoundation`、`AppKit`、`SwiftUI`、`SQLite3` 等），不向 `Package.swift` 引入外部依赖。
- **纯本地、不越权**：数据只存本机（目录权限 `0700`、数据库文件 `0600`），绝不联网上传；App 只提供诊断建议，**绝不替用户结束/挂起进程或篡改系统设置**（仅 `siprobe calibrate-screen` 在用户显式执行标定时临时调节亮度，结束立即恢复）。
- **自身开销（当前阶段放宽）**：现阶段先把功能做对，自身开销不作为硬约束（2026-12-15 用户决定），后续版本再专门优化。长期目标仍是窗口关闭或被完全遮挡时平均 CPU 占用压向 **< 0.2% 单核**；新增采样时记下大致开销和可以省的地方，方便以后优化。窗口不可见时界面不刷新、菜单栏读数与主窗口视图状态隔离这两条照旧。

## 4. 代码结构与分层边界

- `Sources/CSMC/`：C 语言实现的 `AppleSMC` 打开、枚举与单键读取。**调用结构体的内存布局必须与内核驱动一字节不差，严禁用 Swift 重写该结构体。**
- `Sources/CSys/`：C 语言实现的应用组（coalition）账、IOReport 订阅取样与 HID 温度读取；私有符号一律 `dlopen` / `dlsym` 动态加载，缺失时返回错误码降级。**与内核对接的结构体同样严禁用 Swift 重写。**
- `Sources/SiLensCore/`：无 UI 核心库，`SiLens` 与 `siprobe` 共用（机器识别、芯片配置、SMC 与传感器读取、功耗分解、进程与 GPU 采样、功率分摊、四态与窗口遮挡、屏幕曲线与空闲底数自学、SQLite 增量存储、隐形耗电规则、跳变归因）。核心计算（如 `AppPower`、`Presence`、`Findings`）应保持纯函数，便于构造确定性单测。
- `Sources/SiLens/`：SwiftUI 菜单栏与窗口界面，不塞入底层采集与分摊算法。
- `Sources/siprobe/`：命令行诊断、开销测量与新芯片适配工具，必须与 App 共用 `SiLensCore` 的同一套口径。
- **芯片适配解耦铁律**：具体芯片的 SMC 键名、电源轨归属与屏幕标定参数，**只准出现在 `Sources/SiLensCore/Resources/chips/<platform>.json`**（格式定义在 `ChipProfile.swift`）。采集、分解、归因与界面代码中**严禁硬编码具体 SMC 键名**；未匹配到芯片配置时必须平滑退化到“基础模式”。新芯片适配流程见 `docs/adapting-a-chip.md` 与 `docs/agent-prompt-adapt-chip.md`。

## 5. 物理与统计口径铁律

- **功率守恒与防转嫁**：各路电源轨分摊前先扣空闲底数；CPU（含共用电源轨的 ANE）与 GPU 的分母分别取“全部应用组模型能耗之和”与“芯片 CLPC 模型总量”中的较大值（读不到 CLPC 时，CPU 侧按 P/E 各簇应用组时间占该簇总忙碌时间的比例分别扣留未归属份额），并保留极低活动不分摊与模型比例/峰值封顶；分不下去的部分记入“未列出的进程和内核”单列，其他登录用户合并为不具名行，**严禁将未归因算力或底数漂移归一化转嫁给碰巧在跑的 App**。
- **一律按真实时长 `dt` 加权**：常规采样、异常取证加密采样以及电源插拔/锁屏/熄屏/入睡触发的即时周期截断，会产生不等长样本。所有窗口均值、跳变检测、两段对比、堆叠图分桶必须按 `dt` 加权，严禁按行数简单平均。
- **隐形耗电与四态边界**：隐形耗电规则只在**用电池**时段判定；每个周期区分前台、可见（须按窗口 z-order 从前到后做 2D 遮挡裁剪，被完全盖住算后台；合盖接外接屏不算无人值守）、后台、无人值守（锁屏或所有屏幕熄灭）。周期内亮屏解锁下曾为前台的 App 按前台计，防止频繁切窗误报。
- **口径隔离与诚实标记**：基础模式的内核 CPU 能量估算在存储层带 `mode` 口径标记，切换模式时不混算，且基础模式不做隐形耗电门槛判定与单 App 续航换算；界面与文档严格区分“实测 / 推断 / 差值 / 估算”，缺标定或样本未攒够时只报事实不报虚假省电量。
- **增量落盘防时间回拨**：原始数据按小时分片追加写（`raw-<hour>.jsonl`）；SQLite 汇总在单事务内做增量累加（如 `col = col + delta`，或单事务内读出旧值合并增量后写回），提交成功后才清空内存增量，避免系统时间跨整点回拨或异常退出覆盖既有历史。
- **实测优先与平实中文文风**：涉及 macOS / IOKit / SMC / 内核计数字段语义时，先查源码并用 `siprobe` 实机验证；注释、文档与 Git 提交信息统一使用简洁平实的中文，直陈事实、口径与实测证据，不堆砌空话术语。

## 6. 构建、测试与数据隔离

日常验证命令：

```bash
# 运行全部单元测试（改动 SiLensCore 算法、口径或存储时必须补充可证伪的正反例单测）
swift test

# 使用命令行工具核对机器信息、电源轨读数或测量进程自身开销
swift run siprobe info
swift run siprobe sample 3
swift run siprobe bench
```

**数据隔离要求（重要）**：开发试跑 App、验证基础模式或用 `siprobe fill-history` 灌入合成历史压测时，**必须通过 `SILENS_DATA_DIR` 指定临时数据目录**，严禁读写或污染本机正在运行的真实历史数据库：

```bash
# 隔离数据目录试跑当前芯片模式
SILENS_DATA_DIR=/tmp/silens-test swift run SiLens

# 模拟无芯片配置机型，验证“基础模式”退化行为
SILENS_PLATFORM=t9999 SILENS_DATA_DIR=/tmp/silens-test swift run SiLens
```

构建发布包（产物输出至 `dist/`，可用 `VERSION`、`SIGN_ID` 覆盖默认版本与临时签名）：

```bash
scripts/build_dmg.sh
```
