# SiLens 0.3 方案：把看板的前三块搬进原生 App

2026-12-15（第二稿，按第一轮评审和用户的新决定修订，待 Gemini 复审）

## 结论

把 `mac-perf-dashboard` 的前三个模块（Overview、整机功耗散热与降频、各 App 使用情况）搬进 SiLens，字段、提示文字、配色和看板一致。第四块“性能剖析”不做。

已经定下来的事（2026-12-15 用户决定，不再讨论）：

1. **逐 App 功耗全部换成看板的算法**（`apppower.py`：按应用组的模型能耗比例分），实时页、耗电排行、耗电诊断都用它，现有的 `Apportion` 退役。
2. **四层护栏保留**，AGENTS.md §5、§4 按 2.4 节的措辞改写（方案通过后由主控改，本方案不动该文件）。
3. **看板跟着改**，两边要算出同一组数。看板要改什么见第 13 节，验证时对的是改过之后的看板。
4. **旧算法的历史在升级时删掉**，一次性迁移，见 3.3 节。
5. **采样和看板一样**：功率、温度、频率每 5 秒一个点，逐 App 每 30 秒一次，窗口开没开都采。
6. **中英双语**，带语言切换，英文文案用 `static/index.html` 里现成的。
7. **界面布局**：侧栏分三组，实时 {Overview、功耗散热与降频、各 App} / 长期 {耗电诊断、耗电排行} / 高级 {电源轨读数}；原来的“分解”并进第二页。工具栏放共用时间窗（15 分钟 / 1 小时 / 6 小时 / 24 小时 / 7 天）和整机瓦数。默认窗口 960×680。
8. **自身开销现阶段不是硬约束**（AGENTS.md §3 已改）。每个新采集项记下大致开销和以后能省在哪。“窗口不可见时界面不刷新”“菜单栏读数和主窗口状态隔离”两条照旧。
9. **电池健康**用“满充容量 ÷ 设计容量”，不起 `system_profiler`。

## Round 1 修订记录

第一轮评审（`.collab/response.md`）结论是不通过，六条必须改。逐条的落点：

| 必须改 | 内容 | 改在哪 |
| --- | --- | --- |
| 1 | 系统账户识别和身份归并：以应用组 id 为主键、按 UID 分三类、不落 `bin:pid` 键 | 3.1、3.2；`apps` 表的 `is_sys` 在 7.2 |
| 2 | 护栏的数学边界：纯 ANE 负载不被低活动规则吞掉；没有 CLPC 时按 P/E 簇分别扣留、不用合并时间比；所有除法防 0；GPU 比例封顶；首拍和重建基线后的应用组基线 | 2.1 第 3 步、2.3 |
| 3 | 漏掉的字段和公式：rusage 的缺页等待、换入、最忙进程、等效频率、逐进程中断唤醒 / 内存 / 磁盘；系统组的 `p_share`；混合组；充电时的损耗；芯片 JSON 的模板语法和 HTML；`PMP / Energy Counters`；内存公式里 speculative 页重复计数；网卡计数 | 4.2、4.3、4.4、4.6、5、6 |
| 4 | 存储：老库迁移、`compact` 和 `clearAll` 覆盖新表、`PowerRow.apps` 的门槛和前 40 截断、24 小时和 7 天查询合并没落盘的增量 | 3.3、7。第一稿的 `thermal_levels` 表取消，并进分钟表 `payload` 的 `"lv"`（7.3）；老库的 App 表按用户决定删掉重建，所以不用 `ALTER TABLE` |
| 5 | 热压力通知间隔不到 1 秒时的处理；限速判断按 `dt` 累计 | 1、4.5 |
| 6 | 验证：逐 App 对数分稳态段和专项单测；温度限定稳态并加 M1 断言；补三条单测 | 12 |

建议改里采纳的：私有符号在 `CSys` 里用 `dlopen` / `dlsym` 找、应用组账用加大的缓冲区（第 5 节）；IOReport 整段用 C 写（第 5 节，原 Q11）；温度键不进每秒那一档（第 1 节）；电源状态统一用 `src`（4.3）；跳变归因的文案不照搬“GPU 时间不是功率”（4.4）；`AppInfo` 的英文说明和以 `AppKey` 作字典键（第 8 节）；分钟表用 `payload`（7.3，原 Q9）；空闲判断用屏幕点亮状态而不是“其他 > 1.5 W”（2.2，原 Q4）。

## 1. 采样节奏

三种节奏加一种事件，窗口开没开都一样：

| 节奏 | 读什么 | 产出 |
| --- | --- | --- |
| 每 1 秒 | SMC 功率键（整机、主轨、适配器输入、各路电源轨）。现在是 2 秒，改成和看板一样 | 累加，供 5 秒点取平均 |
| 每 5 秒（一个“点”） | 上面的平均；USB 向外供电；IOReport 一次取样并和上次相减（簇和 GPU 的档位停留、CLPC 模型能耗、内存带宽、片上各域能耗）；SMC 温度键读一遍；热压力等级；磁盘和网络累计字节；亮度；屏幕是否点亮；电池 | 一行 `PointRow`，带真实 `dt` |
| 每 30 秒（一个“分摊周期”，取证时 5 秒） | 应用组账、逐进程 rusage、每核 tick、内存统计、窗口和四态；用这一周期里各点按 `dt` 加权的电源轨平均和 CLPC 能耗做分摊 | 一行 `PowerRow`（现有类型，带各 App 记录） |
| 事件 | 热压力等级变化（`notify` 键 `com.apple.system.thermalpressurelevel`）；现有的电源插拔、锁屏、熄屏、入睡 | 截断当前点；现有事件照旧同时截断分摊周期 |

说明：

- 取证节奏（异常时分摊周期缩到 5 秒、持续 2 分钟）是 0.2 已有的，这里保留。它和“逐 App 每 30 秒”的决定有出入，要用户确认是保留还是去掉（去掉的话 `Findings` 的取证触发一并删）。
- 分摊周期的起止落在点的边界上：周期结束时先结束当前点。电源插拔等事件截断出的短点、短周期都带真实 `dt`，后面所有统计按 `dt` 加权。
- 温度键（M5 上约 55 个）只在每个点结束时读一遍，不进每秒那一档。`ChipProfile.wants(_:)` 分成“每秒读的功率键”和“每点读的温度键”两个集合。
- 看板上写“最近 30 秒平均”的地方，SiLens 取最近 30 秒内各点的 `dt` 加权平均，和看板同一个算法。
- **热压力通知的处理**（必须改 5）：回调一律串行派发到采样队列。先比对 `newLevel != currentLevel`，不同就无条件往 `thermal_events` 记一条（启动后第一次读到的等级和库里最后一条的 `to` 不同，也补记一条，时间记成现在）。然后看当前点已经过了多久：≥ 1 秒就按旧等级结束这个点、再切到新等级；不到 1 秒就只改当前点的等级，不结算（不到 1 秒的旧等级片段忽略，事件不丢）。热压力通知不截断分摊周期：等级表用的是 5 秒点。

各时间窗用什么数据：

| 时间窗 | 曲线、等级表、三段 Wh、平均功率 | App 表的“累计能耗” |
| --- | --- | --- |
| 15 分钟 / 1 小时 / 6 小时 | 内存和原始分片里的点（保留 6 小时） | 内存和原始分片里的 `PowerRow.apps` |
| 24 小时 / 7 天 | 分钟表（保留 7 天）加上还没落盘的增量 | `app_hours`（保留 30 天）加上还没落盘的增量 |

App 表其余各列始终是最近一个分摊周期。走势用内存里最近 60 个周期的 CPU 占用，App 启动后一直记。

## 2. 逐 App 功耗

### 2.1 算法（每个分摊周期算一次，纯函数 `AppPower.run`）

输入：四路电源轨 r ∈ {P 核、E 核、CPU 缓存、GPU} 这一周期的平均实测功率 `w_r` 和底数 `f_r`；每个应用组 c 这一周期的增量（都除以 `dt`）：CPU 模型功率 `Ecpu_c`（`energy`）、GPU 模型功率 `Egpu_c`（`gpu_energy_nj`）、ANE 模型功率 `Eane_c`（`ane_energy_nj`）、P 核时间 `tp_c`（`cpu_ptime`）、E 核时间 `te_c`（`cpu_time − cpu_ptime`）、GPU 时间；每核 tick 算出的两簇忙碌时间 `busyP`、`busyE`；CLPC 给的 `M_cpu`、`M_gpu`、`M_ane`（读不到时为空）；GPU 档位停留算出的在跑比例。

记 `ΣEcpu`、`ΣEane`、`ΣEgpu` 为全部应用组之和，`W = ΣEcpu + ΣEane`。

1. 每一路：`dyn_r = max(0, w_r − f_r)`，`min(f_r, w_r)` 记“底数”。`dynCPU = dyn_P + dyn_E + dyn_缓存`（ANE 和 P 核共用一路，所以这部分是 CPU + ANE）。
2. **低活动不分**（护栏 2）：`busyP + busyE < 0.01 × dt` **并且** `ΣEane < 0.05 W`（有 CLPC 时还要 `M_ane < 0.05 W`）时，`dynCPU` 全部记“未列出”，CPU 一侧到此为止。只有 CPU 闲、ANE 在跑时不算低活动。
3. **可分的 CPU 功率 `attrCPU` 和比例系数 `k`**：
   - `W == 0`：`dynCPU` 全部记“未列出”。
   - 有 CLPC：`denCPU = max(ΣEcpu, M_cpu) + ΣEane`，`k = dynCPU / denCPU`。`M_cpu > ΣEcpu` 的差额自然留在“未列出”，这是内核、中断和整组在周期内生灭的进程的份额。
   - 没有 CLPC（护栏 1）：按簇先扣留不属于任何应用组的份额，再合并。
     - E 核：`attrE = busyE > 0 ? min(1, Σte / busyE) : 0`，扣留 `holdE = (1 − attrE) × dyn_E`。
     - P 核：ANE 不产生 CPU tick，所以只对 `dyn_P` 里属于 CPU 的份额扣：`holdP = (busyP > 0 ? max(0, 1 − Σtp / busyP) : 0) × dyn_P × (ΣEcpu / W)`。
     - 缓存：`holdS = (dyn_P + dyn_E) > 0 ? dyn_缓存 × (holdP + holdE) / (dyn_P + dyn_E) : dyn_缓存`。
     - `attrCPU = dynCPU − holdP − holdE − holdS`，`k = attrCPU / W`。
   - **比例封顶**（护栏 3）：`k = min(k, capFactor)`，`capFactor` 初值 1.5。
4. 每组：`cpuW_c = k × (Ecpu_c + Eane_c)`，其中 `aneShareW_c = k × Eane_c`。
5. GPU：在跑比例 < 1% 或 `ΣEgpu == 0` 时 `dyn_GPU` 全部记“未列出”。否则 `denGPU = max(ΣEgpu, M_gpu ?? 0)`，`k_gpu = min(dyn_GPU / denGPU, capFactorGPU)`（初值 1.5），`gpuW_c = k_gpu × Egpu_c`；再做峰值封顶（护栏 4）：配置里有 `gpuPeakWatts` 时 `gpuW_c ≤ gpuPeakWatts × 1.2 × min(1, GPU 时间占比)`。
6. `未列出 = Σdyn − Σ(cpuW_c + gpuW_c)`，恒 ≥ 0。

