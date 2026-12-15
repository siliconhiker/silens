import SiLensCore
import SwiftUI

/// Overview：顶上一行结论，三张卡片（每核占用 · GPU · ANE；内存 · 磁盘 · 网络；功耗 · 温度 · 续航），下面是功率拆解。
/// 字段、悬停说明和看板 static/index.html 的 Overview 一一对应
struct OverviewView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let h = headline { Text(h).font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true) }
            // 两列：左边 CPU 和内存，右边功耗那张最长的；窗口窄时排成一列
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 12) { CPUCard(); MemoryCard() }.frame(minWidth: 300)
                    PowerCard().frame(minWidth: 300)
                }
                VStack(spacing: 12) { CPUCard(); MemoryCard(); PowerCard() }
            }
            if !engine.basicMode { SegmentsCard() }
        }
    }

    private var headline: String? {
        guard let total = engine.recentMean(30, { $0.total }) else { return nil }
        let top = engine.apps.filter { !$0.unnamed && $0.share != nil }.max { ($0.share?.totalW ?? 0) < ($1.share?.totalW ?? 0) }
        let facts = Overview.Facts(totalW: total,
                                   top: top.map { (AppInfo.info(key: $0.key.id, fallbackName: $0.name).name, $0.share?.totalW ?? 0) },
                                   level: engine.points.last?.th.level, clamped: engine.recorder.clamp != nil,
                                   src: engine.points.last?.src ?? 0, batteryMinutes: batteryMinutes(engine))
        return Overview.headline(facts).text
    }
}

/// 用电池时按最近 15 分钟（醒着时）的平均功率还能用多少分钟
@MainActor func batteryMinutes(_ e: Engine, seconds: Double = 900) -> Double? {
    guard e.battery?.source == .battery, let wh = e.batteryWh, let w = e.recentMean(seconds, { $0.total }), w > 0.5 else { return nil }
    return 60 * wh / w
}

// MARK: 共用的小部件

/// 卡片：标题、正文
struct Card<Content: View>: View {
    let title: String
    var tip: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).help(tip ?? "")
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }
}

/// 大字一行：数字 + 小字说明
struct BigLine: View {
    let value: String
    var sub: String = ""
    var color: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(.system(size: 26, weight: .semibold)).monospacedDigit().foregroundStyle(color ?? .primary)
            if !sub.isEmpty { Text(sub).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

/// 键值表的一行：左边名字（悬停看说明），右边数
struct KV: View {
    let label: String
    var tip: String?
    let value: String
    var valueTip: String?
    var sub: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(.secondary).help(tip ?? "")
                Spacer(minLength: 8)
                Text(value).monospacedDigit().multilineTextAlignment(.trailing).help(valueTip ?? "")
            }
            if let sub, !sub.isEmpty {
                Text(sub).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 12.5))
    }
}

func f(_ v: Double?, _ d: Int) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "–" }

/// 每秒字节数 → 人看得懂的速率
func rate(_ bps: Double?) -> String {
    guard let b = bps else { return "–" }
    return b >= 1e6 ? String(format: "%.1f MB/s", b / 1e6) : b >= 1e3 ? String(format: "%.0f KB/s", b / 1e3) : String(format: "%.0f B/s", b)
}

// MARK: 卡片一

