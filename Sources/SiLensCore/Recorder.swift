import Foundation

/// 某一时刻各进程（或各 App）的占用，单位 %
public struct ProcRow: Codable, Sendable {
    public var ts: Double
    public var use: [String: Double]
}

/// 后台采样 + 历史。窗口关着也在记：跳变归因要用跳变前后各 4 分钟的数据，等看到跳变再开始记就晚了。
///
/// 一个线程，三件事：
/// - 每秒读一次 SMC 的各路功率，攒够一个周期（默认 5 秒）取平均，拆成各块记一行。
///   SMC 的功率键是瞬时值，负载一抖就差出几瓦，所以不能一个周期只读一次。
/// - 每个周期读一次各进程的累计 GPU 时间，和上一次相减。
/// - 每个周期读一次各进程的累计 CPU 时间，和上一次相减，按 App 归并。
public final class Recorder: @unchecked Sendable {
    public static let keepSeconds: Double = 6 * 3600

    public let profile: ChipProfile
    public let interval: Double
    /// 每记下一行就调用一次（在采样线程上）
    public var onUpdate: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var power: [PowerRow] = []
    private var cpu: [ProcRow] = []
    private var gpu: [ProcRow] = []
    private var latestRails: [String: Double] = [:]
    private var lastError: String?
    private let store: URL?
    private var thread: Thread?

    /// store：历史存盘的文件。传 nil 就不存（命令行工具、测试用）
    public init(profile: ChipProfile, interval: Double = 5, store: URL? = Recorder.defaultStore) {
        self.profile = profile
        self.interval = max(1, interval)
        self.store = store.map { $0.appendingPathComponent("history-\(profile.id).json") }
        load()
    }

