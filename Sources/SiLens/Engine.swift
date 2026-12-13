import AppKit
import SiLensCore
import SwiftUI

/// 界面和后台采样之间的一层。采样一直在跑；界面只在窗口看得见的时候才跟着刷新，
/// 免得这个工具自己画图用掉的 CPU / GPU 混进它要量的功耗里
@MainActor
final class Engine: ObservableObject {
    let machine = Machine.current
    let profile: ChipProfile?
    let recorder: Sampler?
    let parts: [Part]

    @Published var rows: [PowerRow] = []
    @Published var jumps: [Jump] = []
    @Published var comparison: Comparison?
    @Published var error: String?
    /// 菜单栏上的数单独放在一个对象里。它每 5 秒变一次；要是和别的状态放在一起，窗口里所有的视图
    /// （包括最贵的那张图）都会跟着重算一遍，窗口关着也一样
    let menu = MenuState()
    /// 图上显示多长时间（秒）
    @Published var window: Double = 3600 { didSet { refresh(force: true) } }

    private var activity: NSObjectProtocol?

    init() {
        profile = ChipRegistry.profile(for: Machine.current)
        parts = profile.map(Part.all) ?? []
        guard let profile else { recorder = nil; return }
        let rec = Sampler(profile: profile, store: try? Store(dir: Sampler.defaultDirectory))
        recorder = rec
        rec.onUpdate = { [weak self] in Task { @MainActor in self?.refresh() } }
        rec.start()
        // 窗口关着时系统会让 App “打盹”，定时器被拉长到几十秒一次，历史就断了
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "持续记录功耗")
        refresh(force: true)
    }

    var windowVisible: Bool { NSApp?.windows.contains { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized } ?? false }

    func refresh(force: Bool = false) {
        guard let recorder else { return }
        if let w = recorder.recentTotal() { menu.title = String(format: "%.1f W", w) }
        guard force || windowVisible else { return }
        let all = recorder.rows()
        error = recorder.error
        rows = all
        let t1 = all.last?.ts ?? Date().timeIntervalSince1970
        jumps = Attribution.jumps(all, since: t1 - window)
    }

    /// “现在”：最近 30 秒的平均。单个 5 秒的点跳得太厉害
    var recent: [PowerRow] {
        guard let last = rows.last else { return [] }
        return rows.suffix(12).filter { $0.ts > last.ts - 30 }
    }

    func compare(base: ClosedRange<Double>, after: ClosedRange<Double>) {
        comparison = recorder?.compare(base: base, after: after)
    }

    func compare(_ j: Jump) { compare(base: (j.t - 240)...j.t, after: j.t...(j.t + 240)) }
}

@MainActor
final class MenuState: ObservableObject {
    @Published var title = "– W"
}

enum Palette {
    /// 芯片配置里的模块按顺序取色；后面四个固定块用固定的颜色
    private static let blocks: [Color] = [
        Color(red: 0.86, green: 0.33, blue: 0.27), Color(red: 0.95, green: 0.62, blue: 0.24), Color(red: 0.93, green: 0.80, blue: 0.36),
        Color(red: 0.36, green: 0.66, blue: 0.42), Color(red: 0.56, green: 0.42, blue: 0.76), Color(red: 0.80, green: 0.45, blue: 0.62),
        Color(red: 0.30, green: 0.62, blue: 0.66),
    ]
    private static let fixed: [String: Color] = [
        "rails_other": Color(red: 0.60, green: 0.56, blue: 0.50), "rest": Color(red: 0.62, green: 0.66, blue: 0.72),
        "usb": Color(red: 0.45, green: 0.72, blue: 0.86), "off": Color(red: 0.27, green: 0.52, blue: 0.85),
    ]

    static func color(_ id: String, in parts: [Part]) -> Color {
        if let c = fixed[id] { return c }
        let i = parts.firstIndex { $0.id == id } ?? 0
        return blocks[i % blocks.count]
    }
}

func sourceLabel(_ s: String) -> String { ["measured": "实测", "inferred": "推断", "diff": "差值"][s] ?? s }

func hm(_ t: Double) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: t))
}