struct CPUCard: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let sys = engine.system
        let n = sys?.cores.count ?? CPUTopology.kinds.count
        let total = engine.split?.totalCPUPct ?? sys.map { 100 * $0.cores.reduce(0) { $0 + $1.load } } ?? 0
        let gpuUse = engine.recentMean(30) { $0.th.gpuUse }
        let ane = engine.recentMean(30) { $0.clpc?["ane"] }
        let aneMax = engine.profile?.peaks?["aneModelW"]
        Card(title: T("每核占用 · GPU · ANE", "Per-core load · GPU · ANE")) {
            BigLine(value: T(String(format: "%.1f 个核", total / 100), String(format: "%.1f cores", total / 100)),
                    sub: T("在忙，共 \(n) 个", "busy, of \(n)"))
            CoreBars(cores: sys?.cores ?? [], gpu: gpuUse, ane: ane.flatMap { a in aneMax.map { min(1, a / $0) } })
            KV(label: T("总占用", "Total CPU"), value: String(format: "%.0f%% / %d%%", total, n * 100))
            KV(label: T("GPU 使用率（按满频折算）", "GPU load (at full clock)"),
               tip: T("相当于 GPU 满频跑了多少时间：不在关断档的时间比例 × 平均频率 ÷ 最高频率。来自 IOReport 的 GPU 档位停留时间",
                      "How much of the time the GPU would be busy if it always ran at full clock: share of time powered on × average clock ÷ top clock. From the GPU frequency residency in IOReport."),
               value: gpuUse.map { String(format: "%.0f%%", 100 * $0) } ?? "–")
            KV(label: T("ANE 功率（模型）", "ANE power (model)"),
               tip: T("神经网络引擎（ANE）的功率，CLPC 能耗模型给的值，最近 30 秒平均。ANE 没有单独的电源轨，它和 P 核共用一路。括号里是功率占比：占 Core ML 跑满 ANE 时本机实测模型功率的比例，不是占用率",
                      "Power of the Neural Engine (ANE), as estimated by the chip's own energy model (CLPC), 30-second average. The ANE has no power rail of its own; it shares one with the P cores. The percentage is power relative to a Core ML job that fully loads the ANE on this Mac, not a busy percentage."),
               value: aneText(ane, aneMax))
            sideRow(.visible)
            sideRow(.rest)
            KV(label: T("P 核 频率", "P-core clock"),
               tip: T("P 簇平均频率（按在跑的时间加权，IOReport 的档位停留时间，最近 30 秒）。后面的百分比是占这个簇最高频率的比例",
                      "Average clock of the P-core cluster while it's running (IOReport frequency residency, last 30 seconds). The percentage is relative to the cluster's top clock."),
               value: ghz(engine.recentMean(30) { $0.th.pGHz }, max: DVFS.current.pMHz?.last))
            KV(label: T("E 核 频率", "E-core clock"), tip: T("E 簇平均频率，口径同上", "Average clock of the E-core cluster, measured the same way."),
               value: ghz(engine.recentMean(30) { $0.th.eGHz }, max: DVFS.current.eMHz?.last))
        }
    }

    private func aneText(_ ane: Double?, _ mx: Double?) -> String {
        guard let ane else { return "–" }
        let v = ane < 0.995 ? String(format: "%.0f mW", 1000 * ane) : String(format: "%.2f W", ane)
        return v + (mx.map { T(String(format: " (功率占满载 %.0f%%)", 100 * ane / $0), String(format: " (%.0f%% of full load)", 100 * ane / $0)) } ?? "")
    }

    private func ghz(_ g: Double?, max mhz: Double?) -> String {
        guard let g else { return "–" }
        return String(format: "%.2f GHz", g) + (mhz.map { String(format: " (%.0f%%)", 100 * g / ($0 / 1000)) } ?? "")
    }


    private func valueTip(_ g: GroupsSummary.Side, label: String, rest: Bool, tot: Double, ipcT: (Double?, Double?, String) -> String) -> String {
        let pk = engine.profile?.peaks
        var vt = T(String(format: "\(label)：CPU %.0f%%（全机 %.0f%%，\(g.count) 个应用组）", g.cpuPct, tot),
                   String(format: "\(label): CPU %.0f%% (whole Mac %.0f%%, \(g.count) app groups)", g.cpuPct, tot))
        if rest {
            vt += T(String(format: "，其中进了应用组的 %.0f%%，其余是内核和中断", g.groupsCPUPct), String(format: ", of which %.0f%% is in app groups and the rest is the kernel and interrupts", g.groupsCPUPct))
        }
        vt += T("；", "; ") + ipcT(g.ipcP, pk?["ipcP"], "P") + T("；", "; ") + ipcT(g.ipcE, pk?["ipcE"], "E")
            + T(String(format: "；空闲唤醒 %.0f 次/秒", g.idleWakeupsPerSec), String(format: "; %.0f idle wake-ups/s", g.idleWakeupsPerSec))
        return vt
    }

    private enum SideKind { case visible, rest }

    @ViewBuilder private func sideRow(_ k: SideKind) -> some View {
        let s = engine.split?.summary
        let g = s.map { k == .visible ? $0.visible : $0.rest }
        let tot = s?.totalCPUPct ?? 0
        let label = k == .visible ? T("用户可见的 App", "Apps you can see") : T("用户不可见的", "Background")
        let tip = k == .visible
            ? T("有 Dock 图标、能切到前台的 App（连同它们的子进程，按应用组 coalition 算）占总 CPU 占用的比例；后面是这些 App 合起来在 P 核、E 核上的 IPC（每个周期执行的指令数，指令数之和 ÷ 周期数之和）。悬停数值看 IPC 占本机微基准实测峰值的比例和空闲唤醒次数。下一行是其中 CPU 占用最多的那个，以及它占全机 CPU、GPU、ANE 的比例",
                "Share of all CPU time used by apps with a Dock icon (including their helper processes, grouped by coalition). After it: the IPC of these apps on P and E cores (instructions per clock cycle). Hover the value for IPC relative to this chip's measured peak and idle wake-ups. The next line shows the busiest of them and its share of total CPU, GPU and ANE.")
            : T("其余全部：菜单栏小工具、后台服务和守护进程、其他用户和系统账户的进程（按应用组读，不需要 root），以及没进任何应用组的内核和中断。后面是这些进程合起来的 P 核、E 核 IPC（内核和中断的计数器读不到，不在里面）。下一行是其中 CPU 占用最多的那个，以及它占全机 CPU、GPU、ANE 的比例",
                "Everything else: menu bar tools, background services and daemons, processes of other users and system accounts (read per coalition, no root needed), and the kernel and interrupts. After it: their combined P and E core IPC (kernel and interrupt counters can't be read, so they're left out). The next line shows the busiest of them and its share of total CPU, GPU and ANE.")
        if let g, let s {
            let share = tot > 0 ? String(format: "%.0f%%", 100 * g.cpuPct / tot) : "–"
            let ipc = { (x: Double?) in x.map { String(format: "%.2f", $0) } ?? "–" }
            let pk = engine.profile?.peaks
            let ipcT = { (x: Double?, peak: Double?, c: String) -> String in
                guard let x else { return T("\(c) 核：这段时间几乎没跑", "\(c) cores: barely ran in this period") }
                return T(String(format: "\(c) 核 IPC %.2f", x), String(format: "\(c)-core IPC %.2f", x))
                    + (peak.map { T(String(format: "，占本机实测峰值 %g 的 %.0f%%", $0, 100 * x / $0), String(format: ", %.0f%% of this chip's measured peak %g", 100 * x / $0, $0)) } ?? "")
            }
            let vt = valueTip(g, label: label, rest: k == .rest, tot: tot, ipcT: ipcT)
            let pc = { (x: Double?, t: Double, min: Double) in t > min ? String(format: "%.0f%%", 100 * (x ?? 0) / t) : "–" }
            let top = g.topKey.map { key in
                let name = AppInfo.info(key: key, fallbackName: GroupKeyer.displayName(key: key)?.text ?? g.topName ?? key).name
                return "\(name)  CPU \(pc(g.topCPUPct, tot, 0)) · GPU \(pc(g.topGPUPct, s.gpuPct, 0.5)) · ANE \(pc(g.topANEW, s.aneW, 0.005))"
            }
            KV(label: label, tip: tip, value: "\(share) · IPC P \(ipc(g.ipcP)) / E \(ipc(g.ipcE))", valueTip: vt, sub: top)
        } else {
            KV(label: label, tip: tip, value: "–")
        }
    }
}

