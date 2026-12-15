import Foundation

/// 把实测的 P 核、E 核、CPU 缓存、GPU 四路电源轨功率分到各个应用组头上（和 mac-perf-dashboard 的 apppower.split 同一个算法）。
///
/// 每一路 = 底数 + 动态部分。底数单列（关掉哪个 App 都省不下来）；动态部分按内核给每个应用组记的模型能耗定比例：
/// - CPU：P 核、E 核、缓存三路的动态部分合在一起。ANE 和 P 核共用一路，所以分子分母都把 ANE 模型能耗算进去
/// - GPU：GPU 一路的动态部分按 GPU 模型能耗分
/// 分母取“全部应用组之和”和“CLPC 给整个 CPU / GPU 的模型值”里大的那个，多出来的（内核、中断、整组在周期内生灭的进程）留给“未列出”。
/// 四条护栏防止把没归属的功率或底数漂移转嫁给碰巧在跑的 App（AGENTS.md §5）：
/// 1. 读不到 CLPC 时，按簇扣留不属于任何应用组的份额（应用组的 P / E 核时间对各簇实际忙碌时间）
/// 2. CPU 几乎全闲、ANE 也没在跑时，CPU 一侧整个不分
/// 3. 比例系数 k、k_gpu 封顶 1.5
/// 4. 每组 GPU 功率不超过 GPU 峰值 × 1.2 × 它的 GPU 时间占比
/// 纯函数：不读系统、不存状态。所有分母先判 0，输出没有 NaN、没有负数。
public enum AppPower {
    public static let capCPU = 1.5
    public static let capGPU = 1.5
    /// 护栏 2：CPU 忙碌低于周期的 1%、ANE 模型功率低于这个数时不分
    public static let lowCPUBusyFraction = 0.01
    public static let lowANEWatts = 0.05
    /// GPU 在跑比例低于 1% 时不分
    public static let lowGPUBusy = 0.01

    public enum Rail: String, CaseIterable, Sendable { case cpuP = "cpu_p", cpuE = "cpu_e", sram, gpu }

    /// 一个应用组这一周期的账（已经是增量）
    public struct Group: Sendable {
        public var id: String
        /// false：这一组分到的功率记进“未列出”（其他登录用户、读不到名字的组），但它的模型能耗照常进分母
        public var listed: Bool
        /// 模型功率，W（周期内能耗 ÷ dt）
        public var cpuW: Double, gpuW: Double, aneW: Double
        /// P 核、E 核、GPU 上的时间，秒
        public var pTime: Double, eTime: Double, gpuTime: Double

        public init(id: String, listed: Bool = true, cpuW: Double, gpuW: Double, aneW: Double, pTime: Double, eTime: Double, gpuTime: Double) {
            self.id = id; self.listed = listed; self.cpuW = cpuW; self.gpuW = gpuW; self.aneW = aneW
            self.pTime = pTime; self.eTime = eTime; self.gpuTime = gpuTime
        }
    }

    public struct Input: Sendable {
        public var dt: Double
        /// 各路这一周期的平均实测功率、底数，W
        public var watts: [Rail: Double]
        public var floors: [Rail: Double]
        /// 两簇的忙碌时间（各核 tick 之和），秒
        public var busyP: Double, busyE: Double
        /// CLPC 的 CPU、GPU、ANE 模型功率，W。读不到为 nil
        public var clpcCPU: Double?, clpcGPU: Double?, clpcANE: Double?
        /// GPU 在跑的时间比例（档位停留算的），读不到为 nil（退回各组 GPU 时间之和）
        public var gpuBusy: Double?
        public var gpuPeakWatts: Double?
        public var groups: [Group]

        public init(dt: Double, watts: [Rail: Double], floors: [Rail: Double], busyP: Double, busyE: Double,
                    clpcCPU: Double? = nil, clpcGPU: Double? = nil, clpcANE: Double? = nil, gpuBusy: Double? = nil,
                    gpuPeakWatts: Double? = nil, groups: [Group]) {
            self.dt = dt; self.watts = watts; self.floors = floors; self.busyP = busyP; self.busyE = busyE
            self.clpcCPU = clpcCPU; self.clpcGPU = clpcGPU; self.clpcANE = clpcANE; self.gpuBusy = gpuBusy
            self.gpuPeakWatts = gpuPeakWatts; self.groups = groups
        }
    }

    public struct Share: Sendable, Equatable {
        /// 分到的 CPU 功率（不含 ANE）、ANE 功率、GPU 功率，W
        public var cpuW: Double, aneW: Double, gpuW: Double
        public var totalW: Double { cpuW + aneW + gpuW }
    }

