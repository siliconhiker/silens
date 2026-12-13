import Darwin
import Foundation
import IOKit

/// 一个 GPU 客户端在一个周期里用掉的 GPU 时间
public struct GPUDelta: Sendable {
    public var identity: Identity
    public var seconds: Double
    /// 不属于当前登录用户的客户端（快速切换用户后，另一个用户的进程）。WindowServer 除外
    public var otherUser: Bool
}

/// 逐进程的 GPU 时间。不需要 root。
///
/// 每个用 GPU 的进程会在 GPU 驱动下面开一个“用户客户端”，驱动在它的属性里记着累计 GPU 时间
/// （accumulatedGPUTime，纳秒）。隔一段时间读两次相减，就是这个进程占了 GPU 多少时间。
/// 它是时间，不是功率：GPU 在低频下干一样多的活，时间会更长
public final class GPUClients {
    private var accelerator: io_service_t = 0
    private var prev: [UInt64: UInt64] = [:]       // IORegistry 节点编号 → 累计纳秒
    private var primed = false
    private let resolver: IdentityResolver
    private let myUID = getuid()

    public init(resolver: IdentityResolver) { self.resolver = resolver }
    deinit { if accelerator != 0 { IOObjectRelease(accelerator) } }

    public func reset() { prev = [:]; primed = false }

    struct Raw { var entry: UInt64; var pid: Int32; var ns: UInt64 }

    func snapshot() -> [Raw] {
        // 用户客户端没有“注册”进匹配系统（ioreg 里标着 !registered），按类名匹配找不到，只能先找到 GPU 驱动再列子节点
        if accelerator == 0 { accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator")) }
        var it: io_iterator_t = 0
        guard accelerator != 0, IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [Raw] = []
        while case let child = IOIteratorNext(it), child != 0 {
            defer { IOObjectRelease(child) }
            guard let creator = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, nil, 0)?.takeRetainedValue() as? String,
                  let usage = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, nil, 0)?.takeRetainedValue() as? [[String: Any]],
                  creator.hasPrefix("pid "), let pid = Int32(creator.dropFirst(4).split(separator: ",").first ?? "")
            else { continue }
            var entry: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(child, &entry)
            let ns = usage.reduce(UInt64(0)) { $0 + ((($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value) ?? 0) }
            out.append(Raw(entry: entry, pid: pid, ns: ns))
        }
        return out
    }

    /// 距上次调用的增量。第一次调用（或 reset 之后）只建基线。
    /// 节点编号是 IORegistry 给每个客户端的唯一编号，不会因为 pid 复用而串；
    /// 不在上一次快照里的节点是这一段里新开的客户端，从 0 算
    public func sample() -> [GPUDelta]? {
        let snap = snapshot()
        defer { prev = Dictionary(snap.map { ($0.entry, $0.ns) }, uniquingKeysWith: max); primed = true }
        guard primed else { return nil }
        var out: [GPUDelta] = []
        for r in snap {
            let before = prev[r.entry] ?? 0
            guard r.ns > before else { continue }
            guard let b = IdentityResolver.bsd(r.pid) else { continue }
            let id = resolver.resolve(pid: r.pid, start: b.start)
            out.append(GPUDelta(identity: id, seconds: Double(r.ns - before) / 1e9, otherUser: b.uid != myUID && id.key != .windowServer && b.uid != 0 && id.key.isBundle))
        }
        return out
    }

    /// 给 siprobe 用：这台机器上能不能读到 GPU 客户端
    public var readable: Bool { !snapshot().isEmpty }
}