`cpu_ptime`、`cpu_time` 的单位是 mach tick，要先换成秒再和 `busyP`、`busyE` 比。看板到现在没读过 `cpu_ptime` 这个字段，所以实现第 1 步先用 `siprobe coalitions` 验证：跑一个 P 核满载，看 `Σtp` 和 `busyP` 是否对得上。如果它读出来是 0 或明显不对，P 核时间改用 `cpu_time × cpu_pcycles ÷ cpu_cycles` 近似（周期数这两个字段看板已经在用），两边用同一个退路。

守恒：各应用组 + 未列出 + 底数 = 四路实测之和，按构造成立，单测断言误差 < 1e-9。所有除法的分母都先判 0，输出里不允许出现 NaN 或负数，单测覆盖全 0 输入。

实机数（2026-12-15 17:12 看板 `/api/snapshot`）：四路实测 1.351 W = 底数 0.119 + 表里列出的 0.828 + 未列出 0.404。这份快照里 `k = 0.83`（`WindowServer` 分到 0.0594 W，模型给它 0.0713 W），GPU 一侧 0.36。拿看板最近 2000 行分钟日志粗算 `k` 的上界（三路减当前底数，除以 CLPC 的 CPU + ANE 模型值）：中位数 0.58，第 95 百分位 1.04，第 99 百分位 1.21，个别分钟模型值接近 0 时到几十。评审给的满载数：跑满 ANE 时 M5 / M1 的 `k` 约 0.81–0.86，GPU 满载时 `k_gpu` 约 0.73 / 0.91。所以两个封顶取 1.5 在正常负载下不触发，拦的是模型值接近 0、电源轨读数因底数漂移不为 0 的时刻。

标记：有芯片配置时 App 的功耗标“推断”（瓦数来自实测的电源轨，归到哪个 App 是按模型比例分的）；ANE 一列和悬停里的模型对照值标“估算”。

### 2.2 底数（纯函数 `Floors`）

逐路降级，绝不拿忙的样本当底数：

| 来源 | 条件 | 取值 |
| --- | --- | --- |
| `log` | 最近 7 天分钟表里，这一路“确实空闲”的分钟 ≥ 10 个 | 这些分钟的第 25 百分位，每小时重算 |
| `recent` | 最近 6 小时的点里，这一路空闲的点累计 ≥ 2 分钟 | 第 20 百分位 |
| `default` / `zero` | 以上都不够 | 芯片配置的 `floorDefaults`；没有配置就是 0 |

“确实空闲”的门槛（平均同时在跑的核数、GPU 折算使用率）：P 核 < 0.20；E 核 < 0.80；缓存要 P、E 同时满足；GPU < 0.12；内存和主轨其余还要求屏幕点亮且 P < 0.25、E < 0.90、GPU < 0.12。内存、主轨其余的底数只给 Overview 的“功率拆解”用，不参与 App 分摊。

和看板现在的代码有两处不同，看板跟着改（第 13 节）：分位数按每行覆盖的秒数加权；“屏幕点亮”用显示器的实际状态（内置屏或外接屏有一个没睡），不用“其他 > 1.5 W”。后者的原因是 M5 在 0%–30% 亮度下“其他”只有 0.86–1.12 W，一直用低亮度的人内存和主轨其余永远攒不到空闲样本。

现有的 `Baselines`（24 小时空闲周期的中位数）和芯片配置里的 `idleBaselines` 由它取代。`idleBaselines` 字段继续能读，只在没有 `floorDefaults` 时当初值。表头提示里的旧说法（“最闲的 10% 分钟的功率中位数”）按现在的算法改写，两边同步。

### 2.3 应用组的基线（必须改 2 的第三点）

应用组 id 开机起单调递增。采样器记 `maxSeenID`：

- App 启动后的第一次采样、每次重建基线（睡眠唤醒后的 `resetPeriod(dropBaselines: true)`）后的第一次采样：只记下每个组的累计值和 `maxSeenID`，不产出任何增量。
- 之后连续的周期里：上次见过的组，增量 = 这次 − 上次（计数回退时取 0）；`id > 上次的 maxSeenID` 的组是这一周期里新建的，从 0 计；`id ≤ maxSeenID` 却不在上次快照里的组（枚举时的竞争）只记基线、不产出增量。
- 上次有、这次没有的组（整组退出）：它最后一段的能耗读不到，留在电源轨读数里，落进“未列出”。

### 2.4 对 AGENTS.md 的改动

逐项对照原 §5 防的事：

| 原来防的事 | 新算法下 | 靠什么 |
| --- | --- | --- |
| root 和系统账户的进程读不到 | 应用组账不带 root 也读得到，成为有名字的系统行 | 3.1 的 UID 分类；系统行不给“退出它”的建议 |
| 内核线程、中断 | 不在任何应用组里 | 有 CLPC 时靠分母里的 `M_cpu`；没有时靠护栏 1 的按簇扣留 |
| 周期内生灭的短命进程 | 应用组账包含组内已退出的进程；整组在周期内生灭的看不到 | 同上，落进“未列出” |
| 别的登录用户 | 应用组账读得到 | 合并成不具名的“其他用户”，计入“未列出” |
| 底数漂移放大到碰巧在跑的 App | — | 护栏 2（低活动不分）、护栏 3（`k`、`k_gpu` 封顶） |
| GPU 客户端退出后转嫁 | 应用组的 GPU 账包含已退出的进程 | 护栏 3 的 `k_gpu`、护栏 4 的峰值封顶 |

§5 第一条改成评审给的收紧后的措辞（用户已同意）：

> **功率守恒与防转嫁**：各路电源轨分摊前先扣空闲底数；CPU（含共用电源轨的 ANE）与 GPU 的分母分别取“全部应用组模型能耗之和”与“芯片 CLPC 模型总量”中的较大值（读不到 CLPC 时，CPU 侧按 P/E 各簇应用组时间占该簇总忙碌时间的比例分别扣留未归属份额），并保留极低活动不分摊与模型比例/峰值封顶；分不下去的部分记入“未列出的进程和内核”单列，其他登录用户合并为不具名行，**严禁将未归因算力或底数漂移归一化转嫁给碰巧在跑的 App**。

§4 的 `SiLensCore` 括号说明里 `Apportion` 换成 `AppPower`，并加一句：新 C 目标 `CSys` 里和内核对接的结构体同样严禁用 Swift 重写。

### 2.5 基础模式

没有芯片配置就没有四路电源轨，各应用组直接显示模型功率（CPU + GPU + ANE），标“估算（内核模型，未经电源轨校准）”，只用来排先后。存储里用单独的 `mode`，不做隐形耗电门槛判定和续航换算（沿用 §5）。

## 3. 身份、状态和历史数据

### 3.1 应用组是归组的第一主键（必须改 1）

每个分摊周期建一张 `cid → GroupIdentity` 表（`cid` 来自 `proc_pidinfo(PROC_PIDCOALITIONINFO)`，pid → cid 缓存到进程退出）。**顺序是先按 3.2 分类、再定键**：

- 其他用户的组不调 `resolve()`，直接归到“其他用户”，不会和当前用户的同名 App 并成一行。
- 系统账户的组用自己的键 `sys:<可执行文件名>`（`WindowServer` 沿用现有的 `com.apple.WindowServer`），不走“责任进程”和父进程链，所以不会并进某个用户 App，一个键是不是系统账户是确定的。
- 当前用户的组按下面的规则定键。

- **当前用户的组的键**：组里 pid 最小、且路径在 `.app` 里的进程，经现有 `IdentityResolver.resolve()` 得到的 `AppKey`；没有 `.app` 进程就取 pid 最小的进程。每个 `cid` 只算一次，组活着就不重算。
- **组内进程一律用所属组的键**：`ProcessSampler` 的逐进程数据、窗口可见性（窗口 pid → cid → 键）、二级明细 `app_exe_hours`，凡是取得到 `cid` 的进程都不再各自调 `resolve()`。这样同一行的 CPU%、IPC、内存和功耗、GPU%、磁盘、唤醒一定来自同一批进程。
- 当前用户的几个 `cid` 得到同一个键（比如独立成组的 XPC 服务经“责任进程”解析回宿主 App）就合并成一行，四态取其中最靠前的状态（前台 < 窗口可见 < 后台 < 无人值守）。
- 取不到 `cid` 的进程（极少）按现有规则单独解析。
- **不落随机键**：组里一个路径都读不到、连进程短名也读不到时，不生成 `bin:pid <n>` 这种键。这样的组这一周期的能耗照常进分母，分到的功耗记“未列出”，不进 `app_hours`、`apps`。

### 3.2 三类归属

按组里读得到 `proc_bsdshortinfo` 的进程的 UID 集合判断：

| 类别 | 条件 | 处理 |
| --- | --- | --- |
| 当前用户的组 | 有进程 `uid == getuid()` | 正常成行。里面还有读不到 rusage 的进程时是“混合组”，见 4.6 |
| 其他用户 | 没有当前用户的进程，但有 `uid ≥ 500` 且不是 `nobody`（`UInt32(bitPattern: -2)`）的进程；`WindowServer` 除外 | 合并成一行“其他用户”，不显示名字，分到的功耗计入“未列出”，不落盘 |
| 系统账户 | 其余（全是 `uid < 500` 或 `nobody`） | 成行，键是 `sys:<名字>`，标“系统账户”（绿色）；`isSystemAccount = true` 存进 `apps.is_sys` |

`Findings` 对 `isSystemAccount || AppKey.isSystem` 的行一律不出“退出 App”类的诊断。`AppKey.isSystem` 那 13 个硬编码名字保留，只当读不到 UID 时的退路。

名词：看板的“可见 App / 后台进程 / 系统账户”（名称三色）里，“可见 App”指有 Dock 图标，用 `NSWorkspace.runningApplications` 的 `activationPolicy == .regular` 判断，不起 `lsappinfo` 子进程。SiLens 原有四态里的“可见”指窗口没被盖住。两套都保留，实时页写“可见 App”，长期页写“窗口可见”。

### 3.3 代码和历史数据的迁移

代码：

- `Apportion.swift` 换成 `AppPower.swift`，旧文件和它的单测删掉，换成新算法的正反例。
- `Sampler`：`GPUClients`（IORegistry 的 GPU 客户端时间）不再参与分摊，GPU 时间和能耗都取应用组账；类保留给 `siprobe gpu` 对照。`ProcessSampler` 保留，供二级明细和 App 表的逐进程列用。
- `Findings`：查询只取新 `mode`；系统账户的判断见 3.2。
- 这三条门槛是在旧算法的数上定的，换算法后用实机数据重看，初值先不动：隐形耗电的 0.5 Wh / 30 分钟；界面合成规则的“`WindowServer` 分到的 GPU 功率 ≥ 0.4 W”；取证触发里“GPU 活跃功率分给前台 App 的不到一半”。

