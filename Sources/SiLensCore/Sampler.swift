import AppKit
import Foundation

/// 后台采样的主循环。窗口关着也在跑。
///
/// 两级节奏：
/// - 平时：SMC 各路功率每 5 秒读一次放进累加器；每 30 秒结束一个“分摊周期”，这时才读一次进程、GPU、窗口列表并分摊。
/// - 取证：发现异常（整机比之前 4 分钟高出 0.8 W 且 15%，或者 GPU 持续偏高而大头不在前台 App）时，
///   SMC 每秒一次、周期 5 秒，持续 2 分钟，10 分钟内最多一次。
/// 电源插拔、锁屏、熄屏、入睡、切用户这些低频事件会立刻结束当前周期，所以一个周期里电源状态和“有没有人在用”不变。
/// 全部工作在一个串行队列上；定时器带 200 毫秒容差，让系统把唤醒并到别的唤醒上
public final class Sampler: @unchecked Sendable {
    public static let keepSeconds: Double = 6 * 3600
    public static let normalPeriod = 30.0, forensicPeriod = 5.0
    // SMC 的读数大约每秒才更新一次，读到的是瞬时值。5 秒读一次时，10 分钟平均会因为抽到的瞬间不同差出 ±0.3 W（实测）；
    // 改成 2 秒读一次（只读整机、主轨和各模块那 10 路，每次约 0.1 ms），抽样误差缩到约 0.6 倍
    public static let normalTick = 2.0, forensicTick = 1.0

