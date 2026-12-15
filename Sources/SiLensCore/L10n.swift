import Foundation

/// 中英两份的一段文字。纯函数（判定、诊断、说明）都返回它，界面按当前语言取一份；切语言不用重算任何数
public struct LocalizedText: Codable, Sendable, Equatable, Hashable {
    public var zh: String
    public var en: String
    public init(_ zh: String, _ en: String) { self.zh = zh; self.en = en }
    public func pick(english: Bool) -> String { english ? en : zh }

    public static func + (a: LocalizedText, b: LocalizedText) -> LocalizedText { LocalizedText(a.zh + b.zh, a.en + b.en) }
}

/// 简写：L("空闲", "Idle")
@inline(__always) public func L(_ zh: String, _ en: String) -> LocalizedText { LocalizedText(zh, en) }

extension LocalizedText {
    /// 没有英文时显示中文（芯片配置里的英文字段都是可选的）
    public static func or(_ zh: String, _ en: String?) -> LocalizedText { LocalizedText(zh, en ?? zh) }
    public var text: String { pick(english: Lang.english) }
}

/// 界面语言：跟随系统 / 中文 / English。存在 UserDefaults 的 “language”。
/// 只有界面和 siprobe 的输出读 Lang.english；纯函数一律返回 LocalizedText，不读这里
public enum Language: String, CaseIterable, Sendable, Identifiable {
    case system, zh, en
    public var id: String { rawValue }

    /// 跟随系统：首选语言里第一个是中文就用中文，否则英文。看的是系统的首选语言列表，
    /// 不是 Bundle.main.preferredLocalizations（App 没有 .lproj，那个永远返回开发语言）
    public var english: Bool {
        switch self {
        case .zh: false
        case .en: true
        case .system: !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
        }
    }
}

public enum Lang {
    public static let defaultsKey = "language"
    nonisolated(unsafe) public static var english: Bool = Language(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "")?.english
        ?? Language.system.english
}
