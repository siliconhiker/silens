import Darwin
import Foundation
import IOKit

/// Overview 卡片二用的内存、磁盘、网络。都不需要 root，不起子进程。
public enum SystemStats {
    // MARK: 内存

    /// vm_statistics64 里用得到的几样（页数和累计计数）
    public struct VMCounts: Sendable {
        public var free, speculative, internalPages, external, purgeable, wired, compressor: UInt64
        public var pageins, pageouts, compressions, decompressions, swapins, swapouts: UInt64
        public init(free: UInt64, speculative: UInt64, internalPages: UInt64, external: UInt64, purgeable: UInt64, wired: UInt64, compressor: UInt64,
                    pageins: UInt64 = 0, pageouts: UInt64 = 0, compressions: UInt64 = 0, decompressions: UInt64 = 0, swapins: UInt64 = 0, swapouts: UInt64 = 0) {
            self.free = free; self.speculative = speculative; self.internalPages = internalPages; self.external = external
            self.purgeable = purgeable; self.wired = wired; self.compressor = compressor; self.pageins = pageins
            self.pageouts = pageouts; self.compressions = compressions; self.decompressions = decompressions
            self.swapins = swapins; self.swapouts = swapouts
        }
    }

    /// 内存构成，GB。五段：App、内核锁定、压缩器、缓存、空闲，加起来等于物理内存里被统计到的部分
    public struct Memory: Sendable, Equatable {
        public var app, wired, compressed, cached, free: Double
        public var available: Double { free + cached }
        public var used: Double { app + wired + compressed }
    }

    /// free_count 和 external_page_count 都已经包含 speculative，vm_stat 打印的 Pages free 是减掉之后的值。
    /// 照字面相加会把推测读入的页算两遍，所以先减
    public static func memory(_ c: VMCounts, pageSize: Double) -> Memory {
        let g = pageSize / 1_073_741_824
        let free = Double(c.free &- min(c.free, c.speculative))
        let app = Double(c.internalPages &- min(c.internalPages, c.purgeable))
        let cached = Double(c.external + c.purgeable)
        return Memory(app: app * g, wired: Double(c.wired) * g, compressed: Double(c.compressor) * g, cached: cached * g, free: free * g)
    }

    public static func vmCounts() -> VMCounts? {
        var s = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &s) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) } }
        guard r == KERN_SUCCESS else { return nil }
        return VMCounts(free: UInt64(s.free_count), speculative: UInt64(s.speculative_count), internalPages: UInt64(s.internal_page_count),
                        external: UInt64(s.external_page_count), purgeable: UInt64(s.purgeable_count), wired: UInt64(s.wire_count),
                        compressor: UInt64(s.compressor_page_count), pageins: s.pageins, pageouts: s.pageouts,
                        compressions: s.compressions, decompressions: s.decompressions, swapins: s.swapins, swapouts: s.swapouts)
    }

    public static var pageSize: Double { Double(vm_kernel_page_size) }

    /// 内存压力：1 正常 / 2 警告 / 4 危急
    public static func memoryPressure() -> Int {
        var v: Int32 = 0; var n = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &n, nil, 0) == 0 ? Int(v) : 1
    }

    // MARK: 磁盘

    /// 所有块存储驱动累计读、写的字节数
    public static func diskBytes() -> (read: UInt64, write: UInt64)? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var r: UInt64 = 0, w: UInt64 = 0, any = false
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            guard let st = IORegistryEntryCreateCFProperty(e, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            r += (st["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            w += (st["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            any = true
        }
        return any ? (r, w) : nil
    }

    // MARK: 网络

    /// 只算物理网卡（名字以 en 开头的链路层接口），不算 lo0、utun*、awdl0。计数是 32 位的，满 4 GB 回绕
    public static func isCounted(interface name: String) -> Bool { name.hasPrefix("en") }

    /// 两次 32 位计数之差，按回绕算
    public static func delta32(_ cur: UInt32, _ prev: UInt32) -> Double { Double(cur &- prev) }

    /// 每个接口的（收，发）字节数
    public static func netCounters() -> [String: (rx: UInt32, tx: UInt32)] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(head) }
        var out: [String: (rx: UInt32, tx: UInt32)] = [:]
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK), let data = a.pointee.ifa_data else { continue }
            let name = String(cString: a.pointee.ifa_name)
            guard isCounted(interface: name) else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            out[name] = (d.ifi_ibytes, d.ifi_obytes)
        }
        return out
    }

    /// 两次读数之间收发的字节数；新出现、消失的接口不算
    public static func netDelta(_ cur: [String: (rx: UInt32, tx: UInt32)], _ prev: [String: (rx: UInt32, tx: UInt32)]) -> (rx: Double, tx: Double) {
        var rx = 0.0, tx = 0.0
        for (k, c) in cur { if let p = prev[k] { rx += delta32(c.rx, p.rx); tx += delta32(c.tx, p.tx) } }
        return (rx, tx)
    }
}
