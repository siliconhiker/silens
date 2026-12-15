import AppKit
import Darwin
import Foundation

/// 一个“App”的身份。CPU、GPU、前台判断三处都用同一套规则把进程归到 App，否则同一个 App 的 CPU 和 GPU 合不到一行。
///
/// 主键是 bundle id（"com.google.Chrome"）；不属于任何 App 的进程用 "bin:可执行文件名"，加前缀免得和 bundle id 撞名。
/// 落盘的只有主键、显示名和可执行文件名，不存命令行参数、窗口标题、文件路径
public struct AppKey: Hashable, Codable, Sendable, Comparable {
    public var id: String
    public init(_ id: String) { self.id = id }
    public var isBundle: Bool { !id.hasPrefix("bin:") }
    public static func < (a: AppKey, b: AppKey) -> Bool { a.id < b.id }

    /// 系统进程：只解释、不建议退出，不进“值得处理”的列表
    public var isSystem: Bool {
        // 0.3 起系统账户的组键是 sys:<名字>（GroupKeyer 按 UID 判出来的，最可靠）；下面的名单只是读不到 UID 时的退路
        id.hasPrefix("sys:") || id.hasPrefix("cid:") || id == "com.apple.WindowServer" || id == "bin:WindowServer" || id == "bin:kernel_task" || id.hasPrefix("bin:com.apple.")
            || (id.hasPrefix("bin:") && ["mds", "mds_stores", "mdworker_shared", "backupd", "cloudd", "bird", "nsurlsessiond", "launchd", "syspolicyd", "coreaudiod", "powerd", "logd"].contains(String(id.dropFirst(4))))
    }
    public static let windowServer = AppKey("com.apple.WindowServer")
}

public struct Identity: Sendable {
    public var key: AppKey
    /// 给人看的名字（本地化名，如“微信”）
    public var name: String
    /// 可执行文件名，用于 App 下面的二级明细（终端里跑的是哪个脚本）
    public var exe: String
    /// 是靠系统的“责任进程”归到这个 App 的（浏览器的网页进程、系统的辅助进程）
    public var viaResponsibility: Bool
}

/// 进程 → App。按 (pid, 启动时间) 缓存，进程活着就不重查
public final class IdentityResolver: @unchecked Sendable {
    private typealias RespFn = @convention(c) (pid_t) -> pid_t
    /// 私有接口：系统记录的“这个进程替谁干活”。M5 / macOS 27 上不带 root 可用；拿不到时退回父进程链
    private static let responsible: RespFn? = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY)
        .flatMap { dlsym($0, "responsibility_get_pid_responsible_for_pid") }.map { unsafeBitCast($0, to: RespFn.self) }

    private struct Key: Hashable { var pid: Int32; var start: UInt64 }
    private var cache: [Key: Identity] = [:]
    private var bundleInfo: [String: (id: String, name: String)] = [:]
    private let lock = NSLock()

    public init() {}

    public static func path(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buf, 4096) > 0 { return String(cString: buf) }
        // App 运行中自动更新、磁盘上的二进制被换掉后 proc_pidpath 拿不到；退回启动时的参数里的路径（和看板 collector.py 一样）
        return execPathAtLaunch(pid) ?? ""
    }

    /// 父进程、所属用户、启动时刻。完整信息只有自己用户的进程读得到；别的用户（WindowServer 是 _windowserver）
    /// 只能读到简短信息，这时启动时刻记为 0（只影响 pid 复用时的缓存区分）
    public static func bsd(_ pid: Int32) -> (ppid: Int32, uid: uid_t, start: UInt64)? {
        var info = proc_bsdinfo()
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size {
            return (Int32(info.pbi_ppid), info.pbi_uid, info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec)
        }
        var s = proc_bsdshortinfo()
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &s, Int32(MemoryLayout<proc_bsdshortinfo>.size)) == MemoryLayout<proc_bsdshortinfo>.size else { return nil }
        return (Int32(s.pbsi_ppid), s.pbsi_uid, 0)
    }

    /// 读不到路径时（别的用户的进程、刚退出的进程）退回内核记的短名字；也读不到时 nil（不生成 "pid <n>" 这种随机键）
    static func shortName(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 64)
        return proc_name(pid, &buf, 64) > 0 ? String(cString: buf) : nil
    }

    /// 路径里最外层的 .app：这样 Chrome Helper、各种 XPC 服务都并回主 App
    static func outermostApp(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    private func bundle(atAppPath app: String) -> (id: String, name: String) {
        if let b = bundleInfo[app] { return b }
        let b = Bundle(path: app)
        let id = b?.bundleIdentifier ?? "app:" + (app as NSString).lastPathComponent
        let name = (b?.localizedInfoDictionary?["CFBundleDisplayName"] ?? b?.infoDictionary?["CFBundleDisplayName"]
            ?? b?.infoDictionary?["CFBundleName"]) as? String ?? ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        bundleInfo[app] = (id, name)
        return (id, name)
    }

    /// start 是进程启动时间（rusage 里的 ri_proc_start_abstime 或 bsdinfo 的启动时刻），只用来区分 pid 复用
    public func resolve(pid: Int32, start: UInt64) -> Identity {
        lock.lock(); defer { lock.unlock() }
        let k = Key(pid: pid, start: start)
        if let id = cache[k] { return id }
        let path = Self.path(pid)
        let exe = path.isEmpty ? (Self.shortName(pid) ?? "pid \(pid)") : (path as NSString).lastPathComponent
        var result: Identity
        if let app = Self.outermostApp(path) {
            let b = bundle(atAppPath: app)
            result = Identity(key: AppKey(b.id), name: b.name, exe: exe, viaResponsibility: false)
        } else if let r = Self.responsible?(pid), r > 0, r != pid, let app = Self.outermostApp(Self.path(r)) {
            let b = bundle(atAppPath: app)
            result = Identity(key: AppKey(b.id), name: b.name, exe: exe, viaResponsibility: true)
        } else if let running = NSRunningApplication(processIdentifier: pid), let bid = running.bundleIdentifier {
            result = Identity(key: AppKey(bid), name: running.localizedName ?? exe, exe: exe, viaResponsibility: false)
        } else if let app = parentApp(pid) {
            let b = bundle(atAppPath: app)
            result = Identity(key: AppKey(b.id), name: b.name, exe: exe, viaResponsibility: false)
        } else {
            result = Identity(key: AppKey("bin:" + exe), name: exe, exe: exe, viaResponsibility: false)
        }
        if result.key.id == "bin:WindowServer" { result.key = .windowServer }
        cache[k] = result
        return result
    }

    /// 顺着父进程往上找 .app（终端里跑的命令归到终端），最多 12 层
    private func parentApp(_ pid: Int32) -> String? {
        var cur = pid
        for _ in 0..<12 {
            guard let b = Self.bsd(cur), b.ppid > 1 else { return nil }
            cur = b.ppid
            if let app = Self.outermostApp(Self.path(cur)) { return app }
        }
        return nil
    }

    /// 丢掉已经退出的进程的缓存
    public func prune(alive: Set<Int32>) {
        lock.withLock { cache = cache.filter { alive.contains($0.key.pid) } }
    }
}
