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

    /// 一条说明在当前数值下显示什么；nil = 不显示
    public static func render(_ item: ChipProfile.LiveItem, english: Bool, _ vars: [String: Double]) -> String? {
        let main = english ? (item.textEn ?? item.text) : item.text
        if let s = fill(main, vars) { return s }
        guard let alt = english ? (item.elseTextEn ?? item.elseText) : item.elseText else { return nil }
        return fill(alt, vars)
    }
}
