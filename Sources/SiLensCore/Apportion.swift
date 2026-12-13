import Foundation

/// 把各路电源轨的实测功率分到 App。纯函数，不碰硬件，单元测试直接喂数据。
///
/// 电源轨只知道“P 核这一路一共用了多少瓦”，不知道是谁用的。每个分摊周期（平时 30 秒）这样分，P 核那一路为例：
/// 1. 活跃功率 = 实测 − 空闲底数（小于 0 取 0）。底数本身记到“空闲底数”，不分给任何 App。
/// 2. 这一簇所有核的忙碌时间来自内核的每核计数，包含读不到的进程（root、别的用户、周期内生灭的短命进程）。
/// 3. 读得到的进程在这一簇上的时间之和 ÷ 总忙碌时间 = 可归属比例（最大 1）。
/// 4. 活跃功率 × 可归属比例，按各进程这一周期内核记的能量增量分给各 App。
/// 5. 剩下的 1 − 可归属比例 记到“系统和读不到的进程”，不转嫁给碰巧在跑的 App。
/// 6. 这一簇忙碌时间不到一个核的 1% 时不分摊，活跃功率全部记到“系统和读不到的进程”：
///    这时的活跃功率多半是底数的漂移，分下去会把漂移放大到某个碰巧在跑的 App 上。
/// 7. 封顶：一个 App 分到的不超过内核给它记的这一路能量 ÷ 周期时长 × capFactor，超出的记回“系统和读不到的进程”。
///
/// E 核同理。缓存那一路按 P、E 两路已经分到的活跃功率之比分，参与分的包括“系统和读不到的进程”。
/// GPU 按各客户端的 GPU 时间分，客户端合计不到 1% 时不分，每个客户端封顶为“峰值功率 × 1.2 × 它的时间占比”。
/// 守恒：各 App + 系统和读不到的进程 + 空闲底数 = 参与分摊的各路实测之和
public enum Apportion {
    public typealias Role = ChipProfile.Role

    public struct Input: Sendable {
        public var dt: Double
        /// 各角色的实测功率（同一角色有几路就加起来），W
        public var rails: [Role: Double]
        /// 各角色的空闲底数，W
        public var baselines: [Role: Double]
        /// 各簇这一周期的忙碌时间（核·秒），包含读不到的进程
        public var busyP: Double
        public var busyE: Double
        public var procs: [ProcDelta]
        /// 已经去掉了其他用户的客户端
        public var gpu: [GPUDelta]
        public var gpuPeakWatts: Double?
        public var capFactor: Double = 1.5

        public init(dt: Double, rails: [Role: Double], baselines: [Role: Double], busyP: Double, busyE: Double,
                    procs: [ProcDelta], gpu: [GPUDelta], gpuPeakWatts: Double?) {
            self.dt = dt; self.rails = rails; self.baselines = baselines; self.busyP = busyP; self.busyE = busyE
            self.procs = procs; self.gpu = gpu; self.gpuPeakWatts = gpuPeakWatts
        }
    }

    public struct AppShare: Sendable, Equatable {
        public var cpuW = 0.0
        public var gpuW = 0.0
        public var totalW: Double { cpuW + gpuW }
    }

    public struct Output: Sendable {
        public var apps: [AppKey: AppShare] = [:]
        /// 各角色记到“系统和读不到的进程”的功率
        public var unattributed: [Role: Double] = [:]
        /// 各角色的空闲底数部分
        public var idle: [Role: Double] = [:]
        /// 各角色是否处在“空闲”（用来更新底数）
        public var isIdle: [Role: Bool] = [:]
        public var unattributedTotal: Double { unattributed.values.reduce(0, +) }
        public var idleTotal: Double { idle.values.reduce(0, +) }
    }

