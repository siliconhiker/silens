import Foundation

/// 各路电源轨的空闲底数（方案 §2.2，和看板 apppower._floors 同一个算法）。
/// 逐路降级，绝不拿忙的样本当底数：
/// - log：最近 7 天分钟表里这一路“确实空闲”的分钟累计 ≥ 10 分钟，取按时长加权的第 25 百分位
/// - recent：最近 6 小时的点里这一路空闲的点累计 ≥ 2 分钟，取第 20 百分位
/// - default / zero：都不够时用芯片配置的 floorDefaults，没有配置就是 0
/// 纯函数。
public enum Floors {
    public enum Key: String, CaseIterable, Sendable { case cpuP = "cpu_p", cpuE = "cpu_e", sram, gpu, rest, dram, railsOther = "rails_other" }
    public enum Source: String, Sendable { case log, recent, `default`, zero, mixed }

    /// 一个样本：一分钟（log）或一个点（recent）
    public struct Sample: Sendable {
        /// 覆盖了多少秒（按它加权）
        public var seconds: Double
        public var values: [Key: Double]
        /// 平均同时在跑的 P、E 核数，GPU 折算使用率
        public var pCores: Double?, eCores: Double?, gpuUse: Double?
        /// 屏幕点亮（内置屏或外接屏有一个没睡）
        public var screenOn: Bool
        public init(seconds: Double, values: [Key: Double], pCores: Double?, eCores: Double?, gpuUse: Double?, screenOn: Bool) {
            self.seconds = seconds; self.values = values; self.pCores = pCores; self.eCores = eCores; self.gpuUse = gpuUse; self.screenOn = screenOn
        }
    }

    public struct Result: Sendable {
        public var value: [Key: Double]
        public var source: [Key: Source]
        /// 整体：全 log 为 log；只有 log 和 recent 为 recent；实测和默认都有为 mixed；全默认为 default / zero
        public var overall: Source
    }

    /// 这个样本对某一路算不算“真正空闲”
    public static func isIdle(_ k: Key, _ s: Sample) -> Bool {
        let p = s.pCores, e = s.eCores, g = s.gpuUse
        switch k {
        case .cpuP: return p.map { $0 < 0.20 } ?? false
        case .cpuE: return e.map { $0 < 0.80 } ?? false
        case .sram: return (p.map { $0 < 0.20 } ?? false) && (e.map { $0 < 0.80 } ?? false)
        case .gpu: return g.map { $0 < 0.12 } ?? false
        case .railsOther:
            guard let p, let e, let g else { return false }
            return p < 0.25 && e < 0.90 && g < 0.12
        case .rest, .dram:
            guard s.screenOn, let p, let e, let g else { return false }
            return p < 0.25 && e < 0.90 && g < 0.12
        }
    }

    /// 按时长加权的分位数：从小到大累加秒数，第一个累计到总时长 q 的值
    public static func weightedQuantile(_ xs: [(value: Double, weight: Double)], _ q: Double) -> Double? {
        let v = xs.filter { $0.weight > 0 && $0.value.isFinite }.sorted { $0.value < $1.value }
        let total = v.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var acc = 0.0
        for x in v {
            acc += x.weight
            if acc >= q * total { return x.value }
        }
        return v.last?.value
    }

    public static func compute(keys: [Key], log: [Sample], recent: [Sample], defaults: [String: Double]?) -> Result {
        let src: Source = defaults?.isEmpty == false ? .default : .zero
        var value: [Key: Double] = [:], source: [Key: Source] = [:]
        for k in keys {
            value[k] = defaults?[k.rawValue] ?? 0; source[k] = src
            let fromLog = log.compactMap { s in s.values[k].flatMap { isIdle(k, s) ? ($0, min(s.seconds, 60)) : nil } }
            if fromLog.reduce(0, { $0 + $1.1 }) >= 600, let v = weightedQuantile(fromLog.map { ($0.0, $0.1) }, 0.25) {
                value[k] = v; source[k] = .log; continue
            }
            let fromRecent = recent.compactMap { s in s.values[k].flatMap { isIdle(k, s) ? ($0, s.seconds) : nil } }
            if fromRecent.reduce(0, { $0 + $1.1 }) >= 120, let v = weightedQuantile(fromRecent.map { ($0.0, $0.1) }, 0.20) {
                value[k] = v; source[k] = .recent
            }
        }
        let used = Set(source.values)
        let overall: Source
        if used == [.log] { overall = .log }
        else if used.isSubset(of: [.log, .recent]) && !used.isEmpty { overall = .recent }
        else if !used.isDisjoint(with: [.log, .recent]) { overall = .mixed }
        else { overall = src }
        return Result(value: value, source: source, overall: overall)
    }
}
