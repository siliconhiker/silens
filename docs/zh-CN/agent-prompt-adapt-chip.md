# 给编程 Agent 的提示词：为 SiLens 适配一颗新芯片

[English](../agent-prompt-adapt-chip.md) | 中文

> 用法：在这台 Mac 上克隆仓库，然后把下面“提示词”一节整段交给你的编程 Agent（Claude Code、Codex、Gemini 等）。
> 它会自己调用 `siprobe` 做实验，需要你动手（拔电源、调亮度、关掉某些 App）时会停下来叫你。整个过程约 1–2 小时，大部分时间在等测量。

---

## 提示词

你要为 SiLens（一个 macOS 功耗诊断 App）写一份新芯片的配置文件。仓库就在当前目录。先完整读一遍 `docs/zh-CN/adapting-a-chip.md`（或英文版 `docs/adapting-a-chip.md`），它解释了为什么每种芯片要单独适配、配置里每个字段的含义和测法。再读 `Sources/SiLensCore/Resources/chips/t8142.json`（M5 的配置）当样板。

### 安全边界（必须遵守）

- 不用 `sudo`，不改任何系统设置（亮度由 `siprobe calibrate-screen` 自己改，结束后会恢复）。
- 不结束、不挂起用户的任何进程。需要安静的环境时，请用户自己退出 App。
- 不联网上传任何数据。`siprobe export` 的输出只有读数，可以放进拉取请求。
- 负载程序只用系统自带的（`yes`、`taskpolicy`）或你在仓库外临时写的小程序，跑完就删。

### 步骤

1. `swift build --product siprobe`，之后用 `.build/debug/siprobe`。
2. `siprobe info` 和 `siprobe export 10`，把输出存成 `docs/chips/<平台名>-export.json`。确认 `gpuClientsReadable` 为 true、`cores` 里 P、E 核数量和这颗芯片的规格一致。
3. **请用户配合**：拔掉电源、拔掉 USB-C 设备、亮度固定在 50% 左右、关掉自动亮度、退出占用 CPU / GPU 的 App。等用户确认后再继续。
4. 按 `docs/adapting-a-chip.md` 第 2–6 步做实验，每一步都用 `siprobe keys` 或 `siprobe diff` 拿数据：
   - 第 2 步：找电源轨的命名规律，写 `railPattern` / `railExclude`。
   - 第 3 步：定整机键。用电池时让用户保持稳定负载 15–20 分钟，开始和结束各读一次 `ioreg -rn AppleSmartBattery` 里 BatteryData 的 `AppleRawCurrentCapacity` 和 `Voltage`，换算实际放电功率，和 `PSTR`、`PPBR` 等候选键比。至少两种负载各做一次。
   - 第 4 步：`siprobe diff 20 4核 -n 4 -- yes` 找主电源轨；再让用户在提示出现时把亮度从最低调到最高，确认候选主轨键不动。
   - 第 5 步：P 核 `siprobe diff 20 P核 -- yes`（再加 `-n 4` 一次）；E 核 `siprobe diff 20 E核 -n 6 -- taskpolicy -b yes`；GPU 让用户在第二段时跑一个吃 GPU 的东西（或你写一个离屏 Metal 计算程序）；内存交替跑“只在寄存器里算”和“在两块大内存之间拷”的同线程数程序（拷内存循环里要有 `__asm__ volatile("" : : "r"(dst), "r"(src) : "memory")` 这类带指针输入的屏障，防编译器删掉）。每组至少两遍。
   - 第 6 步：`siprobe keys 30` 在完全空闲时读各路，写 `idleBaselines`；记下 GPU 满载时那一路的功率写 `gpuPeakWatts`；用几组不同负载拟合“主轨其余 ≈ 截距 + 系数 × 各路之和”，系数写 `conversionLossRatio`。
5. **请用户配合**（可选，约 4 分钟）：用电池、拔掉 USB 设备时跑 `siprobe calibrate-screen`，把输出贴进 `screen`。不做也可以，App 会自己从历史里学。
6. 写 `Sources/SiLensCore/Resources/chips/<平台名>.json`。对不出归属的电源轨不要写进 `blocks`（它们会合在“其他部件”里），每个 `blocks[].note` 写明证据，归属是对出来的就标 `"source": "inferred"`。
7. 验证：`siprobe sample 6`，检查 `rest` 不为负、加 CPU / GPU 负载时 `off` 基本不动、调亮度时只有 `off` 动；`swift test`；`scripts/build_dmg.sh` 打包后打开 App，看分解树和排行是否合理。
8. 在 `Tests/SiLensCoreTests/CoreTests.swift` 里照 `testSplitMatchesDashboard` 加一个用例：用一组真实读数和你手算的分解结果。

### 交付

开一个拉取请求，标题“适配 <芯片名>（<平台名>，<机型>）”，正文包括：

- 每一步的实验结果表（负载、各候选键的读数、结论），以及哪些地方证据弱。
- `docs/chips/<平台名>-export.json`。
- 你没能确认、需要维护者或其他用户复核的地方。

遇到 `docs/adapting-a-chip.md` 最后一节“配置表达不了的情况”（比如这颗芯片没有单独的主电源轨），停下来，在拉取请求里说明，不要自己改分解代码。