    public static func run(_ x: Input) -> Output {
        var out = Output()
        let dt = max(x.dt, 1e-6)
        var cpuByApp: [AppKey: [Role: Double]] = [:]

        func split(_ role: Role) -> (active: Double, w: Double) {
            let w = max(0, x.rails[role] ?? 0)
            let base = min(w, max(0, x.baselines[role] ?? 0))
            out.idle[role] = base
            return (w - base, w)
        }

        // P 核、E 核
        for role in [Role.cpuP, .cpuE] where x.rails[role] != nil {
            let (active, _) = split(role)
            let busy = role == .cpuP ? x.busyP : x.busyE
            let secs: (ProcDelta) -> Double = role == .cpuP ? { $0.pSeconds } : { $0.eSeconds }
            let joules: (ProcDelta) -> Double = role == .cpuP ? { $0.pJoules } : { $0.eJoules }
            out.isIdle[role] = busy < 0.01 * dt * (role == .cpuP ? 1 : 5)
            guard busy >= 0.01 * dt, active > 0 else { out.unattributed[role, default: 0] += active; continue }
            let readable = x.procs.reduce(0) { $0 + secs($1) }
            let attributable = active * min(1, readable / busy)
            var unattributed = active - attributable
            // 权重：内核记的能量；全是 0 时退回按时间
            var weights: [AppKey: Double] = [:], caps: [AppKey: Double] = [:]
            let useJoules = x.procs.contains { joules($0) > 0 }
            for p in x.procs {
                let wgt = useJoules ? joules(p) : secs(p)
                guard wgt > 0 else { continue }
                weights[p.identity.key, default: 0] += wgt
                caps[p.identity.key, default: 0] += joules(p) / dt * x.capFactor
            }
            let sum = weights.values.reduce(0, +)
            if sum > 0 {
                for (k, wgt) in weights {
                    var share = attributable * wgt / sum
                    if useJoules, let cap = caps[k], share > cap { unattributed += share - cap; share = cap }
                    cpuByApp[k, default: [:]][role, default: 0] += share
                }
            } else { unattributed += attributable }
            out.unattributed[role, default: 0] += unattributed
        }

        // 缓存：按 P、E 两路已分到的活跃功率之比分，“系统和读不到的进程”也参与
        if x.rails[.cpuShared] != nil {
            let (active, _) = split(.cpuShared)
            out.isIdle[.cpuShared] = (out.isIdle[.cpuP] ?? true) && (out.isIdle[.cpuE] ?? true)
            let sysPE = (out.unattributed[.cpuP] ?? 0) + (out.unattributed[.cpuE] ?? 0)
            let appsPE = cpuByApp.mapValues { ($0[.cpuP] ?? 0) + ($0[.cpuE] ?? 0) }
            let total = sysPE + appsPE.values.reduce(0, +)
            if total > 0 {
                for (k, v) in appsPE where v > 0 { cpuByApp[k, default: [:]][.cpuShared, default: 0] += active * v / total }
                out.unattributed[.cpuShared, default: 0] += active * sysPE / total
            } else { out.unattributed[.cpuShared, default: 0] += active }
        }

        for (k, roles) in cpuByApp { out.apps[k, default: AppShare()].cpuW += roles.values.reduce(0, +) }

        // GPU
        if x.rails[.gpu] != nil {
            let (active, _) = split(.gpu)
            let clientSec = x.gpu.reduce(0) { $0 + $1.seconds }
            out.isIdle[.gpu] = clientSec < 0.01 * dt
            if clientSec >= 0.01 * dt, active > 0 {
                var unattributed = 0.0
                var byApp: [AppKey: Double] = [:]
                for g in x.gpu { byApp[g.identity.key, default: 0] += g.seconds }
                for (k, s) in byApp {
                    var share = active * s / clientSec
                    if let peak = x.gpuPeakWatts {
                        let cap = peak * 1.2 * min(1, s / dt)
                        if share > cap { unattributed += share - cap; share = cap }
                    }
                    out.apps[k, default: AppShare()].gpuW += share
                }
                out.unattributed[.gpu, default: 0] += unattributed
            } else {
                out.unattributed[.gpu, default: 0] += active
            }
        }
        return out
    }
}
