import Foundation
import IOKit

/// 散热与降频要用的几样纯计算和读取：簇的平均频率、调频档位表、温度分组。
/// 口径照 mac-perf-dashboard 的 thermal.py。
public enum Thermal {
    /// 热压力通知的处理（方案 §1 必须改 5），抽成纯函数好测
    public enum Watch {
        /// 启动时：库里最后一条的 to 和现在读到的不同，补记一条（时间记成现在）；相同就沿用它的时刻当“从什么时候起”。
        /// 库里一条都没有时不知道何时进入当前等级，since 为 nil（界面不写“已持续多久”）
        public static func onLaunch(last: Store.ThermalEvent?, current: Int, now: Double) -> (record: Store.ThermalEvent?, since: Double?) {
            guard let last else { return (nil, nil) }
            if last.to == current { return (nil, last.ts) }
            return (Store.ThermalEvent(ts: now, from: last.to, to: current), now)
        }
        /// 收到通知：等级变了才记；当前点开始已满 1 秒就先按旧等级结束这个点，不满 1 秒的并进下一个点
        public static func onChange(old: Int?, new: Int, sincePointStart: Double) -> (record: Bool, endPoint: Bool) {
            guard new != old else { return (false, false) }
            return (old != nil, sincePointStart >= 1)
        }
    }

    /// 热压力等级（libkern/OSThermalNotification.h 的 macOS 取值）
    public static let levels = ["Nominal", "Moderate", "Heavy", "Trapping", "Sleeping"]

    public struct Cluster: Sendable, Equatable {
        /// 簇里有核在跑时的平均频率、用到的最高档（GHz），有核在跑的时间比例
        public var ghz: Double?, cap: Double?, busy: Double?
    }

    /// 一个簇在各调频档位上的停留时间 -> 平均频率、最高档、忙碌比例。
    /// states 第一项是 IDLE（GPU 是 OFF），后面从低到高，和档位表一一对应；档位数对不上时只给忙碌比例。
    /// 几乎没在跑（< 2%）时平均频率只是噪声，留空；“用到的最高档”要占运行时间 2% 以上才算
    public static func cluster(_ states: [(String, Double)], tableMHz: [Double]?) -> Cluster {
        guard let idle = states.first?.1 else { return Cluster() }
        let res = states.dropFirst().map(\.1)
        let active = res.reduce(0, +), total = idle + active
        guard total > 0 else { return Cluster() }
        let busy = active / total
        guard let t = tableMHz, t.count == res.count, busy >= 0.02 else { return Cluster(ghz: nil, cap: nil, busy: busy) }
        let mean = zip(res, t).reduce(0) { $0 + $1.0 * $1.1 } / active / 1000
        let cap = zip(res, t).filter { $0.0 >= 0.02 * active }.map(\.1).max().map { $0 / 1000 }
        return Cluster(ghz: mean, cap: cap, busy: busy)
    }

    /// GPU：GPUPH 的档位比表多时，多出来的几档从来没停留过就截掉。
    /// 使用率 = 忙碌比例 × 平均频率 ÷ 最高频率（相当于满频跑了多少时间）
    public static func gpu(_ states: [(String, Double)], tableMHz: [Double]?) -> (ghz: Double?, busy: Double?, use: Double?) {
        guard let t = tableMHz, !t.isEmpty else {
            let c = cluster(states, tableMHz: nil)
            return (nil, c.busy, nil)
        }
        var s = states
        if s.count > 1 + t.count, s[(1 + t.count)...].allSatisfy({ $0.1 == 0 }) { s = Array(s.prefix(1 + t.count)) }
        let c = cluster(s, tableMHz: t)
        guard let busy = c.busy else { return (nil, nil, nil) }
        return (c.ghz, busy, busy * (c.ghz ?? t[0] / 1000) / (t.last! / 1000))
    }

    /// 平均同时有几个核在跑：各核不空闲的时间比例之和。通道名是簇名加核序号（PCPU0、ECPU5…）
    public static func cores(_ residency: [String: [(String, Double)]], cluster prefix: String) -> Double? {
        let chans = residency.filter { $0.key.hasPrefix(prefix) && Int($0.key.dropFirst(prefix.count)) != nil }
        guard !chans.isEmpty else { return nil }
        return chans.values.reduce(0) { acc, st in
            let total = st.reduce(0) { $0 + $1.1 }
            return acc + (1 - (st.first?.1 ?? 0) / max(1, total))
        }
    }

