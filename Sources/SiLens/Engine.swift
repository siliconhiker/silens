import AppKit
import SiLensCore
import SwiftUI

/// 界面和后台采样之间的一层。采样一直在跑；界面只在窗口看得见（没被遮住、没最小化）的时候才跟着刷新，
/// 免得这个工具自己画图用掉的 CPU / GPU 混进它要量的功耗里
@MainActor
final class Engine: ObservableObject {
    let machine = Machine.current
    let profile: ChipProfile?
    let store: Store?
    let recorder: Sampler
    let parts: [Part]

    @Published var rows: [PowerRow] = []
    @Published var chart: [ChartBucket] = []
    @Published var jumps: [Jump] = []
    @Published var comparison: Comparison?
    @Published var error: LocalizedText?
    @Published var findings: [Finding] = []
    @Published var avgBatteryWatts: Double?
    @Published var fullWh: Double?
    /// 现在用电池时的剩余电量，Wh（接着电源时为 nil）
    @Published var remainingWh: Double?
    @Published var remainingPct: Double?
    @Published var ranking: [Store.RankRow] = []
    @Published var rankBlocks: [String: Double] = [:]
    @Published var rankHours = 24 { didSet { refreshRanking() } }
    /// 结论页平均功耗的时间窗（秒）
    @Published var avgWindow: Double = 3600 { didSet { refreshAverage() } }
    @Published var average: Average?

    struct Average {
        /// 用电池时的平均；这段时间用电池不足 5 分钟时为 nil
        var battery: Double?
        var batteryS: Double
        /// 全部时间（用电池和接电源）的平均
        var all: Double?
    }
    /// 界面语言。先改 Lang.english 再发布，视图重算时取到的就是新语言
    @Published var language = Language(rawValue: UserDefaults.standard.string(forKey: Lang.defaultsKey) ?? "") ?? .system {
        willSet {
            Lang.english = newValue.english
            UserDefaults.standard.set(newValue.rawValue, forKey: Lang.defaultsKey)
        }
    }
    /// 菜单栏上的数单独放在一个对象里，免得它每次变化都让窗口里所有视图重算
    let menu = MenuState()
    /// 图上显示多长时间（秒）
    @Published var window: Double = 3600 { didSet { refresh(force: true) } }

    private var activity: NSObjectProtocol?
    private var lastFindings = 0.0
    private var seenFindings: Set<String> = []

    var basicMode: Bool { profile == nil }

    init() {
        profile = ChipRegistry.profile(for: Machine.current)
        parts = profile.map(Part.all) ?? []
        store = try? Store(dir: Sampler.defaultDirectory)
        recorder = Sampler(profile: profile, store: store)
        recorder.onUpdate = { [weak self] in Task { @MainActor in self?.refresh() } }
        recorder.start()
        // 窗口关着时系统会让 App“打盹”，定时器被拉长到几十秒一次。这个声明不提高优先级，只是不让定时器被拉长
        activity = ProcessInfo.processInfo.beginActivity(options: [.background], reason: "Recording power")
        refresh(force: true)
    }

    var windowVisible: Bool {
        NSApp?.windows.contains { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
    }

    func refresh(force: Bool = false) {
        if let w = recorder.recentTotal() {
            let t = String(format: "%.1f W", w)
            if menu.title != t { menu.title = t }
        }
        let now = Clock.wall
        // 结论要查 SQLite：窗口看得见时每分钟一次；关着时每 10 分钟一次，只为了菜单栏上的“有新发现”小点
        let visible = windowVisible
        if force || now - lastFindings > (visible ? 60 : 600) { refreshFindings() }
        guard force || visible else { return }
        error = recorder.error
        rows = recorder.rows()
        if avgWindow <= 6 * 3600 { refreshAverage() }
        let b = Battery.state()
        refreshRemaining(b, volts: profile?.batteryNominalVolts?[machine.model] ?? b?.volts)
        chart = ChartBucket.make(rows: rows, window: window, parts: parts.count)
        let t1 = rows.last?.ts ?? now
        jumps = Attribution.jumps(rows, since: t1 - window)
        if force { refreshRanking() }
    }

    func refreshFindings() {
        lastFindings = Clock.wall
        guard let store else { return }
        let b = Battery.state()
        let volts = profile?.batteryNominalVolts?[machine.model] ?? b?.volts
        let full = b?.rawMax.flatMap { m in volts.map { m * $0 / 1000 } }
        let x = store.findingInputs(now: Clock.wall, profile: profile, model: machine.model, screen: recorder.screenModel, fullWh: full)
        findings = Findings.evaluate(x)
        avgBatteryWatts = x.avgBatteryWatts
        fullWh = full
        refreshRemaining(b, volts: volts)
        refreshAverage()
        let unseen = !Set(findings.map(\.id)).isSubset(of: seenFindings)
        if menu.dot != unseen { menu.dot = unseen }
    }

    func refreshRemaining(_ b: Battery.State?, volts: Double?) {
        if let b, b.source == .battery, let cur = b.rawCurrent, let v = volts {
            remainingWh = cur * v / 1000
            remainingPct = b.rawMax.map { cur / $0 }
        } else { remainingWh = nil; remainingPct = nil }
    }

    /// 6 小时以内用原始数据（按时长加权），更长用小时汇总
    func refreshAverage() {
        if avgWindow <= 6 * 3600 {
            let rs = recorder.rows(since: Clock.wall - avgWindow)
            let bat = rs.filter { $0.src == 0 }, wb = bat.reduce(0) { $0 + $1.dt }, wa = rs.reduce(0) { $0 + $1.dt }
            average = Average(battery: wb >= 300 ? bat.reduce(0) { $0 + $1.total * $1.dt } / wb : nil, batteryS: wb,
                              all: wa > 0 ? rs.reduce(0) { $0 + $1.total * $1.dt } / wa : nil)
        } else if let store {
            let a = store.averagePower(hours: Int(avgWindow / 3600), now: Clock.wall)
            average = Average(battery: a.batteryS >= 300 ? a.battery : nil, batteryS: a.batteryS, all: a.all)
        }
    }

    func markFindingsSeen() {
        seenFindings.formUnion(findings.map(\.id))
        if menu.dot { menu.dot = false }
    }

    func refreshRanking() {
        guard let store else { return }
        ranking = store.ranking(hours: rankHours, now: Clock.wall, mode: basicMode ? 3 : 2)
        rankBlocks = store.blockEnergy(hours: rankHours, now: Clock.wall)
    }

    func ignore(_ f: Finding, days: Double?) {
        store?.setIgnore(app: f.ignoreKey, until: days.map { Clock.wall + $0 * 86_400 } ?? .greatestFiniteMagnitude)
        refreshFindings()
    }

    func clearHistory() {
        store?.clearAll()
        refresh(force: true)
    }

    /// “现在”：最近 30 秒（至少一行）的数据
    var recent: [PowerRow] {
        guard let last = rows.last else { return [] }
        return rows.suffix(8).filter { $0.ts > last.ts - max(30, last.dt) - 0.5 }
    }

    func compare(base: ClosedRange<Double>, after: ClosedRange<Double>) {
        comparison = recorder.compare(base: base, after: after)
    }

    func compare(_ j: Jump) { compare(base: (j.t - 240)...j.t, after: j.t...(j.t + 240)) }
}

/// 堆叠图的一格。时间窗切成最多 300 格，每格按时长加权平均；没有数据的格子（机器在睡眠）画成 0
struct ChartBucket {
    var ts: Double
    var total: Double
    var parts: [Double]

