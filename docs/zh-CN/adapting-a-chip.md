# 适配一种新芯片

[English](../adapting-a-chip.md) | 中文

SiLens 里和芯片有关的知识全部在一份 JSON 里（`Sources/SiLensCore/Resources/chips/<平台名>.json`）。适配一种新芯片就是在那台机器上做几组实验，把结果写成一份新的 JSON，不需要改 Swift 代码。

这份文档先讲为什么每种芯片要单独适配，再讲配置里每个字段是什么，最后是一步一步的实验做法。M5 的配置 [t8142.json](../../Sources/SiLensCore/Resources/chips/t8142.json) 可以当样板对着看。

## 为什么不能通用

分解靠的是 SMC 里各路电源轨的功率读数。问题在于：

- **键名没有公开含义。** `PP0b` 在 M5 上是 P 核，在别的芯片上是什么不知道，可能根本没有这个键。
- **电源树的形状不一样。** M5 的 Wi-Fi / 蓝牙芯片（N1）从主电源轨取电；M1 的（BCM4378）不从主轨取电，会落进“其他”里。同一个差值在两颗芯片上包含的东西不同。
- **整机该读哪个键也要验证。** M5 上三个“整机”读数互相差 0.3–0.5 W，对照电量计之后才选定 `PSTR`。
- **屏幕标定跟机型走。** 同一颗芯片装在 13 寸和 15 寸里，屏幕功耗不一样。

所以配置按 SoC 的平台名（如 `t8142`）匹配，屏幕标定在配置里再按机型（如 `Mac17,3`）分开存。

## 配置里有什么