历史数据（用户决定：旧算法的历史升级时删掉）。库的版本用 `PRAGMA user_version`，0.2 的库是 0，0.3 是 1。打开库时版本是 0 有两种情况：库里没有 `app_hours` 表，是全新的库，直接按新结构建表、把版本设成 1；有 `app_hours` 表，是 0.2 的库，做一次迁移（下面的 `DROP`、`DELETE`、`UPDATE` 都只在对应的表存在时执行）：

1. 先删 `raw/` 下全部 `raw-*.jsonl`（里面的 App 记录是旧算法的，只有 6 小时）。删文件可以重复做，放在事务外。
2. 一个事务里：
   - `DROP TABLE app_hours`、`app_exe_hours`、`apps`，按 7.2 的新结构重建；
   - `DELETE FROM hour_blocks WHERE block IN ('sys', 'idle')`（“系统和读不到的进程”“空闲底数”是旧算法的产物）；
   - `UPDATE hours SET glass_s = 0, glass_wh = 0`（界面合成规则用的是旧算法分给 `WindowServer` 的 GPU 功率）；
   - 删 `meta` 里旧的底数学习样本；
   - 建 7.2、7.3 的新表；`meta` 记下迁移时刻；
   - `PRAGMA user_version = 1`。
3. 事务失败就整体回滚，库保持 0.2 的样子（第 1 步删掉的 6 小时原始分片已经没了，不恢复），这次启动不写历史并在界面上报错，下次启动重试。

保留不动的：`hour_blocks` 里各模块、整机、USB、“其他”的能量（电源轨实测，和分摊算法无关）；`hours` 的其余列；`sleeps`；`ignores`（键是 bundle id，不变）；屏幕曲线的桶。

迁移之后：新算法写 `mode = 2`（电源轨 + 应用组比例）和 `mode = 3`（基础模式的模型值），不复用 0 和 1，免得旧版本再打开这个库时写进来的行混进去；新的未归属和底数写成 `unlisted`、`floor` 两个块 id。排行和诊断页在所选时间段早于迁移时刻时注明“逐 App 的数据自某日某时起”，7 天类的结论在数据不足时只报事实、不报省电量。README 的更新说明里写明“升级到 0.3 会清掉逐 App 的历史，整机和各模块的历史保留”。

## 4. 字段清单

“看板来源”写文件和系统接口，“SiLens”写用现有类型还是新增。“点”表示每 5 秒采，“周期”表示每 30 秒采。**全部不需要 root。**

### 4.1 Overview 卡片一：每核占用 · GPU · ANE

| 字段 | 看板来源 | SiLens | 节奏 | 依赖芯片配置 |
| --- | --- | --- | --- | --- |
| 几个核在忙、总占用、每核柱子（P 橙、E 青） | `collector.cpu_ticks`（`host_processor_info`）；核的类型按下标切 | 扩展 `CPUTopology` 给出每核占用；类型用现有的 IORegistry `cluster-type` 表 | 周期 | 否 |
| GPU 柱子、GPU 使用率（按满频折算） | `thermal_helper.c`：IOReport “GPU Stats / GPU Performance States” 的 `GPUPH`；使用率 = 在跑比例 × 平均频率 ÷ 最高频率 | 新 `IOReportSampler` + `DVFS` | 点 | 否 |
| ANE 柱子、ANE 功率（模型）和占满载的比例 | CLPC 隐藏通道的 `ane`；满载值 `peaks.aneModelW` | CLPC 订阅；读不到时用各应用组 ANE 模型值之和（周期），仍没有就显示“读不到” | 点 | `clpc`、`peaks.aneModelW` |
| 用户可见的 App / 用户不可见的：CPU 占比、P 和 E 的 IPC、空闲唤醒、最忙的一组及其 CPU / GPU / ANE 占比 | `apppower.groups_summary`（应用组账的 `cpu_time`、`cpu_instructions/cycles`、`cpu_pinstructions/pcycles`、`platform_idle_wakeups`）。“不可见”的 CPU 取 max(各组之和, 全机 − 可见)，把内核和中断算进去 | 新 `Coalitions` + 纯函数 `GroupsSummary` | 周期 | 悬停里的峰值用 `peaks.ipcP/ipcE` |
| P 核、E 核频率和占最高频率的比例 | IOReport “CPU Stats” 组里名为 `PCPU`、`ECPU` 的簇通道，各档位停留时间按在跑的时间加权；带序号的 `PCPU0…`、`ECPU0…` 是每核通道，各核不空闲的比例相加得“平均几个核在跑” | `IOReportSampler` + 纯函数 `clusterFrequency` | 点 | 否（档位数和表对不上时只给占用） |

### 4.2 Overview 卡片二：内存 · 磁盘 · 网络

| 字段 | 看板来源 | SiLens | 节奏 |
| --- | --- | --- | --- |
| 内存压力（正常 / 警告 / 危急） | `sysctl kern.memorystatus_vm_pressure_level`（1 / 2 / 4） | 新 `SystemStats.memory()` | 周期 |
| 构成条和图例、已用 / 可用 | 起 `vm_stat` 子进程 | `host_statistics64(HOST_VM_INFO64)`，公式见下 | 周期 |
| 压缩 / 解压、换入 / 换出（MB/s） | `vm_stat` 累计值求差 | 同一次调用的累计字段求差 | 周期 |
| 内存带宽 读 / 写 | IOReport `PMP / DRAM Bandwidth`（M1，字节计数），没有时退到 `PMP / DCS BW`、`PMP / Bandwidth`（M5，直方图取档位中点） | `IOReportSampler`，有哪个用哪个 | 点 |
| 磁盘 IO 读 / 写 | IORegistry `IOBlockStorageDriver` 的 `Statistics`（`Bytes (Read)`、`Bytes (Write)`，64 位） | `SystemStats.disk()` | 点 |
| 网络 IO 下行 / 上行 | `getifaddrs` 的 `if_data` | `SystemStats.net()`，规则见下 | 点 |

内存公式（必须改 3 的第 4 点）。`vm_statistics64` 的 `free_count` 和 `external_page_count` 都已经包含 `speculative_count`，而 `vm_stat` 打印的 “Pages free” 是减掉之后的值，照字面相加会把它算两遍。页数换成 GB 之前先算：

- `free = free_count − speculative_count`
- `app = max(0, internal_page_count − purgeable_count)`
- `cached = external_page_count + purgeable_count`
- `available = free + cached`
- `wired = wire_count`，`compressed = compressor_page_count`
- 构成条五段：App、内核锁定、压缩器、缓存、空闲（= `available − cached`）；已用 = `app + wired + compressed`

网络计数（第 5 点）：只取 `sa_family == AF_LINK` 且接口名以 `en` 开头的接口（排除 `lo0`、`utun*`、`awdl0`）。`ifi_ibytes`、`ifi_obytes` 是 32 位无符号数，满 4 GB 回绕，求差用 `UInt32` 的环绕减法 `cur &- prev`，再换成 `Double`。5 秒一个点时，速率要到约 6.9 Gbit/s 才会在一个点内绕满一圈而分不清，够用。

### 4.3 Overview 卡片三：功耗 · 温度 · 续航，和“功率拆解”

| 字段 | 看板来源 | SiLens | 节奏 | 依赖芯片配置 |
| --- | --- | --- | --- | --- |
| 整机功率 | SMC `PSTR`，每秒读、5 秒平均 | 点里的 `total`；工具栏的数用最近 30 秒的点 | 点 | `keys.total` |
| 电量条、百分比、剩余 Wh、充电状态 | `ioreg AppleSmartBattery` | 现有 `Battery.state()` | 点 | `batteryNominalVolts` |
| 平均功率、醒着时长、用电量（按时间窗） | 分钟日志 + 5 秒点，按覆盖秒数加权 | 点 / 分钟表按 `dt` 加权 | — | 否 |
| 续航（按最近 15 分钟功率；悬停有最近 1 分钟和系统估计） | 剩余 Wh ÷ 平均功率；`TimeRemaining` | 现有 `refreshRemaining` 扩展 | — | 否 |
| 热压力等级和已持续多久 | `notify_get_state` | 新 `Thermal`（事件） | 事件 | 否 |
| 机身表面、CPU / GPU、电池温度 | SMC `TVS0/1`、`Tp*` / `Tg*`、`TB?T`，各组取最大；M1 的 GPU 退到 IOHID | 新 `Temperatures`，键表在芯片配置 | 点 | `temperature.*` |
| 屏幕亮度 | `DisplayServicesGetBrightness(CGMainDisplayID())` | 现有 `Brightness.get()`（读内置屏） | 点 | 否 |
| USB-C 对外供电 | `AppleSmartBattery` 的 `PowerOutDetails` | 现有 `USBOut.watts()` | 点 | 否 |
| 电池健康 / 循环，悬停有满充、设计容量和设计循环数 | 满充 ÷ 设计容量 | `Battery` 扩展：`AppleRawMaxCapacity`、`DesignCapacity`、`CycleCount`、`DesignCycleCount9C` | 点 | 否 |
| 功率拆解：底数 / 随负载 / 外部三段的瓦数、占比、时间窗里的 Wh；每段的分项 | `index.html` 的 `pwSummary`、`segRow` | 纯函数 `PowerSegments`（输入一个点和各路底数），对时间窗里每行算一次再按 `dt` 累加 | — | `floorDefaults`、`acInputLoss`、`usbBoostLossWatts` |
| 底数来源说明 | `floor_src`、`floor_per` | `Floors` 的输出 | — | 否 |
| 顶上一行结论（新增） | 无 | 纯函数：整机多少瓦、最费电的是谁、有没有在限速 | — | 否 |

接电源时的损耗（必须改 3 的第 2 点），照看板 `index.html` 的算法，改 `Breakdown.lossEstimates`：

- 点里新增 `acIn`：适配器输入功率（`keys.acInput`，M5 / M1 都是 `PDTR`），读不到为空。
- 电源状态一律用 `src`（0 用电池 / 1 接电源不充 / 2 正在充电，来自 `AppleSmartBattery`），不再按某个功率键是否小于 0.5 W 去猜。
- `src ≠ 0`（**包括正在充电**）且配置里有 `acInputLoss` 时：`acLoss = perWatt × max(0, max(total, acIn ?? 0) − freeBelowWatts)`。`usb > 0.05 W` 时 `usbLoss = usbBoostLossWatts`。
- 两项之和超过“其他”时按比例缩小到刚好等于“其他”（“其他”为负时两项都是 0），所以“屏幕等”不会是负数。
- `src == 2` 时这一格叫“电源与充电损耗”，`src == 1` 时叫“电源输入损耗”，都标“估算”。

现在的代码在充电时返回 0，升级后充电时段的 `acLoss` 块会变大、“其他”相应变小，这是有意的改动；充电时这个估算没有单独实测过，提示里照看板写明“电池正在充电的情况没有实测过，那时整机和‘其他’不可信”。