    static func make(rows: [PowerRow], window: Double, parts n: Int) -> [ChartBucket] {
        guard let last = rows.last, let first = rows.first else { return [] }
        let t1 = last.ts, t0 = max(t1 - window, min(t1 - 300, first.start))
        let cells = min(300, max(1, Int(((t1 - t0) / 45).rounded()))), w = (t1 - t0) / Double(cells)
        var sum = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: cells), wt = [Double](repeating: 0, count: cells)
        for r in rows where r.ts > t0 {
            let i = min(cells - 1, Int((r.ts - t0) / w))
            wt[i] += r.dt
            sum[i][0] += r.total * r.dt
            for (k, v) in r.parts().enumerated() where k < n { sum[i][k + 1] += max(0, v) * r.dt }
        }
        return (0..<cells).map { i in
            let c = max(wt[i], 1e-9)
            return ChartBucket(ts: t0 + (Double(i) + 0.5) * w, total: sum[i][0] / c, parts: sum[i].dropFirst().map { $0 / c })
        }
    }
}

@MainActor
final class MenuState: ObservableObject {
    @Published var title = "– W"
    /// 有没看过的发现
    @Published var dot = false
}

enum Palette {
    /// 芯片配置里的模块按顺序取色；后面四个固定块用固定的颜色
    private static let blocks: [Color] = [
        Color(red: 0.86, green: 0.33, blue: 0.27), Color(red: 0.95, green: 0.62, blue: 0.24), Color(red: 0.93, green: 0.80, blue: 0.36),
        Color(red: 0.36, green: 0.66, blue: 0.42), Color(red: 0.56, green: 0.42, blue: 0.76), Color(red: 0.80, green: 0.45, blue: 0.62),
        Color(red: 0.30, green: 0.62, blue: 0.66),
    ]
    private static let fixed: [String: Color] = [
        "rails_other": Color(red: 0.60, green: 0.56, blue: 0.50), "rest": Color(red: 0.62, green: 0.66, blue: 0.72),
        "usb": Color(red: 0.45, green: 0.72, blue: 0.86), "off": Color(red: 0.27, green: 0.52, blue: 0.85),
        "usb_loss": Color(red: 0.62, green: 0.80, blue: 0.90), "ac_loss": Color(red: 0.55, green: 0.66, blue: 0.88),
    ]

    static func color(_ id: String, in parts: [Part]) -> Color {
        if let c = fixed[id] { return c }
        let i = parts.firstIndex { $0.id == id } ?? 0
        return blocks[i % blocks.count]
    }
}

/// 界面文字取当前语言的一份
func T(_ zh: String, _ en: String) -> String { Lang.english ? en : zh }

func sourceLabel(_ s: String) -> String {
    switch s {
    case "measured": T("实测", "Measured")
    case "inferred": T("推断", "Inferred")
    case "diff": T("差值", "Difference")
    case "estimate": T("估算", "Estimate")
    default: s
    }
}
func srcLabel(_ src: Int) -> String { [T("用电池", "On battery"), T("接电源、不在充电", "On AC, not charging"), T("正在充电", "Charging")][max(0, min(2, src))] }

private let hmFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()

func hm(_ t: Double) -> String { hmFormatter.string(from: Date(timeIntervalSince1970: t)) }