    public static var defaultStore: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("SiLens")
        // 改名前叫 PowerSplit：第一次启动时把旧目录整个挪过来，历史和用户放的芯片配置都不丢
        let old = support.appendingPathComponent("PowerSplit")
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: dir) }
        return dir
    }

    // MARK: 读

    public func rows(since: Double = 0) -> [PowerRow] { lock.withLock { power.filter { $0.ts > since } } }
    /// 最近 seconds 秒的整机平均。菜单栏用：不必为了一个数把几千行历史拷一遍
    public func recentTotal(seconds: Double = 30) -> Double? {
        lock.withLock {
            guard let last = power.last else { return nil }
            let recent = power.suffix(Int(seconds / interval) + 2).filter { $0.ts > last.ts - seconds }
            return recent.reduce(0) { $0 + $1.total } / Double(recent.count)
        }
    }
    public var rails: [String: Double] { lock.withLock { latestRails } }
    public var error: String? { lock.withLock { lastError } }

    public func compare(base: ClosedRange<Double>, after: ClosedRange<Double>) -> Comparison {
        lock.withLock { Attribution.compare(base: base, after: after, power: power, cpu: cpu, gpu: gpu, parts: Part.all(profile)) }
    }

    // MARK: 采样

    public func start() {
        guard thread == nil else { return }
        let t = Thread { [weak self] in self?.run() }
        t.name = "SiLens.sampler"
        t.qualityOfService = .utility
        thread = t
        t.start()
    }

    private func run() {
        let keys = SMC.floatKeys(where: profile.wants)
        guard !keys.isEmpty else {
            lock.withLock { lastError = "读不到 SMC 的功率键。App 开了沙盒，或者这台机器的 SMC 不认识这些键" }
            onUpdate?()
            return
        }
        let gpuReader = GPUClients(), cpuReader = ProcessCPU()
        var sums = [Double](repeating: 0, count: keys.count), counts = [Int](repeating: 0, count: keys.count)
        var usbSum = 0.0, usbN = 0
        var periodStart = Date().timeIntervalSince1970, lastTick = periodStart
        var gpuPrev: (t: Double, snap: [GPUClients.Client: UInt64])?
        var cpuPrevT: Double?
        var lastSave = periodStart
        _ = cpuReader.sample(dt: 0)

        while !Thread.current.isCancelled {
            Thread.sleep(forTimeInterval: 1)
            let now = Date().timeIntervalSince1970
            // 两次循环之间隔了很久：机器睡过一觉。这一段的平均没有意义，累计值的差也会被睡眠拉平，全部作废重来
            if now - lastTick > 10 {
                sums = sums.map { _ in 0 }; counts = counts.map { _ in 0 }; usbSum = 0; usbN = 0
                periodStart = now; gpuPrev = nil; cpuPrevT = nil
                _ = cpuReader.sample(dt: 0)
            }
            lastTick = now
            for (i, k) in keys.enumerated() {
                if let v = SMC.read(k) { sums[i] += v; counts[i] += 1 }
            }
            usbSum += USBOut.watts(); usbN += 1
            guard now + 0.5 >= periodStart + interval else { continue }
            periodStart = now

            var smc: [String: Double] = [:]
            for (i, k) in keys.enumerated() where counts[i] > 0 { smc[k.name] = sums[i] / Double(counts[i]) }
            let usb = usbN > 0 ? usbSum / Double(usbN) : 0
            sums = sums.map { _ in 0 }; counts = counts.map { _ in 0 }; usbSum = 0; usbN = 0

            let snap = gpuReader.snapshot()
            var gpuRow: ProcRow?
            if let p = gpuPrev, now > p.t { gpuRow = ProcRow(ts: now, use: gpuReader.usage(from: p.snap, to: snap, dt: now - p.t)) }
            gpuPrev = (now, snap)
            var cpuRow: ProcRow?
            if let t = cpuPrevT, let use = cpuReader.sample(dt: now - t) { cpuRow = ProcRow(ts: now, use: use) }
            else if cpuPrevT == nil { _ = cpuReader.sample(dt: 0) }
            cpuPrevT = now

            let cut = now - Self.keepSeconds
            lock.withLock {
                latestRails = smc
                if let b = Breakdown.split(smc: smc, usb: usb, profile: profile) {
                    power.append(PowerRow(ts: now, b: b, bright: Brightness.get()))
                    lastError = nil
                } else {
                    lastError = "SMC 里没有整机（\(profile.keys.total.joined(separator: " / "))）或主电源轨（\(profile.keys.main)）的读数"
                }
                if let gpuRow { gpu.append(gpuRow) }
                if let cpuRow { cpu.append(cpuRow) }
                power.removeFirst(power.prefix { $0.ts < cut }.count)
                gpu.removeFirst(gpu.prefix { $0.ts < cut }.count)
                cpu.removeFirst(cpu.prefix { $0.ts < cut }.count)
            }
            onUpdate?()
            if now - lastSave > 120 { save(); lastSave = now }
        }
    }

    // MARK: 存盘
    // 重启 App 后曲线和逐进程历史接着上次的画，不清空

    private struct Saved: Codable {
        var blocks: [String]
        var power: [PowerRow]
        var cpu: [ProcRow]
        var gpu: [ProcRow]
    }

    private func load() {
        guard let store, let data = try? Data(contentsOf: store), let s = try? JSONDecoder().decode(Saved.self, from: data),
              s.blocks == profile.blockIDs else { return }     // 配置里的模块改过以后，旧文件的列对不上，整份丢掉
        let cut = Date().timeIntervalSince1970 - Self.keepSeconds
        power = s.power.filter { $0.ts >= cut }
        cpu = s.cpu.filter { $0.ts >= cut }
        gpu = s.gpu.filter { $0.ts >= cut }
    }

    public func save() {
        guard let store else { return }
        let s = lock.withLock { Saved(blocks: profile.blockIDs, power: power, cpu: cpu, gpu: gpu) }
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: store, options: .atomic)        // 先写临时文件再改名，写到一半断电不会留下坏文件
    }
}
