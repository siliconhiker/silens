import Foundation

/// 一条“值得处理的耗电”
public struct Finding: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable { case app, brightness, idleScreen, usb, otherHigh, glass, sleep }
    public var id: String
    public var kind: Kind
    /// 是什么、多少
    public var title: LocalizedText
    /// 怎么办
    public var advice: LocalizedText
    /// 补充说明（原因标签、口径）
    public var note: LocalizedText?
    /// 过去 24 小时用电池时的能量，Wh（睡眠那条是 7 天）
    public var wh: Double
    /// 相当于少用了多少分钟（按过去 7 天用电池时的平均整机功率换算）；算不出来时为 nil
    public var minutes: Double?
    /// 可以“忽略”的对象（App 的主键，或规则名）
    public var ignoreKey: String
    /// 最近 3 天每天都满足条件
    public var persistent: Bool
}

/// 隐形耗电判定的输入。全部来自小时汇总表（Store.findingInputs），不依赖原始数据
public struct FindingInputs: Sendable {
    public struct App: Sendable {
        public var key: String
        public var name: String
        public var viaResponsibility: Bool
        /// 过去 24 小时用电池、“后台”和“无人值守”两种状态下的能量和有功耗的秒数（只算按电源轨分摊的）
        public var bgWh: Double
        public var bgActiveS: Double
        public var cpuWh: Double
        public var gpuWh: Double
        /// 后台和无人值守状态下的空闲唤醒次数和对应的秒数
        public var wakeN: Double
        public var wakeS: Double
        /// 最近 3 天每天的（能量，秒数），最旧在前
        public var days: [(wh: Double, s: Double)]
        /// 能量最高的可执行文件
        public var topExe: String?
        public init(key: String, name: String, viaResponsibility: Bool, bgWh: Double, bgActiveS: Double, cpuWh: Double, gpuWh: Double,
                    wakeN: Double, wakeS: Double, days: [(wh: Double, s: Double)], topExe: String?) {
            self.key = key; self.name = name; self.viaResponsibility = viaResponsibility; self.bgWh = bgWh; self.bgActiveS = bgActiveS
            self.cpuWh = cpuWh; self.gpuWh = gpuWh; self.wakeN = wakeN; self.wakeS = wakeS; self.days = days; self.topExe = topExe
        }
    }
    public var apps: [App] = []
    // 过去 24 小时用电池时的各项累计
    public var batteryS24h = 0.0
    public var screenS = 0.0, brightS = 0.0, save50Wh = 0.0
    public var otherExS = 0.0, otherExWh = 0.0
    public var idleScreenS = 0.0, idleScreenWh = 0.0
    public var glassS = 0.0, glassWh = 0.0
    public var usbWh = 0.0
    /// 过去 7 天全程用电池、不短于 15 分钟的睡眠：总时长（小时）、总耗电（Wh）、短暂唤醒次数
    public var sleepHours = 0.0, sleepWh = 0.0, darkWakes = 0
    /// 过去 7 天用电池时的整机能量和开机秒数
    public var batteryWh7d = 0.0, batteryS7d = 0.0
    /// 电池满充能量，Wh
    public var fullWh: Double?
    public var ignores: Set<String> = []
    public var glassSavingRatio: Double?
    public var conversionLossRatio = 0.0
    /// 本机曲线在亮度 0% 的值（“亮度调到最低屏幕仍要多少瓦”），没有就不写数
    public var screenAtZero: Double?
    public var hasScreenCurve = false
    public var basicMode = false
    public init() {}

    /// 过去 7 天用电池时的平均整机功率；不足 1 小时返回 nil
    public var avgBatteryWatts: Double? { batteryS7d >= 3600 ? batteryWh7d * 3600 / batteryS7d : nil }
}

