import Foundation

/// 芯片配置里 liveNotes 的小语法：只有 `{变量}` 和 `{变量|小数位}`，纯文本，没有标签和条件。
/// 变量只认 `variables` 这张表；一条里只要有一个变量当前没有值，这一条就不显示（有 elseText 时换成它）。
public enum LiveText {
    /// 能用的变量。加新变量时先加到这里，单测会检查配置里没有表外的名字
    public static let variables: Set<String> = [
        "m_cpu", "m_gpu", "m_ane", "m_dram", "m_pkg", "cpu_sum", "gpu_model",
        "rest", "rest_base", "rest_load", "bright_delta", "span", "base",
        "io", "net", "n_other_rails", "soc", "soc_x025", "soc_x040", "ssd",
        "pmp_sum", "pmp_soc", "pmp_disp", "pmp_gsram", "pmp_media",
    ]

    private static let token = try! Regex(#"\{([a-z_0-9]+)(?:\|([0-9]))?\}"#)

    /// 文本里用到的变量名
    public static func names(in text: String) -> [String] {
        text.matches(of: token).compactMap { $0.output[1].substring.map(String.init) }
    }

    /// 填变量。有变量没有值时返回 nil
    public static func fill(_ text: String, _ vars: [String: Double]) -> String? {
        var ok = true
        let out = text.replacing(token) { m -> String in
            let name = m.output[1].substring.map(String.init) ?? ""
            guard let x = vars[name], x.isFinite else { ok = false; return "" }
            let digits = m.output[2].substring.flatMap { Int($0) } ?? 0
            return String(format: "%.\(digits)f", x)
        }
        return ok ? out : nil
    }

    /// 变量的当前值：最近几个点（一般取 30 秒）按时长加权平均，和看板 pwSummary 里的 vals 同口径。
    /// 读不到的量不放进表（用到它的那条说明就整条不显示），不当成 0
    public static func vars(recent ps: [PointRow], blockIDs: [String], screen: ScreenModel?, restBase: Double?) -> [String: Double] {
        let w = ps.reduce(0) { $0 + $1.dt }
        guard w > 0, let last = ps.last else { return [:] }
        func mean(_ f: (PointRow) -> Double?) -> Double? {
            var s = 0.0, t = 0.0
            for p in ps { if let x = f(p) { s += x * p.dt; t += p.dt } }
            return t > 0 ? s / t : nil
        }
        func block(_ id: String) -> Double? { blockIDs.firstIndex(of: id).flatMap { i in mean { $0.blocks.indices.contains(i) ? $0.blocks[i] : nil } } }
        var v: [String: Double] = [:]
        let rest = mean { $0.rest } ?? 0
        v["rest"] = rest
        if let rb = restBase { v["rest_base"] = rb; v["rest_load"] = max(0, rest - rb) }
        let soc = ["cpu_p", "cpu_e", "sram", "gpu", "dram", "ssd"].compactMap(block).reduce(0, +) + (mean { $0.railsOther } ?? 0)
        v["soc"] = soc; v["soc_x025"] = soc * 0.25; v["soc_x040"] = soc * 0.40
        v["cpu_sum"] = ["cpu_p", "cpu_e", "sram"].compactMap(block).reduce(0, +)
        if let x = block("ssd") { v["ssd"] = x }
        let mb = 1_048_576.0
        if let r = mean({ $0.diskRead }), let wr = mean({ $0.diskWrite }) { v["io"] = (r + wr) / mb }
        if let r = mean({ $0.netRx }), let t = mean({ $0.netTx }) { v["net"] = (r + t) / mb }
        // 片上能耗模型（CLPC），只作对照
        for (k, name) in [("m_cpu", "cpu"), ("m_ane", "ane"), ("m_pkg", "pkg"), ("gpu_model", "gpu")] { if let x = mean({ $0.clpc?[name] }) { v[k] = x } }
        if ps.contains(where: { $0.clpc?["dram"] != nil }) { v["m_dram"] = (mean { $0.clpc?["dram"] } ?? 0) + (mean { $0.clpc?["dcs"] } ?? 0) }
        // 片上各域（PMP），通道名按 M1 上看到的写，和看板 power.py 一致
        if ps.contains(where: { !($0.pmp ?? [:]).isEmpty }) {
            func pm(_ ks: [String]) -> Double { ks.compactMap { k in mean { $0.pmp?[k] } }.reduce(0, +) }
            let a = pm(["SOC_REST", "SOC_AON"]), b = pm(["DISP", "DISPX"]), c = pm(["GPU SRAM"]), d = pm(["AVE", "VDEC", "ISP", "MSR"])
            v["pmp_soc"] = a; v["pmp_disp"] = b; v["pmp_gsram"] = c; v["pmp_media"] = d; v["pmp_sum"] = a + b + c + d
        }
        // 屏幕：最暗时的“其他”、当前亮度下的预期、最亮比最暗多多少
        if let sm = screen {
            let base = sm.calibration?.points.first?[1] ?? sm.value(brightness: 0)
            let top = sm.calibration?.points.last?[1] ?? sm.value(brightness: 1)
            if let base {
                v["base"] = base
                if let top { v["span"] = top - base }
                if let b = last.bright, let exp = sm.value(brightness: b) { v["bright_delta"] = exp - base }
            }
        }
        return v
    }

    /// 一条说明在当前数值下显示什么；nil = 不显示
    public static func render(_ item: ChipProfile.LiveItem, english: Bool, _ vars: [String: Double]) -> String? {
        let main = english ? (item.textEn ?? item.text) : item.text
        if let s = fill(main, vars) { return s }
        guard let alt = english ? (item.elseTextEn ?? item.elseText) : item.elseText else { return nil }
        return fill(alt, vars)
    }
}
