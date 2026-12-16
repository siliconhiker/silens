// 适配新芯片、核对读数用的命令行工具。用法见 docs/adapting-a-chip.md。
//
//   siprobe info                      这台机器的平台名、机型，有没有匹配的芯片配置
//   siprobe keys [秒]                 列出 SMC 里所有以 P 开头的 flt 键和当前读数（默认平均 5 秒）
//   siprobe diff <秒> [标签] [-n 份数] [-- 命令…]
//                                     连续量两段各 <秒> 的平均，列出变化最大的键。第一段空闲、第二段加负载，
//                                     就能看出哪一路电源轨跟着这个负载走。给了命令就在第二段开始前启动它（-n 4 就同时启动 4 份）、量完杀掉；
//                                     不给就自己在提示出现时手动加负载
//   siprobe sample [次数]             按芯片配置分解，每 5 秒打印一行 JSON（和 App 里的数同源）
//   siprobe gpu                       各 App 的 GPU 时间占比（5 秒）
//   siprobe cpu                       各 App 的 CPU 时间、内核记的能量、空闲唤醒（5 秒）
//   siprobe topology                  每个逻辑核是 P 核还是 E 核
//   siprobe bench                     采样各部分一次花多少 CPU 时间
//   siprobe watch <pid> <秒>          量一个进程（比如 SiLens 自己）在这段时间里的 CPU、其中 P 核的比例、空闲唤醒、磁盘写入。验收自身开销用
//   siprobe fill-history <目录>       往一个空的数据目录里灌满 6 小时原始数据和 30 天小时汇总（合成的），用来在“历史已存满”的状态下验收开销
//   siprobe export [秒]               把这台机器的基本事实导出成一份 JSON，附在适配新芯片的拉取请求里（默认平均 10 秒）
//   siprobe coalitions [秒]          各应用组这段时间的 CPU、GPU、ANE 模型功率和 CPU 时间（默认 5 秒），按应用组 id 列，JSON
//   siprobe ioreport [秒]            IOReport 一次取样：各簇频率和忙碌、在跑的核数、GPU、CLPC 模型功率、内存带宽、片上各域（默认 5 秒），JSON
//   siprobe temps                    按芯片配置的温度分组读一遍，JSON
//   siprobe live [分钟]              跑一个和 App 里一样的采样器（设了 SILENS_DATA_DIR 才写盘），每个分摊周期打印一行 JSON：分摊结果按应用组 id、
//                                    底数和来源、护栏、最近一个点的散热数据。和看板对数用。SILENS_NO_CLPC=1 时不用 CLPC（走护栏 1）；
//                                    SILENS_FLOORS='{"cpu_p":0.03,…}' 固定各路底数
//   siprobe calibrate-screen          扫 11 档亮度，量“其他”那一块，打印可以贴进芯片配置的 screen 段（约 4 分钟）
import Foundation
import SiLensCore

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let machine = Machine.current

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

/// 每秒读一次，读 seconds 秒，返回每个键的平均
func average(_ keys: [SMC.Key], seconds: Double) -> [String: Double] {
    var sum: [String: Double] = [:], n: [String: Int] = [:]
    let end = Date().addingTimeInterval(seconds)
    repeat {
        for k in keys { if let v = SMC.read(k) { sum[k.name, default: 0] += v; n[k.name, default: 0] += 1 } }
        Thread.sleep(forTimeInterval: 1)
    } while Date() < end
    return sum.reduce(into: [:]) { $0[$1.key] = $1.value / Double(n[$1.key]!) }
}

func powerKeys() -> [SMC.Key] {
    let keys = SMC.floatKeys { $0.hasPrefix("P") }
    if keys.isEmpty { fail("读不到 SMC。") }
    return keys
}

func requireProfile() -> ChipProfile {
    guard let p = ChipRegistry.profile(for: machine) else { fail("没有 \(machine.platform) 的芯片配置。先按 docs/adapting-a-chip.md 写一份。") }
    return p
}

func json(_ v: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]), as: UTF8.self)
}