### 4.4 第二页：整机功耗

| 字段 | 看板来源 | SiLens | 依赖芯片配置 |
| --- | --- | --- | --- |
| 分解树（整机 → 主轨 → 各部件 / 主轨其余；主轨之外 → USB、两项损耗、其他），每格带标记 | `pwSummary` | 现有 `TreeView`、`Breakdown`，补副标题和悬停说明 | `blocks`、`notes` |
| 树下的说明条（电源状态、亮度、磁盘网络流量、接电源时的提示；各块的补充说明） | `pwCtx`，文字来自配置的 `ui.notes`，带占位符 | 新，见第 6 节的 `liveNotes` | `liveNotes` |
| 堆叠图（各块随时间），悬停读数，拖选一段做对比 | `pwDraw`、`pwBuckets` | 现有 `ChartView`、`ChartBucket`，数据改用点，时间窗放开到 7 天 | `blocks` 顺序 |
| 自动找到的跳变（前后 4 分钟相差 ≥ 0.8 W 且 ≥ 15%，最多 6 个） | `pwJumps` | 现有 `Attribution.jumps`，口径相同 | 否 |
| 跳变归因：各块前后差、亮度和 USB 变化、多用了电的 App | `attrib.compare` | 现有 `Attribution.compare`、`AttributionView`；App 部分只有 6 小时内有 | 否 |
| 明细表：每块的现值、占整机、来源和依据 | `pwTable` | 现有 `BreakdownDetail`，补“来源和依据”列 | `blocks[].note` |
| 屏幕标定曲线 | `pwCalib` | 现有 `ScreenModel`（配置里的标定优先，其次自学曲线），画成小图 | `screen` |
| 其他有读数的部件（前 8 路 + 其余合计） | `pwRails` | 现有 `RailsView` 的数据，这里只列摘要 | `railPattern`、`keyNotes` |
| 标记说明和模型对照一行 | 页面文字；CLPC 的 `m_cpu`、`gpu_model`、`m_dram`、`m_pkg`；M1 上还有 `PMP / Energy Counters` 的 `SOC_REST`、`DISP`、`GPU SRAM`、媒体引擎 | 文字照搬；数值来自 `IOReportSampler` | `clpc` |

跳变归因有一处口径不同：看板比的是两段里各 App 的 CPU 占用和 GPU 时间，SiLens 比的是分到的瓦数（`cpuW`、`gpuW`）。所以看板归因表下面那句“GPU 时间不是功率”不搬，换成说明这两列是分摊后的功率。

IOReport 的 “Energy Model” 组（带不带 root 计数器都是冻结的）不搬，只保留那句说明。

### 4.5 第二页：散热与降频

每个点记下的热数据（`PointRow.th`，和看板 `/api/thermal` 的列一一对应）：`level`、`pGHz`、`pCap`、`pBusy`、`eGHz`、`eCap`、`eBusy`、`pCores`、`eCores`、`gpuBusy`、`gpuGHz`、`gpuUse`、`tP`、`tE`、`tSkin`、`tPalm`、`tBatt`、`tGpu`、`tAne`。

| 字段 | 看板来源 | SiLens |
| --- | --- | --- |
| 四张卡片：热压力等级（已持续多久）；P 簇频率 平均 / 用到的最高档（硬件上限）；E 簇同；`TVS0/1` | `thSummary`：最近 30 秒，频率和温度取平均，最高档取最大，等级取当前 | 最近 30 秒的点，平均按 `dt` 加权。“用到的最高档”要求占运行时间 ≥ 2% |
| 曲线：频率（P、E 簇平均）、温度（各组最大值）；顶上的等级色带和离开 Nominal 的底色；空白表示睡眠 | `thDraw`、`thBuckets` | 新 `ThermalChartView` |
| 悬停浮窗：各簇频率、最高档、平均几个核在跑；功率；各组温度 | `thHover`；功率一行里 P 核、E 核用 rusage 能耗（只含当前用户的进程，偏小） | 同上。P 核、E 核功率改用电源轨实测，看板同步改（第 13 节） |
| 各等级下的表现：时间占比、P 簇占满时平均 GHz、占满时用到的最高档、整机平均 W | `thSummary`：只统计平均 ≥ 0.75 × P 核数个核在跑的行，按覆盖秒数加权 | ≤6 小时用点；更长用分钟表里按等级分开存的累计（7.3） |
| 等级变化记录（最近 8 条，每条持续多久） | `thermal.py` 的 `events` | `thermal_events` 表 |
| “整机性能被限制”提示 | `thermal.clamp_state` | 纯函数 `Thermal.clamp(points:)`，见下 |

限速判断（必须改 5）纯按 `dt` 累计，不数行数：从最新的点往前，取连续满足 `(pCores ?? 0) < 0.05 && eCap != nil && eCap! <= eFloor × 1.01` 的点；要求这些点的 `Σdt ≥ 60` 秒；再要求其中最近 60 秒覆盖的那一段里 `eCores` 的 `dt` 加权平均 ≥ 1.0。`since` 取这一串里最早那个点的开始时刻（`ts − dt`）。`eFloor` 是 E 簇档位表的最低档。

### 4.6 第三页：各 App 使用情况

主行一行一个键（3.1），可展开看子进程。默认显示 7 列（App、判定、CPU、GPU、功耗、内存、空闲唤醒），其余用 SwiftUI `Table` 的列自定义打开；选中一行时在下方的检查条里列出全部字段。全部每周期更新。

`ProcDelta` 要从 `rusage_info_v6` 里多取的字段（必须改 3 的第 1 点；字段名在实现时对 SDK 的 `<sys/resource.h>` 核一遍）：`ri_instructions`、`ri_cycles`、`ri_pinstructions`、`ri_pcycles`、`ri_runnable_time`、`ri_page_wait_time_mach`、`ri_pageins`、`ri_interrupt_wkups`、`ri_phys_footprint`、`ri_diskio_bytesread`、`ri_diskio_byteswritten`。P 核时间、总 CPU 时间、内核能量、空闲唤醒现在已经在取。

| 列 | 当前用户的组 | 系统账户的组 |
| --- | --- | --- |
| App 名、进程数、三色（可见 App `#1d4ed8` / 后台进程 `#475569` / 系统账户 `#15803d`）、悬停说明 | `GroupIdentity` + 现有 `AppInfo` | 同左，不标进程数 |
| CPU%（P 橙 / E 青两段条） | rusage 的 CPU 时间和 P 核时间之和 | 应用组的 `cpu_time`；条不分段 |
| 走势 | 引擎里最近 60 个周期的环形缓冲，按 `AppKey` 存 | 同左 |
| GPU% | 应用组 `gpu_time` | 同左 |
| ANE（mW，模型） | 应用组 `ane_energy_nj` | 同左 |
| 功耗（瓦数、占整机；悬停 CPU / ANE / GPU 各多少和模型对照） | `AppPower` | 同左 |
| 累计能耗 | 时间窗内累计 | 同左 |
| IPC（悬停 P / E 分开） | rusage 指令数 ÷ 周期数，组内先加再除 | 应用组的 `cpu_instructions/cycles`、`cpu_pinstructions/pcycles` |
| 等效 GHz（只在检查条里，判定也用） | `周期数 ÷ CPU 秒 ÷ 1e9` | 空 |
| 内存 | rusage `phys_footprint` 之和 | 应用组 `phys_footprint` |
| 磁盘（MB/s，悬停读写分开） | 应用组 `bytesread/byteswritten` | 同左 |
| 排队 | （`runnable_time` − 在核上的时间）÷ `runnable_time` | 空 |
| 空闲唤醒/秒；悬停：全部唤醒、估算落在 P 核上的、组里唤醒最多的进程 | 应用组 `platform_idle_wakeups`、`interrupt_wakeups`；后两项用逐进程的 `ri_interrupt_wkups`（P 核的估算 = 各进程唤醒数 × 它的 P 核时间占比） | 只有前两个数 |
| P 核占用（排序键） | rusage P 核时间 | 0 |
| 子进程行（按可执行文件名合并，各自有 CPU、IPC、内存、磁盘、排队、唤醒；低活跃的折成一行） | 逐进程 rusage：`phys_footprint`、`diskio_bytes*`、`interrupt_wkups` 等 | 没有子进程行 |
| 判定用的中间量 | `peakProcPct`（组里最忙的单个进程占一个核的百分比）、`pShare`（P 核时间占比）、`pagewaitPct`（`page_wait_time_mach` 增量 ÷ `dt`）、`pageinsPerSec`、`ghz` | `pShare` 用 `P 核周期数 ÷ 总周期数` 近似，只传给判定，表上的条仍不分段 |

混合组（当前用户的组里有读不到 rusage 的进程，比如 `loginwindow`、`configd`）：整组的 CPU% 和内存取 max(rusage 之和, 应用组账)，和 `apppower.py` 一样。

判定：纯函数 `Classify`，照 `classify.py` 的 11 条规则和同一组门槛，中英文依据各一份。当前用户的组走 `classify()` 全部规则（换页等待要 `pagewaitPct > 5` 或“内存压力 ≥ 警告且每秒换入 > 50 页”；排队等核要排队 > 30% 且 CPU > 20%；“够忙”看 `peakProcPct ≥ 40`）。系统账户的组走 `classify_group()`，跳过换页等待、排队等核、疑似访存受限三条。整机被限速时的处理也照搬。

表下的拆分说明（四路实测 = 底数 + 表里列出的 + 没列出的进程和内核）来自 `AppPower` 的输出。排序键和看板相同，排序值做 0.75 / 0.25 的指数平滑，只显示前 25 行。平滑值、走势、展开状态、忽略列表都以 `AppKey` 为字典键，不用显示名，切换语言不丢状态。看板的采样间隔选择器不做。

## 5. SiLensCore 要新增的系统数据源

新 C 目标 `Sources/CSys/`。原则（采纳评审的建议和 Q11 的表态）：

- **私有符号一律在 C 里用 `dlopen` / `dlsym` 找**，放进一张函数指针表，不做强链接。`Package.swift` 不加 `.linkedLibrary("IOReport")`。哪个符号找不到，对应的功能返回“不可用”，App 照常启动，基础模式也进得去。涉及：`/usr/lib/libIOReport.dylib` 的全部函数、`IOHIDEventSystemClient*`、`coalition_info_resource_usage`。
- **IOReport 整段用 C 写**，照 `power_helper.c` / `thermal_helper.c` 已经在 M5、M1 上跑通的实现。原因：这个库没有头文件和所有权注解，并且会往传进去的通道字典里写缓存（必须是可变字典）。Swift 只传配置、拿回一个定长结构体。C 里没有任何芯片相关的常量：CLPC 的驱动包名、系统大版本、6 个通道号，HID 传感器的产品名，都由 Swift 从 `ChipProfile` 读出来传进去。
- 结构体布局必须和内核一致的（`coalition_resource_usage`）只在 C 头文件里定义。

