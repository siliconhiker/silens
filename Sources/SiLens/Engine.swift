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
    @Published var findingSummary = FindingSummary()
    @Published var findingsUpdatedAt: Double?
    @Published var avgBatteryWatts: Double?
    @Published var fullWh: Double?
    /// 现在用电池时的剩余电量，Wh（接着电源时为 nil）
    @Published var remainingWh: Double?
    @Published var remainingPct: Double?
    @Published var ranking: [Store.RankRow] = []
    @Published var rankBlocks: [String: Double] = [:]
    @Published var rankHours = 24 { didSet { refreshRanking() } }
    @Published var average: Average?
    // Overview 用：最近一个周期的系统状态和分摊、最近 15 分钟的点、电池、热压力等级从什么时候起
    @Published var system: LiveSystem?
    @Published var split: LiveSplit?
    @Published var apps: [LiveApp] = []
    @Published var points: [PointRow] = []
    @Published var battery: Battery.State?
    @Published var thermalSince: Double?
    // 散热与降频：曲线的格子（时间窗切成 n 格）、各等级下的表现、最近的等级变化
    @Published var thermalBuckets: [ThermalSeries.Bucket?] = []
    @Published var thermalRange: ClosedRange<Double> = 0...1
    @Published var levelStats: [ThermalSeries.LevelStat] = []
    @Published var thermalEvents: [Store.ThermalEvent] = []
    /// 功率拆解：时间窗里三段各用了多少 Wh
    @Published var segmentWh: (base: Double, load: Double, ext: Double) = (0, 0, 0)
    /// 上面两样只在有新数据或时间窗变了时重算（它们要把整个时间窗过一遍）
    private var thermalKey = "", segmentKey = ""
    // 各 App：排序（存在本机）、平滑后排出的前 25 行、时间窗里的累计能耗（Wh，按键）、最近 60 个周期的 CPU 走势
    @Published var appSort: AppSort = AppSort(rawValue: UserDefaults.standard.string(forKey: "appSort") ?? "") ?? .cpu {
        didSet { UserDefaults.standard.set(appSort.rawValue, forKey: "appSort"); appEMA = [:]; rankApps() }
    }
    @Published var appRows: [LiveApp] = []
    /// 整机性能被限制（散热页和 App 页上方的提示条），每个周期取一次，不在画面里加锁读
    @Published var clamp: Thermal.ClampState?
    @Published var appEnergy: [String: Double] = [:]
    private(set) var sparks: [AppKey: [Double]] = [:]
    private var appEMA: [AppKey: Double] = [:]
    private var lastAppTs = 0.0
    /// 侧栏选中的页，下次打开还停在这一页
    @Published var page: Page = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .overview {
        didSet { UserDefaults.standard.set(page.rawValue, forKey: "page"); thermalKey = ""; segmentKey = ""; refresh(force: true) }
    }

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
    /// 工具栏上的共用时间窗（秒）：曲线、跳变、平均功耗都按它
    @Published var window: Double = 3600 { didSet { olderAt = -1e9; refresh(force: true); refreshAppEnergy(now: Clock.wall); if appSort == .energy { appEMA = [:]; rankApps() } } }
    static let windows: [Double] = [900, 3600, 21_600, 86_400, 604_800]
    /// 原始行（6 小时）之前的部分从分钟表现取；分钟表每 5 分钟重读一次
    private var older: [PowerRow] = []
    /// 和 older 同一次查出来的分钟表，散热曲线和等级表用
    private var olderMinutes: [Int: Store.Minute] = [:]
    private var olderAt = -1e9
    /// 当前时间窗里的全部行：6 小时以内是 30 秒一行，更早的是 1 分钟一行（没有逐 App 记录）
    private(set) var history: [PowerRow] = []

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
        if window <= 6 * 3600 { refreshAverage() }
        let b = Battery.state()
        refreshRemaining(b, volts: profile?.batteryNominalVolts?[machine.model] ?? b?.volts)
        history = olderRows(now: now) + rows
        system = recorder.system
        split = recorder.split
        apps = recorder.apps
        // 按 App 的那份每 30 秒一次，和整机系统读数一起出（没有芯片配置、没有分摊时也有）
        if let ts = system?.ts, ts != lastAppTs { lastAppTs = ts; clamp = recorder.clamp; updateApps(now: now) }
        points = recorder.points(since: now - 900)
        battery = b
        thermalSince = recorder.thermalChanges.last?.ts
        let key = "\(points.last?.ts ?? 0)|\(window)|\(history.count)"
        if page == .power, key != thermalKey {
            thermalKey = key; refreshThermal(now: now)
            // 堆叠图和跳变只在这一页上用
            chart = ChartBucket.make(rows: history, window: window, parts: parts.count)
            jumps = Attribution.jumps(history, since: (rows.last?.ts ?? now) - window)
        }
        if page == .overview, key != segmentKey { segmentKey = key; refreshSegments() }
        if force { refreshRanking() }
    }

    func refreshFindings() {
        lastFindings = Clock.wall
        guard let store else { return }
        recorder.commitPending()
        let b = Battery.state()
        let volts = profile?.batteryNominalVolts?[machine.model] ?? b?.volts
        let full = b?.rawMax.flatMap { m in volts.map { m * $0 / 1000 } }
        let x = store.findingInputs(now: Clock.wall, profile: profile, model: machine.model, screen: recorder.screenModel, fullWh: full)
        findings = Findings.evaluate(x)
        findingSummary = Findings.summarize(x)
        findingsUpdatedAt = lastFindings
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

    private func olderRows(now: Double) -> [PowerRow] {
        let firstRaw = rows.first?.start ?? now
        guard now - window < firstRaw - 60 else { return [] }
        if now - olderAt > 300 {
            olderAt = now
            // 基础模式没有各块，只拼整机、USB 这些不靠芯片配置的量
            let ids = profile?.blockIDs ?? []
            let ms = recorder.minutes(from: Int((now - window) / 60), to: Int(firstRaw / 60))
            older = ms.keys.sorted().compactMap { ms[$0]?.asRow(minute: $0, blockIDs: ids) }
            olderMinutes = ms
        }
        return older.filter { $0.ts <= firstRaw }
    }

    /// 6 小时以内用原始数据（按时长加权），更长用小时汇总
    func refreshAverage() {
        let avgWindow = window
        if avgWindow <= 6 * 3600 {
            let rs = recorder.rows(since: Clock.wall - avgWindow)
            let bat = rs.filter { $0.src == 0 }, wb = bat.reduce(0) { $0 + $1.dt }, wa = rs.reduce(0) { $0 + $1.dt }
            average = Average(battery: wb >= 300 ? bat.reduce(0) { $0 + $1.total * $1.dt } / wb : nil, batteryS: wb,
                              all: wa > 0 ? rs.reduce(0) { $0 + $1.total * $1.dt } / wa : nil)
        } else if let store {
            recorder.commitPending()
            let a = store.averagePower(hours: Int(avgWindow / 3600), now: Clock.wall)
            average = Average(battery: a.batteryS >= 300 ? a.battery : nil, batteryS: a.batteryS, all: a.all)
        }
    }

    /// 新的一个分摊周期：记走势、算累计能耗、重新排序
    private func updateApps(now: Double) {
        let shown = apps.filter { $0.klass != .otherUser }
        let alive = Set(shown.map(\.key))
        for a in shown {
            var h = sparks[a.key] ?? Array(repeating: 0, count: 60)
            h.append(a.table?.cpuPct ?? a.cpuPct); h.removeFirst(max(0, h.count - 60))
            sparks[a.key] = h
        }
        sparks = sparks.filter { alive.contains($0.key) }
        appEMA = appEMA.filter { alive.contains($0.key) }
        refreshAppEnergy(now: now)
        for a in shown {
            let v = sortValue(a)
            appEMA[a.key] = appEMA[a.key].map { 0.75 * $0 + 0.25 * v } ?? v
        }
        rankApps()
    }

    /// 累计能耗：6 小时以内按原始行里各 App 分到的功率 × 时长加；更长的用小时表
    private func refreshAppEnergy(now: Double) {
        if window <= 6 * 3600 {
            var e: [String: Double] = [:]
            for r in rows where r.ts > now - window { for a in r.apps { e[a.key, default: 0] += a.totalW * r.dt / 3600 } }
            appEnergy = e
        } else if let store {
            // 先把还没写盘的增量提交，24 小时、7 天也包含最近这一两分钟；不限前 60 名，表里每一行都有数
            recorder.commitPending()
            appEnergy = Dictionary(store.ranking(hours: Int(window / 3600), now: now, mode: basicMode ? 3 : 2, limit: nil).map { ($0.app, $0.wh) }, uniquingKeysWith: +)
        }
    }

    func sortValue(_ a: LiveApp) -> Double {
        let t = a.table
        switch appSort {
        case .cpu: return t?.cpuPct ?? a.cpuPct
        case .gpu: return a.gpuPct
        case .power: return a.share?.totalW ?? 0
        case .energy: return appEnergy[a.key.id] ?? 0
        case .mem: return t?.memBytes ?? a.memBytes
        case .wait: return (t?.cpuPct ?? 0) >= 1 ? t?.schedWait ?? 0 : 0
        case .wake: return a.idleWakeupsPerSec
        case .pcpu: return t?.pCpuPct ?? 0
        }
    }

    /// 按平滑后的排序值取前 25 行（换排序时平滑值清零，第一份直接用当前值）
    private func rankApps() {
        let shown = apps.filter { $0.klass != .otherUser }
        appRows = Array(shown.sorted { (appEMA[$0.key] ?? sortValue($0)) > (appEMA[$1.key] ?? sortValue($1)) }.prefix(25))
    }

    /// 时间窗里每行按当前底数拆一次，乘 dt 加起来，Wh
    func refreshSegments() {
        guard let p = profile else { segmentWh = (0, 0, 0); return }
        let floors = split?.floors ?? [:]
        let t0 = (rows.last?.ts ?? Clock.wall) - window
        var out = (base: 0.0, load: 0.0, ext: 0.0)
        for r in history where r.ts > t0 && r.total > 0 {
            var blocks: [String: Double] = [:]
            for (i, id) in p.blockIDs.enumerated() where i < r.blocks.count { blocks[id] = r.blocks[i] }
            let o = PowerSegments.split(.init(total: r.total, blocks: blocks, railsOther: r.railsOther, rest: r.rest,
                                              off: r.off + (r.usbLoss ?? 0) + (r.acLoss ?? 0), usb: r.usb, acIn: r.acIn, src: r.src),
                                        floors: floors, profile: p)
            out.base += o.base * r.dt / 3600; out.load += o.load * r.dt / 3600; out.ext += o.external * r.dt / 3600
        }
        segmentWh = out
    }

    /// 散热曲线和等级表：6 小时以内用点，更早的用分钟表（和功耗堆叠图同一个时间窗）
    func refreshThermal(now: Double) {
        let ids = profile?.blockIDs ?? []
        let t0 = now - window
        let pts = recorder.points(since: t0)
        let firstPt = pts.first.map { $0.ts - $0.dt } ?? now
        let mins = t0 < firstPt - 60 ? olderMinutes.filter { Double($0.key + 1) * 60 <= firstPt && Double($0.key) * 60 >= t0 - 60 } : [:]
        let samples = mins.keys.sorted().compactMap { ThermalSeries.sample(minute: $0, mins[$0]!) } + pts.map { ThermalSeries.sample($0, blockIDs: ids) }
        thermalRange = t0...now
        thermalBuckets = ThermalSeries.buckets(samples, from: t0, to: now, count: 240)
        levelStats = ThermalSeries.levelStats(points: pts, minutes: Array(mins.values), blockIDs: ids,
                                              nP: CPUTopology.kinds.values.filter { $0 == .p }.count)
        thermalEvents = Array(recorder.thermalEvents(since: now - 7 * 86400).suffix(8).reversed())
    }

    /// 最近 sec 秒里点的某一项按 dt 加权的平均；没有数时为 nil
    func recentMean(_ sec: Double = 30, _ f: (PointRow) -> Double?) -> Double? {
        guard let last = points.last else { return nil }
        var s = 0.0, w = 0.0
        for p in points where p.ts > last.ts - sec { if let v = f(p) { s += v * p.dt; w += p.dt } }
        return w > 0 ? s / w : nil
    }

    /// 时间窗里醒着的秒数和平均整机功率（睡眠时没有数据，只算醒着的时间）
    var windowStats: (awake: Double, avg: Double)? {
        let t0 = (rows.last?.ts ?? Clock.wall) - window
        let rs = history.filter { $0.ts > t0 }
        let w = rs.reduce(0) { $0 + $1.dt }
        return w > 0 ? (w, rs.reduce(0) { $0 + $1.total * $1.dt } / w) : nil
    }

    /// 电池剩余能量，Wh：配置里有额定 Wh 时按“剩余容量 × 额定 Wh ÷ 设计容量”，否则按剩余 mAh × 电压
    var batteryWh: Double? {
        guard let b = battery, let cur = b.rawCurrent else { return nil }
        if let rated = profile?.batteryRatedWh, let d = b.designCapacity, d > 0 { return cur * rated / d }
        return (profile?.batteryNominalVolts?[machine.model] ?? b.volts).map { cur * $0 / 1000 }
    }

    func markFindingsSeen() {
        seenFindings.formUnion(findings.map(\.id))
        if menu.dot { menu.dot = false }
    }

    func refreshRanking() {
        guard let store else { return }
        recorder.commitPending()
        ranking = store.ranking(hours: rankHours, now: Clock.wall, mode: basicMode ? 3 : 2)
        rankBlocks = store.blockEnergy(hours: rankHours, now: Clock.wall)
    }

    func ignore(_ f: Finding, days: Double?) {
        store?.setIgnore(app: f.ignoreKey, until: days.map { Clock.wall + $0 * 86_400 } ?? .greatestFiniteMagnitude)
        refreshFindings()
    }

    func clearHistory() {
        recorder.clearHistory()
        older = []; olderMinutes = [:]; olderAt = -1e9; appEnergy = [:]; sparks = [:]; appEMA = [:]; comparison = nil
        refresh(force: true)
    }

    /// “现在”：最近 30 秒（至少一行）的数据
    var recent: [PowerRow] {
        guard let last = rows.last else { return [] }
        return rows.suffix(8).filter { $0.ts > last.ts - max(30, last.dt) - 0.5 }
    }

    func compare(base: ClosedRange<Double>, after: ClosedRange<Double>) {
        comparison = Attribution.compare(base: base, after: after, rows: history, parts: parts)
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
        // 每行按它覆盖的时间段和各格的重叠秒数摊（分钟行 60 秒，格子可能只有 45 秒宽）
        for r in rows where r.ts > t0 {
            let ps = r.parts()
            for (i, o) in ThermalSeries.overlaps(end: r.ts, dt: r.dt, t0: t0, w: w, n: cells) {
                wt[i] += o
                sum[i][0] += r.total * o
                for (k, v) in ps.enumerated() where k < n { sum[i][k + 1] += max(0, v) * o }
            }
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
func srcLabel(_ src: Int) -> String { [T("用电池", "On battery"), T("接电源，但不再充电", "On AC, battery not charging"), T("正在充电", "Charging")][max(0, min(2, src))] }

private let hmFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()

func hm(_ t: Double) -> String { hmFormatter.string(from: Date(timeIntervalSince1970: t)) }

/// App 表的排序指标（和看板一样）
enum AppSort: String, CaseIterable, Identifiable {
    case cpu, gpu, power, energy, mem, wait, wake, pcpu
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .power: T("功耗", "Power")
        case .energy: T("累计能耗", "Energy")
        case .mem: T("内存", "Memory")
        case .wait: T("排队", "Waiting")
        case .wake: T("空闲唤醒", "Idle wake-ups")
        case .pcpu: T("P 核占用", "P-core use")
        }
    }
}