    /// 温度分组：每组读得到的键和值（1–150 ℃ 之外丢弃）。M1 上同一颗传感器会出 *a/*b/*z 几个键，
    /// 配置写了 preferSuffix 时，同组里 *a 和 *z 成对出现就只取 *a
    public static func pick(_ group: ChipProfile.TempGroup, smc: [String: Double], hid: () -> Double?) -> [String: Double] {
        var matched = smc.keys.filter { group.matches($0) }
        if let suf = group.preferSuffix, !matched.isEmpty {
            let pre = { (s: String) -> Set<String> in Set(matched.filter { $0.count == 4 && $0.hasSuffix(s) }.map { String($0.prefix(3)) }) }
            if !pre(suf).isDisjoint(with: pre("z")) { matched = matched.filter { $0.count == 4 && $0.hasSuffix(suf) } }
        }
        var vals = Dictionary(uniqueKeysWithValues: matched.compactMap { k in smc[k].flatMap { 1 < $0 && $0 < 150 ? (k, $0) : nil } })
        if vals.isEmpty, let p = group.hidProduct, !p.isEmpty, let v = hid() { vals = ["HID": v] }
        if vals.isEmpty, let fb = group.fallbackKeys {
            vals = Dictionary(uniqueKeysWithValues: fb.compactMap { k in smc[k].flatMap { 1 < $0 && $0 < 150 ? (k, $0) : nil } })
        }
        return vals
    }
}

/// 调频档位表：IORegistry 里 pmgr 节点的 voltage-states*-sram（CPU 两簇）和 voltage-states*（GPU），每 8 字节一档（频率 + 电压）。
/// 哪张表属于哪个簇没有文档：最大值小的是 E 簇。CPU 表的单位按数量级认（M5 是 kHz，M1 是 Hz）；GPU 的表单位 Hz、第一档是 0（关）
public struct DVFS: Sendable {
    public var eMHz: [Double]?, pMHz: [Double]?, gpuMHz: [Double]?

    public static let current = DVFS.read()

    static func read() -> DVFS {
        var cpu: [[Double]] = [], gpu: [Double]?
        var it: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIODeviceTreePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return DVFS() }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(e, &name)
            guard String(cString: name) == "pmgr" else { continue }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(e, &props, nil, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any] else { continue }
            for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                guard k.hasPrefix("voltage-states"), let data = v as? Data else { continue }
                let vals = stride(from: 0, to: data.count - 7, by: 8).map { i in data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt32.self) } }
                guard let mx = vals.max() else { continue }
                if k.hasSuffix("-sram") {
                    guard let mn = vals.min(), mn > 0 else { continue }
                    if 500_000 < mx && mx < 8_000_000 { cpu.append(Array(Set(vals.map { Double($0) / 1000 })).sorted()) }
                    else if 5e8 < Double(mx) && Double(mx) < 8e9 { cpu.append(Array(Set(vals.map { Double($0) / 1e6 })).sorted()) }
                } else if gpu == nil, vals.count > 3, vals[0] == 0, let mn = vals.dropFirst().min(), Double(mn) > 2e8, Double(mx) < 5e9,
                          Int(k.dropFirst("voltage-states".count)) != nil {
                    gpu = vals.dropFirst().map { Double($0) / 1e6 }
                }
            }
        }
        cpu.sort { ($0.last ?? 0) < ($1.last ?? 0) }
        return DVFS(eMHz: cpu.count >= 2 ? cpu.first : nil, pMHz: cpu.count >= 2 ? cpu.last : nil, gpuMHz: gpu)
    }
}

extension Thermal {
    /// 一个 5 秒点（或 30 秒一行）里判断降频要用的几样
    public struct ClampSample: Sendable {
        /// 这一段结束的时刻、长度，秒
        public var end: Double, dt: Double
        public var pCores: Double?, eCap: Double?, eCores: Double?
        public init(end: Double, dt: Double, pCores: Double?, eCap: Double?, eCores: Double?) {
            self.end = end; self.dt = dt; self.pCores = pCores; self.eCap = eCap; self.eCores = eCores
        }
    }

    public struct ClampState: Sendable, Equatable {
        public var since: Double, eGHz: Double, eCores: Double
    }

    /// 性能是否被钳制：P 簇整簇不用（平均不到 0.05 个核），E 簇有活干（平均至少 1 个核）却一直停在最低档。
    /// 从最新往回找条件连续成立的一段，累计时长要满 minSeconds；中间断开（两段之间空出超过 2 秒）就重新计。
    /// E 核个数按时长加权平均（看板原来按行平均，第 4 步同步改）
    public static func clamp(_ rows: [ClampSample], eFloorGHz: Double, minSeconds: Double = 60) -> ClampState? {
        guard eFloorGHz > 0 else { return nil }
        var run: [ClampSample] = []
        for r in rows.reversed() {
            guard (r.pCores ?? 0) < 0.05, let cap = r.eCap, cap <= eFloorGHz * 1.01, r.dt > 0 else { break }
            if let newer = run.last, newer.end - newer.dt - r.end > 2 { break }
            run.append(r)
        }
        let span = run.reduce(0) { $0 + $1.dt }
        guard span >= minSeconds else { return nil }
        // 只看最近 minSeconds 里的 E 核平均
        var acc = 0.0, w = 0.0
        for r in run {
            let take = min(r.dt, minSeconds - w)
            guard take > 0 else { break }
            acc += (r.eCores ?? 0) * take; w += take
        }
        let e = w > 0 ? acc / w : 0
        guard e >= 1.0 else { return nil }
        return ClampState(since: run.last!.end - run.last!.dt, eGHz: eFloorGHz, eCores: e)
    }
}