/// 每核一根柱子（P 橙、E 青），最后是 GPU（紫）和 ANE（粉）
struct CoreBars: View {
    let cores: [LiveSystem.Core]
    let gpu: Double?
    let ane: Double?

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(cores) { c in bar(c.load, c.p ? Theme.pCore : Theme.eCore, "\(c.p ? "P" : "E")\(c.id)", tip: "CPU \(c.id): \(Int((100 * c.load).rounded()))%") }
            Spacer().frame(width: 6)
            bar(gpu ?? 0, Theme.gpu, "GPU", tip: T("GPU 使用率（按最高频率折算）: ", "GPU load (at full clock): ") + (gpu.map { "\(Int((100 * $0).rounded()))%" } ?? T("没有读数", "no reading")))
            bar(ane ?? 0, Theme.ane, "ANE", tip: T("ANE 功率占满载（模型）: ", "ANE power vs. full load (model): ") + (ane.map { "\(Int((100 * $0).rounded()))%" } ?? T("没有读数", "no reading")))
        }
        .frame(height: 64)
    }

    private func bar(_ v: Double, _ c: Color, _ label: String, tip: String) -> some View {
        VStack(spacing: 2) {
            GeometryReader { g in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2).fill(.quaternary.opacity(0.6))
                    RoundedRectangle(cornerRadius: 2).fill(c).frame(height: g.size.height * max(0, min(1, v)))
                }
            }
            Text(label).font(.system(size: 8.5)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        .frame(minWidth: 12, maxWidth: 22)
        .help(tip)
        .animation(.easeOut(duration: 0.3), value: v)
    }
}

// MARK: 卡片二

