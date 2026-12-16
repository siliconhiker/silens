import AppKit
import Foundation
import notify

/// 实时 App 表的一行：一个键（3.1）这一周期的全部数据。来自应用组账，和看板的 App 表同口径
public struct LiveApp: Sendable {
    public var key: AppKey
    public var name: String
    public var klass: GroupClass
    public var cids: [UInt64]
    /// 读不到名字的临时行（不落盘）
    public var unnamed: Bool
    /// 有 Dock 图标的 App（activationPolicy == .regular）
    public var dockApp: Bool
    public var state: AppState
    /// 占一个核的百分比
    public var cpuPct: Double, pCpuPct: Double, gpuPct: Double
    /// 内核按模型记的功率，W
    public var cpuModelW: Double, gpuModelW: Double, aneModelW: Double
    /// 分摊结果；其他用户、不成行的临时行为 nil
    public var share: AppPower.Share?
    public var memBytes: Double
    public var instructions: Double, cycles: Double, pInstructions: Double, pCycles: Double
    public var idleWakeupsPerSec: Double, wakeupsPerSec: Double
    public var diskReadBps: Double, diskWriteBps: Double
    /// 组里读得到 rusage 的进程合起来的那些量（系统账户的组没有）
    public var procs: AppTable.Procs? = nil
    /// 组里有读不到 rusage 的进程
    public var hasUnreadable = false
    /// 表上显示的 CPU、IPC、内存、排队、唤醒和判定
    public var table: AppTable.Row? = nil
    /// 这一行是靠“责任进程”归过来的（辅助进程替某个 App 干活），诊断里据此提示“耗电的是它的辅助进程”
    public var viaResponsibility = false
}

/// 一个分摊周期的分摊结果和输入（界面的“功率拆解”说明和对数脚本用）
public struct LiveSplit: Sendable {
    public var ts: Double, dt: Double
    /// 四路实测之和、各路底数、来源
    public var rails: Double
    public var floors: [String: Double]
    public var floorSource: [String: String]
    public var floorOverall: String
    public var floorW: Double
    /// 表里列出的、分不下去的（AppPower 的 unlisted）、不成行的临时行和其他用户
    public var listedW: Double, unlistedW: Double, tempW: Double
    public var k: Double, kGPU: Double, cpuIdle: Bool, cappedCPU: Bool, cappedGPU: Bool
    public var clpc: Bool
    public var busyP: Double, busyE: Double
    public var totalCPUPct: Double
    public var summary: GroupsSummary.Output?
}

/// 一个分摊周期里的系统状态（Overview 卡片一、二）
public struct LiveSystem: Sendable {
    public struct Core: Sendable, Identifiable {
        public var id: Int
        public var p: Bool
        /// 0–1
        public var load: Double
        public init(id: Int, p: Bool, load: Double) { self.id = id; self.p = p; self.load = load }
    }
    public var ts: Double, dt: Double
    /// 按逻辑核编号排；P / E 来自 IORegistry 的 cluster-type
    public var cores: [Core]
    public var memory: SystemStats.Memory?
    /// 1 正常 / 2 警告 / 4 危急
    public var pressure: Int
    /// MB/s
    public var compressMBs: Double, decompressMBs: Double, swapInMBs: Double, swapOutMBs: Double
}

/// 后台采样的主循环。窗口关着也在跑。三种节奏（方案 §1），全部在一个串行队列上：
/// - 每 1 秒：SMC 的功率键（整机、主轨、适配器输入、各模块电源轨）累加
/// - 每 5 秒一个“点”：上面的平均、其余电源轨、IOReport 一次取样、温度、热压力等级、磁盘和网络、亮度、电池 → PointRow
/// - 每 30 秒一个“分摊周期”（取证时 5 秒）：应用组账、逐进程 rusage、窗口和四态；用这一周期里各点按 dt 加权的
///   电源轨平均和 CLPC 能耗做分摊（AppPower）→ PowerRow
/// 周期的起止落在点的边界上：结束周期先结束当前点。电源插拔、锁屏、熄屏、入睡这些事件同时截断点和周期；
/// 热压力等级变化只截断点。睡醒后应用组账、rusage、IOReport 的基线一起重建
public final class Sampler: @unchecked Sendable {
    public static let keepSeconds: Double = 6 * 3600
    public static let normalPeriod = 30.0, forensicPeriod = 5.0, pointSeconds = 5.0, tickSeconds = 1.0

    public let profile: ChipProfile?
    public let machine: Machine
    public let store: Store?
    public let presence = Presence()
    /// 每结束一个周期调用一次（在采样队列上）
    public var onUpdate: (@Sendable () -> Void)?
    /// 对数用：固定各路底数（不重算），让两边的差只剩算法
    public var floorOverride: [String: Double]?

    private let queue = DispatchQueue(label: "SiLens.sampler", qos: .utility)
    private var tickTimer: DispatchSourceTimer?
    private var pointTimer: DispatchSourceTimer?
    private let lock = NSLock()

    // 采集器
    private let resolver = IdentityResolver()
    private lazy var procs = ProcessSampler(resolver: resolver)
    private lazy var keyer = GroupKeyer(resolver: resolver)
    private var tracker = CoalitionTracker()
    private var ior: IOReportSampler?
    private let dvfs = DVFS.current
    private lazy var blockIDs = profile?.blockIDs ?? []
    private let nP = CPUTopology.kinds.values.filter { $0 == .p }.count
    private var keys: [SMC.Key] = []
    private var hot: [Bool] = []
    private var tempKeys: [SMC.Key] = []
    private var thermalToken: Int32 = 0
    private var level: Int?