    public let profile: ChipProfile?
    public let machine: Machine
    public let store: Store?
    public let presence = Presence()
    /// 每结束一个周期调用一次（在采样队列上）
    public var onUpdate: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "SiLens.sampler", qos: .utility)
    private var tickTimer: DispatchSourceTimer?
    private var periodTimer: DispatchSourceTimer?
    private let lock = NSLock()

    // 采集器
    private let resolver = IdentityResolver()
    private lazy var procs = ProcessSampler(resolver: resolver)
    private lazy var gpu = GPUClients(resolver: resolver)
    private var keys: [SMC.Key] = []
    private var frequent: [Bool] = []

    // 当前周期
    private var periodStart = Clock.uptime
    private var periodSlept = Clock.slept
    /// 这个周期开始时的电源状态。插拔电源在下一次读 SMC（最多 5 秒）时发现，立刻结束周期
    private var periodSrc: Int?
    private var sums: [Double] = []
    private var counts: [Int] = []
    private var usbSum = 0.0, usbN = 0
    private var busyPrev: (p: Double, e: Double)?

    // 取证
    private var forensicUntil = 0.0
    private var lastForensic = -1e9
    private var gpuHighSince: Double?

    // 学习和汇总
    private var baselines = Baselines()
    private var curve = ScreenCurve()
    private var delta = Store.Delta()
    private var lastFlush = Clock.uptime
    private var lastHour = Int(Clock.wall / 3600)

    // 睡眠
    private var sleepStart: (wall: Double, mah: Double?, ac: Bool, darkWakes: Int?)?

    // 给界面读
    private var rows: [PowerRow] = []
    private var latestRails: [String: Double] = [:]
    private var lastError: String?

    public init(profile: ChipProfile?, machine: Machine = .current, store: Store?) {
        self.profile = profile
        self.machine = machine
        self.store = store
        if let store {
            rows = store.loadRaw(since: Clock.wall - Self.keepSeconds)
            baselines = store.meta("baselines", as: Baselines.self) ?? Baselines()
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
    public var rails: [String: Double] { lock.withLock { latestRails } }
    public var error: String? { lock.withLock { lastError } }
    public var screenModel: ScreenModel {
        lock.withLock { ScreenModel(calibration: profile?.screen[machine.model], learned: curve) }
    }

    /// 最近 seconds 秒的整机平均（按 dt 加权）
    public func recentTotal(seconds: Double = 30) -> Double? {
        lock.withLock {
            guard let last = rows.last else { return nil }
            return rows.suffix(64).weightedMean(last.ts - max(seconds, last.dt), last.ts) { $0.total }
        }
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
            // 每次都读的：整机、主轨、各模块的电源轨（分解和取证要用，变化快）。其余二十几路小电源轨又小又稳，
            // 每个周期结束时读一次就够。读 SMC 要等它应答，读一个键约 0.5 毫秒，少读一半能省下大半采样开销
            let hot = Set((profile?.keys.total ?? ["PSTR"]) + [profile?.keys.main].compactMap { $0 } + (profile?.blocks.flatMap(\.keys) ?? []))
            frequent = keys.map { hot.contains($0.name) }
            sums = Array(repeating: 0, count: keys.count)
            counts = Array(repeating: 0, count: keys.count)
            if keys.isEmpty && profile != nil { setError("读不到 SMC 的功率键。App 开了沙盒，或者这台机器的 SMC 不认识这些键") }
            primeBaselines()
            schedule()
        }
        presence.onCut = { [weak self] cut in self?.handle(cut) }
        DispatchQueue.main.async { self.presence.start() }
    }

    private func schedule() {
        let forensic = Clock.uptime < forensicUntil
        let tick = forensic ? Self.forensicTick : Self.normalTick
        let period = forensic ? Self.forensicPeriod : Self.normalPeriod
        tickTimer?.cancel(); periodTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        // 读 SMC 的时刻和周期结束错开半个间隔：周期结束时 SiLens 自己要扫进程、GPU、窗口（几毫秒），
        // 要是紧接着读 SMC，读到的是被自己抬高的那一下（实测和看板对照时 P 核偏高 0.15 W、主轨偏高 0.3 W）
        t.schedule(deadline: .now() + tick / 2, repeating: tick, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.readSMC() }
        t.resume()
        let p = DispatchSource.makeTimerSource(queue: queue)
        p.schedule(deadline: .now() + period, repeating: period, leeway: .milliseconds(200))
        p.setEventHandler { [weak self] in self?.endPeriod() }
        p.resume()
        tickTimer = t; periodTimer = p
    }

    /// 退出前调用：结束当前周期并落盘
    public func stop() {
        queue.sync {
            endPeriod()
            flush(force: true)
        }
    }

    private func setError(_ s: String?) { lock.withLock { lastError = s } }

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
                if cut == .didWake { resetPeriod(dropBaselines: true) } else if Clock.uptime - periodStart >= 1 { endPeriod() }
            }
        default:
            queue.async { [self] in
                // 锁屏后往往紧跟着熄屏，间隔极短的第二次截断只重置起点
                if Clock.uptime - periodStart < 1 { return }
                endPeriod()
            }
        }
    }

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

    static let otherUserKey = AppKey("sys:other-user")
    static func maskOtherUser(_ g: GPUDelta) -> GPUDelta {
        guard g.otherUser else { return g }
        var x = g
        x.identity = Identity(key: otherUserKey, name: "其他用户", exe: "", viaResponsibility: false)
        return x
    }

    private func nominalVolts(_ b: Battery.State?) -> Double? {
        profile?.batteryNominalVolts?[machine.model] ?? b?.volts
    }

    private func primeBaselines() {
        busyPrev = CPUTopology.busySeconds()
        _ = procs.sample()
        _ = gpu.sample()
    }

    private func resetPeriod(dropBaselines: Bool) {
        for i in sums.indices { sums[i] = 0; counts[i] = 0 }
        usbSum = 0; usbN = 0
        periodStart = Clock.uptime
        periodSlept = Clock.slept
        if dropBaselines {
            procs.reset(); gpu.reset()
            primeBaselines()
        }
    }

    // MARK: 采样

    private func readSMC() {
        let src = Battery.state()?.source.rawValue ?? 1
        if let p = periodSrc, p != src { endPeriod(); periodSrc = src; return }
        periodSrc = src
        for (i, k) in keys.enumerated() where frequent[i] { if let v = SMC.read(k) { sums[i] += v; counts[i] += 1 } }
        usbSum += Battery.usbOutWatts(); usbN += 1
    }

    /// 周期结束时读一次不常变的那些键
    private func readSlowSMC() {
        for (i, k) in keys.enumerated() where !frequent[i] { if let v = SMC.read(k) { sums[i] += v; counts[i] += 1 } }
    }

    private func endPeriod() {
        let now = Clock.uptime, wall = Clock.wall
        let dt = now - periodStart
        // 中间睡过：这一段的平均和累计差都被睡眠污染了，作废，基线重建
        if Clock.slept - periodSlept > 5 { resetPeriod(dropBaselines: true); return }
        guard dt >= 1 else { return }
        if counts.allSatisfy({ $0 == 0 }) { readSMC() }
        readSlowSMC()
        var smc: [String: Double] = [:]
        for (i, k) in keys.enumerated() where counts[i] > 0 { smc[k.name] = sums[i] / Double(counts[i]) }
        let usb = usbN > 0 ? usbSum / Double(usbN) : 0
        let forensic = now < forensicUntil
        resetPeriod(dropBaselines: false)

        let battery = Battery.state()
        let src = periodSrc ?? battery?.source.rawValue ?? 1
        let snap = presence.endPeriod()
        let builtinOn = Displays.builtinOn, externalOn = Displays.externalOn
        let bright = builtinOn ? Brightness.get() : nil
        let busy = CPUTopology.busySeconds()
        let procDeltas = procs.sample()
        let gpuDeltas = gpu.sample()
        let visible: Set<AppKey> = snap.attended ? Set(Presence.visiblePids(Presence.windows()).compactMap { pid in
            IdentityResolver.bsd(pid).map { resolver.resolve(pid: pid, start: $0.start).key }
        }) : []

        // 分解
        var b: Breakdown
        if let profile, let x = Breakdown.split(smc: smc, usb: usb, profile: profile) {
            b = x
            setError(nil)
        } else if profile != nil {
            setError("SMC 里没有整机（\(profile!.keys.total.joined(separator: " / "))）或主电源轨（\(profile!.keys.main)）的读数")
            return
        } else {
            // 基础模式：整机读 PSTR；读不到时只在用电池放电时用电池的电压 × 电流，接着电源时留空
            guard let total = smc["PSTR"] ?? (battery?.source == .battery ? battery?.dischargeWatts : nil) else { return }
            b = Breakdown(total: total, main: 0, off: 0, usb: usb, ac: src != 0, blocks: [], railsOther: 0, rest: 0)
        }

        var lossUSB = 0.0, lossAC = 0.0
        // 分摊
        var apps: [AppKey: Apportion.AppShare] = [:]
        var sysW = 0.0, idleW = 0.0
        var names: [AppKey: Identity] = [:]
        if let procDeltas { for p in procDeltas { names[p.identity.key] = p.identity } }
        if let gpuDeltas { for g in gpuDeltas { names[g.identity.key] = names[g.identity.key] ?? g.identity } }
        let mode = profile == nil ? 1 : 0
        if let profile, let procDeltas, let gpuDeltas, let busy, let busyPrev {
            var rails: [ChipProfile.Role: Double] = [:], bases: [ChipProfile.Role: Double] = [:]
            for (i, blk) in profile.blocks.enumerated() {
                guard let role = blk.role else { continue }
                rails[role, default: 0] += b.blocks[i]
                bases[role, default: 0] += lock.withLock { baselines.value(block: blk.id, fallback: profile.idleBaselines?[blk.id]) } ?? 0
            }
            let input = Apportion.Input(dt: dt, rails: rails, baselines: bases, busyP: max(0, busy.p - busyPrev.p), busyE: max(0, busy.e - busyPrev.e),
                                        procs: procDeltas, gpu: gpuDeltas.map(Self.maskOtherUser), gpuPeakWatts: profile.gpuPeakWatts)
            let out = Apportion.run(input)
            apps = out.apps
            // 别的登录用户的 GPU 客户端：参与分摊（否则它们的功耗会转嫁给本用户的 App），分到的记进“系统和读不到的进程”
            let other = apps.removeValue(forKey: Self.otherUserKey)?.totalW ?? 0
            sysW = out.unattributedTotal + other
            idleW = out.idleTotal
            // 空闲的周期拿来更新底数
            if !forensic {
                lock.withLock {
                    for (i, blk) in profile.blocks.enumerated() {
                        guard let role = blk.role, out.isIdle[role] == true else { continue }
                        baselines.add(block: blk.id, watts: b.blocks[i], dt: dt, at: wall)
                    }
                }
            }
        } else if profile == nil, let procDeltas {
            for p in procDeltas { apps[p.identity.key, default: .init()].cpuW += (p.pJoules + p.eJoules) / dt }
        }
        busyPrev = busy

        func state(_ k: AppKey) -> AppState {
            guard snap.attended else { return .unattended }
            if snap.frontSet.contains(k.id) { return .foreground }
            return visible.contains(k) ? .visible : .background
        }

        let records = apps.filter { $0.value.totalW >= 0.01 }.map {
            AppRecord(key: $0.key.id, name: names[$0.key]?.name ?? $0.key.id, state: state($0.key).rawValue, cpuW: $0.value.cpuW, gpuW: $0.value.gpuW)
        }.sorted { $0.totalW > $1.totalW }
        if let profile {
            let loss = Breakdown.lossEstimates(total: b.total, off: b.off, usb: b.usb, src: src, profile: profile)
            b.off -= loss.usb + loss.ac
            lossUSB = loss.usb; lossAC = loss.ac
        }
        var row = PowerRow(ts: wall, dt: dt, b: b, src: src, bright: bright, forensic: forensic, builtinOn: builtinOn, externalOn: externalOn,
                           attended: snap.attended, apps: Array(records.prefix(40)), sysW: sysW, idleW: idleW)
        if profile != nil { row.usbLoss = lossUSB; row.acLoss = lossAC }

        accumulate(row: row, apps: apps, names: names, procs: procDeltas ?? [], gpu: gpuDeltas ?? [], state: state, mode: mode)
        if !forensic, src == 0, !externalOn, usb < 0.05, profile != nil {
            lock.withLock {
                if builtinOn { curve.add(brightness: bright ?? 0, otherWatts: b.off, seconds: dt, hour: Int(wall / 3600)) }
                else if !snap.asleep && !Displays.externalOn { curve.add(brightness: nil, otherWatts: b.off, seconds: dt, hour: Int(wall / 3600)) }
            }
        }

        let cut = wall - Self.keepSeconds
        lock.withLock {
            latestRails = smc
            rows.append(row)
            if let i = rows.firstIndex(where: { $0.ts >= cut }), i > 0 { rows.removeFirst(i) }
        }
        store?.appendRaw(row)
        checkForensic(row: row, apps: apps, profile: profile, snap: snap)
        flush(force: false)
        onUpdate?()
    }

    // MARK: 汇总

    private func accumulate(row: PowerRow, apps: [AppKey: Apportion.AppShare], names: [AppKey: Identity], procs: [ProcDelta], gpu: [GPUDelta],
                            state: (AppKey) -> AppState, mode: Int) {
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
        delta.blocks[.init(hour: hour, src: src, block: "sys"), default: 0] += row.sysW * h
        delta.blocks[.init(hour: hour, src: src, block: "idle"), default: 0] += row.idleW * h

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
        if let ws = apps[.windowServer], ws.gpuW >= 0.4, !row.externalOn, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            hv.glassS += dt; hv.glassWh += ws.gpuW * h
        }
        delta.hours[hk] = hv

        // 各 App
        var wakes: [AppKey: Double] = [:], joules: [AppKey: Double] = [:]
        for p in procs { wakes[p.identity.key, default: 0] += p.idleWakeups; joules[p.identity.key, default: 0] += p.pJoules + p.eJoules }
        for (k, share) in apps where share.totalW > 0 {
            let st = state(k)
            let key = Store.Delta.AppKeyRow(hour: hour, src: src, app: k.id, state: st.rawValue, mode: mode)
            var v = delta.apps[key] ?? .init()
            v.cpu += share.cpuW * h; v.gpu += share.gpuW * h
            if share.totalW >= 0.05 { v.active += dt }
            if st == .background || st == .unattended { v.wakeN += wakes[k] ?? 0; v.wakeS += dt }
            delta.apps[key] = v
            if let id = names[k] { delta.names[k.id] = (id.name, id.viaResponsibility) }
        }
        // 二级明细：App 的 CPU 能量按各进程的内核能量分给可执行文件，GPU 按 GPU 时间
        for p in procs {
            guard let share = apps[p.identity.key], let j = joules[p.identity.key], j > 0 else { continue }
            delta.exes[.init(hour: hour, app: p.identity.key.id, exe: p.identity.exe, mode: mode), default: 0] += share.cpuW * (p.pJoules + p.eJoules) / j * h
        }
        var gsec: [AppKey: Double] = [:]
        for g in gpu { gsec[g.identity.key, default: 0] += g.seconds }
        for g in gpu {
            guard let share = apps[g.identity.key], let s = gsec[g.identity.key], s > 0 else { continue }
            delta.exes[.init(hour: hour, app: g.identity.key.id, exe: g.identity.exe, mode: mode), default: 0] += share.gpuW * g.seconds / s * h
        }
    }

    private func flush(force: Bool) {
        let now = Clock.uptime
        guard force || now - lastFlush >= 120 else { return }
        lastFlush = now
        guard let store else { return }
        if store.commit(delta) { delta = Store.Delta() }
        store.flushRaw()
        let (bl, cv) = lock.withLock { (baselines, curve) }
        store.setMeta("baselines", bl)
        store.setMeta("screen_curve", cv)
        let hour = Int(Clock.wall / 3600)
        if hour != lastHour { store.compact(before: hour); lastHour = hour }
    }

    // MARK: 取证

    private func checkForensic(row: PowerRow, apps: [AppKey: Apportion.AppShare], profile: ChipProfile?, snap: Presence.Snapshot) {
        let now = Clock.uptime
        if forensicUntil > 0 {
            if now < forensicUntil { return }
            // 取证结束，切回平时节奏
            forensicUntil = 0
            schedule()
        }
        guard now - lastForensic >= 600 else { return }
        var trigger = false
        // 条件一：最近这个周期比之前 4 分钟高出 0.8 W 且 15%
        let recent = lock.withLock { Array(rows.suffix(64)) }
        if let before = recent.weightedMean(row.start - 240, row.start, { $0.total }), row.total - before >= 0.8, row.total >= before * 1.15 { trigger = true }
        // 条件二：GPU 活跃功率连续 60 秒超过 0.8 W，而其中分给前台 App 的不到一半（基础模式没有这一路）
        if let profile, !profile.blockIndices(.gpu).isEmpty {
            let gpuActive = apps.values.reduce(0) { $0 + $1.gpuW }
            let fg = apps.filter { snap.frontSet.contains($0.key.id) }.values.reduce(0) { $0 + $1.gpuW }
            if gpuActive > 0.8, fg < gpuActive / 2 {
                if gpuHighSince == nil { gpuHighSince = row.start }
                if row.ts - gpuHighSince! >= 60 { trigger = true }
            } else { gpuHighSince = nil }
        }
        guard trigger else { return }
        lastForensic = now
        forensicUntil = now + 120
        gpuHighSince = nil
        schedule()
    }

    /// 给测试和 siprobe 用：现在是不是在取证节奏
    public var isForensic: Bool { queue.sync { Clock.uptime < forensicUntil } }
}