struct MemoryCard: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let s = engine.system
        Card(title: T("内存 · 磁盘 · 网络", "Memory · Disk · Network")) {
            let pr = s?.pressure ?? 0
            BigLine(value: Overview.pressure(pr).text, color: pr == 1 ? Theme.ok : pr == 2 ? Theme.warn : pr == 4 ? Theme.bad : Theme.idle)
            if let m = s?.memory {
                MemoryBar(m: m)
                KV(label: T("内存 已用 / 可用", "Memory used / available"),
                   tip: T("已用 = App 内存 + 内核锁定 + 压缩器；可用 = 缓存 + 空闲。两者相加比物理内存少几百 MB，那部分是固件和内核启动时留用的，系统不计入",
                          "Used = app memory + wired + compressed. Available = cached files + free. Together they come to a few hundred MB less than the installed memory; that part is reserved by firmware and the kernel at boot."),
                   value: String(format: "%.1f / %.1f GB", m.used, m.available))
            }
            let rd = engine.recentMean(30) { $0.memRead }, wr = engine.recentMean(30) { $0.memWrite }
            KV(label: T("内存带宽 读 / 写", "Memory bandwidth read / write"),
               tip: T("内存控制器自己统计的读、写带宽（IOReport 的 DRAM Bandwidth 字节计数或 DCS BW 直方图），最近 30 秒平均",
                      "Read and write bandwidth as counted by the memory controller itself (IOReport DRAM bandwidth counters), 30-second average."),
               value: rd == nil && wr == nil ? "–" : String(format: "%.1f / %.1f GB/s", rd ?? 0, wr ?? 0))
            KV(label: T("内存压缩 / 解压", "Compress / decompress"), value: String(format: "%.1f / %.1f MB/s", s?.compressMBs ?? 0, s?.decompressMBs ?? 0))
            KV(label: T("换入 / 换出", "Swap in / out"), value: String(format: "%.1f / %.1f MB/s", s?.swapInMBs ?? 0, s?.swapOutMBs ?? 0))
            KV(label: T("磁盘 IO 读 / 写", "Disk read / write"),
               tip: T("系统累计读写字节数求差，最近 30 秒平均", "Difference in the system's total bytes read and written, 30-second average."),
               value: "\(rate(engine.recentMean(30) { $0.diskRead })) / \(rate(engine.recentMean(30) { $0.diskWrite }))")
            KV(label: T("网络 IO 下行 / 上行", "Network down / up"),
               tip: T("网卡累计收发字节数求差，最近 30 秒平均", "Difference in total bytes received and sent by the network interfaces, 30-second average."),
               value: "\(rate(engine.recentMean(30) { $0.netRx })) / \(rate(engine.recentMean(30) { $0.netTx }))")
        }
    }
}

/// 物理内存的五段：App、内核锁定、压缩器（已用），缓存、空闲（可用）
struct MemoryBar: View {
    let m: SystemStats.Memory

    var body: some View {
        let parts: [(String, Double, Color)] = [("App", m.app, Theme.memApp), (T("内核锁定", "Wired"), m.wired, Theme.memWired),
                                                (T("压缩器", "Compressed"), m.compressed, Theme.memCompressed),
                                                (T("缓存", "Cached"), m.cached, Theme.memCache), (T("空闲", "Free"), m.free, Theme.memFree)]
        let tot = max(parts.reduce(0) { $0 + $1.1 }, 1e-9)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle().fill(p.2).frame(width: max(0, (g.size.width - 4) * p.1 / tot)).help(String(format: "%@ %.1f GB", p.0, p.1))
                    }
                }
            }
            .frame(height: 12).clipShape(RoundedRectangle(cornerRadius: 3))
            .help(T("物理内存的构成，左边三块是已用，右边两块是可用", "What physical memory holds. The three blocks on the left are in use; the two on the right are available."))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 2) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(p.2).frame(width: 8, height: 8)
                        Text(p.0).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        Text(String(format: "%.1f GB", p.1)).monospacedDigit()
                        Text(String(format: "%.0f%%", 100 * p.1 / tot)).foregroundStyle(.tertiary).monospacedDigit()
                    }
                    .font(.system(size: 11))
                }
            }
        }
    }
}

// MARK: 卡片三