| 数据源 | 做法 |
| --- | --- |
| 应用组账 | `csys_coalition_usage(cid, out)`：内部传一块清零的 64 个 `uint64_t`（512 字节）的缓冲区，比现在的 45 个字段大，只检查返回值是否为 0，内核以后在末尾加字段也不会失败；再把用到的字段拷进输出结构体。字段顺序照 XNU `osfmk/mach/coalition.h`，实现时对当前 SDK 版本的源码核一遍。`proc_pidinfo(PROC_PIDCOALITIONINFO)` 是 libproc 的公开函数，flavor 值 20 和返回结构写在 C 头里 |
| IOReport | `csys_ioreport_open(config)` 建一个订阅，合并五组通道：CPU Stats（Complex 和 Core 两个子组，按通道名筛 `PCPU*`、`ECPU*`）、GPU Stats 的 `GPUPH`、CLPC 隐藏通道、PMP 的内存带宽（`DRAM Bandwidth` → `DCS BW` → `Bandwidth` 依次试）、`PMP / Energy Counters`（M1 有，M5 没有）。`csys_ioreport_sample(out)` 取样、和上次相减、填结构体：各簇各档位的停留时间数组、每核不空闲比例、GPU 各档位、6 个 CLPC 能耗（nJ）、读写字节数、片上各域能耗。子组不存在时返回的是空字典不是 NULL，要看里面有没有通道 |
| CLPC 隐藏通道 | 必须带进来：它在分摊的分母里，ANE 功率也靠它。通道号按“驱动包名 + 系统大版本”写在芯片配置里；包名或大版本对不上就不订阅，分摊走护栏 1，界面上 ANE 功率和模型对照写“读不到” |
| 热压力等级 | `notify_register_dispatch` + `notify_get_state`，公开接口，直接在 Swift 里用 |
| SMC 温度键 | 现有 `SMC.read`；读哪些键由芯片配置决定 |
| GPU 管芯温度的 HID 退路 | `csys_hid_temperature(productSubstring)`：M1 上 SMC 的 GPU 温度键恒为 0，走 `IOHIDEventSystemClient`，产品名由配置给 |
| 调频档位表 | IORegistry `pmgr` 节点的 `voltage-states*-sram`（CPU 两簇）和 `voltage-states*`（GPU），用 `IORegistryEntryCreateCFProperty` 读，不起 `ioreg` 子进程。最大值小的是 E 簇；单位按数量级认（M5 是 kHz，M1 是 Hz）；GPU 的表第一档是 0 |
| Dock 图标 | `NSWorkspace.shared.runningApplications` 的 `activationPolicy` |
| 内存、磁盘、网络 | `host_statistics64`、`sysctlbyname`；IORegistry；`getifaddrs`。公式见 4.2 |
| 电池健康、循环 | `AppleSmartBattery` 的属性，和现有 `Battery.state()` 同一次读取 |
| 亮度 | 现有 `Brightness`（已经是 `dlopen`） |

## 6. 芯片配置（`ChipProfile`）的新增字段

全部是可省字段，不改 `schema`。

| 字段 | 含义 | M5（t8142），来自看板 `chips/m5/profile.json` | M1（t8103） |
| --- | --- | --- | --- |
| `floorDefaults` | 各路底数的初值，W | P 0.03、E 0.03、缓存 0.015、GPU 0.0、主轨其余 1.34、内存 0.07 | P 0.01、E 0.01、缓存 0.01、GPU 0.03、主轨其余 1.05、内存 0.03 |
| `peaks` | IPC 实测峰值、ANE 满载的模型功率 | 10.0、5.96、6.85 | 7.98、3.95、6.09 |
| `ui.ipcWidth`、`ui.memBandwidthGBs`、`ui.coreNames` | 提示文字里用的数 | 10 / 6、153.6、Super / Efficiency | 8 / 4、68.25、Firestorm / Icestorm |
| `restBaseWatts`、`totalUncertaintyWatts` | 说明文字里用 | 1.1、0.3 | 1.0、无 |
| `clpc` | `[{driver, osMajor, channels:{cpu,gpu,ane,dram,dcs,pkg}}]`，通道号用十六进制字符串 | `com.apple.driver.AppleT8142CLPC`，macOS 27 的 6 个号 | `com.apple.driver.AppleT8103CLPCv3`，macOS 27 的 6 个号 |
| `temperature` | 每组一条：`pattern`（整个键名匹配的正则）或 `keys`，可选 `preferSuffix`、`fallbackKeys`、`hidProduct` | `cpuP: Tp..`、`cpuE: Te..`、`gpu: Tg..`、`ane: Ta..`、`skin: [TVS0, TVS1]`、`palm: [Ts0P, Ts1P]`、`battery: TB.T` | 同样的前缀；管芯三组加 `preferSuffix: "a"`（同组里 `*a` 和 `*z` 成对出现时只取 `*a`，`*b`、`*z` 叠了 7–20 ℃ 的固定裕量）；`palm` 的 `fallbackKeys: [TPSP, TCHP, TIOP]`；`gpu` 的 `hidProduct: "GPU MTR Temp Sensor"` |
| `liveNotes` | 树下说明条的条目，见下 | 从看板 `ui.notes` 转 | 同左 |
| `nameEn`、`blocks[].nameEn/noteEn`、`notes.*En`、`keyNotes[].labelEn/noteEn` | 英文文案 | 从看板的 `*_en` 转 | 同左 |

读数在 1–150 ℃ 之外的温度丢弃。

**说明文字里的模板语法和 HTML（必须改 3 的第 3 点）。** 看板配置里的 `blocks[].note`、`notes.*`、`ui.notes` 带 `{{keys:cpu_p}}`、`{{m_cpu|2}}`、`[[A||B]]` 这类占位符和 `<b>`、`<code>` 标签，由页面的 `pwFill` 在运行时填。SiLens 这样处理：

- **`blocks[].note`、`notes.*`、`keyNotes`：转成纯文本再写进 SiLens 的 JSON。** 现有的中文已经是这样（键名和实测数都写死了）。英文从看板的 `*_en` 转：`{{keys:x}}` 换成具体键名，带实时数值的整句去掉，`[[A||B]]` 取不带实时值的 B，标签去掉。这是一次性的手工转换，转完的文件里不留任何 `{{`、`[[`、`<`。
- **`liveNotes`：SiLens 自己的一个小语法，只支持 `{变量}` 和 `{变量|小数位}`**，纯文本，没有标签，没有条件分支。每条是 `{title, titleEn, text, textEn}`。变量只认一张固定的表：`m_cpu`、`m_gpu`、`m_dram`、`m_pkg`、`cpu_sum`、`rest`、`rest_base`、`bright_delta`、`span`、`base`、`io`、`n_other_rails`、以及 `pmp_*`（片上各域）。一条里只要有一个变量当前没有值，这一条整条不显示，界面上不会出现没填的占位符。看板里用 `[[A||B]]` 写的条目拆成两条。
- 单测：两份 JSON 的所有文案字段里不含 `{{`、`[[`、`<`、`>`；`liveNotes` 里的变量名都在表里；缺变量时整条隐藏。

调频档位表运行时从 IORegistry 读，不进配置。判定门槛两种芯片共用 `classify.py` 的那组常量（评审同意）；配置里留一个可省的 `verdictThresholds` 覆盖口，暂不填。

基础模式能显示的：每核占用、GPU 使用率、簇频率、热压力等级和变化记录、内存、磁盘、网络、电池、亮度、整机功率、App 表全部列（功耗一列是模型值，标“估算”）。显示“读不到（这款芯片还没有适配）”的：各组温度、ANE 功率和 CLPC 对照、分解树里整机以下的部分、功率拆解三段、IPC 峰值占比。

## 7. 存储

### 7.1 原始分片（保留 6 小时）

- `raw-<hour>.jsonl`：每个分摊周期一行 `PowerRow`，照旧。新增可省字段：`unlistedW`、`floorW`、各路底数、`acIn`。`AppRecord` 加可省的 `aneW`。
- **`PowerRow.apps` 的门槛降到 0.5 mW（`≥ 0.0005 W`），不再只留前 40 名**（必须改 4 的第 2 点）。原来的 `≥ 0.01 W` 加前 40 会把常驻 8 mW 的后台进程每周期都丢掉，6 小时漏 48 mWh，切到 24 小时又突然冒出来。0.5 mW 和表里 mW 的显示精度一致。
- `pts-<hour>.jsonl`（新）：每个点一行 `PointRow`：`ts`、`dt`、`src`、各块功率和整机 / 主轨 / “其他” / USB / 两项损耗 / `acIn`、亮度、屏幕是否点亮、`th`（4.5 的 19 项）、CLPC 的 5 个模型功率、内存带宽、磁盘和网络速率、片上各域功率。6 小时约 4300 行。
- 两种文件都是追加写，过期整个文件删。

### 7.2 小时表（保留 30 天）

迁移（3.3）之后的结构：

- `app_hours (hour, src, app, state, mode, cpu_wh, gpu_wh, ane_wh, active_s, wake_n, wake_s)`：`ane_wh` 是新列（已含在 `cpu_wh` 里，单列出来对照）。
- `app_exe_hours`：结构不变。
- `apps (app, name, via_resp, is_sys)`：`is_sys` 是新列。
- `thermal_events (ts, from_level, to_level)`：事件来了就在下一次落盘时追加。
- `hour_blocks`、`hours`、`sleeps`、`meta`、`ignores`：结构不变。

因为这三张 App 表在迁移里是删掉重建的，不需要 `ALTER TABLE`。以后再加列走同一套办法：`user_version` 加一，迁移步骤写在 `Store.migrate()` 里，一步一个事务。`Store.init` 里的 `CREATE TABLE IF NOT EXISTS` 只负责全新的库。

### 7.3 分钟表（保留 7 天）

`minutes (minute INTEGER PRIMARY KEY, awake_s REAL, level_max INTEGER, payload TEXT)`。

- `payload` 是紧凑 JSON：`{"量名": [Σ(值 × 秒), 有效秒数], …}`。量包括各块功率（按块的 `id` 作键，芯片配置改了块也不丢列）、整机、主轨、“其他”、USB、两项损耗、`acIn`、亮度、`th` 里的各项、CLPC 各项、带宽、磁盘、网络。每个量带自己的有效秒数：簇没在跑时频率为空、屏幕关着时亮度为空，不能拿总秒数当分母。
- 另有三个键：`"on"` 屏幕点亮的秒数（底数的空闲判断用）；`"src"` 三种电源状态各自的秒数；`"lv"` 按等级分开的累计 `{等级: [秒, P 簇占满的秒, 占满时 GHz × 秒, 占满时最高档 × 秒, 最高档的有效秒, 整机 W × 秒]}`，24 小时和 7 天的等级表直接用它。
- 跨分钟的点按重叠秒数拆到两行。
- 落盘：每 2 分钟和小时表在同一个事务里，对涉及的几个分钟行“读出旧 `payload`、逐项加上增量、写回”，`awake_s` 用 `awake_s = awake_s + ?`，`level_max` 取大。这和 §5 的 `col = col + delta` 是同一个语义（库里已有的数加增量，不是覆盖），提交成功才清内存增量。
- 7 天约 1 万行，几 MB。

