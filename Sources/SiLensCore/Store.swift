import Foundation
import SQLite3

/// 一个分摊周期里一个 App 的记录（原始数据里用）
public struct AppRecord: Codable, Sendable, Equatable {
    public var key: String
    public var name: String
    public var state: Int
    public var cpuW: Double
    public var gpuW: Double
    public var totalW: Double { cpuW + gpuW }
}

/// 两级存储，都是追加或在原有的数上加增量，从不整份重写：
/// - 原始数据（6 小时）：按小时分片的追加写文件 raw-<小时>.jsonl，每行一个分摊周期。留最近 7 片。
/// - 小时汇总（30 天）：SQLite（系统自带），开 WAL，每次落盘一个事务，“在已有的数上加增量”，
///   所以系统时间跨整点往回调也不会把已经存好的数清掉。
/// 目录 0700、文件 0600，只存在本机
public final class Store: @unchecked Sendable {
    public let dir: URL
    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(dir: URL) throws {
        self.dir = dir
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("raw"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let path = dir.appendingPathComponent("silens.db").path
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw NSError(domain: "SiLens", code: 1, userInfo: [NSLocalizedDescriptionKey: "打不开 \(path)"]) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        exec("""
        CREATE TABLE IF NOT EXISTS hour_blocks (hour INTEGER, src INTEGER, block TEXT, wh REAL, PRIMARY KEY (hour, src, block));
        CREATE TABLE IF NOT EXISTS hours (hour INTEGER, src INTEGER, up_s REAL, screen_s REAL, bright_s REAL, save50_wh REAL,
            other_ex_s REAL, other_ex_wh REAL, idle_screen_s REAL, idle_screen_wh REAL, glass_s REAL, glass_wh REAL, external_s REAL,
            PRIMARY KEY (hour, src));
        CREATE TABLE IF NOT EXISTS app_hours (hour INTEGER, src INTEGER, app TEXT, state INTEGER, mode INTEGER,
            cpu_wh REAL, gpu_wh REAL, active_s REAL, wake_n REAL, wake_s REAL, PRIMARY KEY (hour, src, app, state, mode));
        CREATE TABLE IF NOT EXISTS app_exe_hours (hour INTEGER, app TEXT, exe TEXT, mode INTEGER, wh REAL, PRIMARY KEY (hour, app, exe, mode));
        CREATE TABLE IF NOT EXISTS apps (app TEXT PRIMARY KEY, name TEXT, via_resp INTEGER);
        CREATE TABLE IF NOT EXISTS sleeps (start REAL PRIMARY KEY, end REAL, wh REAL, ac_start INTEGER, ac_end INTEGER, dark_wakes INTEGER);
        CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
        CREATE TABLE IF NOT EXISTS ignores (app TEXT PRIMARY KEY, until REAL);
        """)
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    private func exec(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    // MARK: 小时汇总的增量

    /// 一个小时汇总里各表的增量，攒在内存里，每 2 分钟（以及入睡、退出前）一起提交。提交成功才清空
    public struct Delta: Sendable {
        public struct HourKey: Hashable, Sendable { public var hour: Int; public var src: Int }
        public struct AppKeyRow: Hashable, Sendable { public var hour: Int; public var src: Int; public var app: String; public var state: Int; public var mode: Int }
        public struct ExeKey: Hashable, Sendable { public var hour: Int; public var app: String; public var exe: String; public var mode: Int }
        public struct BlockKey: Hashable, Sendable { public var hour: Int; public var src: Int; public var block: String }
        public struct HourVals: Sendable {
            public var up = 0.0, screen = 0.0, bright = 0.0, save50 = 0.0, otherExS = 0.0, otherExWh = 0.0
            public var idleScreenS = 0.0, idleScreenWh = 0.0, glassS = 0.0, glassWh = 0.0, externalS = 0.0
        }
        public struct AppVals: Sendable { public var cpu = 0.0, gpu = 0.0, active = 0.0, wakeN = 0.0, wakeS = 0.0 }

        public var blocks: [BlockKey: Double] = [:]
        public var hours: [HourKey: HourVals] = [:]
        public var apps: [AppKeyRow: AppVals] = [:]
        public var exes: [ExeKey: Double] = [:]
        public var names: [String: (String, Bool)] = [:]
        public var isEmpty: Bool { blocks.isEmpty && hours.isEmpty && apps.isEmpty && exes.isEmpty }
        public init() {}
    }

    /// 提交增量。成功返回 true；失败时调用方保留增量下次再试
    public func commit(_ d: Delta) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard exec("BEGIN") else { return false }
        var ok = true
        func run(_ sql: String, _ bind: (OpaquePointer?) -> Void) {
            var st: OpaquePointer?
            guard ok, sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { ok = false; return }
            bind(st)
            if sqlite3_step(st) != SQLITE_DONE { ok = false }
            sqlite3_finalize(st)
        }
        let T = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (k, wh) in d.blocks {
            run("INSERT INTO hour_blocks VALUES (?,?,?,?) ON CONFLICT DO UPDATE SET wh = wh + excluded.wh") { st in
                sqlite3_bind_int64(st, 1, Int64(k.hour)); sqlite3_bind_int64(st, 2, Int64(k.src)); sqlite3_bind_text(st, 3, k.block, -1, T); sqlite3_bind_double(st, 4, wh)
            }
        }
        for (k, v) in d.hours {
            run("""
            INSERT INTO hours VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT DO UPDATE SET up_s = up_s + excluded.up_s, screen_s = screen_s + excluded.screen_s,
            bright_s = bright_s + excluded.bright_s, save50_wh = save50_wh + excluded.save50_wh, other_ex_s = other_ex_s + excluded.other_ex_s,
            other_ex_wh = other_ex_wh + excluded.other_ex_wh, idle_screen_s = idle_screen_s + excluded.idle_screen_s,
            idle_screen_wh = idle_screen_wh + excluded.idle_screen_wh, glass_s = glass_s + excluded.glass_s, glass_wh = glass_wh + excluded.glass_wh,
            external_s = external_s + excluded.external_s
            """) { st in
                sqlite3_bind_int64(st, 1, Int64(k.hour)); sqlite3_bind_int64(st, 2, Int64(k.src))
                for (i, x) in [v.up, v.screen, v.bright, v.save50, v.otherExS, v.otherExWh, v.idleScreenS, v.idleScreenWh, v.glassS, v.glassWh, v.externalS].enumerated() {
                    sqlite3_bind_double(st, Int32(3 + i), x)
                }
            }
        }
        for (k, v) in d.apps {
            run("""
            INSERT INTO app_hours VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT DO UPDATE SET cpu_wh = cpu_wh + excluded.cpu_wh, gpu_wh = gpu_wh + excluded.gpu_wh,
            active_s = active_s + excluded.active_s, wake_n = wake_n + excluded.wake_n, wake_s = wake_s + excluded.wake_s
            """) { st in
                sqlite3_bind_int64(st, 1, Int64(k.hour)); sqlite3_bind_int64(st, 2, Int64(k.src)); sqlite3_bind_text(st, 3, k.app, -1, T)
                sqlite3_bind_int64(st, 4, Int64(k.state)); sqlite3_bind_int64(st, 5, Int64(k.mode))
                for (i, x) in [v.cpu, v.gpu, v.active, v.wakeN, v.wakeS].enumerated() { sqlite3_bind_double(st, Int32(6 + i), x) }
            }
        }
        for (k, wh) in d.exes {
            run("INSERT INTO app_exe_hours VALUES (?,?,?,?,?) ON CONFLICT DO UPDATE SET wh = wh + excluded.wh") { st in
                sqlite3_bind_int64(st, 1, Int64(k.hour)); sqlite3_bind_text(st, 2, k.app, -1, T); sqlite3_bind_text(st, 3, k.exe, -1, T)
                sqlite3_bind_int64(st, 4, Int64(k.mode)); sqlite3_bind_double(st, 5, wh)
            }
        }
        for (app, v) in d.names {
            run("INSERT INTO apps VALUES (?,?,?) ON CONFLICT DO UPDATE SET name = excluded.name, via_resp = max(via_resp, excluded.via_resp)") { st in
                sqlite3_bind_text(st, 1, app, -1, T); sqlite3_bind_text(st, 2, v.0, -1, T); sqlite3_bind_int64(st, 3, v.1 ? 1 : 0)
            }
        }
        guard ok, exec("COMMIT") else { exec("ROLLBACK"); return false }
        return true
    }

    /// 已经结束的小时：二级明细每个 App 只留能量最高的 5 项；删掉 30 天以前的行
    public func compact(before hour: Int) {
        lock.withLock {
            exec("""
            DELETE FROM app_exe_hours WHERE hour < \(hour) AND rowid NOT IN (
              SELECT rowid FROM (SELECT rowid, ROW_NUMBER() OVER (PARTITION BY hour, app, mode ORDER BY wh DESC) AS r FROM app_exe_hours WHERE hour < \(hour)) WHERE r <= 5);
            """)
            let cut = hour - 30 * 24
            for t in ["hour_blocks", "hours", "app_hours", "app_exe_hours"] { exec("DELETE FROM \(t) WHERE hour < \(cut)") }
            exec("DELETE FROM sleeps WHERE start < \(Double(cut) * 3600)")
        }
    }

    // MARK: 其他表

    public func addSleep(start: Double, end: Double, wh: Double?, acStart: Bool, acEnd: Bool, darkWakes: Int?) {
        lock.withLock {
            exec("INSERT OR REPLACE INTO sleeps VALUES (\(start), \(end), \(wh.map { "\($0)" } ?? "NULL"), \(acStart ? 1 : 0), \(acEnd ? 1 : 0), \(darkWakes.map { "\($0)" } ?? "NULL"))")
        }
    }

    public func setMeta<T: Encodable>(_ k: String, _ v: T) {
        guard let data = try? JSONEncoder().encode(v) else { return }
        let s = String(decoding: data, as: UTF8.self)
        lock.withLock {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta VALUES (?, ?)", -1, &st, nil)
            let T = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(st, 1, k, -1, T); sqlite3_bind_text(st, 2, s, -1, T)
            sqlite3_step(st); sqlite3_finalize(st)
        }
    }

    public func meta<T: Decodable>(_ k: String, as: T.Type) -> T? {
        let rows = query("SELECT v FROM meta WHERE k = '\(k.replacingOccurrences(of: "'", with: "''"))'")
        guard let s = rows.first?.first as? String else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(s.utf8))
    }

    public func setIgnore(app: String, until: Double?) {
        lock.withLock {
            if let until { exec("INSERT OR REPLACE INTO ignores VALUES ('\(app.replacingOccurrences(of: "'", with: "''"))', \(until))") }
            else { exec("DELETE FROM ignores WHERE app = '\(app.replacingOccurrences(of: "'", with: "''"))'") }
        }
    }

    public func ignores(now: Double) -> Set<String> {
        Set(query("SELECT app FROM ignores WHERE until > \(now)").compactMap { $0.first as? String })
    }

    /// 清除全部历史（设置里的按钮）
    public func clearAll() {
        lock.withLock {
            for t in ["hour_blocks", "hours", "app_hours", "app_exe_hours", "apps", "sleeps", "meta", "ignores"] { exec("DELETE FROM \(t)") }
            exec("VACUUM")
        }
        let raw = dir.appendingPathComponent("raw")
        for f in (try? FileManager.default.contentsOfDirectory(at: raw, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    }

    /// 只读查询，每行是列值数组（Int64 / Double / String / nil）
    public func query(_ sql: String) -> [[Any?]] {
        lock.lock(); defer { lock.unlock() }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        var out: [[Any?]] = []
        while sqlite3_step(st) == SQLITE_ROW {
            out.append((0..<sqlite3_column_count(st)).map { i -> Any? in
                switch sqlite3_column_type(st, i) {
                case SQLITE_INTEGER: return sqlite3_column_int64(st, i)
                case SQLITE_FLOAT: return sqlite3_column_double(st, i)
                case SQLITE_TEXT: return String(cString: sqlite3_column_text(st, i))
                default: return nil
                }
            })
        }
        return out
    }

    // MARK: 原始数据分片

    private var rawBuffer: [PowerRow] = []

    public func appendRaw(_ r: PowerRow) { lock.withLock { rawBuffer.append(r) } }

    /// 把缓冲里的行追加到各自小时的分片文件；删掉 7 小时以前的分片
    public func flushRaw() {
        let rows: [PowerRow] = lock.withLock { defer { rawBuffer = [] }; return rawBuffer }
        let rawDir = dir.appendingPathComponent("raw")
        let enc = JSONEncoder()
        for (hour, group) in Dictionary(grouping: rows, by: { Int($0.ts / 3600) }) {
            let url = rawDir.appendingPathComponent("raw-\(hour).jsonl")
            var data = Data()
            for r in group { if let d = try? enc.encode(r) { data.append(d); data.append(0x0A) } }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
            }
        }
        let keep = Int(Clock.wall / 3600) - 7
        for f in (try? FileManager.default.contentsOfDirectory(at: rawDir, includingPropertiesForKeys: nil)) ?? [] {
            if let h = Int(f.deletingPathExtension().lastPathComponent.dropFirst(4)), h < keep { try? FileManager.default.removeItem(at: f) }
        }
    }

    /// 读回最近 seconds 秒的原始数据（启动时用）
    public func loadRaw(since t: Double) -> [PowerRow] {
        let rawDir = dir.appendingPathComponent("raw")
        let dec = JSONDecoder()
        let files = ((try? FileManager.default.contentsOfDirectory(at: rawDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { (Int($0.deletingPathExtension().lastPathComponent.dropFirst(4)) ?? 0) >= Int(t / 3600) }
            .sorted { $0.path < $1.path }
        var out: [PowerRow] = []
        for f in files {
            guard let data = try? Data(contentsOf: f) else { continue }
            for line in data.split(separator: 0x0A) {
                if let r = try? dec.decode(PowerRow.self, from: line), r.ts >= t { out.append(r) }
            }
        }
        return out.sorted { $0.ts < $1.ts }
    }

    // MARK: 验收用

    /// 往数据目录里灌满合成的历史：30 天小时汇总（每小时 40 个 App × 4 种状态 × 2 种电源）和 6 小时原始数据（每 30 秒一行，每行 40 个 App）。
    /// 只给 siprobe fill-history 用，用来在“历史已存满”的状态下验收自身开销
    public func fillSynthetic(profile: ChipProfile, now: Double) {
        for hOff in stride(from: 30 * 24, to: 0, by: -1) {
            var d = Delta()
            let hour = Int(now / 3600) - hOff
            for src in 0..<2 {
                var hv = Delta.HourVals(); hv.up = 1800; hv.screen = 1500; hv.bright = 900
                d.hours[.init(hour: hour, src: src)] = hv
                for p in Part.all(profile) { d.blocks[.init(hour: hour, src: src, block: p.id)] = 0.5 }
                for a in 0..<40 {
                    for st in 0..<4 {
                        var av = Delta.AppVals(); av.cpu = 0.01; av.gpu = 0.005; av.active = 60; av.wakeN = 100; av.wakeS = 60
                        d.apps[.init(hour: hour, src: src, app: "com.example.app\(a)", state: st, mode: 0)] = av
                        d.exes[.init(hour: hour, app: "com.example.app\(a)", exe: "exe\(st)", mode: 0)] = 0.01
                    }
                }
            }
            _ = commit(d)
        }
        compact(before: Int(now / 3600))
        var t = now - 6 * 3600
        let b = Breakdown(total: 6, main: 3.5, off: 2, usb: 0, ac: false, blocks: profile.blocks.map { _ in 0.2 }, railsOther: 0.1, rest: 1.4)
        let apps = (0..<40).map { AppRecord(key: "com.example.app\($0)", name: "App \($0)", state: 2, cpuW: 0.02, gpuW: 0.01) }
        while t < now { appendRaw(PowerRow(ts: t, dt: 30, b: b, src: 0, bright: 0.5, apps: apps)); t += 30 }
        flushRaw()
    }
}