struct PowerCard: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let last = engine.points.last
        let b = engine.battery
        Card(title: T("功耗 · 温度 · 续航", "Power · Temperature · Battery")) {
            BigLine(value: f(engine.recentMean(30) { $0.total }, 1) + " W", sub: T("整机功率", "total power"))
            if let b, let pct = b.percent { BatteryBar(pct: pct, wh: engine.batteryWh, state: acText(b)) }
            let ws = engine.windowStats
            KV(label: T("平均功率", "Average power"),
               tip: T("工具栏“时间窗”选的时间段里的平均整机功率（PSTR），= 用电量 ÷ 醒着的时长。睡眠期间没有采样，只算醒着的时间",
                      "Average total power (PSTR) over the time range picked in the toolbar = energy used ÷ time awake. Nothing is sampled during sleep, so only awake time counts."),
               value: ws.map { String(format: "%.1f W", $0.avg) } ?? "–")
            KV(label: T("醒着 / 用电量", "Awake / energy used"),
               tip: T("工具栏“时间窗”选的时间段里醒着的时长，以及这段时间的用电量（平均功率 × 醒着的时长）",
                      "How long the Mac was awake in the selected time range, and the energy it used (average power × time awake)."),
               value: ws.map { Overview.span($0.awake).text + String(format: " / %.1f Wh", $0.avg * $0.awake / 3600) } ?? "–")
            KV(label: T("续航", "Battery left"),
               tip: T("剩余能量（电池管理芯片报的 mAh × 电压）除以最近 15 分钟醒着时的平均整机功率。悬停在右边的数字上可以看用的功率、按最近 1 分钟算的结果和系统自己的估计",
                      "Remaining energy (mAh × voltage, from the battery chip) divided by the average power over the last 15 awake minutes. Hover the number for the power used, the estimate from the last minute, and macOS's own estimate."),
               value: batteryLeft(b), valueTip: batteryTip(b))
            KV(label: T("热压力等级", "Thermal pressure"),
               tip: T("系统的热压力等级，离开 Nominal 就表示开始因为发热限制性能。详情在“功耗、散热与降频”",
                      "macOS's thermal pressure level. Anything above Nominal means the Mac has started slowing down because of heat. Details under “Power, Thermal & Throttling”."),
               value: levelText(last?.th.level))
            KV(label: T("机身表面温度", "Case surface temp"),
               tip: T("SMC 的 TVS0/1，按实测行为推断的机身表面估算温度，最近 30 秒平均", "SMC sensors TVS0/1, which by their measured behavior look like an estimate of the case surface temperature. 30-second average."),
               value: f(engine.recentMean(30) { $0.th.tSkin }, 1) + " ℃")
            KV(label: T("CPU / GPU 温度", "CPU / GPU temp"),
               tip: T("P 核附近管芯传感器的最高温（SMC 的 Tp*）/ GPU 管芯传感器的最高温（SMC 的 Tg*，读不到时回退到 IOHID GPU MTR 传感器），最近 30 秒平均",
                      "Hottest die sensor near the P cores (SMC Tp*) / hottest GPU die sensor (SMC Tg*, falling back to the IOHID GPU MTR sensor), 30-second average."),
               value: "\(f(engine.recentMean(30) { $0.th.tP }, 1)) / \(f(engine.recentMean(30) { $0.th.tGpu }, 1)) ℃")
            KV(label: T("电池温度", "Battery temp"), tip: T("SMC 的 TB0T–TB2T 中最高的那个，最近 30 秒平均", "Highest of the SMC sensors TB0T–TB2T, 30-second average."),
               value: f(engine.recentMean(30) { $0.th.tBatt }, 1) + " ℃")
            KV(label: T("屏幕亮度", "Screen brightness"), tip: T("内建屏幕的亮度（0–100%），最近 30 秒平均", "Brightness of the built-in display (0–100%), 30-second average."),
               value: engine.recentMean(30) { $0.bright }.map { "\(Int((100 * $0).rounded()))%" } ?? "–")
            let usb = engine.recentMean(30) { $0.usb } ?? 0
            KV(label: T("USB-C 对外供电", "USB-C power out"),
               tip: T("从 USB-C 口给外设供的电（电池管理芯片 AppleSmartBattery 报的 PowerOutDetails），最近 30 秒平均。没插东西时是 0。不含给外设升压的损耗",
                      "Power the USB-C ports supply to connected devices (PowerOutDetails from the AppleSmartBattery chip), 30-second average. 0 when nothing is plugged in. Doesn't include the boost-converter loss."),
               value: usb < 0.005 ? "0 W" : String(format: "%.2f W", usb))
            KV(label: T("电池健康 / 循环", "Battery health / cycles"),
               tip: T("满充容量 ÷ 设计容量（和系统设置“电池健康”里的最大容量同一个意思）和充电循环次数", "Full-charge capacity ÷ design capacity (the same idea as Maximum Capacity in Battery Health) and the charge cycle count."),
               value: b?.health.map { String(format: "%.0f%% / ", 100 * $0) + (b?.cycles.map(String.init) ?? "–") + T(" 次", "") } ?? "–",
               valueTip: healthTip(b))
        }
    }

    private func acText(_ b: Battery.State) -> String? {
        switch b.source {
        case .battery: nil
        case .ac: T("接着电源", "on power")
        case .charging: T("正在充电", "charging")
        }
    }

    private func batteryLeft(_ b: Battery.State?) -> String {
        guard let b else { return "–" }
        if let ac = acText(b) { return ac + T("，不耗电池", ", battery idle") }
        return batteryMinutes(engine).map { T("约 ", "about ") + Overview.hoursMinutes($0).text } ?? "–"
    }

    private func batteryTip(_ b: Battery.State?) -> String {
        guard let b, let pct = b.percent else { return "" }
        var s = T("电量 \(pct)%", "Battery \(pct)%")
        if let ac = acText(b) { return s + T("，", ", ") + ac }
        if let m = batteryMinutes(engine), let w = engine.recentMean(900, { $0.total }) {
            s += T(String(format: "，照最近 15 分钟的 %.1f W 还能用约 ", w), String(format: "; at the last 15 minutes' %.1f W, about ", w)) + Overview.hoursMinutes(m).text + T("", " left")
        }
        if let m = batteryMinutes(engine, seconds: 60), let w = engine.recentMean(60, { $0.total }) {
            s += T(String(format: "；照最近 1 分钟的 %.1f W 约 ", w), String(format: "; at the last minute's %.1f W, about ", w)) + Overview.hoursMinutes(m).text
        }
        if let os = b.osMinutes { s += T("（系统估计 ", " (macOS estimates ") + Overview.hoursMinutes(os).text + T("）", ")") }
        return s
    }

    private func levelText(_ l: Int?) -> String {
        guard let l else { return "–" }
        let name = Thermal.levels[min(max(0, l), Thermal.levels.count - 1)]
        guard let since = engine.thermalSince, let now = engine.points.last?.ts else { return name }
        return name + T("，已持续 ", ", for ") + Overview.span(now - since).text
    }

    private func healthTip(_ b: Battery.State?) -> String {
        guard let b, let full = b.fullCharge, let d = b.designCapacity else { return "" }
        return T(String(format: "满充容量 %.0f mAh，设计容量 %.0f mAh（%.1f%%）", full, d, 100 * full / d), String(format: "Full charge %.0f mAh, design capacity %.0f mAh (%.1f%%)", full, d, 100 * full / d))
            + (b.designCycles.map { T("；设计循环寿命 \($0) 次", "; rated for \($0) cycles") } ?? "")
    }
}