### 7.4 清理和查询

- `Store.compact()`：`minutes` 删 7 天前的；`thermal_events` 和各小时表删 30 天前的；`pts-*.jsonl` 和 `raw-*.jsonl` 一样只留最近 7 个分片。
- `Store.clearAll()`（“清除全部历史”）：加上 `minutes`、`thermal_events` 和 `pts-*.jsonl`。
- **查询要合并还没落盘的增量**（必须改 4 的第 3 点）：内存里的 `Delta` 每 2 分钟才提交一次。24 小时和 7 天的查询（分钟曲线、三段 Wh、等级表、App 的累计能耗、底数重算）都走 `Sampler` 上的一组函数，它们在采样队列上先查库、再把当前 `Delta` 里对应的行加上去再返回。界面不直接查 `Store`。刚启动的头两分钟库里没有新行，结果全部来自 `Delta`。
- 底数不单独存表：每小时从分钟表（加增量）重算，结果和逐路来源放 `meta`。
- 目录 `0700`、文件 `0600` 照旧。

## 8. 双语

- 语言设置三选一：跟随系统 / 中文 / English，存 `UserDefaults`，放在侧栏底部和设置里，切换后立即生效。
- 不用 `.strings` / `.xcstrings`：`scripts/build_dmg.sh` 是手工把资源拷进 `.app` 的（SwiftPM 的资源包放不到能签名的位置），而且系统本地化做不到运行时切换。改用和看板一样的写法：`SiLensCore/L10n.swift` 里一个 `L(_ zh: String, _ en: String) -> String`，读一个进程级的当前语言；界面层用环境值触发重绘。`siprobe` 也能用。
- 纯函数不读全局语言：`Classify`、`Findings`、`Attribution.explain` 返回 `LocalizedText { zh, en }`，由界面取其中一个。单测不受语言影响，切换语言不用重算。
- 所有内存里的字典（平滑排序值、走势、展开状态、忽略列表）以 `AppKey` 为键，不用本地化后的显示名。
- 文案来源：前三块逐条从 `index.html` 搬（`data-en`、`data-tip-en`、`HELP` / `HELP_EN`、`floorSrcText`、各处 `L()`）；4.4 说的归因表那一句、2.2 说的底数提示例外。芯片配置的英文见第 6 节，没有英文时显示中文。
- `AppInfo.swift` 里内置的系统进程说明和路径说明现在只有中文，英文从看板 `appinfo.py` 的对应条目迁入。
- 现有 0.2 界面（诊断、排行、电源轨读数、菜单栏）的英文要新写，放在同一步里做。
- 应用组的显示名用 bundle 的本地化名，不搬看板的别名表（`ALIASES`、`NAME_EN`）。

## 9. 配色

照看板的 CSS 变量，浅色 / 深色各一套，放 `SiLens/Theme.swift`：

| 用途 | 浅色 | 深色 |
| --- | --- | --- |
| P 核 / E 核 | `#ea580c` / `#0891b2` | `#fb923c` / `#22d3ee` |
| GPU、内存轨 / ANE / SSD | `#7c3aed` / `#db2777` / `#be185d` | `#a78bfa` / `#f472b6` / `#f472b6` |
| 判定：空闲 / 计算密集 / 停顿类 / 调度类 / 混合 / 轻载 | `#94a3b8` / `#16a34a` / `#dc2626` / `#d97706` / `#2563eb` / `#64748b` | `#64748b` / `#22c55e` / `#f87171` / `#fbbf24` / `#60a5fa` / `#94a3b8` |
| 三段：底数 / 随负载 / 外部 | `#64748b` / `#ea580c` / `#2563eb` | `#64748b` / `#f97316` / `#3b82f6` |
| 名称：可见 App / 后台进程 / 系统账户 | `#1d4ed8` / `#475569` / `#15803d` | `#60a5fa` / `#94a3b8` / `#4ade80` |
| 内存条：App / 内核锁定 / 压缩器 / 缓存 / 空闲 | `#2563eb` / `#dc2626` / `#7c3aed` / `#16a34a` / `#cbd5e1` | `#3b82f6` / `#ef4444` / `#a78bfa` / `#22c55e` / `#475569` |
| 电量条：好 / 警告 / 低 | `#16a34a` / `#d97706` / `#dc2626` | `#22c55e` / `#f59e0b` / `#ef4444` |

热压力等级 Nominal / Moderate / Heavy / Trapping / Sleeping 依次用“计算密集”绿、“调度类”黄、“停顿类”红、GPU 紫、GPU 紫。标记的颜色：实测绿、差值黄、推断蓝、标定和估算灰。堆叠图各块的颜色照看板的 `PWL`，现有 `Palette` 对齐到这张表。


## 10. 大致开销和以后能省在哪

现在不作约束，只记账。新项的数字在实现第 1 步用 `siprobe bench` 量出来，下表“待量”的不估。

| 项 | 频率 | 单次开销 | 以后可以怎么省 |
| --- | --- | --- | --- |
| SMC 功率键 | 每秒（原来 2 秒） | 约 0.1–0.25 ms（plan-0.2 实测） | 窗口不可见时退回 2 秒或 5 秒 |
| IOReport 取样加相减（五组通道） | 每 5 秒 | 待量 | 每核档位、内存带宽、片上各域只在窗口可见时订阅 |
| SMC 温度键（M5 上约 55 个） | 每 5 秒 | 待量，按每键约 8 µs 估是 0.5 ms 以内 | 每组只读最热的两三个键；窗口不可见时放到每分钟 |
| 磁盘、网络、电池、亮度 | 每 5 秒 | 待量，量级小 | 窗口不可见时放到每周期 |
| 进程 rusage、窗口列表（现有） | 每 30 秒 | 约 4.5 ms（plan-0.2 实测，含旧的 GPU 客户端） | — |
| 应用组账（约 1000 个 pid 取组 id，约 500 个组取账） | 每 30 秒 | 待量 | pid → 组 id 已缓存；长期没活动的组隔几次读 |
| 写盘：点的分片每 5 秒一行；分钟表每 2 分钟读改写 2–4 行 | — | 待量（字节数） | 点可以只在内存里留 6 小时、不落分片 |

`bench` 输出加：每一项的毫秒数、“结束一个点”和“结束一个周期”两个函数各自的毫秒数、窗口关着连跑 10 分钟的平均 CPU 占用和空闲唤醒。界面一侧：窗口不可见时三个实时页都不重算、不重绘；App 表每周期才变一次。

## 11. 文件布局和实现顺序

新增和改动的文件：

- `Sources/CSys/`（新 C 目标）：`include/csys.h`、`csys.c`（应用组账、IOReport 订阅和取样、HID 温度；私有符号用 `dlopen` / `dlsym`）。
- `Sources/SiLensCore/`：新增 `Coalitions.swift`、`AppPower.swift`、`Floors.swift`、`IOReportSampler.swift`、`Thermal.swift`（等级、簇频率、温度分组、限速判断）、`DVFS.swift`、`SystemStats.swift`、`Classify.swift`、`PowerSegments.swift`、`GroupsSummary.swift`、`L10n.swift`；改 `ChipProfile.swift`、`Identity.swift`、`ProcessSampler.swift`、`Sensors.swift`、`Sampler.swift`、`Store.swift`、`Findings.swift`、`Breakdown.swift`、`AppInfo.swift`；删 `Apportion.swift`；两份芯片 JSON 加字段。
- `Sources/SiLens/`：新增 `Sidebar.swift`、`OverviewView.swift`、`PowerThermalView.swift`、`ThermalChartView.swift`、`AppsView.swift`、`Theme.swift`；`ContentView.swift` 拆开，原“分解”并进第二页。
- `Sources/siprobe/`：新子命令 `coalitions`、`ioreport`、`temps`、`apppower`（打印一个周期的分摊，按应用组 id 列出，JSON），`bench` 加新项。
- `../mac-perf-dashboard`：第 13 节列的改动。

每一步都能单独构建、单独验证：

1. `CSys`、`Coalitions`、`IOReportSampler`、`DVFS`、温度读取，只接到 `siprobe`。量开销；在 M5 上和看板的 `/api/snapshot`、`/api/thermal` 对原始读数。M1 上确认私有接口、CLPC 通道号、HID 温度可用。
2. 芯片配置加字段，两份 JSON 填值（含文案转换），`ChipProfile` 解码和文案单测。
3. 纯函数和单测：`AppPower`、`Floors`、`Classify`、`PowerSegments`、`GroupsSummary`、簇频率、限速判断、温度分组。
4. 看板同步改动（第 13 节），改完在 M5 上跑起来当对照。重启正在运行的看板要先问用户。
5. `Sampler` 接入：1 秒 / 5 秒 / 30 秒三种节奏，`PointRow`，身份改成以应用组为主键，换掉 `Apportion`；`Store` 的迁移、新表、合并增量的查询；`Findings` 改查新口径。用 `SILENS_DATA_DIR` 指到临时目录，和改过的看板并排对数。
6. `L10n` 和 `Theme`，现有界面先接上双语。
7. 侧栏和工具栏；把现有的树、堆叠图、跳变归因搬进第二页。
8. Overview 三张卡片、结论行、功率拆解。
9. 散热卡片、曲线、等级表、变化记录、限速提示。
10. App 表：列、排序、展开子进程、检查条、表下说明。
11. 基础模式（`SILENS_PLATFORM=t9999`）、M1、拿一份 0.2 的真实数据目录的拷贝跑迁移，各走一遍；重看 3.3 列出的三条门槛和两个封顶系数。

## 12. 验证

### 12.1 和看板实机对数

对的是按第 13 节改过之后的看板（`http://127.0.0.1:8765`）。对数用一个放在仓库外的小脚本读 `siprobe` 的 JSON 和看板的接口，SiLens 自己不加任何联网代码。看板的 `/api/snapshot` 30 秒才出一份，脚本每 5 秒问一次、按 `ts` 去重，再按每份的 `dt` 加权；两边采样时刻不对齐，所以比 10 分钟的加权平均。

