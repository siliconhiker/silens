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
            return TreeNode(id: id, name: name, watts: w, source: p?.source, sub: sub, help: p?.note, color: Palette.color(id, in: parts))
        }
        // 有 group 的模块归到一组（CPU = P 核 + E 核 + 缓存），其余的直接挂着
        var measured: [TreeNode] = [], groups: [String: Int] = [:]
        for (i, b) in profile.blocks.enumerated() {
            let node = leaf(b.id, b.name, v { $0.blocks[i] }, sub: b.keys.count > 1 ? b.keys.joined(separator: "+") : nil)
            if let g = b.group {
                if let at = groups[g] { measured[at].kids.append(node); measured[at].watts += node.watts }
                else { groups[g] = measured.count; measured.append(TreeNode(id: "g:" + g, name: g, watts: node.watts, source: "inferred", kids: [node])) }
            } else { measured.append(node) }
        }
        measured.append(leaf("rails_other", "其他部件", v(\.railsOther)))
        let src = recent.last?.src ?? 0, usb = v(\.usb)
        let mainSub = profile.notes.mainSub ?? "SoC、内存、SSD、无线"
        let restSub = profile.notes.restSub ?? "SSD、无线、转换损耗"
        let outsideSub = profile.notes.outsideSub ?? "屏幕、USB-C 供电、转换损耗"
        let offSub = profile.notes.offSub ?? "不走主电源轨的部分，主要是屏幕"
        var top = [
            TreeNode(id: "main", name: "主电源轨", watts: v(\.main), source: "measured", sub: mainSub, help: "\(profile.keys.main)：\(mainSub)都从这一路取电", kids: [
                TreeNode(id: "measured", name: "有单独读数的部件", watts: measured.reduce(0) { $0 + $1.watts }, source: "measured", sub: "CPU、GPU、内存……",
                         help: "\(profile.blocks.count) 个已对出归属的模块，加上其余有读数的电源轨", kids: measured),
                leaf("rest", "主轨其余", v(\.rest), sub: restSub),
            ]),
        ]
        // 主轨之外：USB-C 向外供电（实测）、两份估算的损耗、剩下的“其他”（主要是屏幕）
        var outside: [TreeNode] = []
        if usb > 0.05 { outside.append(leaf("usb", "USB-C 供电", usb)) }
        let usbLoss = v { $0.usbLoss ?? 0 }, acLoss = v { $0.acLoss ?? 0 }
        if usbLoss > 0.01 { outside.append(leaf("usb_loss", "升压损耗", usbLoss, sub: "给外设升压，按固定值估算")) }
        if acLoss > 0.01 { outside.append(leaf("ac_loss", "输入损耗", acLoss, sub: "接电源时输入端的转换，按整机功率估算")) }
        outside.append(leaf("off", "其他", v(\.off), sub: src == 2 ? "主要是屏幕；正在充电时还含没拆出来的输入损耗" : offSub))
        top.append(TreeNode(id: "outside", name: "主轨之外", watts: outside.reduce(0) { $0 + $1.watts }, source: "diff",
                            sub: outsideSub, help: "整机 − 主电源轨", kids: outside))
        return TreeNode(id: "total", name: "整机", watts: v(\.total), source: "measured", sub: srcLabel(src),
                        help: profile.notes.total, kids: top)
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
        let tip = "\(node.name)  \(String(format: "%.2f W，占整机 %.0f%%", node.watts, pct))"
            + (node.source.map { "\n来源：\(sourceLabel($0))" } ?? "") + (node.sub.map { "\n\($0)" } ?? "") + (node.help.map { "\n\($0)" } ?? "")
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