/// 电量条：20% 以下红，40% 以下黄
struct BatteryBar: View {
    let pct: Int
    let wh: Double?
    let state: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(.quaternary.opacity(0.6))
                    RoundedRectangle(cornerRadius: 3).fill(pct <= 20 ? Theme.bad : pct <= 40 ? Theme.warn : Theme.ok)
                        .frame(width: g.size.width * Double(pct) / 100)
                }
            }
            .frame(height: 8)
            Text(T("电池 \(pct)%", "Battery \(pct)%") + (wh.map { T(String(format: " · 剩 %.1f Wh", $0), String(format: " · %.1f Wh left", $0)) } ?? "")
                 + (state.map { T("，", ", ") + $0 } ?? ""))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

// MARK: 功率拆解

struct SegmentsCard: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let floors = engine.split?.floors ?? [:]
        let src = engine.split?.floorOverall ?? ""
        let input = currentInput()
        let o = input.map { PowerSegments.split($0, floors: floors, profile: engine.profile) }
        let wh = windowWh(floors: floors)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(T("功率拆解 · 底数 / 随负载 / 外部", "Where the power goes · baseline / load / external")).font(.headline)
                    .help(T("整机功率分成三段，加起来等于整机（最近 30 秒平均），和“功耗、散热与降频”里的分解是同一组数。底数：这个亮度下什么都不干也要的电，逐路优先使用 7 天日志或近期内存里真正空闲时的实测样本；若某一路一直忙、还没有足够空闲样本，则保持用芯片配置里的实测空闲初始值（绝不拿高负载读数充当底数）；随负载：超过底数的部分，关掉 App 能省的电在这里；外部：给插着的设备供电、接电源时的输入损耗。每段下面的 Wh 是工具栏时间窗里醒着时这一段用掉的电。",
                            "Total power split into three parts that add up to the whole (30-second average); same numbers as the breakdown in “Power, Thermal & Throttling”. Baseline: what the Mac draws at this brightness while doing nothing, measured from truly idle moments in the 7-day log or recent samples; a rail that has always been busy keeps the measured idle value from the chip config (a busy reading is never used as the baseline). Load: everything above the baseline; this is what closing apps can save. External: power for plugged-in devices and the adapter's input loss. The Wh under each part is the energy it used while awake in the selected time range."))
                Spacer()
                if let short = Overview.floorSourceShort(src) {
                    Text(short.text).font(.caption).foregroundStyle(["mixed", "default", "zero"].contains(src) ? Theme.warn : .secondary)
                        .help(floorTip(src))
                }
            }
            if let o, let input, input.total > 0 { content(o, input: input, wh: wh, src: src) }
            else { Text(T("正在等第一个读数…", "Waiting for the first reading…")).foregroundStyle(.secondary) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }

    /// 最近 30 秒各点的平均，当作一个点来拆
    private func currentInput() -> PowerSegments.Input? {
        guard let p = engine.profile, let last = engine.points.last else { return nil }
        let pts = engine.points.filter { $0.ts > last.ts - 30 }
        let w = pts.reduce(0) { $0 + $1.dt }
        guard w > 0 else { return nil }
        func m(_ f: (PointRow) -> Double) -> Double { pts.reduce(0) { $0 + f($1) * $1.dt } / w }
        var blocks: [String: Double] = [:]
        for (i, id) in p.blockIDs.enumerated() { blocks[id] = m { i < $0.blocks.count ? $0.blocks[i] : 0 } }
        // off 在点里已经扣掉了两份估算损耗，拆的时候要用扣之前的（split 自己会再估一遍）
        let acIn = pts.compactMap(\.acIn).isEmpty ? nil : m { $0.acIn ?? 0 }
        return .init(total: m(\.total), blocks: blocks, railsOther: m(\.railsOther), rest: m(\.rest), off: m { $0.off + ($0.usbLoss ?? 0) + ($0.acLoss ?? 0) },
                     usb: m(\.usb), acIn: acIn, src: last.src)
    }

    /// 时间窗里每行拆一次，乘 dt 加起来，Wh
    private func windowWh(floors: [String: Double]) -> (base: Double, load: Double, ext: Double) {
        guard let p = engine.profile else { return (0, 0, 0) }
        let t0 = (engine.rows.last?.ts ?? Clock.wall) - engine.window
        var out = (base: 0.0, load: 0.0, ext: 0.0)
        for r in engine.history where r.ts > t0 && r.total > 0 {
            var blocks: [String: Double] = [:]
            for (i, id) in p.blockIDs.enumerated() where i < r.blocks.count { blocks[id] = r.blocks[i] }
            let o = PowerSegments.split(.init(total: r.total, blocks: blocks, railsOther: r.railsOther, rest: r.rest,
                                              off: r.off + (r.usbLoss ?? 0) + (r.acLoss ?? 0), usb: r.usb, acIn: r.acIn, src: r.src),
                                        floors: floors, profile: p)
            out.base += o.base * r.dt / 3600; out.load += o.load * r.dt / 3600; out.ext += o.external * r.dt / 3600
        }
        return out
    }

    private func floorTip(_ src: String) -> String {
        let per = engine.split?.floorSource ?? [:]
        let rn: [String: String] = ["cpu_p": T("P 核", "P cores"), "cpu_e": T("E 核", "E cores"), "sram": T("缓存", "cache"), "gpu": "GPU", "dram": T("内存", "memory"),
                                    "rails_other": T("各路电源轨之和", "sum of rails"), "rest": T("主轨其余", "rest of main rail")]
        let sn: [String: String] = ["log": T("7天日志", "7-day log"), "recent": T("近期空闲", "recent idle"), "default": T("标定初始值", "calibrated start"), "zero": "0"]
        let list = per.keys.sorted().map { k in T("\(rn[k] ?? k)（\(sn[per[k]!] ?? per[k]!)）", "\(rn[k] ?? k) (\(sn[per[k]!] ?? per[k]!))") }
        return T("", "Baseline ") + Overview.floorSource(src).text + (list.isEmpty ? "" : T("。逐路来源：", ". Source per rail: ") + list.joined(separator: T("、", ", ")))
    }

    @ViewBuilder
    private func content(_ o: PowerSegments.Output, input: PowerSegments.Input, wh: (base: Double, load: Double, ext: Double), src: String) -> some View {
        let total = max(input.total, 1e-9)
        let pct = { (w: Double) in String(format: "%.0f%%", 100 * w / total) }
        let segs: [(String, Double, Color)] = [(T("底数", "Baseline"), o.base, Theme.segBase), (T("随负载", "Load"), o.load, Theme.segLoad),
                                               (T("外部", "External"), o.external, Theme.segExt)]
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(segs, id: \.0) { s in
                    let fr = s.1 / total
                    ZStack {
                        Rectangle().fill(s.2)
                        Text(fr > 0.16 ? "\(s.0) \(pct(s.1))" : fr > 0.06 ? pct(s.1) : "").font(.system(size: 11, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    }
                    .frame(width: max(0, (g.size.width - 2) * fr))
                    .help(T(String(format: "%@ %.2f W，占整机 %@", s.0, s.1, pct(s.1)), String(format: "%@ %.2f W, %@ of the total", s.0, s.1, pct(s.1))))
                }
            }
        }
        .frame(height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
        .animation(.easeOut(duration: 0.4), value: o.load)
        let whTot = wh.base + wh.load + wh.ext
        let flWhy = T("底数", "Baseline ") + Overview.floorSource(src).text
        let bright = engine.recentMean(30) { $0.bright }.map { "\(Int((100 * $0).rounded()))%" } ?? "–"
        let hasDram = engine.profile?.blockIDs.contains("dram") ?? false
        let charging = input.src == 2
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16, alignment: .top)], alignment: .leading, spacing: 10) {
            column(segs[0], whNow: wh.base, whTot: whTot, pct: pct, rows: [
                (T("计算", "Compute"), o.baseCompute, T("CPU、GPU、ANE 等芯片部件不干活时的电：P 核、E 核、CPU 缓存、GPU 各自的空闲底数之和。空闲的簇基本断电，所以很小。", "Power of the CPU, GPU, ANE and other chip parts while idle: the sum of the idle baselines of the P cores, E cores, CPU cache and GPU. Idle clusters mostly power off, so it's small. ") + flWhy),
                hasDram ? (T("内存", "Memory"), o.baseDram, T("三路内存电源轨在屏幕亮着、机器最闲时的读数（保持数据、自刷新）。", "Reading of the three memory rails with the screen on and the Mac at its quietest (keeping data, self-refresh). ") + flWhy) : nil,
                (T("SSD、无线、转换", "SSD, wireless, conversion"), o.baseRest, T("主轨其余（SSD、无线芯片、主板其他芯片、降压转换损耗）在屏幕亮着、机器最闲时的读数。", "Rest of the main rail (SSD, wireless chip, other board chips, voltage conversion loss) with the screen on and the Mac at its quietest. ") + flWhy),
                (T("屏幕等", "Screen etc."), o.screen, T("整机 − 主轨 − USB-C，主要是屏幕（当前亮度 \(bright)），也含键盘背光。只随亮度变，不随负载变，这里给当前值", "Whole Mac − main rail − USB-C: mostly the screen (brightness now \(bright)), plus keyboard backlight. Changes with brightness, not with load; this is the current value")),
            ].compactMap { $0 })
            column(segs[1], whNow: wh.load, whTot: whTot, pct: pct, rows: [
                (T("计算", "Compute"), o.loadCompute, T("CPU、GPU、ANE 等各路芯片电源轨超过底数的部分。App 干活时主要涨这一块；“各 App”页的功耗就是把它分给各个 App", "Chip rails (CPU, GPU, ANE…) above their baseline. This is what goes up when apps do work; the power on the Apps page splits it among apps")),
                hasDram ? (T("内存", "Memory"), o.loadDram, T("内存电源轨超过底数的部分，跟着内存读写带宽走", "Memory rails above baseline; follows memory read/write bandwidth")) : nil,
                (T("SSD、无线、转换", "SSD, wireless, conversion"), o.loadRest, T("主轨其余超过底数的部分：读写 SSD、联网，以及负载大时降压转换的损耗也跟着变大", "Rest of the main rail above baseline: SSD reads/writes, networking, and the voltage conversion loss that grows with load")),
            ].compactMap { $0 })
            if o.usb > 0.05 || o.acLoss > 0.01 {
                column(segs[2], whNow: wh.ext, whTot: whTot, pct: pct, rows: [
                    o.usb > 0.05 ? (T("USB-C 对外供电", "USB-C power out"), o.usb + o.usbLoss, T("给插着的设备供电（含升压损耗估算）", "Power for plugged-in devices (incl. estimated boost loss)")) : nil,
                    o.acLoss > 0.01 ? (charging ? T("电源与充电损耗", "Power and charging loss") : T("电源输入损耗", "Power input loss"), o.acLoss,
                                       charging ? T("接电源充电时输入端与充电电路的转换损耗，按适配器总输入估算", "Conversion loss in the input and charging circuits while charging, estimated from total adapter input")
                                                : T("接着电源时输入端的转换损耗，按适配器输入功率估算", "Input conversion loss on power, estimated from adapter input power")) : nil,
                ].compactMap { $0 })
            }
        }
    }

    private func column(_ seg: (String, Double, Color), whNow: Double, whTot: Double, pct: @escaping (Double) -> String,
                        rows: [(String, Double, String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(seg.2).frame(width: 10, height: 10)
                Text(seg.0).fontWeight(.semibold)
                Spacer()
                Text(String(format: "%.2f W", seg.1)).fontWeight(.semibold).monospacedDigit()
                Text(pct(seg.1)).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(whTot > 0 ? T(String(format: "用了 %.2f Wh，占 %.0f%%", whNow, 100 * whNow / whTot), String(format: "Used %.2f Wh, %.0f%%", whNow, 100 * whNow / whTot)) : " ")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(rows, id: \.0) { r in KV(label: r.0, tip: r.2, value: String(format: "%.2f W", max(0, r.1)), sub: nil) }
        }
    }
}