| 量 | 看板接口 | 条件 | 通过的标准 |
| --- | --- | --- | --- |
| 整机、主轨、各块功率 | `/api/power` | 任意 | 相差 ≤ 0.04 W |
| 两项损耗、“屏幕等” | 页面的算法（`/api/power` 的 `total`、`ac_in`、`usb`、`off`） | 用电池、接电源不充、正在充电三种状态各一段 | 相差 ≤ 0.05 W |
| 各路底数和来源 | `power_split.floors`、`floor_per` | 同一份分钟数据离线喂给两边 | 完全相同 |
| 逐 App 功耗 | `apps[].cpu_w/gpu_w/ane_share_w`，按应用组 id 对齐 | **稳态段**：常驻的负载（一个跑满 P 核的进程、一个 GPU 负载、平时开着的 App），10 分钟内没有新启动或退出的大负载 | 功耗最高的 10 个组，相差 ≤ 10% 或 ≤ 20 mW；真正的未列出（`unlisted_w`）相差 ≤ 0.05 W |
| 守恒 | — | 每个周期 | 各组 + 未列出 + 底数 = 四路实测，误差 < 1e-6 W |
| 护栏触发的周期数 | — | 同一段 | 两边都记下各护栏触发了几个周期，写进验证记录；稳态段应为 0 |
| 簇频率、最高档、GPU 使用率 | `/api/thermal` | 任意 | 频率 ≤ 0.05 GHz；最高档相同；GPU 使用率 ≤ 2 个百分点 |
| 各组温度 | `/api/thermal` | **稳态**：空闲 5 分钟，或恒定负载跑满 5 分钟之后 | ≤ 1 ℃。升温、降温的过渡段只看曲线形状，不卡数 |
| M1 的温度 | — | M1 实机 | `tGpu` 非空（走 HID 退路）；空闲时 `tAne` 没有取到 `*z` 键的约 16 ℃ 偏置值；管芯三组用的都是 `*a` 键 |
| 热压力等级和变化记录 | `/api/thermal` 的 `events` | 用 CPU + GPU 满载把机器推离 Nominal | 等级相同；两边都记到，时刻相差 ≤ 5 秒（看板 5 秒轮询一次） |
| 内存各项、带宽、磁盘、网络 | `/api/snapshot`、`/api/power` | 任意 | 内存 ≤ 0.1 GB；速率类 ≤ 10% |
| App 表的 CPU%、GPU%、IPC、内存、唤醒、排队、判定 | `/api/snapshot` | 稳态段 | CPU ≤ 2 个百分点或 10%；IPC ≤ 0.1；CPU 最高的 10 行判定相同 |
| 24 小时 / 7 天的曲线和三段 Wh | `/api/minutes` | 跑满 24 小时后 | 平均功率 ≤ 0.1 W，醒着时长 ≤ 2% |

新启动的应用组、短命进程、低负载下的底数漂移不在实机上卡数，用下面的专项单测。

### 12.2 纯函数的单测

每项都有会失败的反例。

- `AppPower`：
  - 用上面那份实机快照做期望值；守恒；全 0 输入不出 NaN。
  - **纯 ANE 负载**（CPU 忙碌 < 1%、`Eane` = 5 W、P 核那一路 5 W）不被低活动规则吞掉，App 分到功耗；同样的 CPU 忙碌、`Eane` = 0 时全部进未列出。
  - 没有 CLPC：一个 App 跑满 1 个 P 核、内核占 1 个低频 E 核时，App 的 P 核功率不被砍（按簇扣留）；反过来内核在 P 核、小进程在 E 核时，P 核功率不落到 E 核进程上；`Σtp == 0` 且 `busyP == 0` 不出 NaN。
  - `k`、`k_gpu` 封顶：模型值接近 0、电源轨有 0.15 W 漂移时，超出部分进未列出。GPU 低频高时间占比的例子（30% GPU 时间、模型 0.03 W、漂移 0.15 W）峰值封顶拦不住、比例封顶拦住。
  - 别的用户的组并成一行、计入未列出；读不到任何名字的组不产生键。
- `Coalitions`（喂伪造的快照序列）：第一次采样不产出增量；重建基线后的第一次不产出增量（睡前累计了几小时能量的组不会灌进一个周期）；连续周期里 `id > maxSeenID` 的新组从 0 计；计数回退取 0。
- 身份：同一个应用组里的进程都得到组的键；当前用户的两个组解析到同一个键时合并，四态取最靠前的；UID 三类的边界（499、500、`nobody`、当前用户、`WindowServer`）；别的用户的同名 App 不并进当前用户的行；系统账户的组不经“责任进程”并进用户 App。
- `Floors`：忙的样本不进底数；三种来源的降级顺序；按秒数加权的分位数（一行 60 秒和一行 5 秒混在一起时结果不同于按行数）；屏幕没点亮的分钟不进内存和主轨其余的样本，低亮度（“其他” 0.9 W）但屏幕点亮的分钟能进。
- `Classify`：11 条规则各一个命中用例和一个差一点不命中的用例；系统行跳过三条逐进程规则、用周期数之比当 `pShare`。
- `PowerSegments` 和损耗：三段之和等于整机；三种电源状态；充电时用 `max(total, acIn)`；两项损耗之和不超过“其他”。
- `Thermal.clamp`：**5 秒的点连续 3 个（15 秒）不报**；`Σdt` 满 60 秒才报；30 秒一行的数据连续 2 行（`Σdt` = 60）就报；中间断一个点重新计；`eCores` 平均按 `dt` 加权（一个长点和几个短点混在一起时和按行数不同）。
- 热压力事件：两次通知间隔 0.3 秒时两条事件都在、当前点不结算；间隔 3 秒时旧等级的点先结算。
- 簇频率：档位数和表对不上时只给占用；最高档的 2% 门槛。温度分组：M1 的 `*a/*z` 规则、掌托退路、1–150 ℃ 之外丢弃。
- 内存公式：喂一组带 speculative 页的 `vm_statistics64`，五段之和等于 `free + cached + app + wired + compressed`，speculative 只算一次。网络：32 位回绕（上次 `0xFFFFFF00`、这次 `0x100`）得 512 字节；`lo0`、`utun0`、`awdl0` 不计。
- 存储：
  - **0.2 的旧库原地升级**：造一个 `user_version = 0` 的库（10 列的 `app_hours`，里面有 `mode` 0 和 1 的行，`hour_blocks` 里有 `sys`、`idle` 和各模块的行），打开后 `user_version = 1`，三张 App 表是新结构且为空，`sys` / `idle` 没了，各模块、`sleeps`、`ignores` 的行还在；随后提交一份新 `Delta` 成功；排行和诊断的查询结果里没有任何旧行。迁移事务中途失败时库保持原样。
  - 分钟表：跨分钟的点按重叠秒数拆；同一分钟提交两次是累加不是覆盖；系统时间回拨一小时不清掉已有行；`payload` 里没出现过的新块 id 能加进去。
  - 合并增量：库是空的、只有内存 `Delta` 时，24 小时查询有数；提交之后同一查询结果不变（不重复计）。
  - `compact` 删掉 7 天前的分钟行、30 天前的事件；`clearAll` 之后新表都是空的、`pts-*.jsonl` 没了。
  - 常驻 8 mW 的组在 6 小时窗口的累计能耗约 48 mWh，和 24 小时窗口同一段的数接得上。
- `ChipProfile`：没有新字段的旧 JSON 照常解码；两份 JSON 的文案里没有 `{{`、`[[`、`<`；`liveNotes` 缺变量时整条隐藏。
- `L10n`：两种语言下 `LocalizedText` 都非空；切换语言不改变任何数值结果，按 `AppKey` 存的状态不丢。

## 13. 看板同步改动

用户决定看板（`../mac-perf-dashboard`）也改，两边算出同一组数。逐项对了看板现在的代码：

### 13.1 要改的

| 项 | 看板现状 | 改哪里、怎么改 |
| --- | --- | --- |
| 护栏 2：低活动不分（考虑 ANE） | 没有 | `apppower.split()`：`busyP + busyE < 0.01 × dt` 且 `ΣEane < 0.05`（有 CLPC 时还要 `m_ane < 0.05`）时 `dyn_cpu` 全部进 `other_w`。忙碌时间用 `snap["system"]["cores"]` 的每核占用 × `dt`，按 `kind` 分 P、E |
| 护栏 1：没有 CLPC 时按簇扣留 | `den_cpu = max(Σ, m_cpu or 0) + Σane`，`m_cpu` 为空时塌成 `Σ`，内核的份额被摊给各组 | `coalition.py`：`KEEP` 加 `cpu_ptime`，输出每组的 P 核、E 核时间（先按 2.1 说的办法验证这个字段，不可用时两边用同一个周期数比例的退路）。`apppower.split()`：`m_cpu` 为空时走 2.1 第 3 步的按簇扣留；`ΣEcpu + ΣEane == 0` 时全部进 `other_w` |
| 护栏 3：`k`、`k_gpu` 封顶 1.5 | 没有 | `apppower.split()`：`k = min(dyn_cpu / den_cpu, 1.5)`，GPU 同理；两个常数放模块顶上 |
| 护栏 4：GPU 峰值封顶；GPU 低活动 | 没有；`den_gpu > 0` 就分 | `chips/m5/profile.json`、`chips/m1/profile.json` 加 `gpuPeakWatts`（14.3、6.1，和 SiLens 的配置同值）；`apppower.split()` 加封顶，并在 `gpu_busy < 0.01`（`thermal` 这一周期的平均）时不分 |
| 新应用组的第一个周期 | `coalition.Sampler.sample()` 对上次没见过的组 `continue`，`apppower` 给它记 0 W | `coalition.py`：记 `max_seen`，连续周期里 `cid > 上次的 max_seen` 的组从 0 计；第一次采样和重建基线后只记基线（2.3）。`apppower.split()` 里“先不重复分摊”的分支只留给确实没有数据的行 |
| 睡眠后的第一个周期 | `coalition.py` 用 `time.time()` 算 `dt`（含睡眠时长），`collector.py` 用 `time.monotonic()`（不含），两边 `dt` 对不上；没有丢基线的逻辑 | `coalition.py` 改用和 `collector` 同一个 `dt`（由 `split` 传入）；检测到墙钟时间比单调时间多走了 5 秒以上（睡过）时这一周期只重建基线、不出数，和 SiLens 的 `dropBaselines` 一致 |
| 系统账户 / 其他用户 | “系统行”= 组名不在 `collector` 读得到的 App 列表里，没有按 UID 分；别的登录用户的 App 会带着名字出现在系统行里 | `coalition.py`：对每个 pid 读 `proc_bsdshortinfo` 的 `uid`，按 3.2 分三类，输出 `klass`。`apppower.py`：其他用户的组合并、不具名、计入 `other_w`；`system` 标志改用 `klass` |
| 读不到名字的组 | `collector.coalition_name()` 给出 `· ? #<cid>` 这种名字，会进表、进累计能耗字典和每分钟日志 | 这样的组不成行，分到的功耗进 `other_w`；`dailylog` 不写它 |
| 真正的未列出 | `other_w` 里混着两样：分不下去的，和排在前 8 名之外没列出的系统行（`SYSTEM_ROWS = 8`） | `power_split` 加 `unlisted_w`（只含分不下去的）。页面文字不变；对数用 `unlisted_w` |
| 应用组 id | `/api/snapshot` 的行里没有 | 每行加 `cids`（这一行合并了哪些应用组 id），对数时按 id 对齐，不靠名字 |
| 应用组账的缓冲区 | `coalition.py` 传的是恰好 45 个字段的结构体 | 改成 64 个 `uint64_t` 的缓冲区，只看返回值 |
| 底数的分位数 | `_floors_from_log`、`_floors_from_recent` 按行数取分位 | 按每行覆盖的秒数加权（分钟日志的 `dt`、5 秒点的间隔） |
| 底数的“屏幕亮着” | `_is_idle` 对内存和主轨其余用 `off > 1.5` | `power_helper.c` 每行多输出 `screen_on`（内置屏或外接屏有一个没睡，`CGDisplayIsAsleep`）；`power.py` 的 `COLS` 加一列；`dailylog` 的分钟行带上点亮的比例；`apppower._is_idle` 改用它 |
| 底数的提示文字 | `index.html` 的 `HELP.power` / `HELP_EN.power` 写的是“最闲的 10% 分钟的中位数……最低 5%” | 中英文都按现在的算法重写，和 SiLens 用同一段文字 |
| 限速判断 | `thermal.clamp_state` 要求首尾时间戳之差 ≥ 60 秒（5 秒一行时要 13 行、覆盖 65 秒），`e_cores` 按行数平均 | 改成 `Σdt ≥ 60` 和 `dt` 加权平均（4.5）。`thermal.COLS` 加 `dt`（helper 已经输出） |
| 亮度读哪块屏 | `power_helper.c` 用 `CGMainDisplayID()`，外接屏当主屏时读错 | 改成找内置屏（`CGDisplayIsBuiltin`），和 SiLens 的 `Displays.builtin` 一样 |
| 散热浮窗里的 P 核、E 核功率 | `thermal.py` 的 `_Energy`：rusage 能耗，只含当前用户的进程，偏小 | `index.html` 的 `thHover` 改用功耗数据里 `cpu_p`、`cpu_e` 两路的实测；`thermal.py` 的 `w_p`、`w_e` 两列和 `_Energy` 去掉；页面下方那句“P 核、E 核功率只算得到当前用户的进程，会比实际偏小”相应改掉 |

