import Foundation

/// 一个应用组属于谁（方案 §3.2）：按组里读得到 UID 的进程判断。先分类、再定键。
public enum GroupClass: String, Codable, Sendable {
    /// 有当前用户的进程：正常成行
    case user
    /// 没有当前用户的进程，但有别的登录用户（uid ≥ 500，不是 nobody）的：合并成不具名的一行，计入“未列出”
    case otherUser
    /// 其余（全是 uid < 500 或 nobody）：成行，键是 sys:<名字>，不给“退出它”的建议
    case system

    public static let nobody = UInt32(bitPattern: -2)

    public static func of(uids: [UInt32], currentUID: UInt32, names: [String] = []) -> GroupClass {
        if uids.contains(currentUID) { return .user }
        if names.contains("WindowServer") { return .system }
        if uids.contains(where: { $0 >= 500 && $0 != nobody }) { return .otherUser }
        return .system
    }
}