switch args.first ?? "info" {
case "coalitions":
    let secs = args.count > 1 ? Double(args[1]) ?? 5 : 5
    guard Coalitions.available else { fail("这个系统没有 coalition_info_resource_usage。") }
    let a = Coalitions.snapshot(), busyA = CPUTopology.busySeconds()
    Thread.sleep(forTimeInterval: secs)
    let b = Coalitions.snapshot(), busyB = CPUTopology.busySeconds()
    let dt = b.t - a.t
    var rows: [[String: Any]] = []
    for (cid, u) in b.usage {
        guard let p = a.usage[cid] else { continue }
        let d = u.minus(p)
        guard d.cpuTime > 0 || d.gpuTime > 0 || d.aneEnergyJ > 0 else { continue }
        let pid = b.members[cid]?.min() ?? 0
        rows.append(["cid": cid, "pids": b.members[cid]?.count ?? 0, "first": IdentityResolver.path(pid).split(separator: "/").last.map(String.init) ?? "",
                     "cpu_pct": 100 * d.cpuTime / dt, "p_share": d.cpuTime > 0 ? d.cpuPTime / d.cpuTime : 0,
                     "cpu_model_w": d.energyJ / dt, "gpu_model_w": d.gpuEnergyJ / dt, "ane_w": d.aneEnergyJ / dt,
                     "gpu_pct": 100 * d.gpuTime / dt, "idle_wakeups_s": d.idleWakeups / dt, "mem_gb": d.footprint / 1073741824])
    }
    rows.sort { ($0["cpu_pct"] as! Double) > ($1["cpu_pct"] as! Double) }
    // 对账：各组 CPU 时间之和应接近各核忙碌时间之和（新出现、已消失的组没算进来，会略少）
    var sumCPU = 0.0, sumP = 0.0
    for (cid, u) in b.usage { if let p = a.usage[cid] { let d = u.minus(p); sumCPU += d.cpuTime; sumP += d.cpuPTime } }
    var check: [String: Double] = ["groups_cpu_s": sumCPU, "groups_p_s": sumP]
    if let x = busyA, let y = busyB { check["busy_p_s"] = y.p - x.p; check["busy_e_s"] = y.e - x.e }
    print(json(["dt": dt, "check": check, "groups": rows]))
case "ioreport":
    let secs = args.count > 1 ? Double(args[1]) ?? 5 : 5
    let prof = ChipRegistry.profile(for: machine)
    let ior = IOReportSampler(clpc: prof?.clpcForThisOS)
    let dv = DVFS.current
    _ = ior.take(dt: 0)
    let t0 = Clock.uptime
    Thread.sleep(forTimeInterval: secs)
    let dt = Clock.uptime - t0
    guard let s = ior.take(dt: dt) else { fail("IOReport 不可用。caps=\(ior.caps.rawValue)") }
    var out: [String: Any] = ["dt": dt, "caps": ior.caps.rawValue, "channels": s.residency.keys.sorted(),
                              "dvfs": ["e_mhz": dv.eMHz ?? [], "p_mhz": dv.pMHz ?? [], "gpu_mhz": dv.gpuMHz ?? []]]
    for (k, chan, tab) in [("p", "PCPU", dv.pMHz), ("e", "ECPU", dv.eMHz)] {
        if let st = s.residency[chan] {
            let c = Thermal.cluster(st, tableMHz: tab)
            out[k] = ["ghz": c.ghz as Any, "cap": c.cap as Any, "busy": c.busy as Any, "cores": Thermal.cores(s.residency, cluster: chan) as Any]
        }
    }
    if let g = s.residency["GPUPH"] { let r = Thermal.gpu(g, tableMHz: dv.gpuMHz); out["gpu"] = ["ghz": r.ghz as Any, "busy": r.busy as Any, "use": r.use as Any] }
    if let c = s.clpc { out["clpc_w"] = c.mapValues { $0 / dt } }
    out["mem_rd"] = s.memRead as Any; out["mem_wr"] = s.memWrite as Any
    if !s.pmp.isEmpty { out["pmp_w"] = s.pmp.mapValues { $0 / dt } }
    print(json(out.mapValues { $0 is NSNull ? NSNull() : $0 }))
case "live":
    let mins = args.count > 1 ? Double(args[1]) ?? 10 : 10
    var prof = requireProfile()
    if ProcessInfo.processInfo.environment["SILENS_NO_CLPC"] == "1" { prof.clpc = nil }
    // 给了 SILENS_DATA_DIR 时也写盘（验收存储和迁移用）；不给就不写。绝不碰默认的数据目录
    let liveStore = ProcessInfo.processInfo.environment["SILENS_DATA_DIR"].map { try! Store(dir: URL(fileURLWithPath: $0)) }
    if let e = liveStore?.migrationError { fail(e.zh) }
    let sampler = Sampler(profile: prof, machine: machine, store: liveStore)
    if let f = ProcessInfo.processInfo.environment["SILENS_FLOORS"], let d = try? JSONDecoder().decode([String: Double].self, from: Data(f.utf8)) {
        sampler.floorOverride = d
    }
    sampler.onUpdate = { [unowned sampler] in
        guard let s = sampler.split else { return }
        let r = { (x: Double) in (x * 1e4).rounded() / 1e4 }
        var out: [String: Any] = ["ts": s.ts, "dt": r(s.dt), "rails_w": r(s.rails), "floor_w": r(s.floorW), "listed_w": r(s.listedW),
                                  "unlisted_w": r(s.unlistedW), "temp_w": r(s.tempW), "floors": s.floors.mapValues(r), "floor_src": s.floorSource,
                                  "floor_overall": s.floorOverall, "clpc": s.clpc, "busy_p": r(s.busyP), "busy_e": r(s.busyE),
                                  "guard": ["k": r(s.k), "k_gpu": r(s.kGPU), "cpu_idle": s.cpuIdle, "capped_cpu": s.cappedCPU, "capped_gpu": s.cappedGPU]]
        out["groups"] = sampler.apps.filter { ($0.share?.totalW ?? 0) >= 0.0005 || $0.cpuPct >= 1 }.map { a -> [String: Any] in
            ["key": a.key.id, "name": a.name, "klass": a.klass.rawValue, "cids": a.cids, "cpu_pct": r(a.cpuPct), "gpu_pct": r(a.gpuPct),
             "cpu_w": r((a.share?.cpuW ?? 0) + (a.share?.aneW ?? 0)), "ane_w": r(a.share?.aneW ?? 0), "gpu_w": r(a.share?.gpuW ?? 0),
             "cpu_model_w": r(a.cpuModelW), "gpu_model_w": r(a.gpuModelW), "ane_model_w": r(a.aneModelW)]
        }
        if let p = sampler.points().last {
            let nn = { (x: Double?) -> Any in x.map { r($0) as Any } ?? NSNull() }
            out["point"] = ["total": r(p.total), "p_ghz": nn(p.th.pGHz), "e_ghz": nn(p.th.eGHz), "gpu_use": nn(p.th.gpuUse), "p_cores": nn(p.th.pCores),
                            "t_p": nn(p.th.tP), "t_gpu": nn(p.th.tGpu), "level": p.th.level.map { $0 as Any } ?? NSNull(),
                            "clpc": p.clpc?.mapValues(r) ?? [:], "disk_r": nn(p.diskRead), "net_rx": nn(p.netRx)]
        }
        print(json(out.mapValues { $0 is NSNull ? NSNull() : $0 }))
    }
    sampler.start()
    RunLoop.main.run(until: Date().addingTimeInterval(mins * 60))
    sampler.stop()
case "temps":
    let prof = requireProfile()
    let keys = SMC.floatKeys { prof.wantsTemperature($0) }
    let smc = Dictionary(uniqueKeysWithValues: keys.compactMap { k in SMC.read(k).map { (k.name, $0) } })
    var out: [String: Any] = ["keys_read": keys.count]
    for (name, g) in (prof.temperature ?? [:]).sorted(by: { $0.key < $1.key }) {
        let v = Thermal.pick(g, smc: smc) { g.hidProduct.flatMap { HIDTemperature.max(productPrefix: $0) } }
        out[name] = ["max": v.values.max() as Any, "keys": v]
    }
    print(json(out))
case "export":
    // 适配新芯片时附在拉取请求里的“机器事实”：平台名、机型、全部功率键的平均读数、每个核的类型、电池的键、GPU 客户端能不能读
    let secs = args.count > 1 ? Double(args[1]) ?? 10 : 10
    let avg = average(powerKeys(), seconds: secs)
    let b = Battery.state()
    let g = GPUClients(resolver: IdentityResolver())
    _ = g.sample()
    var obj: [String: Any] = [
        "platform": machine.platform, "model": machine.model, "brand": machine.brand, "os": machine.osVersion,
        "averagedSeconds": secs, "watts": avg.mapValues { ($0 * 1000).rounded() / 1000 },
        "cores": CPUTopology.kinds.sorted { $0.key < $1.key }.map { $0.value == .p ? "P" : "E" },
        "gpuClientsReadable": g.readable,
        "battery": b.map { ["source": ["battery", "ac", "charging"][$0.source.rawValue], "rawCurrentMAh": $0.rawCurrent ?? NSNull(),
                            "rawMaxMAh": $0.rawMax ?? NSNull(), "volts": $0.volts ?? NSNull()] as [String: Any] } ?? NSNull(),
        "brightness": Brightness.get() ?? NSNull(),
        "profile": ChipRegistry.profile(for: machine)?.id ?? NSNull(),
    ]
    obj["note"] = "这份 JSON 只有读数，没有任何个人数据。附在适配请求里。"
    print(String(decoding: try! JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))

case "watch":
    guard args.count > 2, let pid = Int32(args[1]), let secs = Double(args[2]) else { fail("用法：siprobe watch <pid> <秒>") }
    func ru() -> rusage_info_v6? {
        var r = rusage_info_v6()
        let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
        return ok == 0 ? r : nil
    }
    guard let a = ru() else { fail("读不到 pid \(pid)") }
    Thread.sleep(forTimeInterval: secs)
    guard let b = ru() else { fail("pid \(pid) 已经退出") }
    let cpu = Clock.seconds(ticks: (b.ri_user_time + b.ri_system_time) - (a.ri_user_time + a.ri_system_time))
    let pcpu = Clock.seconds(ticks: (b.ri_user_ptime + b.ri_system_ptime) - (a.ri_user_ptime + a.ri_system_ptime))
    let mw = Double(b.ri_energy_nj - a.ri_energy_nj) / 1e9 / secs * 1000
    print(String(format: "%.0f 秒里：内核估算的 CPU 功耗 %.1f mW（M5 上内核的数比实测高约 1.6 倍）；CPU %.3f%% 个核（%.2f 秒），其中 P 核 %.0f%%；空闲唤醒 %.2f 次/秒，中断唤醒 %.2f 次/秒；磁盘写入 %.1f KB",
                 secs, mw, cpu / secs * 100, cpu, cpu > 0 ? pcpu / cpu * 100 : 0, Double(b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups) / secs,
                 Double(b.ri_interrupt_wkups - a.ri_interrupt_wkups) / secs, Double(b.ri_diskio_byteswritten - a.ri_diskio_byteswritten) / 1024))

case "fill-history":
    guard args.count > 1 else { fail("用法：siprobe fill-history <目录>") }
    let profile = requireProfile()
    try! Store(dir: URL(fileURLWithPath: args[1])).fillSynthetic(profile: profile, now: Clock.wall)
    print("灌好了：\(args[1])")

case "info":
    print("平台名  \(machine.platform)\n机型    \(machine.model)\n芯片    \(machine.brand)\n系统    macOS \(machine.osVersion)")
    if let p = ChipRegistry.profile(for: machine) {
        print("芯片配置 \(p.id)（\(p.name)）" + (p.verifiedModels.contains(machine.model) ? "，在这个机型上核对过" : "，没有在这个机型上核对过"))
        print("屏幕标定 " + (p.screen[machine.model].map { "有（\($0.date)）" } ?? "没有"))
    } else {
        print("芯片配置 没有。已有的：" + ChipRegistry.loadAll().map { "\($0.id)（\($0.platforms.joined(separator: ","))）" }.joined(separator: "、"))
    }

case "keys":
    let avg = average(powerKeys(), seconds: args.count > 1 ? Double(args[1]) ?? 5 : 5)
    let profile = ChipRegistry.profile(for: machine)
    for (k, v) in avg.sorted(by: { $0.key < $1.key }) {
        let tag = profile.map { p in p.isRail(k) ? "电源轨" : p.wants(k) ? "总量" : "" } ?? ""
        print(String(format: "%@  %8.3f W  %@", k, v, tag))
    }

case "diff":
    guard args.count > 1, let secs = Double(args[1]) else { fail("用法：siprobe diff <秒> [标签] [-n 份数] [-- 命令…]") }
    let cmd = args.firstIndex(of: "--").map { Array(args[($0 + 1)...]) } ?? []
    let keys = powerKeys(), label = args.count > 2 && !args[2].hasPrefix("-") ? args[2] : "负载"
    print("第一段（基线）\(Int(secs)) 秒…")
    let a = average(keys, seconds: secs)
    print("第二段（\(label)）\(Int(secs)) 秒" + (cmd.isEmpty ? "：现在加上负载…" : "：启动 \(cmd.joined(separator: " "))"))
    let copies = args.firstIndex(of: "-n").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil } ?? 1
    var load: [Process] = []
    if !cmd.isEmpty {
        for _ in 0..<copies {
            // 直接启动命令本身，不经过 shell：这样量完能把它杀干净，不会留下还在跑的子进程
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = cmd
            p.standardOutput = FileHandle.nullDevice
            do { try p.run() } catch { fail("启动不了负载：\(error.localizedDescription)") }
            load.append(p)
        }
    }
    Thread.sleep(forTimeInterval: 3)        // 留出切换负载、功率稳定下来的时间
    let b = average(keys, seconds: secs)
    load.forEach { $0.terminate() }
    print("键      基线      \(label)      变化")
    for k in a.keys.sorted(by: { abs((b[$0] ?? 0) - a[$0]!) > abs((b[$1] ?? 0) - a[$1]!) }).prefix(20) {
        print(String(format: "%@  %8.3f  %8.3f  %+8.3f", k, a[k]!, b[k] ?? 0, (b[k] ?? 0) - a[k]!))
    }