public enum Findings {
    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "co.zeit.hyper", "org.alacritty"]

    /// 按方案的规则得出“值得处理的耗电”，按能量从大到小。纯函数
    public static func evaluate(_ x: FindingInputs) -> [Finding] {
        var out: [Finding] = []
        let avgW = x.avgBatteryWatts
        func minutes(_ wh: Double, app: Bool) -> Double? {
            guard let avgW, avgW > 0 else { return nil }
            return wh * (app ? 1 + x.conversionLossRatio : 1) / avgW * 60
        }
        func fmt(_ wh: Double) -> String { String(format: "%.1f Wh", wh) }
        func h1(_ s: Double) -> String { String(format: "%.1f", s / 3600) }

        if !x.basicMode {
            // App：后台和无人值守状态下 24 小时 ≥ 0.5 Wh，并且有功耗的时间 ≥ 30 分钟
            for a in x.apps where a.bgWh >= 0.5 && a.bgActiveS >= 1800 && !x.ignores.contains(a.key) && !AppKey(a.key).isSystem {
                let persistent = a.days.count >= 3 && a.days.allSatisfy { $0.wh >= 0.5 && $0.s >= 1800 }
                let gpuShare = a.cpuWh + a.gpuWh > 0 ? a.gpuWh / (a.cpuWh + a.gpuWh) : 0
                var title = L("\(a.name) 过去 24 小时有 \(h1(a.bgActiveS)) 小时在后台耗电，共 \(fmt(a.bgWh))",
                              "\(a.name) used power in the background for \(h1(a.bgActiveS)) h in the last 24 hours, \(fmt(a.bgWh)) in total")
                if gpuShare >= 0.5 { title = title + L("，大部分在 GPU 上", ", mostly on the GPU") }
                let advice: LocalizedText
                if terminals.contains(a.key) {
                    advice = L("是终端里跑的命令\(a.topExe.map { "（主要是 \($0)）" } ?? "")在耗电。去终端里看一下它是不是还该在跑。",
                               "A command running in the terminal\(a.topExe.map { " (mainly \($0))" } ?? "") is using the power. Check in the terminal whether it should still be running.")
                } else if a.viaResponsibility {
                    advice = L("耗电的是它的辅助进程\(a.topExe.map { "（\($0)）" } ?? "")。退出并重新打开 \(a.name) 通常能让它停下来。",
                               "The power goes to one of its helper processes\(a.topExe.map { " (\($0))" } ?? ""). Quitting and reopening \(a.name) usually stops it.")
                } else if !AppKey(a.key).isBundle {
                    advice = L("这是一个不属于任何 App 的程序（\(a.name)）。如果不认识它，可以查一下它是什么。",
                               "This is a program that doesn't belong to any app (\(a.name)). If you don't recognize it, look up what it is.")
                } else {
                    advice = L("不用的时候退出 \(a.name)，或者检查它的后台设置（自动同步、后台刷新）。",
                               "Quit \(a.name) when you're not using it, or check its background settings (auto-sync, background refresh).")
                }
                var note: LocalizedText?
                if a.wakeS > 0, a.wakeN / a.wakeS > 5 {
                    note = L(String(format: "它在后台平均每秒唤醒处理器 %.0f 次，频繁唤醒会让芯片难以进入低功耗状态。", a.wakeN / a.wakeS),
                             String(format: "In the background it wakes the processor %.0f times a second on average; frequent wakeups keep the chip from reaching low-power states.", a.wakeN / a.wakeS))
                }
                out.append(Finding(id: "app:" + a.key, kind: .app, title: title, advice: advice, note: note, wh: a.bgWh,
                                   minutes: minutes(a.bgWh, app: true), ignoreKey: a.key, persistent: persistent))
            }
            // 界面合成
            if x.glassS >= 1800, x.glassWh >= 0.5, !x.ignores.contains("rule:glass") {
                let save = x.glassSavingRatio.map { x.glassWh * $0 }
                out.append(Finding(id: "glass", kind: .glass,
                                   title: L("界面合成（WindowServer）过去 24 小时在 GPU 上用了 \(fmt(x.glassWh))",
                                            "Window compositing (WindowServer) used \(fmt(x.glassWh)) on the GPU in the last 24 hours"),
                                   advice: L("可以到“系统设置 → 外观”把 Liquid Glass 调得更不透明，或者打开“辅助功能 → 显示 → 减少透明度”。这是可能的原因之一，不一定是唯一原因。",
                                             "You can make Liquid Glass more opaque in System Settings → Appearance, or turn on Accessibility → Display → Reduce transparency. This is one possible cause, not necessarily the only one."),
                                   note: save.map { L("按这颗芯片上的实测，约能省 \(fmt($0))。", "Based on measurements on this chip, that saves about \(fmt($0)).") },
                                   wh: save ?? x.glassWh, minutes: save.flatMap { minutes($0, app: true) }, ignoreKey: "rule:glass", persistent: false))
            }
            // 亮着屏但没人用
            if x.idleScreenS >= 1800, !x.ignores.contains("rule:idleScreen") {
                let wh = x.hasScreenCurve ? x.idleScreenWh : nil
                var advice = L("缩短用电池时的自动熄屏时间（系统设置 → 锁定屏幕）。", "Shorten the display-off time on battery (System Settings → Lock Screen). ")
                if let z = x.screenAtZero {
                    advice = advice + L(String(format: "亮度调到最低屏幕仍要约 %.1f W，熄屏才归零。", z),
                                        String(format: "Even at minimum brightness the screen takes about %.1f W; only turning it off brings that to zero.", z))
                }
                out.append(Finding(id: "idleScreen", kind: .idleScreen,
                                   title: L("过去 24 小时屏幕亮着却没人用的时间有 \(h1(x.idleScreenS)) 小时", "The screen was on with nobody using it for \(h1(x.idleScreenS)) h in the last 24 hours")
                                       + (wh.map { L("，屏幕用了 \(fmt($0))", "; the screen used \(fmt($0))") } ?? L("", "")),
                                   advice: LocalizedText(advice.zh, advice.en.trimmingCharacters(in: .whitespaces)), note: nil, wh: wh ?? 0,
                                   minutes: wh.flatMap { minutes($0, app: false) }, ignoreKey: "rule:idleScreen", persistent: false))
            }
            // 亮度偏高
            if x.screenS >= 1800, x.brightS / x.screenS > 0.7, !x.ignores.contains("rule:brightness") {
                let can = x.save50Wh > 0 ? x.save50Wh : nil
                let pct = x.brightS / x.screenS * 100
                out.append(Finding(id: "brightness", kind: .brightness,
                                   title: L(String(format: "用电池时屏幕平均亮度 %.0f%%", pct), String(format: "Average screen brightness on battery is %.0f%%", pct)),
                                   advice: L("把亮度降到 50% 左右" + (can.map { "，过去 24 小时能省约 \(fmt($0))" } ?? "") + "。",
                                             "Turn brightness down to about 50%" + (can.map { "; that would have saved about \(fmt($0)) in the last 24 hours" } ?? "") + "."),
                                   note: nil, wh: can ?? 0, minutes: can.flatMap { minutes($0, app: false) }, ignoreKey: "rule:brightness", persistent: false))
            }
            // “其他”偏高
            if x.otherExS >= 1800, !x.ignores.contains("rule:otherHigh") {
                out.append(Finding(id: "otherHigh", kind: .otherHigh,
                                   title: L("不走主电源轨的部分比屏幕本身多用了 \(fmt(x.otherExWh))（累计 \(h1(x.otherExS)) 小时）",
                                            "Parts off the main power rail used \(fmt(x.otherExWh)) more than the screen itself (over \(h1(x.otherExS)) h)"),
                                   advice: L("常见原因是键盘背光、外放音量大。可以把键盘背光调暗或设成闲置时自动关闭。",
                                             "Common causes are keyboard backlight and loud speakers. Dim the keyboard backlight or set it to turn off when idle."),
                                   note: nil, wh: x.otherExWh, minutes: minutes(x.otherExWh, app: false), ignoreKey: "rule:otherHigh", persistent: false))
            }
        }
        // USB-C 向外供电（基础模式也有）
        if x.usbWh >= 0.5, !x.ignores.contains("rule:usb") {
            out.append(Finding(id: "usb", kind: .usb,
                               title: L("过去 24 小时用电池时，USB-C 口上的设备取走了 \(fmt(x.usbWh))", "On battery, devices on the USB-C ports drew \(fmt(x.usbWh)) in the last 24 hours"),
                               advice: L("不用时拔掉，或者等接上电源再给它充电。", "Unplug them when not in use, or charge them once you're on AC power."), note: nil, wh: x.usbWh,
                               minutes: minutes(x.usbWh, app: false), ignoreKey: "rule:usb", persistent: false))
        }
        // 合盖后掉电偏快（基础模式也有）
        if x.sleepHours > 0, let full = x.fullWh, full > 0, x.sleepWh / x.sleepHours / full > 0.01, !x.ignores.contains("rule:sleep") {
            var advice = L("睡眠时还在耗电的常见原因是“唤醒以供网络访问”和定时任务。", "Common causes of power use during sleep are \"Wake for network access\" and scheduled tasks.")
            if x.darkWakes > 0 {
                advice = L("这期间机器被短暂唤醒了 \(x.darkWakes) 次。", "The Mac woke briefly \(x.darkWakes) times during this period. ") + advice
                    + L("可以点开看每次的原因。", " You can open the reason for each one.")
            }
            let pct = x.sleepWh / x.sleepHours / full * 100
            out.append(Finding(id: "sleep", kind: .sleep,
                               title: L(String(format: "合盖睡眠时每小时掉电 %.1f%%（过去 7 天，共睡 %.0f 小时）", pct, x.sleepHours),
                                        String(format: "Asleep with the lid closed, the battery drops %.1f%% an hour (last 7 days, %.0f h of sleep)", pct, x.sleepHours)),
                               advice: advice, note: nil, wh: x.sleepWh, minutes: nil, ignoreKey: "rule:sleep", persistent: false))
        }
        return out.sorted { a, b in a.persistent != b.persistent ? a.persistent : a.wh > b.wh }
    }

    /// 诊断空状态下的“已检基线摘要”：让用户看到过去 24 小时 / 7 天实际测到了什么，而不是一句空白“没有发现”。纯函数
    public static func summarize(_ x: FindingInputs) -> FindingSummary {
        let avgBright = (!x.basicMode && x.screenS >= 60) ? (x.brightS / x.screenS * 100) : nil
        let topApp: FindingSummary.TopApp? = x.basicMode ? nil : x.apps
            .filter { !$0.key.isEmpty && !x.ignores.contains($0.key) && !AppKey($0.key).isSystem && $0.bgWh >= 0.01 }
            .max(by: { $0.bgWh < $1.bgWh })
            .map { .init(name: $0.name, wh: $0.bgWh, activeS: $0.bgActiveS) }
        let sleepPct: Double? = (x.sleepHours > 0 && (x.fullWh ?? 0) > 0) ? (x.sleepWh / x.sleepHours / x.fullWh! * 100) : nil
        return FindingSummary(
            batteryS24h: x.batteryS24h,
            avgBrightnessPct: avgBright,
            idleScreenS: x.basicMode ? 0 : x.idleScreenS,
            topApp: topApp,
            sleepHours: x.sleepHours,
            sleepPctPerHour: sleepPct,
            usbWh: x.usbWh,
            basicMode: x.basicMode
        )
    }
}

