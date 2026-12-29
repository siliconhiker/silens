import Foundation

/// Overview 页上的文字（和看板 index.html 同样的说法）和顶上那一行结论。纯函数
public enum Overview {
    /// 时长：90 秒以内写秒，90 分钟以内写分钟，再长写小时
    public static func span(_ s: Double) -> LocalizedText {
        s < 90 ? L("\(Int(s.rounded())) 秒", "\(Int(s.rounded())) s")
            : s < 5400 ? L("\(Int((s / 60).rounded())) 分钟", "\(Int((s / 60).rounded())) min")
            : L(String(format: "%.1f 小时", s / 3600), String(format: "%.1f h", s / 3600))
    }

    /// 剩余时间：一小时以上写“x 小时 y 分”
    public static func hoursMinutes(_ minutes: Double) -> LocalizedText {
        // 先把总分钟数取整再拆，免得 119.6 分写成“1 小时 60 分”
        let m = Int(minutes.rounded())
        return m >= 60 ? L("\(m / 60) 小时 \(m % 60) 分", "\(m / 60) h \(m % 60) min") : L("\(m) 分", "\(m) min")
    }

    /// 底数的来源，长句（悬停）
    public static func floorSource(_ src: String) -> LocalizedText {
        switch src {
        case "log": L("按最近 7 天日志里真正空闲的分钟实测", "measured from truly idle minutes in the last 7 days of logs")
        case "recent": L("按近期空闲样本实测（累计够更多日志后自动平滑更新）", "measured from recent idle samples (smooths out automatically as more log builds up)")
        case "mixed": L("部分电源轨用近期空闲实测，其余空闲样本不足、暂用芯片标定初始值",
                        "some rails measured from recent idle samples; the rest lack idle samples and use the chip's calibrated starting value for now")
        case "default": L("空闲样本不足，暂用芯片标定的空闲初始值（累计到足够空闲后自动动态更新）",
                          "not enough idle samples yet, so the chip's calibrated idle starting value is used (updates automatically once there's enough idle time)")
        case "zero": L("暂无空闲样本且未配置芯片默认底数，暂按 0 算", "no idle samples yet and no default baseline for this chip, so 0 for now")
        default: L("还没算出来", "not computed yet")
        }
    }

    /// 底数的来源，短句（功率拆解标题旁边）；nil 表示不用写
    public static func floorSourceShort(_ src: String) -> LocalizedText? {
        switch src {
        case "log": L("底数：7 天空闲实测", "Baseline: measured idle, 7 days")
        case "recent": L("底数：近期空闲实测", "Baseline: measured recent idle")
        case "mixed": L("底数：部分用标定初始值（空闲样本不足）", "Baseline: partly calibrated starting values (few idle samples)")
        case "default": L("底数：用标定初始值（尚无足够空闲样本）", "Baseline: calibrated starting values (not enough idle samples yet)")
        case "zero": L("底数：暂无空闲样本，暂按 0 估算（空闲约 2 分钟后自动校准）", "Baseline: no idle samples yet, using 0 (self-calibrates after about 2 idle minutes)")
        default: nil
        }
    }

    /// 内存压力：1 正常 / 2 警告 / 4 危急
    public static func pressure(_ level: Int) -> LocalizedText {
        switch level {
        case 1: L("内存压力正常", "Memory: normal")
        case 2: L("内存压力警告", "Memory: warning")
        case 4: L("内存压力危急", "Memory: critical")
        default: L("内存压力未知", "Memory: unknown")
        }
    }