| 字段 | 含义 | 怎么得到 |
|---|---|---|
| `schema` | 配置格式版本，现在是 `1` | 照抄 |
| `id`、`name` | 配置的标识和显示名 | 自己起，`id` 建议用平台名 |
| `platforms` | 匹配哪些平台名 | `siprobe info` 的“平台名” |
| `verifiedModels` | 在哪些机型上做过实验 | `siprobe info` 的“机型”。别的机型也能用这份配置，界面上会提示没有核对过 |
| `keys.total` | 整机功率的键，按顺序取第一个读得到的 | 第 3 步 |
| `keys.main` | 主电源轨的键 | 第 4 步 |
| `keys.acInput` | 适配器输入功率的键，大于 0.5 W 当作接着电源。没有填 `null` | 插拔电源看哪个键从 0 变成整机那么大 |
| `keys.battery` | 电池端功率的键，只在电源轨列表里标注（接电源且不充电时显示“—”），不参与接电源判断（看电量计的 `ExternalConnected`）。M1、M5 上都有零点偏置。没有填 `null` | 同上，反过来 |
| `railPattern` | 哪些键算一路电源轨，正则，整个键名匹配 | 第 2 步 |
| `railExclude` | 名字符合上面的正则但不是电源轨的键 | 第 2 步 |
| `blocks` | 已经对出归属的模块。每项有 `id`、`name`、`keys`（由哪几路轨供电，取和）、`group`（树里归到哪一组，可省）、`source`（`measured` 或 `inferred`）、`note`（证据，鼠标悬停时显示） | 第 5 步 |
| `notes.rest` | “主轨其余”里有什么 | 第 5、6 步的结论 |
| `notes.off` | “其他”里有什么 | 第 4、6 步的结论 |
| `notes.total` | 整机读数的精度 | 第 3 步的结论 |
| `blocks[].role` | 分摊到 App 时这一路归哪一块：`cpu_p`、`cpu_e`、`cpu_shared`（CPU 缓存这类两簇共用的）、`gpu`。0.3 起这几路实测减底数之后，CPU 三路合在一起、GPU 单独，按各应用组的模型能耗比例分（见[原理与统计口径](methodology.md#把功率分到-app)）。不填就不分到 App | 第 5 步 |
| `screen` | 屏幕标定，按机型存；可以加 `screenOffWatts`（关掉显示器、系统没睡时“其他”的功率） | 第 7 步。不写也行：App 会用电池时从历史里自学这条曲线 |
| `idleBaselines` | 0.2 用的空闲底数初值，0.3 起不再读，换成下面的 `floorDefaults`。旧配置留着也没关系 | — |
| `gpuPeakWatts` | GPU 那一路满载时的功率，W。分摊时给每个 GPU 客户端封顶 | 第 5 步的 GPU 负载 |
| `conversionLossRatio` | 有读数的各路每多 1 W，“主轨其余”约多出多少瓦（降压转换损耗）。只在换算“能多用多久”时用 | 第 6 步：拟合“主轨其余 ≈ 截距 + 系数 × 各路之和” |
| `glassSavingRatio` | 把 Liquid Glass 调到最不透明后，WindowServer 的 GPU 功率下降的比例。不写就只报耗电、不报能省多少 | 可选实验，见第 6 步 |
| `batteryNominalVolts` | 电池标称电压，按机型存，V。系统不报这个数，用来把 mAh 换成 Wh | 机型规格页上的电池 Wh ÷ `siprobe export` 里的设计容量（mAh） × 1000 |

### 0.3 加的字段

都可以不写，不写的部分界面上就不显示。M5 的 [t8142.json](../../Sources/SiLensCore/Resources/chips/t8142.json) 里每项都有。

| 字段 | 含义 | 怎么得到 |
|---|---|---|
| `floorDefaults` | 各路底数（这一路不干活也在耗的电，关掉哪个 App 都省不下来）的初值，W，键是 `cpu_p`、`cpu_e`、`sram`、`gpu`、`rest`、`dram`。App 从真正空闲的样本里自学，样本不够时用它，绝不拿忙碌样本凑 | 第 6 步：屏幕亮着、没有负载、GPU 客户端合计不到 1% 时各路的低分位 |
| `clpc` | 芯片自带能耗模型（CLPC）的隐藏通道：`driver`（AppleCLPC 驱动的包名）、`osMajor`（在哪个系统大版本上核对过）、`channels`（`cpu`、`gpu`、`ane`、`dram`、`dcs`、`pkg` 各自的通道号，十六进制字符串）。驱动包名或系统大版本对不上就不订阅，分摊退回只用应用组账 | `siprobe ioreport` 列出通道，跑一个只用 GPU、只用 ANE 的负载看哪个通道跟着涨 |
| `temperature` | 温度分组：`cpuP`、`cpuE`、`gpu`、`ane`、`skin`、`palm`、`battery`，每组取最大值。每组写 `pattern`（整个键名匹配的正则）或 `keys`；`preferSuffix` 处理成对出现的键（M1 上 `*z` 叠了固定裕量，只取 `*a`）；`fallbackKeys`、`hidProduct` 是本组读不到时的退路 | `siprobe temps`：空闲 5 分钟、CPU 满载、GPU 满载各看一次，看哪些键跟着哪种负载涨 |
| `peaks` | `ipcP`、`ipcE`（实测的 IPC 峰值）、`aneModelW`（ANE 跑满时 CLPC 给的模型功率）。Overview 上的百分比用它当满格 | 跑一个高 IPC 的小循环；跑满 ANE 的 Core ML 模型 |
| `batteryRatedWh` | 电池额定能量，Wh。剩余能量 = 剩余容量 × 它 ÷ 设计容量 | 机型规格页 |
| `restBaseWatts`、`totalUncertaintyWatts` | “主轨其余”的基础开销、整机读数的不确定度，W。只写进说明文字 | 第 6 步的拟合截距；第 3 步的对照 |
| `ui` | `coreNames`（P、E 两种核叫什么）、`ipcWidth`（每周期最多发射几条指令）、`memBandwidthGBs`（内存理论带宽）。表头说明和提示里用 | 公开资料 |
| `liveNotes` | 分解树下面带实时数值的说明条（语法见 [LiveText.swift](../../Sources/SiLensCore/LiveText.swift)） | 可选 |
| `keyNotes` | “电源轨读数”页上每个键的名字和证据，鼠标悬停显示 | 第 5 步的实验记录 |

### 英文文案

界面有中英两种语言。配置里给人看的文字都可以配一个英文版，字段名是原名加 `En`：`blocks[].nameEn`、`blocks[].noteEn`，`notes` 下的 `restEn`、`offEn`、`totalEn`、`mainSubEn`、`restSubEn`、`outsideSubEn`、`offSubEn`，`keyNotes` 每项的 `labelEn`、`noteEn`，`liveNotes` 的 `titleEn` 和每项的 `textEn`、`elseTextEn`。没写英文的，英文界面上显示中文原文，不会空着。

没有芯片配置的机器会进“基础模式”：能看 Overview（整机功耗、每核占用、内存、电池；温度要配置里的 `temperature` 才有）、各 App 表（功耗是内核的模型值，只用来排先后）、按内核估算的排行和睡眠耗电。整机功耗用 `PSTR`，读不到时只在用电池时用电池的电压 × 电流。上面的配置写好之后就是完整模式。

`blocks` 的顺序就是堆叠图从下往上的顺序。没有列进 `blocks` 的电源轨不会丢，它们合在“其他部件”里；所以先只对出把握大的几路，以后再补，分解的总和始终等于整机。

分解的公式是固定的（[Breakdown.swift](../../Sources/SiLensCore/Breakdown.swift)）：

```
其他       = 整机 − 主轨 − USB 向外供电
主轨其余   = 主轨 − 所有电源轨之和
其他部件   = 没列进 blocks 的电源轨之和
```

## 让编程 Agent 来做

[agent-prompt-adapt-chip.md](agent-prompt-adapt-chip.md) 是一份可以整段交给编程 Agent（Claude Code、Codex 之类）的提示词：它按下面的步骤调用 `siprobe` 做实验、在需要你配合时停下来叫你、把结果写成配置文件并验证。你只需要在它提示时拔电源、调亮度。

## 实验前的准备

功率的变化要归到你施加的那个负载上，别的东西就得尽量不动：

- 用电池。接着电源时整机是在适配器一侧量的，多一级转换损耗。
- 拔掉 USB-C 口上的设备。
- 把亮度固定在一档，关掉自动亮度。
- 退掉占 CPU、GPU 的 App，暂停音乐，等风扇和温度稳定。

先编译工具：

```bash
swift build --product siprobe
```

下面的命令都写成 `siprobe …`，实际是 `.build/debug/siprobe …`。

## 第 1 步：认出这台机器

```bash
siprobe info
```

记下平台名和机型。“芯片配置”那一行应该是“没有”。

## 第 2 步：看有哪些功率键

```bash
siprobe keys 10
```

它列出 SMC 里所有以 `P` 开头、类型是浮点的键和 10 秒平均。从里面找三类东西：

- **几个大的总量**：数值和你估计的整机功率（轻载的笔记本 4–8 W）差不多的。M5 上是 `PSTR`、`PPBR`、`Pb0f`，以及只比它们小两三瓦的 `PMVC`。
- **成批的小读数**：名字有规律的几十个键，M5 上形如 `PP0b`、`PR8l`（第 2 个字符 `P` 或 `R`，第 4 个字符 `b` 或 `l`，按惯例是 buck 和 LDO 两种稳压器）。这些是各路电源轨，把规律写成 `railPattern`。
- **混在规律里的例外**：如果某个总量键的名字正好也符合你写的正则，把它放进 `railExclude`，不然它会被当成一路电源轨加进各路之和。M5 的配置里排除了 `PPBR`。

判断一组键是不是电源轨的一个旁证：它们之和应当小于主轨，并且随 SoC 负载一起涨。

## 第 3 步：定整机用哪个键

候选的几个总量键可能互相差零点几瓦。用电量计的库仑计做独立参照：

1. 用电池，保持一个稳定的负载 15–20 分钟。
2. 开始和结束时各读一次电池的原始剩余容量和电压：

```bash
ioreg -rn AppleSmartBattery | grep -E '"AppleRawCurrentCapacity"|"Voltage"'
```

3. 实际功率 =（容量下降的 mAh × 平均电压）÷ 时长。同一段时间里用 `siprobe keys <秒数>` 量各候选键的平均，哪个最接近就用哪个。
4. 换一个明显不同的负载（比如 2 个核跑满）再做一次。只做一次分不清候选键是差一个比例还是差一个固定值。

`ioreg` 里的 `Amperage` 更新很慢，不能当瞬时参照；要用容量的下降。

把选定的键放在 `keys.total` 的第一个，把误差写进 `notes.total`。

## 第 4 步：找主电源轨

主电源轨是这样一个键：数值比整机小，SoC 负载涨多少它就涨多少，而“整机 − 它”在各种计算负载下基本不变、只随屏幕亮度变。

```bash
siprobe diff 20 "4核跑满" -n 4 -- yes
```

`diff` 先量 20 秒基线，再启动 `--` 后面的命令（`-n 4` 是同时启动 4 份）量 20 秒，然后杀掉它，按变化从大到小列出各键。看涨幅和整机几乎一样的那个键。然后手动把亮度从最低拉到最高各量一次：

```bash
siprobe diff 15 "亮度最高"
```

（不带命令时，在它提示“现在加上负载”的时候去调亮度。）亮度变化应当只让整机涨，候选的主轨键不动。

如果这颗芯片上找不到这样的键，现在的配置格式表达不了，见最后一节。

## 第 5 步：对出各路电源轨的归属

原则是一次只加一种负载，看哪一路跟着涨而别的不动。每种负载至少做两遍。

| 想找的模块 | 负载 | 看什么 |
|---|---|---|
| P 核 | `siprobe diff 20 P核 -- yes` | 涨得最多的那一路。再加 `-n 4` 做一次，它应当接着涨 |
| E 核 | `siprobe diff 20 E核 -- taskpolicy -b yes`（后台优先级的线程只在 E 核上跑），可以加 `-n 6` | 另一路涨，P 核那一路基本不动 |
| GPU | 第二段时跑一个吃 GPU 的程序（Core ML 指定 GPU、Metal 示例、浏览器里的 WebGL 压测） | 一路大涨，CPU 的几路只小涨 |
| 内存 | 交替跑“只在寄存器里算”和“在两大块内存之间拷”的同线程数程序，比较两者 | 只在拷内存时涨的那几路。M5 上是三路 |

几条经验：

- **比较要控制变量。** 找内存不能拿“拷内存”直接和“空闲”比，那样 CPU 的几路也在涨。要和同样线程数的纯计算比。
- **写内存负载要防编译器。** `memcpy` 的结果没人用时会被整段删掉，测出来的是空转。循环里要加带指针输入的屏障，例如 `__asm__ volatile("" : : "r"(dst), "r"(src) : "memory")`。
- **确认负载真的在跑你以为的东西。** 内存块太大会开始换页，带宽掉到几 GB/s，电源轨的表现完全不同。
- **看电压能帮忙。** 每个功率键 `PP??` 有配对的电压键 `VP??`。核的供电电压会随频率变（M5 的 P 核 0.62 → 1.01 V），内存颗粒的供电电压基本不变。`siprobe keys` 只列功率键，电压键要自己另读。
- **对不出来就不写。** 没把握的轨留在“其他部件”里，比写一个错的归属好。把证据的强弱写进 `note`，归属是对出来的都标 `"source": "inferred"`。

## 第 6 步：弄清两个差值里有什么

“主轨其余”和“其他”是差值，里面是什么要靠开关各个部件来确认，结论写进 `notes`：

- **SSD**：持续读写时看是“主轨其余”涨还是“其他”涨。
- **Wi-Fi / 蓝牙**：分别关掉再打开，看哪一块降。关 Wi-Fi 可以用 `networksetup -setairportpower en0 off`。M5 上两者都在“主轨其余”里，而且小到分辨不出来；M1 上两个都关能省约 0.6 W，落在主轨之外。
- **键盘背光、USB-C 向外供电**：M5 上都在主轨之外。
- **熄屏**：`pmset displaysleepnow` 后“其他”应当接近 0。如果剩下不少，要么有别的东西在主轨之外耗电，要么整机键选得偏高，回第 3 步。
- **转换损耗**：“主轨其余”通常随 SoC 负载一起涨，这是降压转换的损耗。在 `notes.rest` 里说明。

## 第 7 步：标定屏幕

先把前面几步的结果写成 JSON（`screen` 先留空 `{}`），放到用户配置目录里，这样不用重新编译就能生效：

```bash
mkdir -p ~/Library/Application\ Support/SiLens/chips
```

把文件存成那个目录下的 `<平台名>.json`。然后：

```bash
siprobe calibrate-screen
```

它把亮度打乱顺序设 11 档、来回两遍，每档停 10 秒（前 4 秒不计），量“其他”那一块，大约 4 分钟，结束后（包括按 Ctrl-C）恢复原来的亮度。打乱顺序、第二遍反过来走，是为了让机器慢慢变热带来的漂移不会全压在高亮度或低亮度一头。输出的最后一段可以直接贴进配置的 `screen` 里。

要用电池、不接 USB 设备，否则它会直接退出。

## 第 8 步：验证

```bash
siprobe info
```

```bash
siprobe sample 6
```

`sample` 每 5 秒打印一行分解结果。检查：

- 空闲和各种负载下，`rest`（主轨其余）都不是负数。负数说明 `railPattern` 把不是电源轨的键算进去了，或者 `keys.main` 选错了。
- 加 CPU、GPU 负载时 `off`（其他）基本不动；调亮度时只有 `off` 动。
- 加哪种负载，对应的块涨得最多。
- 打开 App（它会读用户配置目录里的文件），对着树和堆叠图再看一遍，做一次跳变归因：跑一个 5 分钟的负载，停下后图下面应当出现一升一降两个跳变，点开后结论指向你跑的那个程序。

## 第 9 步：收进仓库

1. 把 JSON 放到 `Sources/SiLensCore/Resources/chips/`。
2. 在 `Tests/SiLensCoreTests/CoreTests.swift` 里照 `testSplitMatchesDashboard` 加一个用例：抓一组真实的 SMC 读数，把你手算的分解结果写成期望值。以后有人改分解的代码，这个用例能保证新芯片的结果不变。
3. 在 README 开头的支持列表里加上这颗芯片和核对过的机型，把精度和局限写进“精度和已知的局限”。
4. `swift test`，`scripts/build_dmg.sh`。

## 配置表达不了的情况

现在的格式假设了三件事。新芯片不满足时需要改代码，改的地方都很集中：

| 假设 | 不满足时 | 改哪里 |
|---|---|---|
| 有一个“主电源轨”的键，整机 − 它 ≈ 屏幕 | 树少一层，屏幕拆不出来 | `Breakdown.split`（让 `main` 可以没有），`TreeView.swift` 里的 `Engine.tree()` |
| 一个模块的功率 = 若干路电源轨之和 | 比如需要“A 轨减 B 轨” | `ChipProfile.Block` 加字段，`Breakdown.split` 里算 `blocks` 的那一行 |
| GPU 驱动把逐进程 GPU 时间挂在 `IOAccelerator` 的子节点的 `AppUsage` 里 | 只影响 `siprobe gpu` 和 `export`（会报错）；0.3 起分摊和各 App 表的 GPU 读应用组账，不受影响 | `GPUClients.swift` |

改了配置格式里已有字段的含义时，把 `ChipProfile.currentSchema` 和所有 JSON 里的 `schema` 一起加一，旧格式的文件会被跳过而不是被读错。只是新增可省的字段不用加。
