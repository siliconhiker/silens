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
                if let err = engine.error { Text(err).foregroundStyle(.red) }
                SummaryView()
                Divider()
                Picker("", selection: $tab) {
                    Text("排行").tag(0)
                    if !engine.basicMode { Text("分解").tag(1) }
                    Text("电源轨读数").tag(2)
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
                Text("基础模式").font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(.orange.opacity(0.2)))
                    .help("这颗芯片（平台名 \(engine.machine.platform)）还没有芯片配置：能看整机功耗、按内核估算的排行和睡眠耗电，没有分解和依赖电源轨的判断。适配步骤见仓库的 docs/adapting-a-chip.md")
            } else if let p = engine.profile, !p.verifiedModels.contains(engine.machine.model) {
                Text("这份芯片配置没有在这个机型上核对过").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
        }
    }

    private var footer: some View {
        HStack {
            Text("数据只存在这台机器上（~/Library/Application Support/SiLens），不联网。").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("清除全部历史") { engine.clearHistory() }.controlSize(.small)
        }
    }
}

/// 第一屏：用电池时的平均功耗和续航，加上最多三条值得处理的耗电
struct SummaryView: View {
    @EnvironmentObject var engine: Engine
    static let spans: [(Double, String)] = [(900, " 15 分钟"), (3600, " 1 小时"), (21_600, " 6 小时"), (86_400, "一天"), (259_200, " 3 天"), (604_800, " 7 天")]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                let span = Self.spans.first { $0.0 == engine.avgWindow }?.1 ?? ""
                if let a = engine.average, let w = a.battery {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.1f W", w)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                        Text("过去\(span)用电池时的平均功耗（用电池 \(duration(a.batteryS))）").font(.caption).foregroundStyle(.secondary)
                    }
                    if let rem = engine.remainingWh, w > 0 {
                        // 现在用着电池：按这段时间的平均功耗，剩下的电还能用多久
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hoursText(rem / w)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                            Text("按这个功耗，剩余电量（\(engine.remainingPct.map { String(format: "%.0f%%，", $0 * 100) } ?? "")\(String(format: "%.0f Wh", rem))）还能用多久")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let full = engine.fullWh, w > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hoursText(full / w)).font(.system(size: engine.remainingWh == nil ? 28 : 18, weight: .semibold)).monospacedDigit()
                            Text(String(format: "满电（%.0f Wh）能用多久", full)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if let a = engine.average, let all = a.all {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.1f W", all)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                        Text("过去\(span)的平均功耗。这段时间几乎一直接着电源，算不出续航").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("过去\(span)还没有数据。").foregroundStyle(.secondary)
                }
                Picker("", selection: $engine.avgWindow) {
                    ForEach(Self.spans, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                if let now = engine.recent.last {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: "现在 %.1f W", engine.recent.reduce(0) { $0 + $1.total * $1.dt } / max(1e-9, engine.recent.reduce(0) { $0 + $1.dt })))
                            .monospacedDigit()
                        Text(srcLabel(now.src)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("值得处理的耗电").font(.headline).padding(.top, 4)
            if engine.findings.isEmpty {
                Text("没有发现。这里只看用电池的时段：在后台或者锁屏时持续耗电的 App、亮着屏却没人用的时间、亮度、USB 设备取电、合盖后的掉电。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(engine.findings.prefix(3)) { f in FindingCard(f: f) }
                if engine.findings.count > 3 {
                    DisclosureGroup("另外 \(engine.findings.count - 3) 条") {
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
                if f.persistent { Text("持续").font(.caption2).padding(.horizontal, 5).background(Capsule().fill(.red.opacity(0.18))) }
                Text(f.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let m = f.minutes, m >= 1 {
                    Text(String(format: "约少用 %.0f 分钟", m)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        .help("按过去 7 天用电池时的平均整机功率换算：这部分耗电相当于少用了多久")
                }
            }
            if f.kind == .app {
                let i = AppInfo.info(key: f.ignoreKey, fallbackName: f.ignoreKey)
                HStack(spacing: 6) {
                    if let icon = i.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                    if let w = i.what { Text(w).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Text(f.advice).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let n = f.note { Text(n).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                Button("忽略 7 天") { engine.ignore(f, days: 7) }
                Button("一直忽略") { engine.ignore(f, days: nil) }
                if f.kind == .sleep { Button("看每次唤醒的原因") { openWakeLog() } }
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
        try? ("最近的唤醒记录（pmset -g log，只保留含 Wake 的行）\n\n" + lines.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }
}

/// 排行：今天 / 7 天 / 30 天，每个 App 的估算能量
struct RankingView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $engine.rankHours) {
                Text("24 小时").tag(24); Text("7 天").tag(24 * 7); Text("30 天").tag(24 * 30)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            let total = engine.ranking.reduce(0) { $0 + $1.wh }
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("App").gridColumnAlignment(.leading)
                    Text("能量"); Text("其中 GPU"); Text("有功耗的时间"); Text("后台和锁屏占比")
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
                        Text("系统和读不到的进程").foregroundStyle(.secondary); Text(energy(engine.rankBlocks["sys"] ?? 0)); Text(""); Text(""); Text("")
                    }.font(.system(size: 12)).monospacedDigit()
                    GridRow {
                        Text("空闲底数").foregroundStyle(.secondary); Text(energy(engine.rankBlocks["idle"] ?? 0)); Text(""); Text(""); Text("")
                    }.font(.system(size: 12)).monospacedDigit()
                }
            }
            Text(engine.basicMode
                 ? "基础模式下这里是内核按自己的模型给每个进程记的 CPU 能量：不含 GPU，没有经过电源轨校准（在 M5 上比实测高约 1.6 倍），只用来排先后。"
                 : String(format: "各行相加（%.1f Wh，含最后两行）等于 CPU 和 GPU 各路电源轨的实测，不等于整机：内存、屏幕、SSD、转换损耗不分给 App。", total + (engine.rankBlocks["sys"] ?? 0) + (engine.rankBlocks["idle"] ?? 0)))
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
                    Text("15 分钟").tag(900.0); Text("1 小时").tag(3600.0); Text("6 小时").tag(21600.0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let tree = engine.tree() {
                TreeView(root: tree)
                footnote
            } else {
                Text("正在等第一个读数（约 30 秒）…").foregroundStyle(.secondary).frame(height: 80)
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
        var s = "格子的宽度是占整机的比例，取最近 30 秒的平均。实测 = 有传感器直接量；推断 = 读数是实测，归属是按负载对出来的；差值 = 两个实测相减；估算 = 没有读数，按经验值算的。"
        if let last = recent.last {
            if let b = last.bright, let exp = engine.recorder.screenModel.value(brightness: b) {
                let srcName = engine.profile?.screen[engine.machine.model] != nil ? "标定" : "本机学到的曲线"
                if (engine.recorder.screenModel.screenOff ?? 0) > 0.05 {
                    s += String(format: "现在亮度 %.0f%%，按%@“其他”应为 %.2f W（含不走主轨的常驻底数），实际 %.2f W。", b * 100, srcName, exp, off)
                } else {
                    s += String(format: "现在亮度 %.0f%%，按%@屏幕这一块应为 %.2f W，“其他”实际 %.2f W。", b * 100, srcName, exp, off)
                }
            } else if let b = last.bright {
                s += String(format: "现在亮度 %.0f%%。这个亮度还没有屏幕曲线（标定或者本机用电池时自学），“其他”里屏幕占多少拆不出来。", b * 100)
            }
            if last.src == 1 {
                if engine.profile?.acInputLoss != nil {
                    s += "接着电源：输入端的转换损耗按整机功率估算，单独拆成“输入损耗”一格，已经从“其他”里扣掉。"
                } else {
                    s += "接着电源：整机在适配器输入侧测量，含输入端转换损耗（该芯片尚未标定拆分），“其他”会偏大；想看屏幕占多少，用电池时看。"
                }
            }
            if last.src == 2 { s += "正在充电：这种情况下的输入损耗没测过，没有拆，“其他”会偏大，比屏幕本身多 2 W 左右也正常。想看屏幕占多少，用电池时看。" }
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
                Text("这台机器（平台名 \(engine.machine.platform)）还没有芯片配置。下面是它的 SMC 功率键读数，适配新芯片就从这里开始：步骤见仓库的 docs/adapting-a-chip.md，可以直接把 docs/agent-prompt-adapt-chip.md 交给编程 Agent。写好的配置放进 \(ChipRegistry.userDirectory.path) 后重开 App 就能用。")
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
            Button("拷贝为 JSON") {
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
            let label = b.keys.count > 1 ? "\(b.name) \((b.keys.firstIndex(of: k) ?? 0) + 1)/\(b.keys.count)" : b.name
            return (label, "\(b.name)（\(sourceLabel(b.source))）：" + (b.note ?? ""))
        }
        if let n = p.keyNotes?[k] { return (n.label, n.note) }
        if p.isRail(k) { return ("未识别", "一路电源轨，还没对出它给谁供电。它的功率合在分解树的“其他部件”里，不会丢。适配步骤见 docs/adapting-a-chip.md") }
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
func duration(_ s: Double) -> String { s >= 3600 ? String(format: "%.1f 小时", s / 3600) : String(format: "%.0f 分钟", s / 60) }

/// 排行里的一行名字：图标、本地化名、一句“这是什么”；悬停看包 id 和路径
struct AppLabel: View {
    let key: String
    let name: String

    var body: some View {
        let i = AppInfo.info(key: key, fallbackName: name)
        HStack(spacing: 6) {
            if let icon = i.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            else { Image(systemName: AppKey(key).isSystem ? "gearshape" : "terminal").foregroundStyle(.secondary).frame(width: 16) }
            VStack(alignment: .leading, spacing: 0) {
                Text(i.name + (AppKey(key).isSystem ? "（系统）" : "")).lineLimit(1).truncationMode(.middle)
                if let w = i.what { Text(w).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
            }
        }
        .help([key, i.path, i.what].compactMap { $0 }.joined(separator: "\n"))
        .frame(maxWidth: 420, alignment: .leading)
    }
}

func hoursText(_ h: Double) -> String {
    h >= 1 ? String(format: "%.0f 小时 %02.0f 分", h.rounded(.down), (h - h.rounded(.down)) * 60) : String(format: "%.0f 分钟", h * 60)
}