case "sample":
    let profile = requireProfile(), keys = SMC.floatKeys(where: profile.wants)
    let n = args.count > 1 ? Int(args[1]) ?? 1 : 1
    for _ in 0..<n {
        var usb = 0.0, un = 0.0
        var sum: [String: Double] = [:], cnt: [String: Double] = [:]
        for _ in 0..<5 {
            Thread.sleep(forTimeInterval: 1)
            for k in keys { if let v = SMC.read(k) { sum[k.name, default: 0] += v; cnt[k.name, default: 0] += 1 } }
            usb += USBOut.watts(); un += 1
        }
        let smc = sum.reduce(into: [String: Double]()) { $0[$1.key] = $1.value / cnt[$1.key]! }
        guard let b = Breakdown.split(smc: smc, usb: usb / un, profile: profile, external: Battery.state().map { $0.source != .battery }) else { fail("没有整机或主电源轨的读数") }
        var out: [String: Any] = ["ts": Date().timeIntervalSince1970, "total": b.total, "main": b.main, "off": b.off, "usb": b.usb,
                                  "ac": b.ac, "rails_other": b.railsOther, "rest": b.rest, "bright": Brightness.get() ?? NSNull()]
        for (blk, w) in zip(profile.blocks, b.blocks) { out[blk.id] = w }
        print(json(out.mapValues { ($0 as? Double).map { ($0 * 1000).rounded() / 1000 } ?? $0 }))
    }