    public struct Output: Sendable {
        /// 只有 listed 的组
        public var shares: [String: Share]
        /// 各路的底数部分 min(底数, 实测)
        public var floor: [Rail: Double]
        /// 未列出：内核、中断、生灭的进程、别的用户、读不到名字的组、护栏拦下来的部分
        public var unlisted: Double
        /// 四路实测之和
        public var rails: Double
        public var k: Double, kGPU: Double
        /// 护栏 2 生效（CPU 一侧整个没分）
        public var cpuIdle: Bool
        /// 封顶生效
        public var cappedCPU: Bool, cappedGPU: Bool
    }

    private static func ok(_ x: Double?) -> Double { guard let x, x.isFinite, x > 0 else { return 0 }; return x }

    public static func run(_ i: Input) -> Output {
        let dt = max(i.dt, 1e-9)
        var dyn: [Rail: Double] = [:], floor: [Rail: Double] = [:]
        for r in Rail.allCases {
            let w = ok(i.watts[r]), f = ok(i.floors[r])
            floor[r] = min(f, w); dyn[r] = max(0, w - f)
        }
        let rails = Rail.allCases.reduce(0) { $0 + ok(i.watts[$1]) }
        let dynP = dyn[.cpuP]!, dynE = dyn[.cpuE]!, dynS = dyn[.sram]!, dynG = dyn[.gpu]!
        let dynCPU = dynP + dynE + dynS
        let gs = i.groups
        let sCPU = gs.reduce(0) { $0 + ok($1.cpuW) }, sANE = gs.reduce(0) { $0 + ok($1.aneW) }, sGPU = gs.reduce(0) { $0 + ok($1.gpuW) }
        let sTP = gs.reduce(0) { $0 + ok($1.pTime) }, sTE = gs.reduce(0) { $0 + ok($1.eTime) }
        let busyP = ok(i.busyP), busyE = ok(i.busyE)
        let W = sCPU + sANE

        // CPU 一侧
        var k = 0.0, cpuIdle = false, cappedCPU = false
        let aneQuiet = sANE < lowANEWatts && (i.clpcANE.map { ok($0) < lowANEWatts } ?? true)
        if busyP + busyE < lowCPUBusyFraction * dt && aneQuiet {
            cpuIdle = true
        } else if W > 0 {
            if let m = i.clpcCPU, m.isFinite {
                k = dynCPU / (max(sCPU, ok(m)) + sANE)
            } else {
                let attrE = busyE > 0 ? min(1, sTE / busyE) : 0
                let holdE = (1 - attrE) * dynE
                let holdP = (busyP > 0 ? max(0, 1 - sTP / busyP) : 0) * dynP * (sCPU / W)
                let holdS = dynP + dynE > 0 ? dynS * (holdP + holdE) / (dynP + dynE) : dynS
                k = max(0, dynCPU - holdP - holdE - holdS) / W
            }
            if k > capCPU { k = capCPU; cappedCPU = true }
        }

        // GPU 一侧
        var kG = 0.0, cappedGPU = false
        let gpuBusy = i.gpuBusy ?? min(1, gs.reduce(0) { $0 + ok($1.gpuTime) } / dt)
        if gpuBusy >= lowGPUBusy && sGPU > 0 {
            kG = dynG / max(sGPU, ok(i.clpcGPU))
            if kG > capGPU { kG = capGPU; cappedGPU = true }
        }

        var shares: [String: Share] = [:], given = 0.0
        for g in gs {
            let ane = k * ok(g.aneW), cpu = k * ok(g.cpuW)
            var gpu = kG * ok(g.gpuW)
            if let peak = i.gpuPeakWatts, peak > 0 { gpu = min(gpu, peak * 1.2 * min(1, ok(g.gpuTime) / dt)) }
            guard g.listed else { continue }
            let s = Share(cpuW: cpu, aneW: ane, gpuW: gpu)
            if let old = shares[g.id] {
                shares[g.id] = Share(cpuW: old.cpuW + cpu, aneW: old.aneW + ane, gpuW: old.gpuW + gpu)
            } else { shares[g.id] = s }
            given += s.totalW
        }
        let dynSum = dynCPU + dynG
        return Output(shares: shares, floor: floor, unlisted: max(0, dynSum - given), rails: rails,
                      k: k, kGPU: kG, cpuIdle: cpuIdle, cappedCPU: cappedCPU, cappedGPU: cappedGPU)
    }
}
