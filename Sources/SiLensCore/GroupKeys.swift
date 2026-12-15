import Darwin
import Foundation

/// 一个应用组在表里归到哪一行（方案 §3.1、§3.2）。先按 UID 分三类，再定键
public struct GroupInfo: Sendable, Equatable {
    public var key: AppKey
    public var name: String
    public var klass: GroupClass
    /// 代表进程的可执行文件名
    public var exe: String
    public var viaResponsibility: Bool
    /// 组里一个路径、一个短名都读不到：临时行“未知应用组 #cid”，不落盘
    public var unnamed: Bool
}

/// cid -> GroupInfo，组活着就不重算
public final class GroupKeyer: @unchecked Sendable {
    public static let otherUserKey = AppKey("sys:other-user")
    private let resolver: IdentityResolver
    private var cache: [UInt64: GroupInfo] = [:]
    private let me = getuid()

    public init(resolver: IdentityResolver) { self.resolver = resolver }

    public func info(cid: UInt64, pids: [Int32]) -> GroupInfo {
        if let g = cache[cid] { return g }
        let sorted = pids.sorted()
        var uids: [UInt32] = [], names: [String] = []
        var paths: [(Int32, String)] = []
        for pid in sorted {
            if let b = IdentityResolver.bsd(pid) { uids.append(b.uid) }
            let p = IdentityResolver.path(pid)
            paths.append((pid, p))
            if let n = p.isEmpty ? IdentityResolver.shortName(pid) : (p as NSString).lastPathComponent { names.append(n) }
        }
        let klass = GroupClass.of(uids: uids, currentUID: me, names: names)
        var g: GroupInfo
        switch klass {
        case .otherUser:
            g = GroupInfo(key: Self.otherUserKey, name: "其他用户", klass: klass, exe: "", viaResponsibility: false, unnamed: false)
        case .system:
            if let n = names.first {
                let key = n == "WindowServer" ? AppKey.windowServer : AppKey("sys:" + n)
                g = GroupInfo(key: key, name: n, klass: klass, exe: n, viaResponsibility: false, unnamed: false)
            } else {
                g = Self.unnamed(cid, klass)
            }
        case .user:
            // 按 pid 升序第一个路径在 .app 里的进程；没有就取 pid 最小、读得到路径的进程（和看板 coalition_name 一样）
            let pick = paths.first { IdentityResolver.outermostApp($0.1) != nil } ?? paths.first { !$0.1.isEmpty }
            if let (pid, _) = pick, let b = IdentityResolver.bsd(pid) {
                let id = resolver.resolve(pid: pid, start: b.start)
                g = GroupInfo(key: id.key, name: id.name, klass: klass, exe: id.exe, viaResponsibility: id.viaResponsibility, unnamed: false)
            } else if let n = names.first {
                g = GroupInfo(key: AppKey("bin:" + n), name: n, klass: klass, exe: n, viaResponsibility: false, unnamed: false)
            } else {
                g = Self.unnamed(cid, klass)
            }
        }
        cache[cid] = g
        return g
    }

    static func unnamed(_ cid: UInt64, _ klass: GroupClass) -> GroupInfo {
        GroupInfo(key: AppKey("cid:\(cid)"), name: "未知应用组 #\(cid)", klass: klass, exe: "", viaResponsibility: false, unnamed: true)
    }

    /// 丢掉已经不在的组
    public func prune(alive: Set<UInt64>) { cache = cache.filter { alive.contains($0.key) } }
}

extension GroupKeyer {
    /// 核心里给读不到名字的组起的名字是中文的（也可能已经落盘），界面按键现起一份中英的；别的键返回 nil，用存的名字
    public static func displayName(key: String) -> LocalizedText? {
        if key == otherUserKey.id { return L("其他用户", "Other users") }
        if key.hasPrefix("cid:") { let n = key.dropFirst(4); return L("未知应用组 #\(n)", "Unknown app group #\(n)") }
        return nil
    }
}