    /// 压力警告、危急时标题下面的一句原因；正常或读不到等级时为 nil。
    /// 等级是内核给的，这里只说同一周期里读得到的现象，按要紧程度选一条：正在往硬盘换出 > 反复压缩解压 > 压缩器占用。
    /// 1 MB/s（滤掉零星换页）和 5%（压缩器占用值得一提）都是显示门槛，不是内核判定压力的门槛
    public static func pressureReason(_ level: Int, memory m: SystemStats.Memory?, compressMBs: Double, decompressMBs: Double,
                                      swapOutMBs: Double) -> LocalizedText? {
        guard level == 2 || level == 4 else { return nil }
        let tight = level == 4 ? L("内存严重吃紧", "Memory is critically tight") : L("内存吃紧", "Memory is tight")
        if swapOutMBs >= 1 {
            return L(tight.zh + String(format: "，系统正在把一部分数据挪到硬盘（%.1f MB/s），App 可能变慢。", swapOutMBs),
                     tight.en + String(format: ": macOS is moving some data to disk (%.1f MB/s). Apps may slow down.", swapOutMBs))
        }
        // 压缩器占得少时（比如内存主要被内核锁定）不提它的大小。按比例算，8 GB 和 128 GB 的机器都适用
        let held = m.flatMap { $0.compressed >= 0.05 * ($0.used + $0.available) && $0.compressed > 0 ? $0.compressed : nil }
        if compressMBs >= 1, decompressMBs >= 1 {
            return L(tight.zh + "，系统在反复压缩、解压数据来腾地方" + (held.map { String(format: "，压缩后的数据占了 %.1f GB", $0) } ?? "") + "。",
                     tight.en + ": macOS keeps compressing and decompressing data to make room"
                         + (held.map { String(format: ", and compressed data takes up %.1f GB", $0) } ?? "") + ".")
        }
        if let held {
            return L(tight.zh + String(format: "，系统把一部分数据压缩起来省地方，压缩后仍占 %.1f GB。", held),
                     tight.en + String(format: ". macOS has compressed some data to save room, and it still takes up %.1f GB.", held))
        }
        return level == 4 ? L("系统报告内存严重吃紧。", "macOS reports that memory is critically tight.")
            : L("系统报告内存吃紧。", "macOS reports that memory is tight.")
    }

    /// 顶上一行结论要用的事实
    public struct Facts: Sendable {
        /// 整机最近 30 秒的平均功率，W
        public var totalW: Double
        /// 分到功率最多的应用组和它的瓦数（CPU + GPU + ANE）
        public var top: (name: String, watts: Double)?
        /// 热压力等级（Thermal.levels 的下标），读不到为 nil
        public var level: Int?
        /// 系统层面的限速（P 簇整簇不用、E 簇停在最低档），见 Thermal.clamp
        public var clamped: Bool
        /// 0 用电池 / 1 接电源不充 / 2 正在充电
        public var src: Int
        /// 用电池时按最近 15 分钟功率还能用多少分钟
        public var batteryMinutes: Double?
        public init(totalW: Double, top: (name: String, watts: Double)?, level: Int?, clamped: Bool, src: Int, batteryMinutes: Double?) {
            self.totalW = totalW; self.top = top; self.level = level; self.clamped = clamped; self.src = src; self.batteryMinutes = batteryMinutes
        }
    }

    /// Overview 顶上一行结论：给普通用户看的一句话，先说最要紧的。
    public static func headline(_ f: Facts) -> LocalizedText {
        // 最要紧的放最前：系统限速 > 发热降频 > 平常（功率、谁在用、还能用多久）
        if f.clamped {
            return L("Mac 正在被系统限速：P 核没在用，E 核停在最低频率，所有 App 都会变慢。常见原因是低电量模式或电池供电不足。",
                     "macOS is holding the Mac back: the P cores are off and the E cores are stuck at their lowest clock, so every app runs slower. Common causes are Low Power Mode or a battery that can't deliver enough power.")
        }
        var zh = String(format: "整机 %.1f W", f.totalW), en = String(format: "Using %.1f W", f.totalW)
        if let t = f.top, t.watts >= 0.3, t.watts >= 0.15 * f.totalW {
            zh += String(format: "，最耗电的是 %@（%.1f W）", t.name, t.watts)
            en += String(format: ", mostly %@ (%.1f W)", t.name, t.watts)
        } else {
            zh += "，没有哪个 App 特别耗电"; en += ", no app stands out"
        }
        if let l = f.level, l >= 1 {
            let name = Thermal.levels[min(l, Thermal.levels.count - 1)]
            zh += "。发热已到 \(name)，系统开始降频"; en += ". Heat is at \(name), so macOS has started slowing things down"
        }
        switch f.src {
        case 2: zh += "。正在充电"; en += ". Charging"
        case 1: zh += "。接着电源"; en += ". On power"
        default:
            if let m = f.batteryMinutes {
                let h = hoursMinutes(m)
                zh += "。照这样电池还能用约 \(h.zh)"; en += ". At this rate the battery lasts about \(h.en)"
            }
        }
        return L(zh + "。", en + ".")
    }
}
