import SiLensCore
import SwiftUI

/// 分解树的一个格子
struct TreeNode: Identifiable {
    var id: String
    var name: String
    var watts: Double
    var source: String?
    var sub: String?
    var help: String?
    var color: Color?
    var kids: [TreeNode] = []

    var depth: Int { 1 + (kids.map(\.depth).max() ?? 0) }
}

extension Engine {
    /// 和 Breakdown 文档里那棵树一一对应。叶子的颜色和下面的堆叠图一致
    func tree() -> TreeNode? {
        guard let profile, !recent.isEmpty else { return nil }
        let wt = recent.reduce(0) { $0 + $1.dt }
        func v(_ f: (PowerRow) -> Double) -> Double { max(0, recent.reduce(0) { $0 + f($1) * $1.dt } / max(wt, 1e-9)) }
        func leaf(_ id: String, _ name: String, _ w: Double, sub: String? = nil) -> TreeNode {
            let p = parts.first { $0.id == id }
            return TreeNode(id: id, name: name, watts: w, source: p?.source, sub: sub, help: p?.note?.text, color: Palette.color(id, in: parts))
        }
        // 有 group 的模块归到一组（CPU = P 核 + E 核 + 缓存），其余的直接挂着
        var measured: [TreeNode] = [], groups: [String: Int] = [:]
        for (i, b) in profile.blocks.enumerated() {
            let node = leaf(b.id, b.title.text, v { $0.blocks[i] }, sub: b.keys.count > 1 ? b.keys.joined(separator: "+") : nil)
            if let g = b.group {
                if let at = groups[g] { measured[at].kids.append(node); measured[at].watts += node.watts }
                else { groups[g] = measured.count; measured.append(TreeNode(id: "g:" + g, name: g, watts: node.watts, source: "inferred", kids: [node])) }
            } else { measured.append(node) }
        }
        measured.append(leaf("rails_other", T("其他部件", "Other parts"), v(\.railsOther)))
        let src = recent.last?.src ?? 0, usb = v(\.usb)
        let n = profile.notes
        let mainSub = n.mainSubT?.text ?? T("SoC、内存、SSD、无线", "SoC, memory, SSD, wireless")
        let restSub = n.restSubT?.text ?? T("SSD、无线、转换损耗", "SSD, wireless, conversion loss")
        let outsideSub = n.outsideSubT?.text ?? T("屏幕、USB-C 供电、转换损耗", "Screen, USB-C power, conversion loss")
        let offSub = n.offSubT?.text ?? T("不走主电源轨的部分，主要是屏幕", "Parts off the main power rail, mostly the screen")
        var top = [
            TreeNode(id: "main", name: T("主电源轨", "Main power rail"), watts: v(\.main), source: "measured", sub: mainSub,
                     help: T("\(profile.keys.main)：\(mainSub)都从这一路取电", "\(profile.keys.main): \(mainSub) all draw from this rail"), kids: [
                TreeNode(id: "measured", name: T("有单独读数的部件", "Separately metered parts"), watts: measured.reduce(0) { $0 + $1.watts }, source: "measured", sub: T("CPU、GPU、内存……", "CPU, GPU, memory…"),
                         help: T("\(profile.blocks.count) 个已对出归属的模块，加上其余有读数的电源轨", "\(profile.blocks.count) parts matched to their rails, plus the other metered rails"), kids: measured),
                leaf("rest", T("主轨其余", "Rest of main rail"), v(\.rest), sub: restSub),
            ]),
        ]
        // 主轨之外：USB-C 向外供电（实测）、两份估算的损耗、剩下的“其他”（主要是屏幕）
        var outside: [TreeNode] = []
        if usb > 0.05 { outside.append(leaf("usb", T("USB-C 供电", "USB-C power"), usb)) }
        let usbLoss = v { $0.usbLoss ?? 0 }, acLoss = v { $0.acLoss ?? 0 }
        if usbLoss > 0.01 { outside.append(leaf("usb_loss", T("升压损耗", "Boost loss"), usbLoss, sub: T("给外设升压，按固定值估算", "Boosting voltage for devices, fixed estimate"))) }
        if acLoss > 0.01 { outside.append(leaf("ac_loss", T("输入损耗", "Input loss"), acLoss, sub: T("接电源时输入端的转换，按整机功率估算", "Input conversion on AC, estimated from total power"))) }
        outside.append(leaf("off", T("其他", "Other"), v(\.off), sub: src == 2 && acLoss <= 0.01 ? T("主要是屏幕；正在充电时还含没拆出来的输入损耗", "Mostly the screen; while charging it also holds the input loss that isn't split out") : offSub))
        top.append(TreeNode(id: "outside", name: T("主轨之外", "Off main rail"), watts: outside.reduce(0) { $0 + $1.watts }, source: "diff",
                            sub: outsideSub, help: T("整机 − 主电源轨", "Total − main power rail"), kids: outside))
        return TreeNode(id: "total", name: T("整机", "Whole machine"), watts: v(\.total), source: "measured", sub: srcLabel(src),
                        help: n.totalT.text, kids: top)
    }
}

