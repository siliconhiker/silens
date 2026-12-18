import Combine
import SiLensCore
import SwiftUI

/// 第一屏：用电池时的平均功耗和续航，加上最多三条值得处理的耗电
struct SummaryView: View {
    @EnvironmentObject var engine: Engine
    /// 句子里“过去……”的说法
    static func phrase(_ s: Double) -> String {
        switch s {
        case 900: T(" 15 分钟", "15 minutes")
        case 3600: T(" 1 小时", "hour")
        case 21_600: T(" 6 小时", "6 hours")
        case 86_400: T(" 24 小时", "24 hours")
        default: T(" 7 天", "7 days")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MigrationNote(seconds: engine.window)
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                let span = Self.phrase(engine.window)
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
                Spacer()
                if let now = engine.recent.last {
                    Text(srcLabel(now.src))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(.quaternary.opacity(0.6)))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(T("值得处理的耗电", "Worth fixing")).font(.headline)
                let updated = engine.findingsUpdatedAt.map { T(" · 更新于 \(hm($0))", " · Updated \(hm($0))") } ?? ""
                Text(T("固定排查过去 24 小时（合盖睡眠查 7 天），仅统计用电池时段",
                       "Always checks the last 24 hours (7 days for sleep), on battery only") + updated)
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            if engine.findings.isEmpty {
                FindingBaselineCard(summary: engine.findingSummary)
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

struct FindingBaselineCard: View {
    let summary: FindingSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if summary.batteryS24h < 60 && summary.sleepHours == 0 {
                Text(T("没有发现。过去 24 小时几乎未用电池，拔掉电源使用一段时间后会开始排查。",
                       "Nothing found. Almost no battery use in the last 24 hours; checks begin once you run on battery."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(summary.batteryS24h >= 60
                     ? T("没有发现异常。过去 24 小时用电池 \(duration(summary.batteryS24h))，已检查各项均低于告警门槛：",
                         "Nothing unusual found. Checked \(duration(summary.batteryS24h)) on battery in the last 24 hours — all metrics are below alert thresholds:")
                     : T("没有发现异常。过去 24 小时几乎未用电池，已检查合盖睡眠记录均正常：",
                         "Nothing unusual found. Almost no awake battery use in the last 24 hours; lid-closed sleep records look normal:"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    if summary.batteryS24h >= 60 {
                        if !summary.basicMode {
                            row(T("后台最高 App", "Top background app"),
                                value: summary.topApp.map { String(format: "%@ · %.2f Wh", $0.name, $0.wh) } ?? T("无明显耗电", "Negligible"),
                                limit: T("门槛 ≥ 0.50 Wh 且 ≥ 30 分钟", "threshold ≥ 0.50 Wh & ≥ 30 min"))
                            if let pct = summary.avgBrightnessPct {
                                row(T("屏幕平均亮度", "Avg screen brightness"),
                                    value: String(format: "%.0f%%", pct),
                                    limit: T("门槛 > 70%", "threshold > 70%"))
                            }
                            row(T("亮屏无人用", "Unattended screen-on"),
                                value: duration(summary.idleScreenS),
                                limit: T("门槛 ≥ 30 分钟", "threshold ≥ 30 min"))
                        }
                        row(T("USB-C 对外供电", "USB-C power out"),
                            value: String(format: "%.2f Wh", summary.usbWh),
                            limit: T("门槛 ≥ 0.50 Wh", "threshold ≥ 0.50 Wh"))
                    }
                    if let sp = summary.sleepPctPerHour {
                        row(T("合盖睡眠掉电（7 天）", "Lid-closed sleep (7 d)"),
                            value: String(format: T("%.1f%%/小时（共 %.1f 小时）", "%.1f%%/h (%.1f h total)"), sp, summary.sleepHours),
                            limit: T("门槛 > 1.0%/小时", "threshold > 1.0%/h"))
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
    }

    private func row(_ label: String, value: String, limit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
            Text(value).font(.callout).monospacedDigit()
            Spacer(minLength: 8)
            Text(limit).font(.caption).foregroundStyle(.tertiary)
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
            MigrationNote(seconds: Double(engine.rankHours) * 3600)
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
        DataFooter()
    }
}

/// 历史放在哪、怎么清掉（长期两页的底部）
struct DataFooter: View {
    @EnvironmentObject var engine: Engine
    @State private var confirm = false

    var body: some View {
        HStack {
            Text(T("数据只存在这台机器上（~/Library/Application Support/SiLens），不联网。", "Data stays on this Mac (~/Library/Application Support/SiLens) and never goes online."))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(T("清除全部历史", "Clear All History")) { confirm = true }.controlSize(.small)
        }
        .padding(.top, 8)
        .confirmationDialog(T("清除全部历史？", "Clear all history?"), isPresented: $confirm) {
            Button(T("清除", "Clear"), role: .destructive) { engine.clearHistory() }
        } message: {
            Text(T("排行、诊断和曲线用的历史都会删掉，不能恢复。", "The history behind the ranking, diagnosis and charts is deleted and can't be restored."))
        }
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
                        if idleBatteryOffset(k) {
                            // 接电源、电池不充不放时电池端读数只剩零点偏置（M5 上 0.6–1.3 W），显示成“—”，原值放在悬停里
                            Text("—").foregroundStyle(.secondary)
                                .help(T(String(format: "接电源、电池不充不放，电池实际没有放电。传感器此时读 %.3f W，是零点偏置", v),
                                        String(format: "On AC with the battery idle, so it isn't actually discharging. The sensor reads %.3f W, which is its zero offset", v)))
                        } else {
                            Text(String(format: "%.3f W", v)).foregroundStyle(v >= 0.05 ? .primary : .secondary)
                        }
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

    /// 芯片配置里的电池端功率键，且此刻接着电源、不在充电
    private func idleBatteryOffset(_ k: String) -> Bool {
        !all && k == engine.profile?.keys.battery && engine.battery?.source == .ac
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
        guard engine.windowVisible else { return }      // 窗口被挡住时不读 SMC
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
    let m = Int((h * 60).rounded())
    return m >= 60 ? String(format: T("%d 小时 %02d 分", "%d h %02d min"), m / 60, m % 60) : String(format: T("%d 分钟", "%d min"), m)
}

/// 升级到 0.3 时清掉了旧算法的逐 App 历史：所选时间段早于升级时刻时说明逐 App 的数据从哪天起
struct MigrationNote: View {
    @EnvironmentObject var engine: Engine
    let seconds: Double

    var body: some View {
        if let m = engine.store?.migratedAt, m > Clock.wall - seconds {
            let when = Date(timeIntervalSince1970: m).formatted(.dateTime.month().day().hour().minute())
            Label(T("逐 App 的数据自 \(when) 起：升级到 0.3 时换了分摊算法，旧算法的逐 App 历史清掉了，整机和各模块的历史保留。",
                    "Per-app data starts at \(when): 0.3 switched to a new way of sharing out power, so per-app history from the old method was cleared. Whole-machine and per-component history is kept."),
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