case "gpu":
    let g = GPUClients(resolver: IdentityResolver())
    _ = g.sample()
    if !g.readable { fail("没有读到 GPU 客户端（IOAccelerator 下面没有带 AppUsage 的子节点）。") }
    Thread.sleep(forTimeInterval: 5)
    var use: [String: Double] = [:]
    for d in g.sample() ?? [] { use[d.identity.name + (d.otherUser ? "（其他用户）" : ""), default: 0] += d.seconds / 5 * 100 }
    print("5 秒里的 GPU 时间占比：")
    for (k, v) in use.sorted(by: { $0.value > $1.value }) where v >= 0.2 { print(String(format: "%6.1f%%  %@", v, k)) }

case "cpu":
    // 各 App 的 CPU 时间和内核记的能量（5 秒）
    let p = ProcessSampler(resolver: IdentityResolver())
    _ = p.sample()
    Thread.sleep(forTimeInterval: 5)
    var agg: [String: (s: Double, j: Double, w: Double)] = [:]
    for d in p.sample() ?? [] {
        var a = agg[d.identity.name] ?? (0, 0, 0)
        a.s += d.pSeconds + d.eSeconds; a.j += d.pJoules + d.eJoules; a.w += d.idleWakeups
        agg[d.identity.name] = a
    }
    print("App                               CPU     内核能量    空闲唤醒")
    for (k, v) in agg.sorted(by: { $0.value.j > $1.value.j }).prefix(15) {
        print(String(format: "%-30@ %6.1f%%  %7.2f W  %6.1f /s", k as NSString, v.s / 5 * 100, v.j / 5, v.w / 5))
    }

