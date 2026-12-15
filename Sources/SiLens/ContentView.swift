import Combine
import SiLensCore
import SwiftUI

/// 窗口：打开只有一屏结论；分解树、曲线、排行、电源轨读数都在“详情”里
struct ContentView: View {
    @EnvironmentObject var engine: Engine
    @State private var tab = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let err = engine.error { Text(err.text).foregroundStyle(Theme.bad) }
                SummaryView()
                Divider()
                Picker("", selection: $tab) {
                    Text(T("排行", "Ranking")).tag(0)
                    if !engine.basicMode { Text(T("分解", "Breakdown")).tag(1) }
                    Text(T("电源轨读数", "Rail readings")).tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                switch tab {
                case 1: BreakdownDetail()
                case 2: RailsView(all: engine.basicMode)
                default: RankingView()
                }
                footer
            }
            .padding(16)
        }
        .onAppear { engine.markFindingsSeen() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("SiLens").font(.title2).fontWeight(.semibold)
            Text("\(engine.machine.brand) · \(engine.machine.model)").foregroundStyle(.secondary)
            if engine.basicMode {
                Text(T("基础模式", "Basic mode")).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Theme.warn.opacity(0.2)))
                    .help(T("这颗芯片（平台名 \(engine.machine.platform)）还没有芯片配置：能看整机功耗、按内核估算的排行和睡眠耗电，没有分解和依赖电源轨的判断。适配步骤见仓库的 docs/adapting-a-chip.md",
                             "This chip (platform \(engine.machine.platform)) has no chip profile yet: you get whole-machine power, a ranking from the kernel's estimates and sleep drain, but no breakdown or rail-based checks. See docs/adapting-a-chip.md in the repo to add one"))
            } else if let p = engine.profile, !p.verifiedModels.contains(engine.machine.model) {
                Text(T("这份芯片配置没有在这个机型上核对过", "This chip profile hasn't been checked on this model")).font(.caption).foregroundStyle(Theme.warn)
            }
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            Text(T("数据只存在这台机器上（~/Library/Application Support/SiLens），不联网。", "Data stays on this Mac (~/Library/Application Support/SiLens) and never goes online."))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Picker(T("语言", "Language"), selection: $engine.language) {
                Text(T("跟随系统", "System")).tag(Language.system)
                Text("中文").tag(Language.zh)
                Text("English").tag(Language.en)
            }
            .fixedSize().controlSize(.small)
            Button(T("清除全部历史", "Clear All History")) { engine.clearHistory() }.controlSize(.small)
        }
    }
}

