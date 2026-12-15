import AppKit
import SiLensCore
import SwiftUI

/// 配色：照看板 static/index.html 的 CSS 变量，浅色 / 深色各一套（方案 §9）。
/// 颜色跟着系统外观自动切换；界面里一律用这里的名字，不写裸色值
enum Theme {
    /// 浅色、深色两个十六进制色值合成一个跟随外观的颜色
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        })
    }

    private static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    // 部件
    static let pCore = dynamic(0xea580c, 0xfb923c)
    static let eCore = dynamic(0x0891b2, 0x22d3ee)
    static let gpu = dynamic(0x7c3aed, 0xa78bfa)          // 看板 --mem：GPU 和内存轨共用
    static let ane = dynamic(0xdb2777, 0xf472b6)
    static let ssd = dynamic(0xbe185d, 0xf472b6)

    // 判定（Classify.Tone）和通用状态
    static let idle = dynamic(0x94a3b8, 0x64748b)
    static let compute = dynamic(0x16a34a, 0x22c55e)      // 看板 --cpu：计算密集，也是“实测”标记的颜色
    static let stall = dynamic(0xdc2626, 0xf87171)
    static let sched = dynamic(0xd97706, 0xfbbf24)
    static let mixed = dynamic(0x2563eb, 0x60a5fa)
    static let light = dynamic(0x64748b, 0x94a3b8)

    // 功率三段：底数 / 随负载 / 外部
    static let segBase = dynamic(0x64748b, 0x64748b)
    static let segLoad = dynamic(0xea580c, 0xf97316)
    static let segExt = dynamic(0x2563eb, 0x3b82f6)

    // App 名字：可见 App / 后台进程 / 系统账户
    static let visibleApp = dynamic(0x1d4ed8, 0x60a5fa)
    static let backgroundApp = dynamic(0x475569, 0x94a3b8)
    static let systemApp = dynamic(0x15803d, 0x4ade80)

    // 内存条
    static let memApp = dynamic(0x2563eb, 0x3b82f6)
    static let memWired = dynamic(0xdc2626, 0xef4444)
    static let memCompressed = dynamic(0x7c3aed, 0xa78bfa)
    static let memCache = dynamic(0x16a34a, 0x22c55e)
    static let memFree = dynamic(0xcbd5e1, 0x475569)

    // 电量条和告警
    static let ok = dynamic(0x16a34a, 0x22c55e)
    static let warn = dynamic(0xd97706, 0xf59e0b)
    static let bad = dynamic(0xdc2626, 0xef4444)

    /// 数据来源标记：实测绿、差值黄、推断蓝、标定和估算灰
    static func source(_ s: String) -> Color {
        switch s {
        case "measured": compute
        case "diff": sched
        case "inferred": mixed
        default: light
        }
    }

    /// 判定标签的底色（看板 TONE）
    static func tone(_ t: Classify.Tone) -> Color {
        switch t {
        case .idle: idle
        case .cpu: compute
        case .stall: stall
        case .mem: gpu
        case .sched: sched
        case .mixed: mixed
        case .light: light
        }
    }

    /// 热压力等级 0 Nominal … 4 Sleeping
    static func thermal(_ level: Int) -> Color {
        switch level {
        case ...0: compute
        case 1: sched
        case 2: stall
        default: gpu
        }
    }
}

/// 功耗分解各块的颜色，和看板的 PWL 一一对应；芯片配置里看板没有的块按顺序轮流取色
enum Palette {
    private static let byID: [String: Color] = [
        "cpu_p": Theme.pCore, "cpu_e": Theme.eCore, "sram": Theme.sched, "gpu": Theme.gpu, "dram": Theme.stall, "ssd": Theme.ssd,
        "rails_other": Theme.mixed, "rest": Theme.idle, "usb": Theme.light, "off": Theme.compute,
        "usb_loss": Theme.light.opacity(0.55), "ac_loss": Theme.compute.opacity(0.55),
    ]
    private static let cycle: [Color] = [Theme.pCore, Theme.eCore, Theme.sched, Theme.gpu, Theme.stall, Theme.ssd, Theme.ane, Theme.mixed]

    static func color(_ id: String, in parts: [Part]) -> Color {
        if let c = byID[id] { return c }
        let i = parts.firstIndex { $0.id == id } ?? 0
        return cycle[i % cycle.count]
    }
}

/// 从左到右排，一行放不下就换行（图例用）
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - s.height) / 2), proposal: .unspecified)
                x += s.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [], cur = Row()
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            let w = cur.items.isEmpty ? s.width : cur.width + spacing + s.width
            if w > width, !cur.items.isEmpty { rows.append(cur); cur = Row() }
            cur.width = cur.items.isEmpty ? s.width : cur.width + spacing + s.width
            cur.items.append(i); cur.height = max(cur.height, s.height)
        }
        if !cur.items.isEmpty { rows.append(cur) }
        return rows
    }
}