case "topology":
    let k = CPUTopology.kinds.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value == .p ? "P" : "E")" }
    print("逻辑核：" + k.joined(separator: " "))
    if let b = CPUTopology.busySeconds() { print(String(format: "开机以来忙碌：P 簇 %.0f 核·秒，E 簇 %.0f 核·秒", b.p, b.e)) }

case "phase":
    // 找 SiLens 读数偏高的原因：像 SiLens 一样每 5 秒醒一次（定时器有 200 ms 余量），醒来立刻读一次（r1），
    // 查一次电池状态后再读（r2），过 300 ms 再读（r3）。每行一个 JSON，拿去和看板同一时段比
    let keys = SMC.floatKeys { ["PP0b", "PMVC", "PSTR"].contains($0) }
    let n = args.count > 1 ? Int(args[1]) ?? 120 : 120
    func snap() -> [String: Double] { keys.reduce(into: [:]) { if let v = SMC.read($1) { $0[$1.name] = v } } }
    let q = DispatchQueue(label: "phase", qos: .utility)
    let t = DispatchSource.makeTimerSource(queue: q)
    var left = n
    t.schedule(deadline: .now() + 2.5, repeating: 5, leeway: .milliseconds(200))
    t.setEventHandler {
        let ts = Clock.wall
        let r1 = snap(); _ = Battery.state(); let r2 = snap()
        Thread.sleep(forTimeInterval: 0.3); let r3 = snap()
        let o: [String: Any] = ["ts": ts, "r1": r1, "r2": r2, "r3": r3]
        print(String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!); fflush(stdout)
        left -= 1; if left == 0 { exit(0) }
    }
    t.resume()
    dispatchMain()