/// 第一屏：用电池时的平均功耗和续航，加上最多三条值得处理的耗电
struct SummaryView: View {
    @EnvironmentObject var engine: Engine
    /// (秒, 选择器上的字, 句子里“过去……”的说法)
    static var spans: [(Double, String, String)] {
        [(900, T(" 15 分钟", "15 min"), T(" 15 分钟", "15 minutes")), (3600, T(" 1 小时", "1 hour"), T(" 1 小时", "hour")),
         (21_600, T(" 6 小时", "6 hours"), T(" 6 小时", "6 hours")), (86_400, T("一天", "1 day"), T("一天", "day")),
         (259_200, T(" 3 天", "3 days"), T(" 3 天", "3 days")), (604_800, T(" 7 天", "7 days"), T(" 7 天", "7 days"))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                let span = Self.spans.first { $0.0 == engine.avgWindow }?.2 ?? ""
                if let a = engine.average, let w = a.battery {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.1f W", w)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                        Text(T("过去\(span)用电池时的平均功耗（用电池 \(duration(a.batteryS))）", "Average power on battery over the past \(span) (\(duration(a.batteryS)) on battery)")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let rem = engine.remainingWh, w > 0 {
                        // 现在用着电池：按这段时间的平均功耗，剩下的电还能用多久
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hoursText(rem / w)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                            Text(T("按这个功耗，剩余电量（\(engine.remainingPct.map { String(format: "%.0f%%，", $0 * 100) } ?? "")\(String(format: "%.0f Wh", rem))）还能用多久",
                                   "Time left on the remaining charge (\(engine.remainingPct.map { String(format: "%.0f%%, ", $0 * 100) } ?? "")\(String(format: "%.0f Wh", rem))) at this power"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let full = engine.fullWh, w > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hoursText(full / w)).font(.system(size: engine.remainingWh == nil ? 28 : 18, weight: .semibold)).monospacedDigit()
                            Text(String(format: T("满电（%.0f Wh）能用多久", "Time on a full charge (%.0f Wh)"), full)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if let a = engine.average, let all = a.all {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.1f W", all)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                        Text(T("过去\(span)的平均功耗。这段时间几乎一直接着电源，算不出续航", "Average power over the past \(span). It was on AC almost the whole time, so battery life can't be estimated")).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(T("过去\(span)还没有数据。", "No data for the past \(span) yet.")).foregroundStyle(.secondary)
                }
                Picker("", selection: $engine.avgWindow) {
                    ForEach(Self.spans, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                if let now = engine.recent.last {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: T("现在 %.1f W", "Now %.1f W"), engine.recent.reduce(0) { $0 + $1.total * $1.dt } / max(1e-9, engine.recent.reduce(0) { $0 + $1.dt })))
                            .monospacedDigit()
                        Text(srcLabel(now.src)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(T("值得处理的耗电", "Worth fixing")).font(.headline).padding(.top, 4)
            if engine.findings.isEmpty {
                Text(T("没有发现。这里只看用电池的时段：在后台或者锁屏时持续耗电的 App、亮着屏却没人用的时间、亮度、USB 设备取电、合盖后的掉电。",
                       "Nothing found. Only time on battery is checked: apps that keep using power in the background or while locked, the screen on with nobody using it, brightness, USB devices drawing power, and drain while asleep."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(engine.findings.prefix(3)) { f in FindingCard(f: f) }
                if engine.findings.count > 3 {
                    DisclosureGroup(T("另外 \(engine.findings.count - 3) 条", "\(engine.findings.count - 3) more")) {
                        ForEach(engine.findings.dropFirst(3)) { f in FindingCard(f: f) }
                    }
                }
            }
        }
    }
}

struct FindingCard: View {
    @EnvironmentObject var engine: Engine
    let f: Finding

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if f.persistent { Text(T("持续", "Ongoing")).font(.caption2).padding(.horizontal, 5).background(Capsule().fill(Theme.bad.opacity(0.18))) }
                Text(f.title.text).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let m = f.minutes, m >= 1 {
                    Text(String(format: T("约少用 %.0f 分钟", "≈ %.0f min less"), m)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        .help(T("按过去 7 天用电池时的平均整机功率换算：这部分耗电相当于少用了多久", "Converted with the average power on battery over the past 7 days: how much battery time this costs"))
                }
            }
            if f.kind == .app {
                let i = AppInfo.info(key: f.ignoreKey, fallbackName: f.ignoreKey)
                HStack(spacing: 6) {
                    if let icon = i.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                    if let w = i.what { Text(w.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Text(f.advice.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let n = f.note { Text(n.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                Button(T("忽略 7 天", "Ignore for 7 days")) { engine.ignore(f, days: 7) }
                Button(T("一直忽略", "Always ignore")) { engine.ignore(f, days: nil) }
                if f.kind == .sleep { Button(T("看每次唤醒的原因", "See wake reasons")) { openWakeLog() } }
            }
            .controlSize(.small).buttonStyle(.link)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }

    /// 只在用户点开时读系统日志里最近的唤醒记录，放进临时文件用“控制台”之外的文本编辑器打开
    private func openWakeLog() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "log"]
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let lines = text.split(separator: "\n").filter { $0.contains("DarkWake") || $0.contains("Wake ") }.suffix(300)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SiLens-wake-reasons.txt")
        try? (T("最近的唤醒记录（pmset -g log，只保留含 Wake 的行）\n\n", "Recent wakes (pmset -g log, only lines containing Wake)\n\n") + lines.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }
}

/// 排行：今天 / 7 天 / 30 天，每个 App 的估算能量
struct RankingView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $engine.rankHours) {
                Text(T("24 小时", "24 hours")).tag(24); Text(T("7 天", "7 days")).tag(24 * 7); Text(T("30 天", "30 days")).tag(24 * 30)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            let total = engine.ranking.reduce(0) { $0 + $1.wh }
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("App").gridColumnAlignment(.leading)
                    Text(T("能量", "Energy")); Text(T("其中 GPU", "On GPU")); Text(T("有功耗的时间", "Active time")); Text(T("后台和锁屏占比", "Background share"))
                }
                .font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(engine.ranking.prefix(25)) { r in
                    GridRow {
                        AppLabel(key: r.app, name: r.name)
                        Text(energy(r.wh)); Text(energy(r.gpuWh))
                        Text(duration(r.activeS)); Text(String(format: "%.0f%%", r.bgShare * 100))
                    }
                    .font(.system(size: 12)).monospacedDigit()
                }
                if !engine.basicMode {
                    Divider()
                    GridRow {
                        Text(T("没列出的进程和内核", "Unlisted processes and kernel")).foregroundStyle(.secondary); Text(energy(engine.rankBlocks["unlisted"] ?? 0)); Text(""); Text(""); Text("")
                    }.font(.system(size: 12)).monospacedDigit()
                    GridRow {
                        Text(T("底数", "Floor")).foregroundStyle(.secondary); Text(energy(engine.rankBlocks["floor"] ?? 0)); Text(""); Text(""); Text("")
                    }.font(.system(size: 12)).monospacedDigit()
                }
            }
            Text(engine.basicMode
                 ? T("基础模式下这里是内核按自己的模型给每个应用组记的 CPU、GPU、ANE 能量，没有经过电源轨校准，只用来排先后。",
                     "In basic mode this is the CPU, GPU and ANE energy the kernel books to each app group by its own model. It isn't calibrated against the power rails; use it only for ordering.")
                 : String(format: T("各行相加（%.1f Wh，含最后两行）等于 CPU 和 GPU 各路电源轨的实测，不等于整机：内存、屏幕、SSD、转换损耗不分给 App。",
                                     "The rows add up (%.1f Wh, including the last two) to the measured CPU and GPU rails, not the whole machine: memory, screen, SSD and conversion loss aren't given to apps."), total + (engine.rankBlocks["unlisted"] ?? 0) + (engine.rankBlocks["floor"] ?? 0)))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { engine.refreshRanking() }
    }
}

/// 0.1.0 的分解树、曲线、跳变归因
struct BreakdownDetail: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                Picker("", selection: $engine.window) {
                    Text(T("15 分钟", "15 min")).tag(900.0); Text(T("1 小时", "1 hour")).tag(3600.0); Text(T("6 小时", "6 hours")).tag(21600.0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let tree = engine.tree() {
                TreeView(root: tree)
                footnote
            } else {
                Text(T("正在等第一个读数（约 30 秒）…", "Waiting for the first reading (about 30 s)…")).foregroundStyle(.secondary).frame(height: 80)
            }
            ChartView()
            JumpsBar()
            if let c = engine.comparison { AttributionView(c: c) }
        }
    }

    /// 屏幕按曲线的估算不画成格子，写在脚注里，免得把估算和实测混在一层
    private var footnote: some View {
        let recent = engine.recent, wt = max(1e-9, recent.reduce(0) { $0 + $1.dt })
        let off = recent.reduce(0) { $0 + $1.off * $1.dt } / wt
        var s = T("格子的宽度是占整机的比例，取最近 30 秒的平均。实测 = 有传感器直接量；推断 = 读数是实测，归属是按负载对出来的；差值 = 两个实测相减；估算 = 没有读数，按经验值算的。",
                  "Cell width is the share of the whole machine, averaged over the last 30 s. Measured = read directly from a sensor; Inferred = the reading is measured but its owner was matched by load; Difference = one measurement minus another; Estimate = no reading, worked out from typical values. ")
        if let last = recent.last {
            if let b = last.bright, let exp = engine.recorder.screenModel.value(brightness: b) {
                let srcName = engine.profile?.screen[engine.machine.model] != nil ? T("标定", "the calibration") : T("本机学到的曲线", "the curve learned on this Mac")
                if (engine.recorder.screenModel.screenOff ?? 0) > 0.05 {
                    s += String(format: T("现在亮度 %.0f%%，按%@“其他”应为 %.2f W（含不走主轨的常驻底数），实际 %.2f W。", "Brightness is %.0f%%; by %@ \"Other\" should be %.2f W (including the constant floor off the main rail), and it is %.2f W. "), b * 100, srcName, exp, off)
                } else {
                    s += String(format: T("现在亮度 %.0f%%，按%@屏幕这一块应为 %.2f W，“其他”实际 %.2f W。", "Brightness is %.0f%%; by %@ the screen should be %.2f W, and \"Other\" is %.2f W. "), b * 100, srcName, exp, off)
                }
            } else if let b = last.bright {
                s += String(format: T("现在亮度 %.0f%%。这个亮度还没有屏幕曲线（标定或者本机用电池时自学），“其他”里屏幕占多少拆不出来。", "Brightness is %.0f%%. There's no screen curve for this brightness yet (calibrated, or learned on battery on this Mac), so the screen's share of \"Other\" can't be split out. "), b * 100)
            }
            if last.src == 1 {
                if engine.profile?.acInputLoss != nil {
                    s += T("接着电源：输入端的转换损耗按整机功率估算，单独拆成“输入损耗”一格，已经从“其他”里扣掉。", "On AC: the input conversion loss is estimated from total power, shown as its own \"Input loss\" cell and taken out of \"Other\". ")
                } else {
                    s += T("接着电源：整机在适配器输入侧测量，含输入端转换损耗（该芯片尚未标定拆分），“其他”会偏大；想看屏幕占多少，用电池时看。", "On AC: the whole machine is measured on the adapter input side and includes the input conversion loss (not yet calibrated for this chip), so \"Other\" reads high. Check on battery to see the screen's share. ")
                }
            }
            if last.src == 2 { s += T("正在充电：这种情况下的输入损耗没测过，没有拆，“其他”会偏大，比屏幕本身多 2 W 左右也正常。想看屏幕占多少，用电池时看。", "Charging: the input loss in this state hasn't been measured or split out, so \"Other\" reads high; 2 W or so above the screen itself is normal. Check on battery to see the screen's share.") }
        }
        return Text(s).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// SMC 功率键的实时读数。all = true 时列出全部 P 开头的键（基础模式用，也是适配新芯片的起点）。
/// 读 SMC 放在后台队列，不卡界面
struct RailsView: View {
    @EnvironmentObject var engine: Engine
    var all = false
    @State private var values: [(String, Double)] = []
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private static let reader = RailReader()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.basicMode {
                Text(T("这台机器（平台名 \(engine.machine.platform)）还没有芯片配置。下面是它的 SMC 功率键读数，适配新芯片就从这里开始：步骤见仓库的 docs/adapting-a-chip.md，可以直接把 docs/agent-prompt-adapt-chip.md 交给编程 Agent。写好的配置放进 \(ChipRegistry.userDirectory.path) 后重开 App 就能用。",
                       "This Mac (platform \(engine.machine.platform)) has no chip profile yet. Below are its SMC power-key readings, which is where adapting a new chip starts: see docs/adapting-a-chip.md in the repo, or hand docs/agent-prompt-adapt-chip.md to a coding agent. Put the finished profile in \(ChipRegistry.userDirectory.path) and reopen the app."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(values, id: \.0) { k, v in
                    HStack(spacing: 6) {
                        Text(k).fontWeight(.medium)
                        Text(String(format: "%.3f W", v)).foregroundStyle(v >= 0.05 ? .primary : .secondary)
                        if let (label, note) = describe(k) {
                            Text(label).foregroundStyle(.secondary)
                            Text(Image(systemName: "info.circle")).foregroundStyle(.tertiary).help(note)
                        }
                    }
                }
            }
            .font(.system(size: 11.5, design: .monospaced))
            Button(T("拷贝为 JSON", "Copy as JSON")) {
                let obj: [String: Any] = ["platform": engine.machine.platform, "model": engine.machine.model, "brand": engine.machine.brand,
                                          "os": engine.machine.osVersion, "watts": Dictionary(uniqueKeysWithValues: values)]
                if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(decoding: d, as: UTF8.self), forType: .string)
                }
            }
            .controlSize(.small)
        }
        .onAppear { read() }
        .onReceive(timer) { _ in read() }
    }

    /// 每个键的短名和悬停说明：模块里的电源轨（几路合成一块的标“内存 1/3”）、芯片配置里标注过的键、
    /// 其余符合电源轨命名规律的键（还没对出归属，合在“其他部件”里）
    private func describe(_ k: String) -> (String, String)? {
        guard let p = engine.profile else { return nil }
        if let b = p.blocks.first(where: { $0.keys.contains(k) }) {
            let name = b.title.text
            let label = b.keys.count > 1 ? "\(name) \((b.keys.firstIndex(of: k) ?? 0) + 1)/\(b.keys.count)" : name
            return (label, T("\(name)（\(sourceLabel(b.source))）：", "\(name) (\(sourceLabel(b.source))): ") + (b.help?.text ?? ""))
        }
        if let n = p.keyNotes?[k] { return (n.title.text, n.help.text) }
        if p.isRail(k) {
            return (T("未识别", "Unknown"), T("一路电源轨，还没对出它给谁供电。它的功率合在分解树的“其他部件”里，不会丢。适配步骤见 docs/adapting-a-chip.md",
                                         "A power rail not yet matched to what it powers. Its power is counted in \"Other parts\" in the breakdown tree, so nothing is lost. See docs/adapting-a-chip.md"))
        }
        return nil
    }

    private func read() {
        if all {
            Self.reader.read { v in values = v }
        } else {
            values = engine.recorder.rails.sorted { $0.key < $1.key }
        }
    }
}

/// 在后台队列里读全部 P 开头的 SMC 键
final class RailReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "SiLens.rails", qos: .utility)
    private var keys: [SMC.Key] = []

    func read(_ done: @escaping @MainActor ([(String, Double)]) -> Void) {
        queue.async { [self] in
            if keys.isEmpty { keys = SMC.floatKeys { $0.hasPrefix("P") } }
            let v = keys.compactMap { k in SMC.read(k).map { (k.name, $0) } }.sorted { $0.0 < $1.0 }
            DispatchQueue.main.async { done(v) }
        }
    }
}

func energy(_ wh: Double) -> String { wh >= 0.1 ? String(format: "%.2f Wh", wh) : String(format: "%.0f mWh", wh * 1000) }
func duration(_ s: Double) -> String { s >= 3600 ? String(format: T("%.1f 小时", "%.1f h"), s / 3600) : String(format: T("%.0f 分钟", "%.0f min"), s / 60) }

/// 排行里的一行名字：图标、本地化名、一句“这是什么”；悬停看包 id 和路径
struct AppLabel: View {
    let key: String
    let name: String

    var body: some View {
        let i = AppInfo.info(key: key, fallbackName: GroupKeyer.displayName(key: key)?.text ?? name)
        HStack(spacing: 6) {
            if let icon = i.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            else { Image(systemName: AppKey(key).isSystem ? "gearshape" : "terminal").foregroundStyle(.secondary).frame(width: 16) }
            VStack(alignment: .leading, spacing: 0) {
                Text(i.name + (AppKey(key).isSystem ? T("（系统）", " (system)") : "")).lineLimit(1).truncationMode(.middle)
                if let w = i.what { Text(w.text).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
            }
        }
        .help([key, i.path, i.what?.text].compactMap { $0 }.joined(separator: "\n"))
        .frame(maxWidth: 420, alignment: .leading)
    }
}

func hoursText(_ h: Double) -> String {
    h >= 1 ? String(format: T("%.0f 小时 %02.0f 分", "%.0f h %02.0f min"), h.rounded(.down), (h - h.rounded(.down)) * 60) : String(format: T("%.0f 分钟", "%.0f min"), h * 60)
}
