import Foundation

/// 从历史里自学“亮度 → ‘其他’的功率”曲线，给没有屏幕标定的机型用。纯数据结构，存在 SQLite 里。
///
/// - 只收平时节奏的 30 秒周期，并且要用电池、没接外接屏、没有 USB 设备取电（调用方过滤）。
/// - 分桶：熄屏一桶，亮度 0% 一桶，其余每 5% 一桶。
/// - 攒够：一个桶累计满 30 分钟、并且样本来自至少 2 个不同的小时（熄屏桶放宽到 10 分钟）。
/// - 取值：第 25 百分位。键盘背光、扬声器、下载时的无线都只会让“其他”变大，取偏低的分位能挡住它们。
/// - 插值：只在相邻两个攒够的桶之间插值，中间隔着空桶不插；桶之外不外推。曲线强制随亮度不下降。
public struct ScreenCurve: Codable, Sendable, Equatable {
    public static let offBucket = -1
    public static let binWidth = 0.1           // 直方图一格 0.1 W
    public static let bins = 120               // 0–12 W

    public struct Bucket: Codable, Sendable, Equatable {
        public var seconds = 0.0
        public var brightSeconds = 0.0         // 亮度 × 秒，用来求平均亮度
        public var hours: Set<Int> = []        // 样本来自哪些小时（只留最近几个，够判断“至少 2 个”）
        public var hist = [Double](repeating: 0, count: ScreenCurve.bins)

        public var meanBrightness: Double { seconds > 0 ? brightSeconds / seconds : 0 }

        public func percentile(_ q: Double) -> Double {
            let total = hist.reduce(0, +)
            guard total > 0 else { return 0 }
            var acc = 0.0
            for (i, v) in hist.enumerated() {
                acc += v
                if acc >= q * total { return (Double(i) + 0.5) * ScreenCurve.binWidth }
            }
            return Double(hist.count) * ScreenCurve.binWidth
        }
    }

    public var buckets: [Int: Bucket] = [:]
    public init() {}

    /// 亮度 → 桶号。熄屏用 offBucket
    public static func bucket(brightness b: Double?) -> Int {
        guard let b else { return offBucket }
        if b <= 0.005 { return 0 }
        return 1 + min(19, Int((b - 0.005) / 0.05))     // 1…20：(0,5%]、(5,10%]…
    }

    public mutating func add(brightness: Double?, otherWatts: Double, seconds: Double, hour: Int) {
        let k = Self.bucket(brightness: brightness)
        var b = buckets[k] ?? Bucket()
        b.seconds += seconds
        b.brightSeconds += (brightness ?? 0) * seconds
        b.hours.insert(hour)
        if b.hours.count > 4 { b.hours.remove(b.hours.min()!) }
        let i = max(0, min(Self.bins - 1, Int(otherWatts / Self.binWidth)))
        b.hist[i] += seconds
        buckets[k] = b
    }

    public func ready(_ k: Int) -> Bool {
        guard let b = buckets[k] else { return false }
        return k == Self.offBucket ? b.seconds >= 600 : (b.seconds >= 1800 && b.hours.count >= 2)
    }

    /// 熄屏时“其他”的功率
    public var screenOff: Double? { ready(Self.offBucket) ? buckets[Self.offBucket]!.percentile(0.25) : nil }

    /// 亮度 b 处“其他”的功率。b 所在的桶没攒够时返回 nil
    public func value(brightness b: Double) -> Double? {
        let k = Self.bucket(brightness: b)
        guard ready(k), let own = buckets[k] else { return nil }
        let pts = monotonePoints()
        guard let i = pts.firstIndex(where: { $0.k == k }) else { return own.percentile(0.25) }
        let p = pts[i]
        // 和紧邻的已攒够的桶之间插值；邻桶不是紧挨着的（中间有空桶）就不插
        if b < p.x, i > 0, pts[i - 1].k == k - 1 { return lerp(pts[i - 1], p, b) }
        if b > p.x, i + 1 < pts.count, pts[i + 1].k == k + 1 { return lerp(p, pts[i + 1], b) }
        return p.y
    }

    private struct Pt { var k: Int; var x: Double; var y: Double }

    /// 攒够的亮度桶（不含熄屏），按亮度排序，y 强制不下降
    private func monotonePoints() -> [Pt] {
        var pts = buckets.keys.filter { $0 >= 0 && ready($0) }.sorted().map { Pt(k: $0, x: buckets[$0]!.meanBrightness, y: buckets[$0]!.percentile(0.25)) }
        for i in pts.indices.dropFirst() where pts[i].y < pts[i - 1].y { pts[i].y = pts[i - 1].y }
        return pts
    }

    private func lerp(_ a: Pt, _ b: Pt, _ x: Double) -> Double {
        guard b.x > a.x else { return a.y }
        return a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
    }
}

/// 屏幕曲线的统一入口：芯片配置里有这个机型的标定就用标定，没有就用自学的
public struct ScreenModel: Sendable {
    public var calibration: ChipProfile.ScreenCalibration?
    public var learned: ScreenCurve

    public init(calibration: ChipProfile.ScreenCalibration?, learned: ScreenCurve) {
        self.calibration = calibration; self.learned = learned
    }

    public func value(brightness b: Double) -> Double? { calibration?.expected(brightness: b) ?? learned.value(brightness: b) }
    public var screenOff: Double? { calibration?.screenOffWatts ?? learned.screenOff }
}

/// 各路电源轨的空闲底数：过去 24 小时里“这一路空闲”的周期的加权中位数，空闲周期累计不足 15 分钟时用芯片配置的初值
public struct Baselines: Codable, Sendable {
    public struct Sample: Codable, Sendable { public var t: Double; public var w: Double; public var dt: Double }
    public var samples: [String: [Sample]] = [:]           // block id → 样本
    public init() {}

    public mutating func add(block: String, watts: Double, dt: Double, at t: Double) {
        var s = samples[block] ?? []
        s.append(Sample(t: t, w: watts, dt: dt))
        s.removeAll { $0.t < t - 86_400 }
        if s.count > 4000 { s.removeFirst(s.count - 4000) }
        samples[block] = s
    }

    public func value(block: String, fallback: Double?) -> Double? {
        guard let s = samples[block], s.reduce(0, { $0 + $1.dt }) >= 900 else { return fallback }
        let sorted = s.sorted { $0.w < $1.w }
        let half = sorted.reduce(0) { $0 + $1.dt } / 2
        var acc = 0.0
        for x in sorted { acc += x.dt; if acc >= half { return x.w } }
        return sorted.last?.w
    }
}