case "bench":
    // 采样各部分各花多少 CPU 时间（毫秒 / 次）。改采集代码后用它看开销有没有变大
    func cpuMS(_ n: Int, _ f: () -> Void) -> Double {
        let t0 = clock()
        for _ in 0..<n { f() }
        return Double(clock() - t0) / Double(CLOCKS_PER_SEC) * 1000 / Double(n)
    }
    let keys = SMC.floatKeys(where: requireProfile().wants), r = IdentityResolver(), g = GPUClients(resolver: r), c = ProcessSampler(resolver: r)
    print(String(format: "SMC 读一遍 %d 个键   %.2f ms", keys.count, cpuMS(20) { for k in keys { _ = SMC.read(k) } }))
    print(String(format: "USB 向外供电          %.2f ms", cpuMS(20) { _ = USBOut.watts() }))
    print(String(format: "GPU 客户端快照        %.2f ms", cpuMS(10) { _ = g.sample() }))
    print(String(format: "各进程 CPU            %.2f ms", cpuMS(10) { _ = c.sample() }))
    print(String(format: "屏幕亮度              %.2f ms", cpuMS(20) { _ = Brightness.get() }))
    print(String(format: "窗口列表和遮挡        %.2f ms", cpuMS(10) { _ = Presence.visiblePids(Presence.windows()) }))
    print(String(format: "各簇忙碌时间          %.2f ms", cpuMS(20) { _ = CPUTopology.busySeconds() }))
    print(String(format: "电池状态              %.2f ms", cpuMS(20) { _ = Battery.state() }))
    let prof = requireProfile(), ior = IOReportSampler(clpc: prof.clpcForThisOS)
    let tkeys = SMC.floatKeys(where: prof.wantsTemperature)
    print(String(format: "应用组账（全部）      %.2f ms", cpuMS(10) { _ = Coalitions.snapshot() }))
    print(String(format: "IOReport 取样         %.2f ms", cpuMS(20) { _ = ior.take(dt: 5) }))
    print(String(format: "温度键 %d 个          %.2f ms", tkeys.count, cpuMS(20) { for k in tkeys { _ = SMC.read(k) } }))