### 13.2 已经一致、不用改的

| 项 | 核对结果 |
| --- | --- |
| 内存公式里的 speculative 页 | `collector.memory()` 读的是 `vm_stat` 的文字输出：“Pages free”已经不含 speculative，“File-backed pages”含，`available = free + file + purgeable` 没有重复计。问题只会出在直接用 `host_statistics64` 的一方，也就是 SiLens |
| 网卡计数 | `power_helper.c` 的 `net_bytes()` 已经限定 `AF_LINK` 且接口名以 `en` 开头，用 32 位无符号数累加；`power.py` 第 134–135 行求差时取了 `% 2**32` |
| 充电时的损耗 | `index.html` 的 `pwSummary`、`segRow` 已经是 `max(total, ac_in)`、含充电状态、两项损耗不超过“其他”。SiLens 向它对齐（4.3） |
| 混合组、系统行的 `p_share` | `apppower.py` 已经这样做，SiLens 照搬 |
| 功率和热数据的节奏 | 每秒读 SMC、5 秒一个点、App 30 秒，SiLens 改成一样 |
| 判定规则和门槛 | `classify.py` 是基准，SiLens 照搬 |
| 跳变检测的门槛 | 两边都是前后 4 分钟、≥ 0.8 W 且 ≥ 15% |

### 13.3 改完以后仍然有意不同的

| 项 | 看板 | SiLens | 对数时怎么处理 |
| --- | --- | --- | --- |
| 行的身份 | `.app` 的名字或 `· 可执行文件名`，同名合并 | bundle id；独立成组的辅助服务经“责任进程”并回宿主 App | 按应用组 id 对齐，不按行 |
| 系统行列多少 | 只列模型功耗最高的 8 个 | 全部列出 | 比 `unlisted_w`，不比 `other_w` |
| 累计能耗 | 从看板启动起算 | 按时间窗 | 不对这一列 |
| 跳变归因的 App 部分 | 比 CPU 占用和 GPU 时间 | 比分到的瓦数 | 只对各块的差值 |
| 热压力等级 | 每 5 秒读一次，5 秒内来回跳的记不到 | 通知驱动 | 事件时刻允许差 5 秒；看板少记的短跳变不算错 |
| 取证节奏 | 没有 | 异常时 App 周期缩到 5 秒 | 对数的时段里不触发取证（或关掉） |
| 没有芯片配置的机型 | 对全部电源轨之和学底数、照样分 | 基础模式只显示模型值 | 不对 |
| 四态、隐形耗电、睡眠记录、屏幕曲线自学 | 没有 | 有 | 不对 |
| 采样间隔选择器、PMU 面板、第四块 | 有 | 不做 | 不对 |
| 电池健康 | 另外每小时起一次 `system_profiler`，读不到再用满充 ÷ 设计 | 只用满充 ÷ 设计 | 允许差一两个百分点 |

## 14. 风险

- **R1 私有接口**：`coalition_info_resource_usage`、`libIOReport`、CLPC 通道号、`IOHIDEventSystemClient` 都不是公开接口。全部走 `dlsym`，找不到就降级并在界面上写明。应用组账读不到时分摊退回看板的旧办法（CPU 按 rusage 能量比例、GPU 按时间），按簇扣留里的时间改用“读得到 rusage 的进程的 P 核 / E 核时间”，和现在的 `Apportion` 一样。
- **R2 CLPC 只对上了 macOS 27**：升到下一个大版本后自动走护栏 1。两种分母下同一段负载的结果差多少，在第 5 步人为关掉 CLPC 对比一次，写进验证记录。
- **R3 模型比例本身的偏差**：CPU 和 ANE 的模型能耗直接相加当权重，两者的偏高倍数未必相同。看板已经这样做，沿用，写进提示。
- **R4 GPU 的模型能耗不回记给 App**：`WindowServer` 替各 App 合成界面的 GPU 能耗记在它自己头上（`*_billed_to_*` 的 GPU 两项全是 0），和现状一致。
- **R5 充电时的损耗估算没有实测依据**：只是和看板对齐。提示里写明不可信。
- **R6 升级会清掉逐 App 的历史**：用户已同意。头几天排行和诊断数据不足，界面写明起算时刻。
- **R7 两套“可见”**：实时页的“可见 App”和长期页的“窗口可见”，文案要分开。
- **R8 取证周期（5 秒）下的应用组账**：每周期能耗增量小，分摊比例会跳。按 `dt` 累加后长期结果不受影响，实时表会抖。
- **R9 看板在改动期间要重启**：它现在在跑、在记 7 天日志。改完重启前要问用户；`dailylog` 的分钟行多了字段，旧行没有，读的时候按缺省处理。
- **R10 分摊周期和点的边界**：周期结束时强制结束当前点，会多出不到 5 秒的短点。都带真实 `dt`，不影响统计，只是点数略多于每小时 720 个。

## 15. 开放问题

用户已经定的都写进了正文。还要用户定的两件小事：取证的 5 秒 App 周期留不留（第 1 节）；看板要不要也把系统行全部列出、少一处差别（13.3，现在靠 `unlisted_w` 对数）。

请 Gemini 复审时表态的技术问题：

- **Q1** 2.1 第 3 步在有 CLPC 时没有做按簇扣留，只靠 `max(ΣEcpu, M_cpu)`。`M_cpu` 是整个 CPU 的模型值、不分簇，这样是否足够？还是有 CLPC 时也应该叠加按簇扣留（代价是和看板原算法偏离更多）？
- **Q2** 护栏 2 的 ANE 门槛 0.05 W、两个封顶系数 1.5 都是初值。第 11 步重看时用什么数据算够：评审给的满载数加一周的日常分布，还是要专门的 ANE / GPU 阶跃实验？
- **Q3** 3.3 的迁移把 `hours.glass_s / glass_wh` 清零、把 `raw-*.jsonl` 全删。有没有漏掉其他由旧分摊派生出来的落盘数据？
- **Q4** 7.3 的分钟表用“读出、合并、写回”，语义上等同于 `col = col + delta`，但不是一条 SQL。AGENTS.md §5 那一条的措辞要不要一并改成“库里已有的数加增量、不覆盖”？
- **Q5** 应用组里一个路径都读不到的组不成行、进“未列出”（3.1）。这类组如果长期耗电，用户就看不到它是谁。要不要改成用应用组 id 作一个只在内存里、不落盘的临时行？

## 16. Round 2 通过后的补充（2026-12-15）

Gemini 第二轮结论“通过”（`.collab/response.md`）。实现时按下面几条补充执行，和正文冲突时以这里为准。

用户的两项决定（“两边全都统一”）：
- **取证两边都有**：SiLens 保留 0.2 的取证（发现异常耗电时各 App 改为每 5 秒一次、持续 2 分钟）；看板也加上同样的取证，触发条件和时长与 SiLens 相同。看板的各 App 历史、分钟日志和跳变归因因此会出现不等长样本，一律按 `dt` 加权。
- **系统进程两边都全部列出**：看板去掉 `SYSTEM_ROWS = 8` 的截断，SiLens 不截断。

AGENTS.md 已按 2.4 改写（§4 加 `CSys`、`Apportion` 换成 `AppPower`；§5 第一条换成收紧措辞；增量落盘那条加上“单事务内读出旧值合并增量后写回”）。

采纳评审的建议改：
1. 看板 `_floors_from_log` 按时长加权时权重取 `r["power"]["sec"]`（老行回退并封顶 60 秒），不用顶层 `r["dt"]`；`_is_idle` 的屏幕点亮判断兼容旧日志：`screen_on > 0.5 if screen_on is not None else (off or 0) > 1.5`；`split` 判低活动写 `gpu_busy is not None and gpu_busy < 0.01`，`None` 时退回 `sum(gpu_pct) < 1.0`；`thermal.py` 去掉 `w_p / w_e` 后，`thHover` 按时间戳从 `PW` 序列取 `cpu_p / cpu_e`。
2. 看板 `coalition.py` 先按 UID 判出 `klass`（user / system / other_user），按 `(klass, name)` 合并，防止系统账户下的同名进程并进当前用户的行。SiLens 的 `Identity.shortName` 读不到时返回 `nil`，不再返回 `"pid <n>"`。
3. `liveNotes` 变量表补齐 `m_ane`、`rest_load`、`net`、`soc`、`soc_x025`、`soc_x040`、`ssd`、`pmp_sum`、`off`、`exp`。`Attribution.swift` 列入改动：跳变和两段对比的各块、亮度、USB 均值改读 `PointRow + minutes`，逐 App 的变化仍查 6 小时内的 `PowerRow`。
4. `PointRow` 先进内存缓冲，随每 2 分钟一次的 `flushRaw()`（以及入睡、退出前）批量写盘。3.3 的迁移先做 SQLite 单事务，`COMMIT` 成功后才删 `raw-*.jsonl`。

开放问题的定论：Q1 有 CLPC 时不叠加按簇扣留；Q2 ANE 门槛 0.05 W 定稿，封顶 1.5 用看板 7 天分钟日志统计触发率加 1–2 分钟间歇 ANE/GPU 负载抽检复核；Q3 迁移无漏项；Q4 已改 AGENTS.md；Q5 无名应用组本周期 ≥ 0.05 W 或 CPU ≥ 1% 时在实时 App 表显示为临时行“未知应用组 #<cid>”（不落盘），低于门槛进“未列出”，看板同样处理。
