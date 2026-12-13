import Darwin
import Foundation

enum ProcessInfoReader {
    static func path(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, 4096) > 0 ? String(cString: buf) : ""
    }

    static func ppid(_ pid: Int32) -> Int32 {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return n == MemoryLayout<proc_bsdinfo>.size ? Int32(info.pbi_ppid) : 0
    }

    /// 路径里最外层的 .app 的名字：这样 Chrome Helper、各种 XPC 服务都并回主 App
    static func outermostApp(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return (String(path[..<r.lowerBound]) as NSString).lastPathComponent
    }
}

/// 各 App 的 CPU 占用。100% = 跑满一个核。不需要 root，但别的用户（包括 root）的进程读不到，
/// 读不到的部分用“整机 CPU − 读得到的进程之和”补成一项“未归到 App”。
public final class ProcessCPU {
    private struct Key: Hashable { var pid: Int32; var start: UInt64 }     // 带启动时间，pid 被复用也不会串
    private var prev: [Key: UInt64] = [:]
    private var meta: [Key: (path: String, ppid: Int32)] = [:]
    private var prevAbs: UInt64 = 0
    private var prevBusy: UInt32?
    /// rusage 里的时间是 mach tick，不是纳秒。Apple Silicon 上一个 tick 是 125/3 ns
    private let tickNS: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()

    public static let unattributed = "未归到 App"

    public init() {}

    /// 距上一次调用这段时间里各 App 的 CPU（%）。第一次调用返回 nil
    public func sample(dt: Double) -> [String: Double]? {
        let nowAbs = mach_absolute_time()
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * 4)))
        var cur: [Key: UInt64] = [:], live: [Key: (path: String, ppid: Int32)] = [:]
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var ru = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }
            let key = Key(pid: pid, start: ru.ri_proc_start_abstime)
            cur[key] = ru.ri_user_time + ru.ri_system_time
            live[key] = meta[key] ?? (ProcessInfoReader.path(pid), ProcessInfoReader.ppid(pid))
        }
        meta = live
        let busy = Self.busyTicks()
        defer { prev = cur; prevAbs = nowAbs; prevBusy = busy }
        guard !prev.isEmpty, dt > 0 else { return nil }

        let byPid = Dictionary(cur.keys.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var apps: [String: Double] = [:]
        for (key, ticks) in cur {
            let d: UInt64
            if let p = prev[key] { d = ticks >= p ? ticks - p : 0 }
            // 上次采样之后才启动的进程：累计值全部发生在这一段里，整份计入。
            // 否则 git、rg 这类一闪而过的子进程永远记不到父 App 头上
            else if key.start > prevAbs { d = ticks }
            else { d = 0 }
            guard d > 0 else { continue }
            apps[group(of: key, byPid), default: 0] += Double(d) * tickNS / 1e9 / dt * 100
        }
        if let busy, let prevBusy {
            // 内核的 CPU tick 是 1/100 秒，计数器是 32 位的，会回绕，按模 2^32 求差
            let total = Double(busy &- prevBusy) / 100 / dt * 100
            apps[Self.unattributed] = max(0, total - apps.values.reduce(0, +))
        }
        return apps.filter { $0.value >= 0.3 }
    }

    /// 进程自己的路径在 .app 里就归那个 App；不在就顺着父进程往上找（终端里跑的命令归到终端）
    private func group(of key: Key, _ byPid: [Int32: Key]) -> String {
        var k: Key? = key
        for _ in 0..<12 {
            guard let cur = k, let m = meta[cur] else { break }
            if let app = ProcessInfoReader.outermostApp(m.path) { return app }
            k = m.ppid > 1 ? byPid[m.ppid] : nil
        }
        let path = meta[key]?.path ?? ""
        return "· " + (path.isEmpty ? "?" : (path as NSString).lastPathComponent)
    }

    /// 所有核加起来的忙碌 tick（用户态 + 内核态 + nice）
    private static func busyTicks() -> UInt32? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return info.cpu_ticks.0 &+ info.cpu_ticks.1 &+ info.cpu_ticks.3
    }
}
