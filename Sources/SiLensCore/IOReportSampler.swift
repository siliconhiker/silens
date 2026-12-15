import CSys
import Foundation

/// IOReport 一次取样（和上次相减）的结果：各簇、各核、GPU 在每个调频档位上停留的时间，
/// CLPC 的模型能耗，内存控制器的读写带宽，片上各域的能耗（有的芯片才有）。不需要 root。
public struct IOReportSample: Sendable {
    /// 通道名 -> [(档位名, 停留时间)]。CPU 簇的通道是 ECPU / PCPU，各核是 ECPU0、PCPU3…，GPU 是 GPUPH
    public var residency: [String: [(String, Double)]]
    /// CLPC 的模型能耗，J：cpu gpu ane dram dcs pkg；读不到时为 nil
    public var clpc: [String: Double]?
    /// 内存读、写带宽，GB/s
    public var memRead: Double?, memWrite: Double?
    /// 片上各域能耗，J
    public var pmp: [String: Double]
}

public final class IOReportSampler: @unchecked Sendable {
    public struct Caps: OptionSet, Sendable {
        public let rawValue: Int32
        public init(rawValue: Int32) { self.rawValue = rawValue }
        public static let residency = Caps(rawValue: 1), clpc = Caps(rawValue: 2), bandwidth = Caps(rawValue: 4), pmp = Caps(rawValue: 8)
    }

    public static let clpcNames = ["cpu", "gpu", "ane", "dram", "dcs", "pkg"]
    public let caps: Caps
    private var buf = UnsafeMutablePointer<csys_ior_sample>.allocate(capacity: 1)

    /// clpc 为空时不订阅 CLPC（这款芯片或这个系统大版本没有通道号）
    public init(clpc: ChipProfile.CLPC?) {
        if let c = clpc, c.channels.count == 6 {
            let ids = Self.clpcNames.map { c.ids[$0] ?? 0 }
            caps = Caps(rawValue: ids.withUnsafeBufferPointer { p in
                c.driver.withCString { csys_ior_open($0, Int32(c.osMajor), p.baseAddress) }
            })
        } else {
            caps = Caps(rawValue: csys_ior_open(nil, 0, nil))
        }
    }

    deinit { buf.deallocate() }

    /// 第一次调用只记起点，返回 nil
    public func take(dt: Double) -> IOReportSample? {
        let r = csys_ior_sample_take(dt, buf)
        guard r == 0 else { return nil }
        let s = buf.pointee
        var residency: [String: [(String, Double)]] = [:]
        withUnsafeBytes(of: s.res) { raw in
            let chans = raw.bindMemory(to: csys_res_channel.self)
            for i in 0..<Int(s.n_res) {
                var c = chans[i]
                let name = withUnsafeBytes(of: &c.name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                var states: [(String, Double)] = []
                withUnsafeBytes(of: &c.state) { sraw in
                    withUnsafeBytes(of: &c.residency) { rraw in
                        let rs = rraw.bindMemory(to: Int64.self)
                        for k in 0..<Int(c.nstates) {
                            let p = sraw.baseAddress!.advanced(by: k * 16).assumingMemoryBound(to: CChar.self)
                            states.append((String(cString: p), Double(rs[k])))
                        }
                    }
                }
                residency[name] = states
            }
        }
        var clpc: [String: Double]?
        if s.have_clpc != 0 {
            let v = withUnsafeBytes(of: s.clpc_nj) { Array($0.bindMemory(to: Double.self)) }
            clpc = Dictionary(uniqueKeysWithValues: zip(Self.clpcNames, v.map { $0 / 1e9 }))
        }
        var pmp: [String: Double] = [:]
        withUnsafeBytes(of: s.pmp_name) { nraw in
            withUnsafeBytes(of: s.pmp_nj) { vraw in
                let vs = vraw.bindMemory(to: Double.self)
                for i in 0..<Int(s.n_pmp) {
                    let p = nraw.baseAddress!.advanced(by: i * 24).assumingMemoryBound(to: CChar.self)
                    pmp[String(cString: p)] = vs[i] / 1e9
                }
            }
        }
        return IOReportSample(residency: residency, clpc: clpc,
                              memRead: s.have_bw != 0 ? s.bw_rd_gbs : nil, memWrite: s.have_bw != 0 ? s.bw_wr_gbs : nil, pmp: pmp)
    }
}

/// HID 温度传感器（M1 上 GPU 管芯温度只有这条路）
public enum HIDTemperature {
    public static func max(productPrefix: String) -> Double? {
        let v = productPrefix.withCString { csys_hid_temperature($0) }
        return v > 1 && v < 150 ? v : nil
    }
}

/// 进程启动时的可执行文件路径（KERN_PROCARGS2）。运行中被更新换掉了可执行文件时，proc_pidpath 查不到，这个还在
public func execPathAtLaunch(_ pid: Int32) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    guard csys_proc_exec_path(pid, &buf, buf.count) == 0 else { return nil }
    return String(cString: buf)
}