case "calibrate-screen":
    // 各档的顺序是打乱的，第二遍顺序相反：机器慢慢变热、后台负载漂移带来的误差不会全压在高亮度或低亮度一头
    let profile = requireProfile(), keys = SMC.floatKeys(where: profile.wants)
    let levels = [0.5, 0.0, 1.0, 0.2, 0.8, 0.4, 0.6, 0.1, 0.9, 0.3, 0.7], hold = 10.0, passes = 2
    guard let original = Brightness.get() else { fail("读不到屏幕亮度（外接显示器，或者系统拿掉了 DisplayServices）。") }
    // Ctrl-C：信号处理函数里不能调私有框架（不是异步信号安全的），所以忽略默认处理，在普通队列里收信号、恢复亮度再退出
    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    sigint.setEventHandler { Brightness.set(original); exit(130) }
    sigint.resume()
    atexit_b { Brightness.set(original) }       // fail() 中途退出时也恢复
    defer { Brightness.set(original) }
    var samples: [Double: [Double]] = [:]
    for p in 0..<passes {
        for level in p % 2 == 0 ? levels : levels.reversed() {
            Brightness.set(level)
            Thread.sleep(forTimeInterval: 4)    // 换档后背光有一小段渐变，前 4 秒不要
            let smc = average(keys, seconds: hold - 4)
            guard let b = Breakdown.split(smc: smc, usb: USBOut.watts(), profile: profile, external: Battery.state().map { $0.source != .battery }) else { fail("没有整机或主电源轨的读数") }
            if b.ac { fail("要用电池跑：接着电源时“其他”里多出输入端的转换损耗。") }
            if b.usb > 0 { fail("先拔掉 USB-C 口上的设备：向外供电的升压损耗会算进屏幕这一块。") }
            samples[level, default: []].append(b.off)
            print(String(format: "亮度 %3.0f%%  %5.2f W", level * 100, b.off))
        }
    }
    let points = samples.sorted { $0.key < $1.key }.map { [$0.key, (($0.value.reduce(0, +) / Double($0.value.count)) * 1000).rounded() / 1000] }
    let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
    print("\n贴进芯片配置的 \"screen\" 里：\n\"\(machine.model)\": " + json(["date": day, "totalKey": profile.keys.total[0], "points": points]))

default:
    fail("用法：siprobe info | keys [秒] | diff <秒> [标签] [-n 份数] [-- 命令…] | sample [次数] | live | coalitions | ioreport | temps | gpu | cpu | topology | phase | bench | watch | fill-history | export [秒] | calibrate-screen")
}