    // 当前点
    private var pointStart = Clock.uptime
    private var pointSlept = Clock.slept
    private var pointSrc: Int?
    private var sums: [Double] = []
    private var counts: [Int] = []
    private var usbSum = 0.0, usbN = 0
    private var diskPrev: (read: UInt64, write: UInt64)?
    private var netPrev: [String: (rx: UInt32, tx: UInt32)]?

    // 当前周期
    private var periodPoints: [PointRow] = []
    private var busyPrev: (p: Double, e: Double)?

    // 取证
    private var forensicUntil = 0.0
    private var lastForensic = -1e9
    private var gpuHighSince: Double?

    // 底数、屏幕曲线、汇总
    private var floors: Floors.Result?
    private var floorsAt = -1e9
    private var curve = ScreenCurve()
    var delta = Store.Delta()      // 只在采样队列上读写；不是 private 只为了单测能塞数
    private var lastFlush = Clock.uptime
    private var lastHour = Int(Clock.wall / 3600)

    // 睡眠
    private var sleepStart: (wall: Double, mah: Double?, ac: Bool, darkWakes: Int?)?

    // 给界面读
    private var points: [PointRow] = []
    private var rows: [PowerRow] = []
    private var latestRails: [String: Double] = [:]
    private var liveApps: [LiveApp] = []
    private var liveSplit: LiveSplit?
    private var lastError: LocalizedText?

    public init(profile: ChipProfile?, machine: Machine = .current, store: Store?) {
        self.profile = profile
        self.machine = machine
        self.store = store
        if let store {
            rows = store.loadRaw(since: Clock.wall - Self.keepSeconds)
            points = store.loadPoints(since: Clock.wall - Self.keepSeconds)
            curve = store.meta("screen_curve", as: ScreenCurve.self) ?? ScreenCurve()
        }
    }

