import CSMC
import Foundation

/// SMC（系统管理控制器）是一颗独立的小芯片，管电源、风扇、传感器。它把每个读数挂在一个四字符的“键”下面，
/// 功率类的键以 P 开头，类型是 flt（32 位浮点，小端），单位瓦。键没有官方文档，含义要靠实验对。
public enum SMC {
    public struct Key: Sendable {
        public let name: String
        let code: UInt32
        let info: smc_keyinfo_t
    }

    private static let flt = fourcc("flt ")

    static func fourcc(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
    static func name(_ code: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((code >> $0) & 255) }, as: UTF8.self)
    }

    public static func open() -> Bool { smc_open() == 0 }

    /// 枚举 SMC 的所有键，留下类型是 flt 而且名字通过 filter 的。要读上千个键的信息，约 0.1 秒，启动时做一次
    public static func floatKeys(where filter: (String) -> Bool) -> [Key] {
        guard open() else { return [] }
        var out: [Key] = []
        for i in 0..<smc_key_count() {
            var code: UInt32 = 0
            guard smc_key_at(i, &code) == 0 else { continue }
            let n = name(code)
            guard filter(n) else { continue }
            var info = smc_keyinfo_t()
            guard smc_key_info(code, &info) == 0, info.dataType == flt else { continue }
            out.append(Key(name: n, code: code, info: info))
        }
        return out
    }

    public static func read(_ key: Key) -> Double? {
        var buf = [UInt8](repeating: 0, count: 32)
        var info = key.info
        guard smc_read(key.code, &info, &buf) == 0 else { return nil }
        let f = buf.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        return f > -500 && f < 500 ? Double(f) : nil       // 顺带滤掉 NaN
    }
}
