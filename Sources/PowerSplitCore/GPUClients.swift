import AppKit
import Foundation
import IOKit

/// 逐进程的 GPU 时间。不需要 root。
///
/// 每个用 GPU 的进程会在 GPU 驱动下面开一个“用户客户端”（AGXDeviceUserClient），驱动在它的属性里记着
/// 累计 GPU 时间（accumulatedGPUTime，纳秒）。隔几秒读两次、相减、除以间隔，就是这个进程占了 GPU 多少比例的时间。
/// 它是“GPU 在为这个进程干活的时间”，不是功率：GPU 在低频下干一样多的活，时间会更长。
public final class GPUClients {
    public struct Client: Hashable { public var pid: Int32; public var creator: String }

    private var accelerator: io_service_t = 0
    private var names: [Int32: String] = [:]

    public init() {}

    /// 每个客户端的累计 GPU 时间（纳秒）
    public func snapshot() -> [Client: UInt64] {
        // 用户客户端没有“注册”进匹配系统（ioreg 里标着 !registered），IOServiceGetMatchingServices 找不到它们，
        // 只能先找到 GPU 驱动本身，再列它的子节点
        if accelerator == 0 { accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator")) }
        var it: io_iterator_t = 0
        guard accelerator != 0, IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &it) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(it) }
        var out: [Client: UInt64] = [:]
        while case let child = IOIteratorNext(it), child != 0 {
            defer { IOObjectRelease(child) }
            guard let creator = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, nil, 0)?.takeRetainedValue() as? String,
                  let usage = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, nil, 0)?.takeRetainedValue() as? [[String: Any]]
            else { continue }
            // creator 形如 "pid 401, WindowServer"
            let parts = creator.dropFirst(4).split(separator: ",", maxSplits: 1)
            guard creator.hasPrefix("pid "), let pid = parts.first.flatMap({ Int32($0) }) else { continue }
            let ns = usage.reduce(UInt64(0)) { $0 + ((($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value) ?? 0) }
            let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            out[Client(pid: pid, creator: name), default: 0] += ns
        }
        return out
    }

    /// 两次快照之间各进程的 GPU 时间占比（%），同名进程合并
    public func usage(from prev: [Client: UInt64], to cur: [Client: UInt64], dt: Double) -> [String: Double] {
        var use: [String: Double] = [:]
        for (client, ns) in cur {
            // 新出现的客户端没有上一次的数，这一轮不算
            guard let before = prev[client], ns > before else { continue }
            use[displayName(client), default: 0] += Double(ns - before) / 1e9 / dt * 100
        }
        let live = Set(cur.keys.map(\.pid))
        names = names.filter { live.contains($0.key) }
        return use.filter { $0.value >= 0.2 }
    }

    /// .app 里的进程取 App 名；系统辅助进程取可执行文件名，再加上系统给它的标签。
    /// 网页内容、自动填充这类辅助进程用的是框架里的通用可执行文件，光看名字看不出是替谁干活
    private func displayName(_ c: Client) -> String {
        if let n = names[c.pid] { return n }
        let path = ProcessInfoReader.path(c.pid)
        var name: String
        if let app = ProcessInfoReader.outermostApp(path) {
            name = app
        } else {
            name = path.isEmpty ? c.creator : (path as NSString).lastPathComponent
            if let label = NSRunningApplication(processIdentifier: c.pid)?.localizedName, !label.isEmpty, label != name {
                name += "（\(label)）"
            }
        }
        names[c.pid] = name
        return name
    }
}