/// 冰柱图：每一层把上一层按功率切开，宽度就是占整机的比例
struct TreeView: View {
    let root: TreeNode
    private let rowHeight: CGFloat = 46

    var body: some View {
        GeometryReader { geo in
            level(root, width: geo.size.width, depthLeft: root.depth)
        }
        .frame(height: CGFloat(root.depth) * rowHeight + CGFloat(root.depth - 1))
    }

    private func level(_ node: TreeNode, width: CGFloat, depthLeft: Int) -> AnyView {
        let shown = node.kids.filter { $0.watts > 0 }
        let sum = max(shown.reduce(0) { $0 + $1.watts }, node.watts, 1e-9)
        let rows = shown.isEmpty ? depthLeft : 1
        return AnyView(VStack(alignment: .leading, spacing: 1) {
            cell(node, width: width, height: CGFloat(rows) * rowHeight + CGFloat(rows - 1))
            if !shown.isEmpty {
                HStack(alignment: .top, spacing: 1) {
                    ForEach(shown) { kid in
                        level(kid, width: max(0, (width - CGFloat(shown.count - 1)) * kid.watts / sum), depthLeft: depthLeft - 1)
                    }
                }
            }
        }.frame(width: width, alignment: .leading))
    }

    private func cell(_ node: TreeNode, width: CGFloat, height: CGFloat) -> some View {
        let pct = root.watts > 0 ? 100 * node.watts / root.watts : 0
        let tip = "\(node.name)  \(String(format: T("%.2f W，占整机 %.0f%%", "%.2f W, %.0f%% of total"), node.watts, pct))"
            + (node.source.map { T("\n来源：", "\nSource: ") + sourceLabel($0) } ?? "") + (node.sub.map { "\n\($0)" } ?? "") + (node.help.map { "\n\($0)" } ?? "")
        return ZStack(alignment: .topLeading) {
            Rectangle().fill((node.color ?? Color.gray).opacity(node.color == nil ? 0.16 : 0.55))
            if width >= 64 {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(node.name).fontWeight(.semibold).lineLimit(1)
                        if let s = node.source, width >= 110 { Text(sourceLabel(s)).font(.system(size: 9)).padding(.horizontal, 3).overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.6))) .foregroundStyle(.secondary) }
                    }
                    Text(String(format: "%.2f W", node.watts)).fontWeight(.semibold).monospacedDigit()
                        + Text(String(format: "  %.0f%%", pct) + (node.sub != nil && width >= 230 ? " · \(node.sub!)" : "")).foregroundStyle(.secondary)
                }
                .font(.system(size: 11.5)).padding(.horizontal, 6).padding(.vertical, 5)
            } else if width >= 30 {
                Text(String(format: "%.1f", node.watts)).font(.system(size: 10)).monospacedDigit().padding(3)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .help(tip)
    }
}