    public static var defaultDirectory: URL {
        // 开发和测试用：SILENS_DATA_DIR 指定另一个数据目录，不碰真实历史
        if let d = ProcessInfo.processInfo.environment["SILENS_DATA_DIR"] { return URL(fileURLWithPath: d) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("SiLens")
        // 改名前叫 PowerSplit：第一次启动时把旧目录整个挪过来，用户放的芯片配置不丢
        let old = support.appendingPathComponent("PowerSplit")
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: dir) }
        return dir
    }

    public var basicMode: Bool { profile == nil }

    // MARK: 给界面读

    public func rows(since: Double = 0) -> [PowerRow] { lock.withLock { rows.filter { $0.ts > since } } }
    public func points(since: Double = 0) -> [PointRow] { lock.withLock { points.filter { $0.ts > since } } }
    public var rails: [String: Double] { lock.withLock { latestRails } }
    public var apps: [LiveApp] { lock.withLock { liveApps } }
    public var split: LiveSplit? { lock.withLock { liveSplit } }
    public var system: LiveSystem? { lock.withLock { liveSystem } }
    public var error: LocalizedText? { lock.withLock { lastError } }
    public var screenModel: ScreenModel {
        lock.withLock { ScreenModel(calibration: profile?.screen[machine.model], learned: curve) }
    }

    /// 最近 seconds 秒的整机平均（按点的 dt 加权）
    public func recentTotal(seconds: Double = 30) -> Double? {
        lock.withLock {
            guard let last = points.last else { return nil }
            return points.suffix(64).filter { $0.ts > last.ts - max(seconds, last.dt) }.mean { $0.total }
        }
    }

    /// 整机被限速（E 簇压在最低档）的状态
    public var clamp: Thermal.ClampState? {
        guard let floor = dvfs.eMHz?.first else { return nil }
        return lock.withLock { Thermal.clamp(points.suffix(120).clampSamples, eFloorGHz: floor / 1000) }
    }

    public func compare(base: ClosedRange<Double>, after: ClosedRange<Double>) -> Comparison {
        let parts = profile.map(Part.all) ?? []
        return lock.withLock { Attribution.compare(base: base, after: after, rows: rows, parts: parts) }
    }

    // MARK: 启停

    public func start() {
        let wanted: (String) -> Bool = profile?.wants ?? { $0 == "PSTR" }
        queue.async { [self] in
            keys = SMC.floatKeys(where: wanted)
            // 每秒读的：整机、主轨、适配器输入、各模块的电源轨（分解和取证要用，变化快）。其余二十几路小电源轨又小又稳，
            // 每个点结束时读一次就够。读 SMC 要等它应答，读一个键约 0.5 毫秒
            var hotNames = Set((profile?.keys.total ?? ["PSTR"]) + [profile?.keys.main, profile?.keys.acInput].compactMap { $0 })
            hotNames.formUnion(profile?.blocks.flatMap(\.keys) ?? [])
            hot = keys.map { hotNames.contains($0.name) }
            sums = Array(repeating: 0, count: keys.count)
            counts = Array(repeating: 0, count: keys.count)
            if let profile, profile.temperature != nil { tempKeys = SMC.floatKeys(where: profile.wantsTemperature) }
            if keys.isEmpty && profile != nil { setError(L("读不到 SMC 的功率键。App 开了沙盒，或者这台机器的 SMC 不认识这些键", "Can't read the SMC power keys. Either the app is sandboxed or this Mac's SMC doesn't know these keys")) }
            ior = IOReportSampler(clpc: profile?.clpcForThisOS)
            watchThermal()
            resetAll()
            schedule()
        }
        presence.onCut = { [weak self] cut in self?.handle(cut) }
        DispatchQueue.main.async { self.presence.start() }
    }

    private var periodSeconds: Double { Clock.uptime < forensicUntil ? Self.forensicPeriod : Self.normalPeriod }

    private func schedule() {
        tickTimer?.cancel(); pointTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        // 读 SMC 的时刻和点结束错开半秒：点和周期结束时 SiLens 自己要读 IOReport、扫进程（几毫秒），
        // 要是紧接着读 SMC，读到的是被自己抬高的那一下
        t.schedule(deadline: .now() + Self.tickSeconds / 2, repeating: Self.tickSeconds, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.readSMC() }
        t.resume()
        let p = DispatchSource.makeTimerSource(queue: queue)
        p.schedule(deadline: .now() + Self.pointSeconds, repeating: Self.pointSeconds, leeway: .milliseconds(200))
        p.setEventHandler { [weak self] in self?.onPointTimer() }
        p.resume()
        tickTimer = t; pointTimer = p
    }

    /// 退出前调用：结束当前点和周期并落盘
    public func stop() {
        queue.sync {
            endPeriod()
            flush(force: true)
        }
    }

    private func setError(_ s: LocalizedText?) { lock.withLock { lastError = s } }

    // MARK: 事件

    private func handle(_ cut: Presence.Cut) {
        switch cut {
        case .willSleep:
            // 入睡前同步结束周期并记下电量：主线程等这一下（几十毫秒），系统随后才睡
            queue.sync {
                endPeriod()
                let b = Battery.state()
                // 短暂唤醒之后再次入睡不另起一条记录：一次睡眠记录从第一次入睡算到真正醒来
                if sleepStart == nil { sleepStart = (Clock.wall, b?.rawCurrent, b.map { $0.source != .battery } ?? true, PowerManagement.darkWakeCount()) }
                flush(force: true)
            }
        case .didWake, .screensOn:
            queue.async { [self] in
                // 一次睡眠记录到“真正醒来”（有屏幕亮起）才结束；短暂唤醒时屏幕不亮，不结束
                if sleepStart != nil, Displays.builtinOn || Displays.externalOn { finishSleep() }
                if cut == .didWake { resetAll() } else if Clock.uptime - pointStart >= 1 { endPeriod() }
            }
        default:
            queue.async { [self] in
                // 锁屏后往往紧跟着熄屏，间隔极短的第二次截断只重置起点
                if Clock.uptime - pointStart < 1 && periodPoints.isEmpty { return }
                endPeriod()
            }
        }
    }

    /// 热压力等级变化（方案 §1 必须改 5）：记一条变化；当前点过了 1 秒以上就按旧等级结束它，不截断分摊周期
    private func watchThermal() {
        guard thermalToken == 0 else { return }
        notify_register_dispatch("com.apple.system.thermalpressurelevel", &thermalToken, queue) { [weak self] tok in
            guard let self else { return }
            var v: UInt64 = 0
            guard notify_get_state(tok, &v) == UInt32(NOTIFY_STATUS_OK) else { return }
            let new = Int(v)
            let r = Thermal.Watch.onChange(old: self.level, new: new, sincePointStart: Clock.uptime - self.pointStart)
            if r.record, let old = self.level { self.recordThermal(from: old, to: new) }
            if r.endPoint { self.endPoint() }
            if new != self.level { self.level = new }
        }
        var v: UInt64 = 0
        if notify_get_state(thermalToken, &v) == UInt32(NOTIFY_STATUS_OK) {
            level = Int(v)
            // 和库里最后一条对上：退出时在 Heavy、重开时已降回 Nominal，要补一条，免得记录里显示“→ Heavy 至今”
            let last = store?.lastThermalEvent()
            let r = Thermal.Watch.onLaunch(last: last, current: Int(v), now: Clock.wall)
            if let e = r.record { recordThermal(from: e.from, to: e.to) }
            else if let s = r.since, let last { lock.withLock { thermalEvents = [(s, last.from, last.to)] } }
        }
    }

    private var thermalEvents: [(ts: Double, from: Int, to: Int)] = []
    private func recordThermal(from: Int, to: Int) {
        lock.withLock { thermalEvents.append((Clock.wall, from, to)); if thermalEvents.count > 64 { thermalEvents.removeFirst() } }
        delta.thermal.append(.init(ts: Clock.wall, from: from, to: to))
    }
    public var thermalChanges: [(ts: Double, from: Int, to: Int)] { lock.withLock { thermalEvents } }
    public var thermalLevel: Int? { queue.sync { level } }

    private func finishSleep() {
        guard let s = sleepStart else { return }
        let b = Battery.state()
        var wh: Double?
        if let m0 = s.mah, let m1 = b?.rawCurrent, let v = nominalVolts(b) { wh = max(0, m0 - m1) * v / 1000 }
        let dw = PowerManagement.darkWakeCount()
        store?.addSleep(start: s.wall, end: Clock.wall, wh: wh, acStart: s.ac, acEnd: b.map { $0.source != .battery } ?? true,
                        darkWakes: dw.flatMap { d in s.darkWakes.map { max(0, d - $0) } })
        sleepStart = nil
    }

    private func nominalVolts(_ b: Battery.State?) -> Double? {
        profile?.batteryNominalVolts?[machine.model] ?? b?.volts
    }

    /// 重建全部基线（启动、睡醒、中间睡过）：当前点和周期作废，应用组账、rusage、IOReport、每核 tick、磁盘网络下一次只记起点
    private func resetAll() {
        resetPoint()
        periodPoints = []
        tracker.dropBaseline()
        tracker = CoalitionTracker()
        _ = tracker.feed(Coalitions.snapshot().usage)
        procs.reset(); _ = procs.sample()
        _ = ior?.take(dt: 0)
        busyPrev = CPUTopology.busySeconds()
        ticksPrev = CPUTopology.coreTicks()
        vmPrev = SystemStats.vmCounts()
        diskPrev = SystemStats.diskBytes()
        netPrev = SystemStats.netCounters()
    }

    private func resetPoint() {
        for i in sums.indices { sums[i] = 0; counts[i] = 0 }
        usbSum = 0; usbN = 0
        pointStart = Clock.uptime
        pointSlept = Clock.slept
    }

    // MARK: 每秒

    private func readSMC() {
        let src = Battery.state()?.source.rawValue ?? 1
        // 插拔电源：在下一次读 SMC（最多 1 秒）时发现，立刻结束点和周期
        if let p = pointSrc, p != src { endPeriod(); pointSrc = src; return }
        pointSrc = src
        for (i, k) in keys.enumerated() where hot[i] { if let v = SMC.read(k) { sums[i] += v; counts[i] += 1 } }
        usbSum += Battery.usbOutWatts(); usbN += 1
    }

    // MARK: 每 5 秒：点

    private func onPointTimer() {
        endPoint()
        if periodPoints.seconds >= periodSeconds - 0.5 { endPeriod(pointDone: true) }
    }

    /// 结束当前点；中间睡过就整个作废、重建基线
    @discardableResult
    private func endPoint() -> PointRow? {
        let now = Clock.uptime, wall = Clock.wall
        let dt = now - pointStart
        if Clock.slept - pointSlept > 5 { resetAll(); return nil }
        guard dt >= 1 else { return nil }
        if counts.enumerated().allSatisfy({ !hot[$0.offset] || $0.element == 0 }) { readSMC() }
        for (i, k) in keys.enumerated() where !hot[i] { if let v = SMC.read(k) { sums[i] += v; counts[i] += 1 } }
        var smc: [String: Double] = [:]
        for (i, k) in keys.enumerated() where counts[i] > 0 { smc[k.name] = sums[i] / Double(counts[i]) }
        let usb = usbN > 0 ? usbSum / Double(usbN) : 0
        let src = pointSrc ?? Battery.state()?.source.rawValue ?? 1
        resetPoint()

        // 分解
        var b: Breakdown
        var usbLoss: Double?, acLoss: Double?, acIn: Double?
        if let profile, let x = Breakdown.split(smc: smc, usb: usb, profile: profile, external: src != 0) {
            b = x
            acIn = profile.keys.acInput.flatMap { smc[$0] }
            let loss = Breakdown.lossEstimates(total: b.total, off: b.off, usb: b.usb, src: src, acIn: acIn, profile: profile)
            b.off -= loss.usb + loss.ac
            usbLoss = loss.usb; acLoss = loss.ac
            setError(nil)
        } else if profile != nil {
            let t = profile!.keys.total.joined(separator: " / "), m = profile!.keys.main
            setError(L("SMC 里没有整机（\(t)）或主电源轨（\(m)）的读数", "The SMC has no reading for the whole machine (\(t)) or the main power rail (\(m))"))
            return nil
        } else {
            // 基础模式：整机读 PSTR；读不到时只在用电池放电时用电池的电压 × 电流，接着电源时留空
            let battery = Battery.state()
            guard let total = smc["PSTR"] ?? (battery?.source == .battery ? battery?.dischargeWatts : nil) else { return nil }
            b = Breakdown(total: total, main: 0, off: 0, usb: usb, ac: src != 0, blocks: [], railsOther: 0, rest: 0)
        }
        let builtinOn = Displays.builtinOn, externalOn = Displays.externalOn
        var p = PointRow(ts: wall, dt: dt, src: src, b: b, usbLoss: usbLoss, acLoss: acLoss, acIn: acIn,
                         bright: builtinOn ? Brightness.get() : nil, builtinOn: builtinOn, externalOn: externalOn)

        // 散热、CLPC、带宽
        var th = ThermalPoint()
        th.level = level
        if let s = ior?.take(dt: dt) {
            if let st = s.residency["PCPU"] {
                let c = Thermal.cluster(st, tableMHz: dvfs.pMHz); (th.pGHz, th.pCap, th.pBusy) = (c.ghz, c.cap, c.busy)
                th.pCores = Thermal.cores(s.residency, cluster: "PCPU")
            }
            if let st = s.residency["ECPU"] {
                let c = Thermal.cluster(st, tableMHz: dvfs.eMHz); (th.eGHz, th.eCap, th.eBusy) = (c.ghz, c.cap, c.busy)
                th.eCores = Thermal.cores(s.residency, cluster: "ECPU")
            }
            if let g = s.residency["GPUPH"] { let r = Thermal.gpu(g, tableMHz: dvfs.gpuMHz); (th.gpuGHz, th.gpuBusy, th.gpuUse) = (r.ghz, r.busy, r.use) }
            p.clpc = s.clpc?.mapValues { $0 / dt }
            p.memRead = s.memRead; p.memWrite = s.memWrite
            if !s.pmp.isEmpty { p.pmp = s.pmp.mapValues { $0 / dt } }
        }
        if let groups = profile?.temperature, !tempKeys.isEmpty {
            let t = Dictionary(uniqueKeysWithValues: tempKeys.compactMap { k in SMC.read(k).map { (k.name, $0) } })
            for (name, path) in ThermalPoint.tempGroups {
                guard let g = groups[name] else { continue }
                th[keyPath: path] = Thermal.pick(g, smc: t) { g.hidProduct.flatMap { HIDTemperature.max(productPrefix: $0) } }.values.max()
            }
        }
        p.th = th

        // 磁盘、网络
        if let d = SystemStats.diskBytes() {
            if let prev = diskPrev, d.read >= prev.read, d.write >= prev.write {
                p.diskRead = Double(d.read - prev.read) / dt; p.diskWrite = Double(d.write - prev.write) / dt
            }
            diskPrev = d
        }
        let net = SystemStats.netCounters()
        if let prev = netPrev { let x = SystemStats.netDelta(net, prev); p.netRx = x.rx / dt; p.netTx = x.tx / dt }
        netPrev = net

        periodPoints.append(p)
        Store.Minute.add(p, to: &delta.minutes, blockIDs: blockIDs, nP: nP)
        store?.appendPoint(p)
        let cut = wall - Self.keepSeconds
        lock.withLock {
            latestRails = smc
            points.append(p)
            if let i = points.firstIndex(where: { $0.ts >= cut }), i > 0 { points.removeFirst(i) }
        }
        return p
    }

    // MARK: 每 30 秒：分摊周期

    private struct Acc {
        var info: GroupInfo
        var cids: [UInt64] = []
        var u = CoalitionUsage.zero
        var dock = false
        /// 靠责任进程归过来的那些组的模型能耗，J
        var viaJ = 0.0
    }

    private func endPeriod(pointDone: Bool = false) {
        if !pointDone { endPoint() }
        let pts = periodPoints
        periodPoints = []
        guard !pts.isEmpty, let last = pts.last else { return }
        let dt = pts.seconds, wall = last.ts
        let forensic = Clock.uptime < forensicUntil
        let snap = presence.endPeriod()

        // 应用组账
        let cs = Coalitions.snapshot()
        let deltas = tracker.feed(cs.usage)
        keyer.prune(alive: Set(cs.members.keys))
        let busy = CPUTopology.busySeconds()
        let busyP = busy.flatMap { b in busyPrev.map { max(0, b.p - $0.p) } } ?? 0
        let busyE = busy.flatMap { b in busyPrev.map { max(0, b.e - $0.e) } } ?? 0
        busyPrev = busy
        let procDeltas = procs.sample()
        let dockPids = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        let visible: Set<Int32> = snap.attended ? Presence.visiblePids(Presence.windows()) : []

        var accs: [AppKey: Acc] = [:]
        var groups: [AppPower.Group] = []
        var listedKeys: [AppKey: Bool] = [:]
        var cidKey: [UInt64: AppKey] = [:]
        for (cid, d) in deltas ?? [:] {
            let pids = cs.members[cid] ?? []
            let info = keyer.info(cid: cid, pids: pids)
            let modelW = (d.energyJ + d.gpuEnergyJ + d.aneEnergyJ) / dt
            // 不成行：其他用户；读不到名字、又小（CPU < 1% 且模型功率 < 0.05 W）的组。它们照常进分母，分到的记“未列出”
            let listed = info.klass != .otherUser && (!info.unnamed || d.cpuTime / dt >= 0.01 || modelW >= 0.05)
            groups.append(AppPower.Group(id: info.key.id, listed: listed, cpuW: d.energyJ / dt, gpuW: d.gpuEnergyJ / dt, aneW: d.aneEnergyJ / dt,
                                         pTime: d.cpuPTime, eTime: max(0, d.cpuTime - d.cpuPTime), gpuTime: d.gpuTime))
            guard listed || info.klass == .otherUser else { continue }
            listedKeys[info.key] = listed
            cidKey[cid] = info.key
            var a = accs[info.key] ?? Acc(info: info)
            if info.viaResponsibility { a.viaJ += d.energyJ + d.gpuEnergyJ + d.aneEnergyJ }
            a.cids.append(cid)
            a.u = a.u.plus(d)
            if pids.contains(where: dockPids.contains) { a.dock = true }
            accs[info.key] = a
        }

        // 分摊
        var out: AppPower.Output?
        var floorVals: [String: Double] = [:]
        let mode = profile == nil ? 3 : 2
        if let profile, deltas != nil {
            refreshFloors(profile: profile)
            floorVals = floors?.value.reduce(into: [:]) { $0[$1.key.rawValue] = $1.value } ?? [:]
            var watts: [AppPower.Rail: Double] = [:], fl: [AppPower.Rail: Double] = [:]
            for (i, blk) in profile.blocks.enumerated() {
                guard let role = blk.role else { continue }
                let rail: AppPower.Rail = [.cpuP: .cpuP, .cpuE: .cpuE, .cpuShared: .sram, .gpu: .gpu][role]!
                watts[rail, default: 0] += pts.mean { $0.blocks.count > i ? $0.blocks[i] : nil } ?? 0
                fl[rail, default: 0] += floorVals[blk.id] ?? 0
            }
            out = AppPower.run(.init(dt: dt, watts: watts, floors: fl, busyP: busyP, busyE: busyE,
                                     clpcCPU: pts.meanCLPC("cpu"), clpcGPU: pts.meanCLPC("gpu"), clpcANE: pts.meanCLPC("ane"),
                                     gpuBusy: pts.mean { $0.th.gpuBusy }, gpuPeakWatts: profile.gpuPeakWatts, groups: groups))
        }

        func state(_ k: AppKey, _ a: Acc) -> AppState {
            guard snap.attended else { return .unattended }
            if snap.frontSet.contains(k.id) { return .foreground }
            return (cs.members.filter { a.cids.contains($0.key) }.values.joined().contains(where: visible.contains)) ? .visible : .background
        }

        var live: [LiveApp] = []
        for (k, a) in accs {
            let u = a.u
            var share = listedKeys[k] == true ? out?.shares[k.id] : nil
            if profile == nil, listedKeys[k] == true { share = AppPower.Share(cpuW: u.energyJ / dt, aneW: u.aneEnergyJ / dt, gpuW: u.gpuEnergyJ / dt) }
            live.append(LiveApp(key: k, name: a.info.name, klass: a.info.klass, cids: a.cids.sorted(), unnamed: a.info.unnamed, dockApp: a.dock,
                                state: state(k, a), cpuPct: 100 * u.cpuTime / dt, pCpuPct: 100 * u.cpuPTime / dt, gpuPct: 100 * u.gpuTime / dt,
                                cpuModelW: u.energyJ / dt, gpuModelW: u.gpuEnergyJ / dt, aneModelW: u.aneEnergyJ / dt, share: share,
                                memBytes: u.footprint, instructions: u.instructions, cycles: u.cycles, pInstructions: u.pInstructions, pCycles: u.pCycles,
                                idleWakeupsPerSec: u.idleWakeups / dt, wakeupsPerSec: u.interruptWakeups / dt,
                                diskReadBps: u.bytesRead / dt, diskWriteBps: u.bytesWritten / dt))
            // 这一行的耗电大半来自靠责任进程归过来的组（替它干活的辅助进程），诊断里才说“是它的辅助进程”
            let totalJ = u.energyJ + u.gpuEnergyJ + u.aneEnergyJ
            live[live.count - 1].viaResponsibility = totalJ > 0 && a.viaJ > 0.5 * totalJ
        }
        // App 表：按应用组把进程的 rusage 加起来，再判定（和看板 collector.py + classify.py 同口径）
        var pidCid: [Int32: UInt64] = [:]
        for (cid, pids) in cs.members { for p in pids { pidCid[p] = cid } }
        var procsByKey: [AppKey: [ProcDelta]] = [:]
        for p in procDeltas ?? [] { if let cid = pidCid[p.pid], let k = cidKey[cid] { procsByKey[k, default: []].append(p) } }
        let readable = procs.readablePids, pressure = SystemStats.memoryPressure(), clampE = clamp?.eGHz
        for i in live.indices {
            let a = live[i]
            let ps = AppTable.aggregate(procsByKey[a.key] ?? [], dt: dt)
            let unreadable = a.cids.contains { cid in (cs.members[cid] ?? []).contains { !readable.contains($0) } }
            live[i].procs = ps
            live[i].hasUnreadable = unreadable
            live[i].table = AppTable.row(procs: ps, hasUnreadable: unreadable, coalCPUPct: a.cpuPct, coalMem: a.memBytes,
                                         coal: (a.instructions, a.cycles, a.pInstructions, a.pCycles), coalWakeupsPerSec: a.wakeupsPerSec,
                                         memPressure: pressure, clampEGHz: clampE)
        }
        live.sort { $0.cpuPct > $1.cpuPct }

        // 临时行（读不到名字）不落盘，它们分到的也记“未列出”，这样落盘的数仍然守恒
        let tempW = live.filter(\.unnamed).reduce(0) { $0 + ($1.share?.totalW ?? 0) }
        let listedW = live.filter { !$0.unnamed }.reduce(0) { $0 + ($1.share?.totalW ?? 0) }
        let totalCPUPct = 100 * (busyP + busyE) / dt
        let summary = deltas == nil ? nil : GroupsSummary.run(live.filter { $0.klass != .otherUser }.map {
            GroupsSummary.Group(key: $0.key.id, name: $0.name, visible: $0.dockApp, cpuPct: $0.cpuPct, gpuPct: $0.gpuPct, aneW: $0.aneModelW,
                                instructions: $0.instructions, cycles: $0.cycles, pInstructions: $0.pInstructions, pCycles: $0.pCycles,
                                idleWakeupsPerSec: $0.idleWakeupsPerSec)
        }, totalCPUPct: totalCPUPct)
        let floorW = out.map { $0.floor.values.reduce(0, +) } ?? 0
        let split = LiveSplit(ts: wall, dt: dt, rails: out?.rails ?? 0, floors: floorVals,
                              floorSource: floors?.source.reduce(into: [:]) { $0[$1.key.rawValue] = $1.value.rawValue } ?? [:],
                              floorOverall: floors?.overall.rawValue ?? "", floorW: floorW, listedW: listedW, unlistedW: out?.unlisted ?? 0, tempW: tempW,
                              k: out?.k ?? 0, kGPU: out?.kGPU ?? 0, cpuIdle: out?.cpuIdle ?? false, cappedCPU: out?.cappedCPU ?? false,
                              cappedGPU: out?.cappedGPU ?? false, clpc: pts.meanCLPC("cpu") != nil, busyP: busyP, busyE: busyE,
                              totalCPUPct: totalCPUPct, summary: summary)

        // 原始数据的一行
        guard let mb = pts.meanBreakdown() else { return }
        let records = live.filter { !$0.unnamed && ($0.share?.totalW ?? 0) >= 0.0005 }.map { a in
            AppRecord(key: a.key.id, name: a.name, state: a.state.rawValue, cpuW: (a.share?.cpuW ?? 0) + (a.share?.aneW ?? 0), gpuW: a.share?.gpuW ?? 0,
                      aneW: a.share?.aneW, cids: a.cids, sys: a.klass == .system ? true : nil)
        }.sorted { $0.totalW > $1.totalW }
        var row = PowerRow(ts: wall, dt: dt, b: mb.b, src: last.src, bright: mb.bright, forensic: forensic, builtinOn: last.builtinOn,
                           externalOn: last.externalOn, attended: snap.attended, apps: records, sysW: (out?.unlisted ?? 0) + tempW, idleW: floorW)
        if profile != nil { row.usbLoss = mb.usbLoss; row.acLoss = mb.acLoss; row.acIn = mb.acIn }
        row.floors = floorVals.isEmpty ? nil : floorVals
        row.floorSrc = floors?.overall.rawValue

        let shares = Dictionary(uniqueKeysWithValues: live.filter { !$0.unnamed && $0.share != nil }.map { ($0.key, $0) })
        accumulate(row: row, live: shares, procs: (procDeltas ?? []).filter(\.active), mode: mode)
        if !forensic, row.src == 0, !row.externalOn, row.usb < 0.05, profile != nil {
            lock.withLock {
                if row.builtinOn { curve.add(brightness: row.bright ?? 0, otherWatts: row.off, seconds: dt, hour: Int(wall / 3600)) }
                else if !snap.asleep && !Displays.externalOn { curve.add(brightness: nil, otherWatts: row.off, seconds: dt, hour: Int(wall / 3600)) }
            }
        }

        let sys = systemSnapshot(ts: wall, dt: dt)
        let cut = wall - Self.keepSeconds
        lock.withLock {
            liveApps = live
            liveSplit = split
            liveSystem = sys
            rows.append(row)
            if let i = rows.firstIndex(where: { $0.ts >= cut }), i > 0 { rows.removeFirst(i) }
        }
        store?.appendRaw(row)
        checkForensic(row: row, live: shares, profile: profile, snap: snap)
        flush(force: false)
        onUpdate?()
    }

    private var ticksPrev: [(busy: UInt32, total: UInt32)]?
    private var vmPrev: SystemStats.VMCounts?
    private var liveSystem: LiveSystem?

    /// 每核占用、内存构成和压缩 / 换页速率。和应用组账同一时刻取，两次之间的差就是这个周期
    private func systemSnapshot(ts: Double, dt: Double) -> LiveSystem {
        let ticks = CPUTopology.coreTicks()
        let loads = ticks.flatMap { t in ticksPrev.map { CPUTopology.coreLoads(t, $0) } } ?? []
        ticksPrev = ticks
        let vm = SystemStats.vmCounts()
        let mb = SystemStats.pageSize / 1_048_576 / max(dt, 1e-9)
        func rate(_ f: (SystemStats.VMCounts) -> UInt64) -> Double {
            guard let vm, let p = vmPrev else { return 0 }
            return Double(f(vm) &- f(p)) * mb
        }
        defer { vmPrev = vm }
        return LiveSystem(ts: ts, dt: dt,
                          cores: loads.enumerated().map { .init(id: $0.offset, p: CPUTopology.kinds[$0.offset] == .p, load: $0.element) },
                          memory: vm.map { SystemStats.memory($0, pageSize: SystemStats.pageSize) }, pressure: SystemStats.memoryPressure(),
                          compressMBs: rate(\.compressions), decompressMBs: rate(\.decompressions),
                          swapInMBs: rate(\.swapins), swapOutMBs: rate(\.swapouts))
    }

    /// 分钟表 [from, to)（分钟号 = 墙上时间 / 60），已落盘的加上内存里还没提交的增量（方案 §7.4）
    public func minutes(from: Int, to: Int) -> [Int: Store.Minute] {
        queue.sync { mergedMinutes(from: from, to: to) }
    }

    private func mergedMinutes(from: Int, to: Int) -> [Int: Store.Minute] {
        var out = store?.minutes(from: from, to: to) ?? [:]
        for (m, v) in delta.minutes where m >= from && m < to {
            if var x = out[m] { x.merge(v); out[m] = x } else { out[m] = v }
        }
        return out
    }

    /// 查 24 小时、7 天这类要读库的时间窗之前调用：把内存里还没提交的增量（平时最多攒 2 分钟）先提交，
    /// 查出来的就包含最近这一段，也不会重复计（提交后增量清空）。方案 §7.4。最多 10 秒一次
    public func commitPending() {
        queue.sync {
            guard let store, !delta.isEmpty, Clock.uptime - lastCommit >= 10 else { return }
            lastCommit = Clock.uptime
            if store.commit(delta) { delta = Store.Delta() }
        }
    }
    private var lastCommit = -1e9

    /// 清除全部历史：库、原始分片，连同内存里的增量、原始行、点、底数样本、屏幕曲线一起清，免得下次写盘又写回去
    public func clearHistory() {
        queue.sync {
            delta = Store.Delta()
            logSamples = []; logSamplesAt = -1e9
            floors = nil; floorsAt = -1e9
            lock.withLock { rows = []; points = []; curve = ScreenCurve(); thermalEvents = [] }
            store?.clearAll()
        }
    }

    public func thermalEvents(since t: Double) -> [Store.ThermalEvent] {
        queue.sync { (store?.thermalEvents(since: t) ?? []) + delta.thermal.filter { $0.ts >= t } }
    }

    private var logSamples: [Floors.Sample] = []
    private var logSamplesAt = -1e9

    /// 底数（方案 §2.2）：日志样本每小时从分钟表重取，近期样本和结果每 5 分钟重算
    private func refreshFloors(profile: ChipProfile) {
        if let o = floorOverride {
            let ks = Floors.Key.allCases.filter { o[$0.rawValue] != nil }
            floors = Floors.Result(value: Dictionary(uniqueKeysWithValues: ks.map { ($0, o[$0.rawValue]!) }),
                                   source: Dictionary(uniqueKeysWithValues: ks.map { ($0, Floors.Source.log) }), overall: .log)
            return
        }
        guard floors == nil || Clock.uptime - floorsAt >= 300 else { return }
        floorsAt = Clock.uptime
        let keys = Floors.Key.allCases.filter { k in profile.blocks.contains { $0.id == k.rawValue } || k == .rest || k == .railsOther }
        if Clock.uptime - logSamplesAt >= 3600 {
            logSamplesAt = Clock.uptime
            let now = Int(Clock.wall / 60)
            logSamples = mergedMinutes(from: now - 7 * 24 * 60, to: now + 1).values.compactMap { $0.floorSample(blockIDs: blockIDs) }
        }
        let recent = lock.withLock { points }.floorSamples(profile: profile)
        floors = Floors.compute(keys: keys, log: logSamples, recent: recent, defaults: profile.floorDefaults)
    }

    // MARK: 汇总

    private func accumulate(row: PowerRow, live: [AppKey: LiveApp], procs: [ProcDelta], mode: Int) {
        let hour = Int(row.ts / 3600), src = row.src, dt = row.dt, h = dt / 3600
        let hk = Store.Delta.HourKey(hour: hour, src: src)
        var hv = delta.hours[hk] ?? .init()
        hv.up += dt
        if row.externalOn { hv.externalS += dt }
        let model = screenModel
        if let profile {
            for (p, w) in zip(Part.all(profile), row.parts()) { delta.blocks[.init(hour: hour, src: src, block: p.id), default: 0] += w * h }
            delta.blocks[.init(hour: hour, src: src, block: "main"), default: 0] += row.main * h
        }
        delta.blocks[.init(hour: hour, src: src, block: "total"), default: 0] += row.total * h
        if profile == nil { delta.blocks[.init(hour: hour, src: src, block: "usb"), default: 0] += row.usb * h }
        delta.blocks[.init(hour: hour, src: src, block: "unlisted"), default: 0] += row.sysW * h
        delta.blocks[.init(hour: hour, src: src, block: "floor"), default: 0] += row.idleW * h

        if row.builtinOn, let br = row.bright {
            hv.screen += dt
            hv.bright += br * dt
            if !row.externalOn && profile != nil {
                // 降到 50% 能省多少：两处都有值才算
                if br > 0.5, let a = model.value(brightness: br), let c = model.value(brightness: 0.5) { hv.save50 += max(0, a - c) * h }
                // “其他”比曲线高出 0.5 W 以上
                if row.usb < 0.05, let exp = model.value(brightness: br), row.off - exp > 0.5 {
                    hv.otherExS += dt; hv.otherExWh += (row.off - exp) * h
                }
                // 亮着屏但没人用：越过 5 分钟之后的时间，并且没有程序声明阻止熄屏
                let idle = PowerManagement.secondsSinceInput
                if idle > 300, !PowerManagement.displaySleepPrevented {
                    let s = min(dt, idle - 300)
                    hv.idleScreenS += s
                    if let v = model.value(brightness: br), let off0 = model.screenOff { hv.idleScreenWh += max(0, v - off0) * s / 3600 }
                }
            }
        }
        // 界面合成：WindowServer 分到的 GPU 功率 ≥ 0.4 W、没接外接屏、没开“减少透明度”
        if let ws = live[.windowServer]?.share, ws.gpuW >= 0.4, !row.externalOn, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            hv.glassS += dt; hv.glassWh += ws.gpuW * h
        }
        delta.hours[hk] = hv

        // 各 App
        for (k, a) in live {
            guard let share = a.share, share.totalW > 0 else { continue }
            let key = Store.Delta.AppKeyRow(hour: hour, src: src, app: k.id, state: a.state.rawValue, mode: mode)
            var v = delta.apps[key] ?? .init()
            v.cpu += (share.cpuW + share.aneW) * h; v.gpu += share.gpuW * h; v.ane += share.aneW * h
            if share.totalW >= 0.05 { v.active += dt }
            if a.state == .background || a.state == .unattended { v.wakeN += a.idleWakeupsPerSec * dt; v.wakeS += dt }
            delta.apps[key] = v
            delta.names[k.id] = (a.name, a.viaResponsibility, a.klass == .system)
        }
        // 二级明细：App 的 CPU 能量按组里各进程的内核能量分给可执行文件（只有读得到 rusage 的进程）
        var joules: [AppKey: Double] = [:]
        let keyOf: (ProcDelta) -> AppKey? = { p in
            Coalitions.coalition(of: p.pid).flatMap { cid in live.first { $0.value.cids.contains(cid) }?.key }
        }
        var pk: [(ProcDelta, AppKey)] = []
        for p in procs { if let k = keyOf(p) { pk.append((p, k)); joules[k, default: 0] += p.pJoules + p.eJoules } }
        for (p, k) in pk {
            guard let share = live[k]?.share, let j = joules[k], j > 0 else { continue }
            delta.exes[.init(hour: hour, app: k.id, exe: p.identity.exe, mode: mode), default: 0] += (share.cpuW + share.aneW) * (p.pJoules + p.eJoules) / j * h
        }
    }

    private func flush(force: Bool) {
        let now = Clock.uptime
        guard force || now - lastFlush >= 120 else { return }
        lastFlush = now
        guard let store else { return }
        if store.commit(delta) { delta = Store.Delta() }
        store.flushRaw()
        let cv = lock.withLock { curve }
        store.setMeta("screen_curve", cv)
        let hour = Int(Clock.wall / 3600)
        if hour != lastHour { store.compact(before: hour); lastHour = hour }
    }

    // MARK: 取证

    private func checkForensic(row: PowerRow, live: [AppKey: LiveApp], profile: ChipProfile?, snap: Presence.Snapshot) {
        let now = Clock.uptime
        if forensicUntil > 0 {
            if now < forensicUntil { return }
            forensicUntil = 0       // 取证结束，下一个周期起切回平时节奏
        }
        guard now - lastForensic >= 600 else { return }
        var trigger = false
        // 条件一：最近这个周期比之前 4 分钟高出 0.8 W 且 15%
        let before = lock.withLock { points.suffix(64).filter { $0.ts > row.start - 240 && $0.ts <= row.start }.mean { $0.total } }
        if let before, row.total - before >= 0.8, row.total >= before * 1.15 { trigger = true }
        // 条件二：GPU 活跃功率连续 60 秒超过 0.8 W，而其中分给前台 App 的不到一半（基础模式没有这一路）
        if let profile, !profile.blockIndices(.gpu).isEmpty {
            let gpuActive = live.values.reduce(0) { $0 + ($1.share?.gpuW ?? 0) }
            let fg = live.filter { snap.frontSet.contains($0.key.id) }.values.reduce(0) { $0 + ($1.share?.gpuW ?? 0) }
            if gpuActive > 0.8, fg < gpuActive / 2 {
                if gpuHighSince == nil { gpuHighSince = row.start }
                if row.ts - gpuHighSince! >= 60 { trigger = true }
            } else { gpuHighSince = nil }
        }
        guard trigger else { return }
        lastForensic = now
        forensicUntil = now + 120
        gpuHighSince = nil
    }

    /// 给测试和 siprobe 用：现在是不是在取证节奏
    public var isForensic: Bool { queue.sync { Clock.uptime < forensicUntil } }
}
