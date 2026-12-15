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