/// 过去 24 小时（睡眠 7 天）用电池诊断的已检基线摘要
public struct FindingSummary: Sendable, Equatable {
    public struct TopApp: Sendable, Equatable {
        public var name: String
        public var wh: Double
        public var activeS: Double
        public init(name: String, wh: Double, activeS: Double) { self.name = name; self.wh = wh; self.activeS = activeS }
    }
    public var batteryS24h: Double
    public var avgBrightnessPct: Double?
    public var idleScreenS: Double
    public var topApp: TopApp?
    public var sleepHours: Double
    public var sleepPctPerHour: Double?
    public var usbWh: Double
    public var basicMode: Bool
    public init(batteryS24h: Double = 0, avgBrightnessPct: Double? = nil, idleScreenS: Double = 0, topApp: TopApp? = nil,
                sleepHours: Double = 0, sleepPctPerHour: Double? = nil, usbWh: Double = 0, basicMode: Bool = false) {
        self.batteryS24h = batteryS24h; self.avgBrightnessPct = avgBrightnessPct; self.idleScreenS = idleScreenS
        self.topApp = topApp; self.sleepHours = sleepHours; self.sleepPctPerHour = sleepPctPerHour
        self.usbWh = usbWh; self.basicMode = basicMode
    }
}

extension Store {
    /// 从小时汇总表里取隐形判定要的数
    public func findingInputs(now: Double, profile: ChipProfile?, model: String, screen: ScreenModel, fullWh: Double?) -> FindingInputs {
        var x = FindingInputs()
        let h = Int(now / 3600), h24 = h - 24, h7 = h - 24 * 7
        func d(_ v: Any?) -> Double { (v as? Double) ?? (v as? Int64).map(Double.init) ?? 0 }
        x.basicMode = profile == nil
        x.conversionLossRatio = profile?.conversionLossRatio ?? 0
        x.glassSavingRatio = profile?.glassSavingRatio
        x.fullWh = fullWh
        x.ignores = ignores(now: now)
        x.screenAtZero = screen.value(brightness: 0).map { max(0, $0 - (screen.screenOff ?? 0)) }
        x.hasScreenCurve = screen.screenOff != nil && screen.value(brightness: 0) != nil || screen.calibration != nil

        if let r = query("""
            SELECT sum(screen_s), sum(bright_s), sum(save50_wh), sum(other_ex_s), sum(other_ex_wh), sum(idle_screen_s), sum(idle_screen_wh),
            sum(glass_s), sum(glass_wh), sum(up_s) FROM hours WHERE src = 0 AND hour > \(h24)
            """).first {
            (x.screenS, x.brightS, x.save50Wh, x.otherExS, x.otherExWh, x.idleScreenS, x.idleScreenWh, x.glassS, x.glassWh, x.batteryS24h) =
                (d(r[0]), d(r[1]), d(r[2]), d(r[3]), d(r[4]), d(r[5]), d(r[6]), d(r[7]), d(r[8]), d(r[9]))
        }
        x.usbWh = d(query("SELECT sum(wh) FROM hour_blocks WHERE src = 0 AND block = 'usb' AND hour > \(h24)").first?.first ?? nil)
        x.batteryWh7d = d(query("SELECT sum(wh) FROM hour_blocks WHERE src = 0 AND block = 'total' AND hour > \(h7)").first?.first ?? nil)
        x.batteryS7d = d(query("SELECT sum(up_s) FROM hours WHERE src = 0 AND hour > \(h7)").first?.first ?? nil)
        if let r = query("SELECT sum(end - start) / 3600.0, sum(wh), sum(coalesce(dark_wakes, 0)) FROM sleeps WHERE ac_start = 0 AND ac_end = 0 AND end - start >= 900 AND wh IS NOT NULL AND start > \(now - 7 * 86_400)").first {
            x.sleepHours = d(r[0]); x.sleepWh = d(r[1]); x.darkWakes = Int(d(r[2]))
        }

        // App：后台（2）和无人值守（3），用电池，按电源轨分摊（mode 2；0.2 的 mode 0 已在升级时删掉）
        let names = Dictionary(query("SELECT app, name, via_resp FROM apps").compactMap { r -> (String, (String, Bool))? in
            guard let a = r[0] as? String else { return nil }
            return (a, ((r[1] as? String) ?? a, d(r[2]) > 0))
        }, uniquingKeysWith: { a, _ in a })
        let rows = query("""
            SELECT app, sum(cpu_wh + gpu_wh), sum(active_s), sum(cpu_wh), sum(gpu_wh), sum(wake_n), sum(wake_s)
            FROM app_hours WHERE src = 0 AND state >= 2 AND mode = 2 AND hour > \(h24) GROUP BY app HAVING sum(cpu_wh + gpu_wh) >= 0.01 ORDER BY 2 DESC LIMIT 30
            """)
        for r in rows {
            guard let app = r[0] as? String else { continue }
            let bgWh = d(r[1]), bgActiveS = d(r[2])
            let qualifies = bgWh >= 0.5 && bgActiveS >= 1800
            let days: [(wh: Double, s: Double)] = qualifies ? (0..<3).reversed().map { i in
                let a = h - 24 * (i + 1), b = h - 24 * i
                let q = query("SELECT sum(cpu_wh + gpu_wh), sum(active_s) FROM app_hours WHERE app = '\(app.replacingOccurrences(of: "'", with: "''"))' AND src = 0 AND state >= 2 AND mode = 2 AND hour > \(a) AND hour <= \(b)").first
                return (d(q?[0] ?? nil), d(q?[1] ?? nil))
            } : []
            let exe: String? = qualifies ? query("SELECT exe FROM app_exe_hours WHERE app = '\(app.replacingOccurrences(of: "'", with: "''"))' AND mode = 2 AND hour > \(h24) GROUP BY exe ORDER BY sum(wh) DESC LIMIT 1").first?.first as? String : nil
            let n = names[app] ?? (app, false)
            x.apps.append(.init(key: app, name: n.0, viaResponsibility: n.1, bgWh: bgWh, bgActiveS: bgActiveS, cpuWh: d(r[3]), gpuWh: d(r[4]),
                                wakeN: d(r[5]), wakeS: d(r[6]), days: days, topExe: exe))
        }
        return x
    }

    /// 排行：过去 n 小时每个 App 的能量（按口径 mode 分开），以及后台和无人值守占比
    public struct RankRow: Sendable, Identifiable {
        public var id: String { app }
        public var app: String
        public var name: String
        public var wh: Double
        public var cpuWh: Double
        public var gpuWh: Double
        public var activeS: Double
        public var bgShare: Double
    }

    public func ranking(hours: Int, now: Double, mode: Int, limit: Int? = 60) -> [RankRow] {
        let h = Int(now / 3600) - hours
        func d(_ v: Any?) -> Double { (v as? Double) ?? (v as? Int64).map(Double.init) ?? 0 }
        let names = Dictionary(query("SELECT app, name FROM apps").compactMap { r -> (String, String)? in
            guard let a = r[0] as? String else { return nil }
            return (a, (r[1] as? String) ?? a)
        }, uniquingKeysWith: { a, _ in a })
        return query("""
            SELECT app, sum(cpu_wh + gpu_wh), sum(cpu_wh), sum(gpu_wh), sum(active_s), sum(CASE WHEN state >= 2 THEN cpu_wh + gpu_wh ELSE 0 END)
            FROM app_hours WHERE mode = \(mode) AND hour > \(h) GROUP BY app ORDER BY 2 DESC\(limit.map { " LIMIT \($0)" } ?? "")
            """).compactMap { r in
            guard let app = r[0] as? String else { return nil }
            let wh = d(r[1])
            return RankRow(app: app, name: names[app] ?? app, wh: wh, cpuWh: d(r[2]), gpuWh: d(r[3]), activeS: d(r[4]), bgShare: wh > 0 ? d(r[5]) / wh : 0)
        }
    }

    /// 过去 n 小时的平均整机功率：(用电池时的平均, 用电池的秒数, 全部时间的平均, 全部秒数)。按小时汇总算，粒度一小时
    public func averagePower(hours: Int, now: Double) -> (battery: Double?, batteryS: Double, all: Double?, allS: Double) {
        let h = Int(now / 3600) - hours
        func d(_ v: Any?) -> Double { (v as? Double) ?? (v as? Int64).map(Double.init) ?? 0 }
        var wh = [0.0, 0.0], s = [0.0, 0.0]
        for r in query("SELECT src, sum(wh) FROM hour_blocks WHERE block = 'total' AND hour > \(h) GROUP BY src") { let i = d(r[0]) == 0 ? 0 : 1; wh[i] += d(r[1]) }
        for r in query("SELECT src, sum(up_s) FROM hours WHERE hour > \(h) GROUP BY src") { let i = d(r[0]) == 0 ? 0 : 1; s[i] += d(r[1]) }
        let allS = s[0] + s[1]
        return (s[0] > 0 ? wh[0] * 3600 / s[0] : nil, s[0], allS > 0 ? (wh[0] + wh[1]) * 3600 / allS : nil, allS)
    }

    /// 过去 n 小时各块的能量（用于排行页的“没列出的进程和内核”“底数”对照）
    public func blockEnergy(hours: Int, now: Double) -> [String: Double] {
        let h = Int(now / 3600) - hours
        var out: [String: Double] = [:]
        for r in query("SELECT block, sum(wh) FROM hour_blocks WHERE hour > \(h) GROUP BY block") {
            if let b = r[0] as? String { out[b] = (r[1] as? Double) ?? 0 }
        }
        return out
    }
}
