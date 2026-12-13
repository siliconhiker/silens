以下评审基于对 [plan-0.2.md](../docs/plan-0.2.md)、[README.md](../README.md)、[adapting-a-chip.md](../docs/adapting-a-chip.md) 以及 `Sources/` 下全部 Swift 源码的核对。结论先行：0.2 方案抓住了产品痛点，但**核心算法、判定逻辑、存储设计与验证方案中存在多处硬伤和内部矛盾，直接交给实现者必定返工**，不能通过。

---

## 一、对“请审核人重点看的问题”逐条表态

### 1. 按时间占比分摊功率是否站得住？是否改用 `ri_energy_nj`？
- **表态：不同意现状方案，必须改。**
- **理由**：
  1. **比“低估高频”更致命的是分母缺失导致的功耗转嫁**：非 root 进程调 `proc_pid_rusage` 读不到 root 进程（`kernel_task`、`mds_stores`、`backupd`、`WindowServer` 等），且两次采样间隔内生死的短命子进程（`clang`、`git`、脚本）也会丢失。如果不把这些未归因算力保留在分母中，直接按“读到的用户态进程时间占比”归一化，一旦系统进程在 P 核狂跑 4 W 而用户态只有一个 App 跑了 1%，这 4 W 会被 100% 扣到那个无辜 App 头上。
  2. **“减去空闲底数”本身站不住**：方案既没定义空闲底数从哪来，也忽略了 Apple Silicon 漏电功耗随温度明显漂移。底数估低了，在极低负载时段同样会通过归一化把底数漂移全砸给仅存的活跃 App。
  3. **先验证，再选权重，不要盲押 `ri_energy_nj`**：[README.md](../README.md#L72) 明确提到 macOS 27 已冻结 IOReport Energy Model，而 `rusage_info_v6` 里的 `ri_energy_nj` / `ri_penergy_nj` 在非 root 下是否仍然有效、非零且反映 DVFS，方案完全没验证就直接写进验收标准了。
- **要改成什么**：
  - **开工前先用 `psprobe` 实测验证** `rusage_info_v6` 在 M5 / macOS 27 非 root 下哪些字段有真实非零输出：`ri_user_ptime` / `ri_system_ptime`、`ri_cycles` / `ri_pcycles`、`ri_energy_nj` / `ri_penergy_nj`。
  - 若 `ri_energy_nj` 和 `ri_penergy_nj` 有效，**直接以它们（而非纯时间）作为每个采样周期内 P 核与 E 核轨的相对权重**（零额外 syscall，天然吸收 DVFS 频率/电压差异），再用 SMC 实测轨功率做总量锚定；若无效，退而用 `ri_cycles` / `ri_pcycles`（或按频率估算 $f^\alpha \cdot \Delta t$）替代纯时间。
  - **在每个 5s/10s 周期即时分摊能量再累加到小时**，而不是小时汇总后再分摊；分母必须纳入系统级总忙碌度（用 `host_processor_info` 按核统计，通过 `hw.perflevel0/1` 区分 P/E 核簇），把无法归属到用户态进程的份额显式划给“系统/未归因”，禁止强行分摊给无辜 App；低占比时段不对底数差值做无上限放大。

### 2. 隐形耗电的三条标准会不会漏报或误报？菜单栏工具、同步盘、下载怎么算？
- **表态：不同意现状方案，必须改。**
- **理由**：
  1. **严重误报场景**：不区分插电/用电池（插电时系统维护、编译、充电转换损耗全会误报）；多窗口分屏或外接显示器上可见但非焦点的 App（看视频、开会、IDE）被算成“不在前台”；`WindowServer`、WebKit 辅助进程、`未归到 App` 永远不是 `frontmostApplication`。
  2. **严重漏报场景**：锁屏/熄屏后 `NSWorkspace.frontmostApplication` **不会切换**，锁屏前最后那个 App 在锁屏期间狂耗 5 小时仍算“在前台”；另外 0.25 W 偷电 24 小时耗掉 6 Wh（超 10% 电池）却因不满 0.3 W 漏报，而 0.31 W 跑 31 分钟仅耗 0.16 Wh 反而报警。
  3. **音频排除没给可落地的非 root 方案**：CoreAudio 基础属性只能知道设备在播，定位到具体进程需要 macOS 14.2+ 的 `kAudioHardwarePropertyProcessObjectList` + `kAudioProcessPropertyIsRunningOutput`，且存在浏览器音频走 helper 进程、静音标签页不释放 AudioUnit 等坑，这部分开销也未计入预算。
- **要改成什么**：
  - **默认只针对用电池时段（或将“用电池异常”与“插电异常”分离）判定隐形耗电**。
  - 门槛改为**“用电池后台累计能量 + 持续性”**（例如 24h 用电池后台能量 ≥ 0.5 Wh 且持续 ≥ 30 分钟，或平均后台功率 ≥ 0.2 W 持续 ≥ 2 小时），既防毛刺又不漏低功率长尾。
  - 前台判定必须叠加**锁屏/熄屏/睡眠状态**（非交互态一律不算前台），并对屏幕可见窗口做基本处理（例如结合屏幕解锁状态与窗口可见性/多屏焦点，详见第三节）；系统级条目（`WindowServer`、`未归到 App`）单列诊断，绝不混入可退出 App 列表。
  - **关于菜单栏常驻工具、同步盘、下载器**：不要写死大名单一概豁免（卡死的 OneDrive/Dropbox 或偷电菜单栏工具正是高发真问题）。正确做法是两层处理：
    1. **行为特征区分**：把“偶发高耗但有结束/持续时间短于数小时（如下载、短期同步）”标为低优先级或“后台活动”，把“跨多日/多小时持续无衰减占用（如卡死同步、泄露 helper）”提升为“异常隐形耗电”；
    2. **提供用户反馈闭环**：“忽略此 App（7 天 / 永久）”持久化设置，让用户自己把有意运行的同步盘、代理、菜单栏工具标记为已知，同时对视频会议/录屏补充摄像头/麦克风活跃检测（不止音频输出）。

### 3. 主动提示做到哪一步？
- **表态：同意 0.2 只在菜单栏加状态点，不同意在 0.2 默认发系统通知。**
- **理由**：
  - 0.2 的分摊与隐形判定规则未经大规模实测收敛，初期必然有误报；ad-hoc 签名 App 重构建还可能导致通知权限失效；且方案中还没有“忽略此项/白名单”交互，贸然弹窗只会造成骚扰并让用户关闭 App。
- **如果 0.3（或作为默认关闭的可选开关）引入通知，频率上限应定为**：
  - 同一来源（同 App 或同类别）**7 天内最多 1 次**（除非用户已处理后再次复发，或功耗翻倍恶化）；全局 **24 小时最多 1 条汇总通知**；
  - 通知的触发阈值要高于界面列表（例如用电池时已累计耗电 ≥ 1.5–2 Wh 且当前仍在持续），并避开全屏/专注模式，通知内必须带“忽略 7 天”操作。

### 4. 开销目标 0.2% 个核与降开销顺序是否合适？
- **表态：目标部分同意（缺关键指标），降开销顺序需微调。**
- **理由**：
  1. **只盯“0.2% 个核”不完整**：对于常驻省电工具，**每秒空闲唤醒次数（Idle Wakeups/s）** 和 **P 核 vs E 核占比** 对电池续航的影响往往大于 0.1% 的 CPU 数值差异。现在 SMC 每秒 1 次无 leeway 唤醒 + `.userInitiatedAllowingIdleSystemSleep`，即便 CPU 压到 0.18%，如果一直唤醒或调度到 P 核依然费电。
  2. **实测环境失真**：0.1.0 测 0.55% 只跑了 30 秒，0.2 验收只跑 10 分钟，**都没覆盖满 6 小时原始数据 + 30 天汇总数据时每 2 分钟一次的全量 JSON 序列化存盘开销**。
- **要改成什么**：
  - 预算改为三项硬指标：**总 CPU ≤ 0.2% 个核、P 核占比 ≈ 0%（采样线程钉在 E 核）、空闲唤醒率显著降低（测试 SMC 改 2 秒间隔或使用带 100–200 ms leeway 的 `DispatchSourceTimer`）**；验收必须在**预填满 6 小时 + 30 天数据的状态下连跑 ≥ 10 分钟（覆盖多次落盘）**。
  - 降开销顺序改为：**① 先用 Instruments/Time Profiler 定位现状 0.55% → ② 先修掉已知代码浪费（全量 JSON 写盘、`isRail` 每次编译正则、值未变仍写 `menu.title`、`occlusionState` 窗口被遮挡仍重绘） → ③ 降菜单栏刷新频率 → ④ 最后才评估是否动进程/GPU 采样间隔**（不要急着把 5s 改成 10s，10s 会让短命进程丢失翻倍、跳变归因变糊；修完 ②③ 后很可能 5s 就能达标）。

---

## 二、方案里的技术错误与站不住的假设

### 【必须改（不改不能开工）】

#### 1. 功率分摊公式存在“分母缺失 + 底数漂移 + 口径自相矛盾”
- **问题**：
  - [plan-0.2.md](../docs/plan-0.2.md#L75-L84) 声称“减去空闲底数，按各 App 的 P/E/GPU 时间占比分摊”，但既未定义空闲底数来源，也未将 root/短命进程计入各核类分母，还明确不计转换损耗；
  - 紧接着在 [plan-0.2.md](../docs/plan-0.2.md#L160) 又要求估算值与“整机差值”误差 ≤ 30%。
- **原因**：
  - 缺乏分核“未归到 App”占位项，任何 root/内核/短命进程负载都会被转嫁给同时刻的用户态进程；GPU 轨同理，底数漂移或系统 GPU 负载（如 `WindowServer` 或刚退出的客户端）会虚高放大低占比进程。
  - [README.md](../README.md#L104) 自己记录转换损耗约为各轨之和的 20%，叠加 DRAM 与 uncore 增量，单论物理定义，仅分摊 CPU/GPU 轨就天然比整机差值低 25%–40%，和验收标准直接冲突。
  - CPU 缓存（`sram`）电压随 `max(P, E)` 走，按 `P + E` 时间等权分摊，会把 P 核满频拉高电压产生的 SRAM 功耗错摊给跑 E 核的轻负载 App。
- **建议怎么改**：
  - 补齐完整的数学定义：明确每个 5s 周期内做分摊并按真实 `dt` 积分成 Wh；明确空闲底数策略（例如运行时滑动低分位估计并做下限钳位，且低利用率时不硬性全额分摊）；通过 `host_processor_info` + `hw.perflevel` 算分簇未归因占比保留在分母中；`sram` 优先按 `P/E 核功耗占比`（而非时间之和）分摊；明确界面估算值是否乘上芯片配置里的转换损耗系数，并与验证标准保持同一口径。

#### 2. “24 小时隐形耗电判断”与“小时汇总存储”数据结构直接冲突
- **问题**：[plan-0.2.md](../docs/plan-0.2.md#L68-L71) 的小时汇总只存每个 App 的 CPU/GPU 时间、估算能量、前台分钟数，原始数据只留 6 小时；但 [plan-0.2.md](../docs/plan-0.2.md#L89-L90) 要求判断“过去 24 小时里，估算功率 ≥ 0.3 W 的时间累计超过 30 分钟，且这些时间里九成以上不在前台”。
- **原因**：从小时汇总反推不出“该小时内有多少分钟瞬时功率 ≥ 0.3 W”以及“恰好在 ≥ 0.3 W 的那些分钟里是否在前台”（总前台分钟数和 ≥ 0.3 W 时段可能完全错开！）；而 6 小时原始数据又覆盖不了 24 小时。实现者拿到这份方案根本写不出来。
- **建议怎么改**：在每个采样周期就判定该 App 当前状态（电池/插电 × 前台/后台 × 是否超功率阈值），在小时汇总中为每个 App 直接累加分状态桶：`batteryBgWh`、`batteryFgWh`、`acBgWh`、`batteryBgActiveSeconds`（满足高功耗且在后台的秒数）等，使 24 小时判断可完全由小时汇总精确计算。

#### 3. “其他比屏幕标定高 0.5 W”规则与插电/充电现实冲突，必然高频误报
- **问题**：[plan-0.2.md](../docs/plan-0.2.md#L99) 写“‘其他’比屏幕标定高出 0.5 W 以上持续 30 分钟（键盘背光等）”即报隐形耗电，未限定用电池及内置屏亮屏状态。
- **原因**：[README.md](../README.md#L100) 与 [t8142.json](../Sources/PowerSplitCore/Resources/chips/t8142.json#L39) 明确指出，接电源不充电时整机每多 1 W “其他”多 0.07 W，**充电时比屏幕标定多出约 2.2 W**。按此规则，插电充电或插电轻中载超过 30 分钟 100% 误报。同理，USB-C 向外供电在插电时提示省电也无意义。
- **建议怎么改**：屏幕偏高、USB-C 外供电、“其他”偏离标定这三条规则**必须全部限定在 `onBattery`（用电池）且内置屏有效点亮（非合盖、非外接主屏无内屏数据）**下触发；且“电源状态”应直接读 `AppleSmartBattery` 的 `ExternalConnected` 和 `IsCharging`，不要靠功率阈值猜。

#### 4. 前台判断只监听 App 切换通知，在锁屏、熄屏、睡眠、多屏和 XPC 场景全面失效
- **问题**：[plan-0.2.md](../docs/plan-0.2.md#L93) 认为只靠 `NSWorkspace.didActivateApplicationNotification` 就能零开销判定“在不在前台”。
- **原因**：
  1. 锁屏、屏保、熄屏、睡眠时系统不发 App 切换通知，最后激活的 App 会被持续计为前台，造成锁屏偷电漏报；
  2. 分屏并排、画中画、外接副屏上正在观看或工作的窗口不是 `frontmostApplication`，被误判为 100% 后台；
  3. WebKit（`com.apple.WebKit.GPU` / `WebContent`）、浏览器 helper、XPC 守护进程永远不会成为激活 App，与主 App 脱节。
- **建议怎么改**：
  - 状态机必须订阅 `NSWorkspace.screensDidSleepNotification` / `screensDidWakeNotification`、`willSleepNotification` / `didWakeNotification`、`sessionDidResignActiveNotification` 以及分布式通知 `com.apple.screenIsLocked` / `screenIsUnlocked`：只要处于熄屏/锁屏/非活跃会话，当前前台 App 一律置 `nil`；
  - 统一进程→主 App 归并（见第三节第 6 点），使关联 helper 能继承或对照宿主 App 的前台状态；
  - 对分屏/多屏可见窗口，在采样周期（如每 10 秒）可低成本用 `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)` 检查是否有大面积可见的常规层（layer == 0）窗口（需实测其开销，且注意无需 Screen Recording 权限即可拿到 `kCGWindowOwnerPID`、`kCGWindowLayer`、`kCGWindowBounds`，只是拿不到窗口标题——我们恰好不需要标题！）。

#### 5. 两级存储缺少增量落盘、当前小时续接、真实 `dt` 积分与 Schema 演进设计
- **问题**：两级存储（6h 细粒度 + 30d 小时汇总）思路合理，但方案完全没写文件格式、未完成小时如何持久化，沿用 0.1.0 的单文件全量 JSON 重写会彻底毁掉 0.2% CPU 预算并损耗 SSD。
- **原因**：
  - 0.1.0 的 [Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L160-L166) 每 2 分钟把整个 6 小时 `power + cpu + gpu` 全量 `JSONEncoder` 重写磁盘，满 6 小时后单文件可达数 MB，每次编码阻塞采样线程几十到上百毫秒，每天写入数 GB；
  - 方案说“每小时写一行”，若整点才写，App 重启或睡眠前未满一小时的数据会直接丢失；
  - 0.1.0 的 `PowerRow` 不存覆盖时长 `dt`，而实际采样间隔受 `Thread.sleep(1)` 和 `now + 0.5 >= periodStart + interval` 抖动，直接按固定 5 秒算能量必然漂移超过 1%；
  - 0.1.0 在 [Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L153) 遇到 `blocks` 变化就整份丢弃历史，30 天历史不能这样设计。
- **建议怎么改**：
  - 30 天小时汇总改用 **SQLite**（系统自带 `libsqlite3`，零第三方依赖）或“按日 JSONL + 独立当前小时 checkpoint”，在每次 2 分钟存盘和 `willSleep`/`willTerminate` 时原子更新当前小时行，块功率按 `block_id` 键值存而非数组下标；
  - 6 小时原始数据改为**按小时分片的追加写（append-only JSONL/二进制）**，只保留最近 7 个分片、到期删旧文件，消除全量重写；
  - `PowerRow` 和采样累加必须用单调时钟（`mach_absolute_time`）记录真实有效 `dt`，按 `P × dt / 3600` 积分。

#### 6. 验证实验多处无法失败或自相矛盾，形同虚设
- **问题**：[plan-0.2.md](../docs/plan-0.2.md#L158-L167) 表格中几乎每一条实验都有设计漏洞：
  1. **20% 单核验证（第 160、162 行）**：没指定 P 核还是 E 核。M5 上 6 个 E 核跑满仅 1.7 W（[t8142.json](../Sources/PowerSplitCore/Resources/chips/t8142.json#L22)），20% 单 E 核增量仅约 **0.06 W**，完全淹没在 `PSTR` ±0.3 W 的仪器误差中，且根本达不到 0.3 W 隐形耗电阈值！即使绑 P 核，估算值不含 20% 转换损耗与 DRAM，与“整机差值”比本身就口径不一致；而且单进程稳态实验测不出多 App 竞争、高低频混跑和 root 干扰下的分摊错误。
  2. **GPU 后台画图验证（第 161 行）**：macOS 对不可见/最小化窗口会自动节流暂停渲染，且 GPU 图形负载伴随显著 DRAM 功耗，与整机差值比同样口径错配；同样缺多客户端竞争测试。
  3. **“正常使用一天不误报”（第 163 行）**：缺少主动构造的负向压力用例，当天恰好没充电重负载、没开会、没外接屏就能“白嫖通过”。
  4. **前五名与 `ri_energy_nj` 对照（第 164 行）**：`ri_energy_nj` 仅计 CPU，拿来对比含 GPU 的总排行口径错配；且日常活跃 App 少时前五名极易重合，无法证伪；前提 `ri_energy_nj` 是否非零也未验证。
  5. **10 分钟空盘测自身开销（第 165 行）**：测不到满 6 小时 + 满 30 天数据的写盘与查询开销，且漏测 P 核占比与唤醒率。
  6. **汇总不丢数（第 166 行）**：只对比“小时行之和 vs 5 秒原始数据积分”，如果两边都漏掉睡眠前最后一段、或都用错误 `dt` 积分，会双双出错却误差 < 1% 虚假通过。
- **建议怎么改**：
  - 负载实验改为：**明确绑定核心（如 1 满核 P 核 ≈ 3.8 W 或 50% P 核 ≈ 1.5–2 W，远超 ±0.3 W 噪声）+ 独立 Metal Compute 离屏负载**，先与**对应硬件轨差值**比对分摊精度（误差 ≤ 20%），再另行校核与整机差值的转换损耗比例；必须加入**双进程并发（高频 P 核 + 低频/E 核，以及 root 负载并发干扰）**用例；
  - “不误报”增加显式红队用例：插电充电 1 小时、后台播音频 40 分钟、分屏播视频 40 分钟、接外接屏工作 1 小时、锁屏时后台跑 1 W 负载（验证不漏报）；
  - `ri_energy_nj` 仅对照**纯 CPU 分摊排行**，且看占比相关性/误差而不只看前五集合；
  - 自身开销在预置满载历史下测 ≥ 10 分钟，同时检查总 CPU ≤ 0.2%、P 核占比、Wakeups/s；
  - 汇总守恒增加跨整点 `SIGKILL` 强杀重启与电池库仑计真实耗电 Wh 对照。

---

### 【建议改】

#### 7. “能多用多久”的换算基准与电池容量字段未明确
- **问题**：[plan-0.2.md](../docs/plan-0.2.md#L107) 只说用“电池实际满充容量和最近平均整机功率”算。
- **原因**：若取“最近 30 分钟”功率，刚跑完编译（25 W）和刚空闲（4 W）算出来的续航增益相差 6 倍，且极易误取 `AppleSmartBattery` 里的百分比字段 `MaxCapacity`（在 Apple Silicon 上常为 `100`）当成 mAh。
- **建议怎么改**：明确用 `AppleRawMaxCapacity`（或 `NominalChargeCapacity`）× 标称电压（或电池组实际平均放电电压）计算满充 Wh；续航基准改用**过去 7 天用电池期间的中位/平均整机功率**，并在文案中注明基准（如“按你用电池平均 6.2 W 算”）。

#### 8. 芯片适配层新字段 `role` 不足以支撑分摊与扩展
- **问题**：[plan-0.2.md](../docs/plan-0.2.md#L150) 只加了 `role`（`cpu_p`、`cpu_e`、`cpu_shared`、`gpu`）。
- **原因**：未表达空闲底数（若需配置或基准）、转换损耗估算系数，也未考虑未来 M 系列 Max/Ultra 多簇或多 die 情况；同时方案忽略了 `ChipProfile.currentSchema` 版本兼容策略在 30 天历史中的影响。
- **建议怎么改**：为 `ChipProfile` 补齐可选的转换损耗估算参数（如 `conversionLossRatio`）与 `role` 映射表，确保新增可选字段不破坏历史兼容。

#### 9. 建议文案缺少按进程类型的分级模板与安全兜底
- **问题**：方案只展示了一条针对 `SafariPlatformSupport.Helper` 的特例文案，未说明普通 App、终端子进程、系统守护进程、未知二进制各自输出什么建议。
- **建议怎么改**：按来源类型定义 4–5 套固定规则模板（知名系统/浏览器 helper → 重启宿主 App；普通 `.app` → 退出或检查后台登录项；系统关键进程如 `WindowServer` / `mds_stores` → 解释原因、严禁提示“退出它”；硬件类 → 调亮度/拔外设），并明确标示估算的不确定性区间。

---

## 三、方案漏掉的重要情况

1. **睡眠与唤醒（含 DarkWake / Power Nap）**
   - 睡眠期间前台计时必须冻结，否则整夜睡眠全算进睡前最后一个 App 的前台时长；
   - 现有用墙钟 `Date()` 判睡眠会在 NTP 校时、时区/夏令时变更时出错，应改用 `mach_continuous_time` 与 `mach_absolute_time` 的差值精确检测睡眠跨度，并订阅 `willSleepNotification` / `didWakeNotification`；
   - DarkWake（合盖后短暂唤醒几秒到几分钟）会被现有 `now - lastTick > 10` 直接清零丢失；同时用户最关心的“合盖一夜掉电”当前完全不可见——只需在 `willSleep` 和 `didWake` 各记一次 `AppleSmartBattery` 剩余 mAh × 电压，就能零开销补上“睡眠耗电”这一大块盲区。

2. **合盖（Clamshell 模式与合盖不睡）**
   - 接电源 + 外接屏合盖时，内置屏灭但机器持续工作：此时不应计入内置屏“亮屏分钟数”，更不能拿外接屏亮度或残留亮度去套内置屏标定曲线；
   - 不接外接屏合盖却因电源断言未能入睡（“放包里发烫掉电”）：属于最高价值的隐形耗电，方案完全未覆盖（可结合合盖状态 `AppleClamshellState` + 熄屏持续高功耗识别）。

3. **外接显示器**
   - 外接显示器设为主屏时，`CGMainDisplayID()` 不再是内置屏，导致内置屏亮度读取失败或错读外接屏（如 Studio Display）亮度；应遍历 `CGGetOnlineDisplayList` 显式查找 `CGDisplayIsBuiltin(id) != 0` 的内置屏 ID；
   - 接外接 4K/5K/6K 屏会显著拉高 Display Engine、DRAM、GPU 与 `WindowServer` 功耗，且 USB-C 便携屏会走 USB 向外供电，外接带 PD 显示器会进入插电态——这些都会触发误报，必须在小时数据中记录“是否连接外接屏”并在规则中考虑。

4. **多用户（快速用户切换与权限不对称）**
   - 切到其他登录账户（`sessionDidResignActiveNotification`）后，本用户进程仍在跑：前台 App 冻结失真、另一用户的 CPU 全部不可读而 GPU 在 IORegistry 里却部分可见（`GPUClients` 能枚举跨用户客户端，但 `proc_pidpath` 对他用户可能失败），造成 CPU/GPU 归属严重撕裂；
   - 两用户同时开 PowerSplit 会双倍轮询 SMC。建议会话失活时暂停前台计时并标记非活跃会话（甚至暂停记账或单列“其他用户活跃时段”）。

5. **App 自身被系统打盹（App Nap）与低电量模式**
   - 方案正文完全未提 App Nap，但 0.1.0 代码在 [Engine.swift](../Sources/PowerSplit/Engine.swift#L35) 挂了永久性的 `.userInitiatedAllowingIdleSystemSleep`。这既提升了调度优先级（存在跑上 P 核的风险），又在用户开启 macOS **低电量模式（Low Power Mode）** 时没有主动降频配合；
   - 若去掉防 App Nap，窗口关闭后定时器被拉长超过 10 秒，又会触发 [Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L94) 的 `now - lastTick > 10` 把采样数据全部清空！必须将“系统真睡眠检测”与“线程被调度延迟”解耦，同时将采样线程明确设低 QoS（`.background`）钉在 E 核，并在 `isLowPowerModeEnabled` 时放宽采样与刷新周期。

6. **进程名归并（CPU、GPU、前台三套口径严重分裂）**
   - 0.1.0 里 `ProcessCPU` 按父进程链向上找 12 层 `.app`（找不到加 `"· "`），而 `GPUClients` 不查父进程链、且可能拼出 `"名（localizedName）"` 或退化为 16 字符截断的 `creator`，导致同一 App 的 CPU 和 GPU 在 0.2 聚合时**根本合不到同一行**（例如终端跑 Python GPU 脚本，CPU 归 `Terminal`，GPU 归 `python3`）；
   - WebKit（`com.apple.WebKit.WebContent` / `GPU` / `Networking`）、`SafariPlatformSupport.Helper` 路径不在 `Safari.app` 下且 `ppid == 1`，三方口径均无法自动归到 `Safari`（也不能正确对齐前台状态）；
   - `.app` 目录名与 `NSRunningApplication.localizedName` 在中文系统下不一致（如 `WeChat` vs `微信`、`System Settings` vs `系统设置`），内部聚合**必须以 `bundleIdentifier`（或规范化 `.app` 路径）为主键**，展示时才渲染本地化名；
   - 需要明确定义终端子进程（是否允许按子命令细分，否则 `Terminal` 长期霸榜且无法定位具体跑飞的脚本）以及 `exec` 变身进程的处理。

7. **隐私**
   - 30 天逐小时的“每个 App 使用时长、前台分钟数、亮屏时长、充放电作息”属于高度敏感的个人行为画像，以明文存在 `~/Library/Application Support/PowerSplit/` 下，任何无沙盒进程或备份都可直接读取；
   - 方案未设计：目录/文件权限收紧（`0700` / `0600`）、UI 明确告知数据仅存本地、提供“一键清除历史数据”和“不记录特定 App”选项，以及严格约束未来归并逻辑**绝不将命令行参数、窗口标题或文件路径落盘**。

---

## 四、对 0.1.0 现有代码的核对问题（均经源码确认）

以下问题全部来自实读源码确认，不含猜测：

1. **每次 `isRail` 调用都重复编译正则表达式** — [ChipProfile.swift](../Sources/PowerSplitCore/ChipProfile.swift#L81-L84)、[Breakdown.swift](../Sources/PowerSplitCore/Breakdown.swift#L30)
   - `isRail(_:)` 内部每次都执行 `try? Regex(railPattern)`。启动枚举上千 SMC 键时编译上千次，运行期每 5 秒在 `Breakdown.split` 里仍对全部 ~33 个键重复编译 33 次。应在加载配置时预编译缓存。
2. **后台 0.55% 开销的直接代码元凶：主线程无条件唤醒、无变化也触发状态栏重绘、`windowVisible` 漏判遮挡** — [Engine.swift](../Sources/PowerSplit/Engine.swift#L32-L45)
   - 第 32 行每 5 秒无条件派发 `Task { @MainActor in self?.refresh() }`；
   - 第 43 行无条件给 `@Published var title` 赋值，即便格式化字符串与旧值相同仍触发 `objectWillChange` 和状态栏重绘；
   - 第 39 行 `windowVisible` 只查 `isVisible && canBecomeMain && !isMiniaturized`，未查 `occlusionState.contains(.visible)`，窗口被全屏 App 遮挡或处于别的桌面时仍每 5 秒拷贝全部历史、重算跳变并重绘图表；
   - 第 91–95 行 `hm(_:)` 每次调用都新建一个 `DateFormatter()`，在图表 hover 和表格渲染中反复分配。
3. **每 2 分钟全量 JSON 编码写盘 + 阻塞采样线程 + 跨线程写盘竞态** — [Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L137)、[Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L160-L166)、[App.swift](../Sources/PowerSplit/App.swift#L78-L80)
   - `save()` 在采样线程每 2 分钟将最多 6 小时的全部 `power`/`cpu`/`gpu` 全量 JSON 编码并原子重写磁盘，随数据增长 CPU 和磁盘写入同步放大；
   - `save()` 仅在拷贝内存快照时加锁，实际写文件无互斥保护，退出时 `applicationWillTerminate` 在主线程调 `save()` 可能与采样线程并发写盘，导致旧快照覆盖新快照；且采样线程没有 `stop()` 清理机制。
4. **使用墙钟 `Date()` 驱动采样周期和睡眠检测，且 `PowerRow` 不存真实 `dt`** — [Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L84-L119)
   - 依赖 `Date().timeIntervalSince1970` 做周期判定（`now + 0.5 >= periodStart + interval`）和睡眠判定（`now - lastTick > 10`）。系统时间向回校时会卡停采样循环与 GPU 差分；向前小幅校时会稀释 CPU%/GPU% 分母；且 `dt` 实际在 ~4.5–5.5 秒波动却未落盘。
5. **在持有 `NSLock` 期间调用 `Brightness.get()`** — [Recorder.swift](../Sources/PowerSplitCore/Recorder.swift#L122-L126)
   - `Brightness.get()` 调用私有框架 `DisplayServices`，写在 `lock.withLock` 内部；显示切换或唤醒卡顿会连带阻塞主线程读锁导致 UI 卡死。
6. **`Brightness` 硬编码 `CGMainDisplayID()`，多屏与合盖必错** — [Sensors.swift](../Sources/PowerSplitCore/Sensors.swift#L14-L24)
   - 外接显示器为主屏时，`CGMainDisplayID()` 指向外接屏而非内置屏，读不到亮度或错读外接屏亮度去套内置屏标定曲线；`psprobe calibrate-screen` 甚至会错调外接屏亮度。
7. **差值块在接电源/充电时的界面说明明显不够（回应作者额外提问）** — [ContentView.swift](../Sources/PowerSplit/ContentView.swift#L50-L60)、[TreeView.swift](../Sources/PowerSplit/TreeView.swift#L47-L48)、[Breakdown.swift](../Sources/PowerSplitCore/Breakdown.swift#L28-L32)
   - [ContentView.swift](../Sources/PowerSplit/ContentView.swift#L53-L57) 仅在有屏幕标定且读到亮度时，才在脚注末尾提一句插电转换损耗；无标定机型或读不到亮度时只字不提；
   - [TreeView.swift](../Sources/PowerSplit/TreeView.swift#L47-L48) 将“其他”固定标为“主要是屏幕”，根节点只写“接着电源 / 用电池”，**完全没区分“插电满电”和“正在充电”**（充电时“其他”会多 ~2.2 W）；
   - [Breakdown.swift](../Sources/PowerSplitCore/Breakdown.swift#L28-L29) 用 `battery < 0.5` 猜 `ac`，传感器瞬时读 0 或极低负载待机时容易误判；第 32 行 `usb = min(usbOut, max(0, total - main))` 在传感器误差或特殊供电状态下会截小真实的 USB 输出读数；
   - [ContentView.swift](../Sources/PowerSplit/ContentView.swift#L51-L56) 脚注里 `off` 是 30 秒均值，`bright` 和 `ac` 却取 `recent.last`，刚调亮度或插拔电源时图文自相矛盾。
8. **`GPUClients` 存在 PID 复用串名、IOKit 对象泄漏与统计漏算** — [GPUClients.swift](../Sources/PowerSplitCore/GPUClients.swift#L10-L71)
   - `Client` 与 `names` 缓存仅按 `pid` 索引，未校验进程启动时间，PID 复用会串名/错减；
   - `accelerator` 缓存的 `io_service_t` 缺少 `deinit` 中的 `IOObjectRelease`；
   - 新出现和采样间隔内退出的客户端均无增量记录，且第 52 行丢弃所有 `< 0.2%` 的客户端；`displayName` 不沿父进程归并，与 `ProcessCPU` 命名口径不一致。
9. **`ProcessCPU` 过滤前先减导致部分 CPU 蒸发、且 `meta` 不感知 `exec`** — [ProcessCPU.swift](../Sources/PowerSplitCore/ProcessCPU.swift#L56-L80)
   - 第 78 行计算 `未归到 App` 时减去的是过滤前全部用户进程之和，第 80 行又滤掉 `< 0.3%` 的小进程，导致大量低占比小进程（合计可达数个百分点）既不在榜单也不在“未归到 App”里，直接丢失；
   - 第 56 行 `meta[key]` 命中后永不更新，发生 `exec` 替换镜像（同 PID 同启动时间）时仍保留旧路径；且 `group(of:)` 遇 root/已退出父进程即断链。
10. **`ChartView` 鼠标悬停触发全量数据分桶和图表重绘** — [ChartView.swift](../Sources/PowerSplit/ChartView.swift#L10-L59)、[ChartView.swift](../Sources/PowerSplit/ChartView.swift#L72-L74)
    - `hover` 变更会重跑 `ChartView.body`，每次鼠标移动都重新遍历全部 6 小时 `engine.rows` 重算 `buckets` 并重建全部 `AreaMark`，拉高窗口打开时的 CPU/GPU 开销。
11. **`RailsView` 在主线程每 2 秒同步轮询全量 SMC 键** — [ContentView.swift](../Sources/PowerSplit/ContentView.swift#L91-L126)
    - 在 `UnsupportedView` 或展开原始电源轨时，`Timer.publish(every: 2, on: .main)` 直接在主线程同步调 `SMC.read` 读几十个键。
12. **`psprobe calibrate-screen` 信号处理非异步信号安全** — [main.swift](../Sources/psprobe/main.swift#L145-L146)
    - 在 `SIGINT` 回调里直接调 `exit(130)` 触发 `atexit_b { Brightness.set(original) }`，在信号上下文中调用非 async-signal-safe 的框架/IOKit 接口，按 Ctrl-C 时存在死锁或崩溃、导致屏幕停在 0% 亮度的风险；应改用 `DispatchSource.makeSignalSource`。

---

结论：不通过（必须先改：1. 实测验证 `rusage_info_v6` 各字段可用性并重写功率分摊模型，补齐分核“未归到 App”分母项、空闲底数定义与转换损耗口径；2. 重写隐形耗电判定与前台状态机，区分用电池与插电/充电、纳入锁屏/熄屏/睡眠/多屏可见性、给出非 root 音频/音视频检测实现并消除与小时存储结构的字段冲突；3. 统一 CPU、GPU、前台 App 三者的进程归并主键与规则，修复外接主屏/合盖亮度读取；4. 改造 6 小时与 30 天两级存储为增量/分片或 SQLite 持久化，改用单调时钟记录真实 `dt` 并补齐当前小时续接与隐私保护；5. 补充唤醒率与 E 核占比开销约束，在满载历史下验收开销，并重构存在口径矛盾和信号不足的验证实验与负向用例）
