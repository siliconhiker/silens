# 从源码构建与代码结构

[English](../development.md) | 中文

## 构建与运行

需要 Xcode（或 Xcode Command Line Tools）以及 Swift 6。

```bash
# 运行全部单元测试
swift test

# 编译、打包并生成 DMG（产物在 dist/ 下）
scripts/build_dmg.sh
```

`scripts/build_dmg.sh` 会在 `dist/` 下生成 `SiLens.app` 和 `SiLens-<版本>.dmg`。如需用自己的证书签名，设置环境变量 `SIGN_ID`；自定义版本号设置 `VERSION`。

开发时无需打包，可直接运行（**建议总是指定 `SILENS_DATA_DIR`，避免读写本机真实历史数据**）：

```bash
SILENS_DATA_DIR=/tmp/silens-test swift run SiLens
```

想体验“基础模式”（无芯片配置时的退化行为），可以伪装平台名并配合独立数据目录运行：

```bash
SILENS_PLATFORM=t9999 SILENS_DATA_DIR=/tmp/silens-test swift run SiLens
```

## 命令行工具 `siprobe`

`siprobe` 与 App 共用 `SiLensCore` 的采集与分解代码，用于芯片适配、核对读数与测量自身开销：

```bash
swift run siprobe info
```

可用子命令包括：`info`、`keys`、`diff`、`sample`、`live`、`coalitions`、`ioreport`、`temps`、`gpu`、`cpu`、`topology`、`phase`、`bench`、`watch`、`fill-history`、`export`、`calibrate-screen`，详细说明见 [Sources/siprobe/main.swift](../../Sources/siprobe/main.swift) 文件开头。

## 代码结构

```
Sources/
  CSMC/                    C：打开 AppleSMC、枚举键、读单个键（结构体内存布局须与内核驱动一致）
  CSys/                    C：应用组账（coalition）、IOReport 订阅与取样（CLPC 能耗、簇频率）、HID 温度；私有符号用 dlopen / dlsym 加载
  SiLensCore/              无界面核心库，App 和 siprobe 共用
    Machine.swift          机器平台名和机型识别
    ChipProfile.swift      芯片配置的格式、加载与按平台名匹配   ← 适配层
    Resources/chips/       每种芯片一份 JSON                     ← 适配新芯片只动这里
    SMC.swift              SMC 键的枚举和读取
    Sensors.swift          单调时钟、内置屏和亮度、电池和电源、熄屏声明、每核类型与占用
    SystemStats.swift      内存各项与压力、磁盘、网络
    Coalitions.swift       应用组账：每组的 CPU、GPU、模型能耗、指令、唤醒、磁盘
    IOReportSampler.swift  CLPC 能耗通道、簇频率分布
    Thermal.swift          热压力等级、簇频率、温度分组、整机限速判断
    Breakdown.swift        一组 SMC 读数 → 分解后的各块；原始数据行
    Floors.swift           各路底数的自学与初值
    AppPower.swift         四路实测减底数后按应用组分摊（纯函数）
    Identity.swift         进程 → App（bundle id、责任进程、父进程链）
    GroupKeys.swift        应用组 → 表里的一行
    ProcessSampler.swift   各进程 rusage（CPU 时间、能量、指令与周期、排队、换页、内存、磁盘、唤醒）
    AppTable.swift         各 App 表的逐进程汇总与子进程行（纯函数）
    Classify.swift         判定：计算密集、轻载、在等内存……（纯函数，照看板 classify.py）
    Overview.swift         Overview 的结论句（纯函数）
    PowerSegments.swift    底数 / 随负载 / 外部三段
    ThermalSeries.swift    散热曲线分桶、各等级统计
    Presence.swift         前台、可见、后台、无人值守；2D 窗口遮挡（纯函数）
    ScreenCurve.swift      屏幕曲线自学
    Sampler.swift          1 秒 / 5 秒 / 30 秒三种节奏的主循环、异常取证、睡眠记录、汇总累加
    Store.swift            SQLite：小时汇总、分钟表、热压力变化、原始数据分片；0.2 → 0.3 迁移
    Findings.swift         隐形耗电判定与建议（纯函数）
    Attribution.swift      跳变检测与两段按时长加权对比
    L10n.swift             中英文文案
  SiLens/                  SwiftUI 界面：侧栏与各页面
  siprobe/                 命令行工具
Tests/                     分解对照、分摊守恒与护栏、判定规则、迁移、窗口遮挡、屏幕曲线、跳变与加权、隐形耗电门槛
scripts/build_dmg.sh       编译 → .app → 签名 → DMG
assets/brand/              图标设计稿
docs/                      中英文文档、芯片适配指南与验证记录；历史 0.2/0.3 方案与评审归档
```

芯片相关配置只存在于两处：`Resources/chips/*.json`（数据）与 `ChipProfile.swift`（结构定义）。采样、分解、归因与界面代码中不硬编码任何具体 SMC 键名。

## 为什么不开 App Sandbox

沙盒里的进程无法打开 `AppleSMC`，一个功率读数都拿不到。因此 SiLens 无法上架 Mac App Store，仅通过 DMG 分发。
