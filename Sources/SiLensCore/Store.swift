import Foundation
import SQLite3

/// 一个分摊周期里一个 App 的记录（原始数据里用）
public struct AppRecord: Codable, Sendable, Equatable {
    public var key: String
    public var name: String
    public var state: Int
    /// 含 ANE 那份（页面这样显示）
    public var cpuW: Double
    public var gpuW: Double
    /// 其中 ANE 分到的，单列出来对照
    public var aneW: Double?
    /// 这一行来自哪几个应用组（和看板按 cid 对数用）
    public var cids: [UInt64]?
    /// 系统账户的组
    public var sys: Bool?
    public var totalW: Double { cpuW + gpuW }
    public init(key: String, name: String, state: Int, cpuW: Double, gpuW: Double, aneW: Double? = nil, cids: [UInt64]? = nil, sys: Bool? = nil) {
        self.key = key; self.name = name; self.state = state; self.cpuW = cpuW; self.gpuW = gpuW; self.aneW = aneW; self.cids = cids; self.sys = sys
    }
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
        // 先看版本再建表：0.2 的库是 user_version 0 且有 app_hours；全新的库是 0 且什么表都没有
        let version = (query("PRAGMA user_version").first?.first as? Int64) ?? 0
        let hasOld = !query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'app_hours'").isEmpty
        if version == 0 && hasOld {
            migrateFrom02()
        } else {
            exec(Self.schema)
            if version == 0 { exec("PRAGMA user_version = \(Self.version)") }
        }
    }

    public static let version = 1

    /// 当前结构（0.3）。CREATE IF NOT EXISTS 只负责全新的库；以后改结构走 user_version 加一 + migrate
    static let schema = """
    CREATE TABLE IF NOT EXISTS hour_blocks (hour INTEGER, src INTEGER, block TEXT, wh REAL, PRIMARY KEY (hour, src, block));
    CREATE TABLE IF NOT EXISTS hours (hour INTEGER, src INTEGER, up_s REAL, screen_s REAL, bright_s REAL, save50_wh REAL,
        other_ex_s REAL, other_ex_wh REAL, idle_screen_s REAL, idle_screen_wh REAL, glass_s REAL, glass_wh REAL, external_s REAL,
        PRIMARY KEY (hour, src));
    CREATE TABLE IF NOT EXISTS app_hours (hour INTEGER, src INTEGER, app TEXT, state INTEGER, mode INTEGER,
        cpu_wh REAL, gpu_wh REAL, ane_wh REAL, active_s REAL, wake_n REAL, wake_s REAL, PRIMARY KEY (hour, src, app, state, mode));
    CREATE TABLE IF NOT EXISTS app_exe_hours (hour INTEGER, app TEXT, exe TEXT, mode INTEGER, wh REAL, PRIMARY KEY (hour, app, exe, mode));
    CREATE TABLE IF NOT EXISTS apps (app TEXT PRIMARY KEY, name TEXT, via_resp INTEGER, is_sys INTEGER);
    CREATE TABLE IF NOT EXISTS sleeps (start REAL PRIMARY KEY, end REAL, wh REAL, ac_start INTEGER, ac_end INTEGER, dark_wakes INTEGER);
    CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
    CREATE TABLE IF NOT EXISTS ignores (app TEXT PRIMARY KEY, until REAL);
    CREATE TABLE IF NOT EXISTS thermal_events (ts REAL PRIMARY KEY, from_level INTEGER, to_level INTEGER);
    CREATE TABLE IF NOT EXISTS minutes (minute INTEGER PRIMARY KEY, awake_s REAL, level_max INTEGER, payload TEXT);
    """

    /// 迁移失败时的说明（界面上报错；这次启动不写历史，下次启动重试）
    public private(set) var migrationError: LocalizedText?
    public var writable: Bool { migrationError == nil }

    /// 0.2 → 0.3（方案 §3.3、§16）：旧算法的逐 App 历史删掉，整机和各模块的历史保留。
    /// 一个事务做完，COMMIT 成功才删 raw-*.jsonl（里面的 App 记录是旧算法的）
    private func migrateFrom02() {
        let sql = """
        BEGIN;
        DROP TABLE IF EXISTS app_hours; DROP TABLE IF EXISTS app_exe_hours; DROP TABLE IF EXISTS apps;
        \(Self.schema)
        DELETE FROM hour_blocks WHERE block IN ('sys', 'idle');
        UPDATE hours SET glass_s = 0, glass_wh = 0;
        DELETE FROM meta WHERE k = 'baselines';
        INSERT OR REPLACE INTO meta VALUES ('migrated_03', '\(Clock.wall)');
        PRAGMA user_version = \(Self.version);
        COMMIT;
        """
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let e = err.map { String(cString: $0) }
            migrationError = L("升级历史数据失败：\(e ?? "未知错误")。这次启动不写历史，下次启动会再试",
                               "Upgrading the history failed: \(e ?? "unknown error"). History won't be written this run; the upgrade is retried at next launch")
            sqlite3_free(err)
            exec("ROLLBACK")
            return
        }
        let raw = dir.appendingPathComponent("raw")
        for f in (try? FileManager.default.contentsOfDirectory(at: raw, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("raw-") {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// 迁移时刻（0.2 升上来的库才有）：排行和诊断页在所选时段早于它时注明“逐 App 的数据自某时起”
    public var migratedAt: Double? { meta("migrated_03", as: Double.self) }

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
        public struct AppVals: Sendable { public var cpu = 0.0, gpu = 0.0, ane = 0.0, active = 0.0, wakeN = 0.0, wakeS = 0.0 }

        public var blocks: [BlockKey: Double] = [:]
        public var hours: [HourKey: HourVals] = [:]
        public var apps: [AppKeyRow: AppVals] = [:]
        public var exes: [ExeKey: Double] = [:]
        /// app -> (显示名, 是不是靠“责任进程”归过来的, 系统账户)
        public var names: [String: (String, Bool, Bool)] = [:]
        public var minutes: [Int: Minute] = [:]
        public var thermal: [ThermalEvent] = []
        public var isEmpty: Bool { blocks.isEmpty && hours.isEmpty && apps.isEmpty && exes.isEmpty && minutes.isEmpty && thermal.isEmpty }
        public init() {}
    }

    public struct ThermalEvent: Sendable, Equatable { public var ts: Double; public var from: Int; public var to: Int
        public init(ts: Double, from: Int, to: Int) { self.ts = ts; self.from = from; self.to = to } }

    /// 分钟表的一行（方案 §7.3）：各量 [Σ(值 × 秒), 有效秒数]，另有 on（屏幕点亮秒数）、src、lv（按热压力等级分开的累计）
    public struct Minute: Codable, Sendable, Equatable {
        public var awake = 0.0
        public var levelMax: Int?
        public var vals: [String: [Double]] = [:]
        /// 屏幕点亮的秒数
        public var on = 0.0
        /// 三种电源状态各自的秒数
        public var src: [String: Double] = [:]
        /// 等级 -> [秒, P 簇占满的秒, 占满时 GHz × 秒, 占满时最高档 × 秒, 最高档的有效秒, 整机 W × 秒]
        public var lv: [String: [Double]] = [:]
        public init() {}

        public mutating func add(_ k: String, _ v: Double?, _ sec: Double) {
            guard let v, v.isFinite else { return }
            var x = vals[k] ?? [0, 0]; x[0] += v * sec; x[1] += sec; vals[k] = x
        }

        public mutating func merge(_ o: Minute) {
            awake += o.awake
            if let l = o.levelMax { levelMax = max(levelMax ?? l, l) }
            for (k, v) in o.vals { var x = vals[k] ?? [0, 0]; x[0] += v[0]; x[1] += v[1]; vals[k] = x }
            on += o.on
            for (k, v) in o.src { src[k, default: 0] += v }
            for (k, v) in o.lv { var x = lv[k] ?? Array(repeating: 0, count: v.count); for i in v.indices where i < x.count { x[i] += v[i] }; lv[k] = x }
        }

        /// 一个量的平均（有效秒数为 0 时 nil）
        public func mean(_ k: String) -> Double? { vals[k].flatMap { $0[1] > 0 ? $0[0] / $0[1] : nil } }

        enum CodingKeys: String, CodingKey { case vals = "v", on, src, lv }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            vals = try c.decodeIfPresent([String: [Double]].self, forKey: .vals) ?? [:]
            on = try c.decodeIfPresent(Double.self, forKey: .on) ?? 0
            src = try c.decodeIfPresent([String: Double].self, forKey: .src) ?? [:]
            lv = try c.decodeIfPresent([String: [Double]].self, forKey: .lv) ?? [:]
        }
        public func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: CodingKeys.self)
            try c.encode(vals, forKey: .vals); try c.encode(on, forKey: .on); try c.encode(src, forKey: .src); try c.encode(lv, forKey: .lv)
        }
    }

    /// 提交增量。成功返回 true；失败时调用方保留增量下次再试
    public func commit(_ d: Delta) -> Bool {
        guard writable else { return false }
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
            INSERT INTO app_hours VALUES (?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT DO UPDATE SET cpu_wh = cpu_wh + excluded.cpu_wh, gpu_wh = gpu_wh + excluded.gpu_wh,
            ane_wh = ane_wh + excluded.ane_wh, active_s = active_s + excluded.active_s, wake_n = wake_n + excluded.wake_n, wake_s = wake_s + excluded.wake_s
            """) { st in
                sqlite3_bind_int64(st, 1, Int64(k.hour)); sqlite3_bind_int64(st, 2, Int64(k.src)); sqlite3_bind_text(st, 3, k.app, -1, T)
                sqlite3_bind_int64(st, 4, Int64(k.state)); sqlite3_bind_int64(st, 5, Int64(k.mode))
                for (i, x) in [v.cpu, v.gpu, v.ane, v.active, v.wakeN, v.wakeS].enumerated() { sqlite3_bind_double(st, Int32(6 + i), x) }
            }
        }
        for (k, wh) in d.exes {
            run("INSERT INTO app_exe_hours VALUES (?,?,?,?,?) ON CONFLICT DO UPDATE SET wh = wh + excluded.wh") { st in
                sqlite3_bind_int64(st, 1, Int64(k.hour)); sqlite3_bind_text(st, 2, k.app, -1, T); sqlite3_bind_text(st, 3, k.exe, -1, T)
                sqlite3_bind_int64(st, 4, Int64(k.mode)); sqlite3_bind_double(st, 5, wh)
            }
        }
        for (app, v) in d.names {
            run("INSERT INTO apps VALUES (?,?,?,?) ON CONFLICT DO UPDATE SET name = excluded.name, via_resp = max(via_resp, excluded.via_resp), is_sys = excluded.is_sys") { st in
                sqlite3_bind_text(st, 1, app, -1, T); sqlite3_bind_text(st, 2, v.0, -1, T); sqlite3_bind_int64(st, 3, v.1 ? 1 : 0); sqlite3_bind_int64(st, 4, v.2 ? 1 : 0)
            }
        }
        // 分钟表：读出旧 payload、逐项加上增量、写回（和其他表 col = col + delta 同一个语义）
        let enc = JSONEncoder(), dec = JSONDecoder()
        for (m, v) in d.minutes {
            guard ok else { break }
            var cur = Minute()
            var old: OpaquePointer?
            var oldAwake = 0.0, oldMax: Int?
            if sqlite3_prepare_v2(db, "SELECT awake_s, level_max, payload FROM minutes WHERE minute = ?", -1, &old, nil) == SQLITE_OK {
                sqlite3_bind_int64(old, 1, Int64(m))
                if sqlite3_step(old) == SQLITE_ROW {
                    oldAwake = sqlite3_column_double(old, 0)
                    if sqlite3_column_type(old, 1) != SQLITE_NULL { oldMax = Int(sqlite3_column_int64(old, 1)) }
                    if let t = sqlite3_column_text(old, 2), let x = try? dec.decode(Minute.self, from: Data(String(cString: t).utf8)) { cur = x }
                }
            } else { ok = false }
            sqlite3_finalize(old)
            cur.awake = oldAwake; cur.levelMax = oldMax
            cur.merge(v)
            guard let data = try? enc.encode(cur) else { ok = false; break }
            run("INSERT OR REPLACE INTO minutes VALUES (?,?,?,?)") { st in
                sqlite3_bind_int64(st, 1, Int64(m)); sqlite3_bind_double(st, 2, cur.awake)
                if let l = cur.levelMax { sqlite3_bind_int64(st, 3, Int64(l)) } else { sqlite3_bind_null(st, 3) }
                sqlite3_bind_text(st, 4, String(decoding: data, as: UTF8.self), -1, T)
            }
        }
        for e in d.thermal {
            run("INSERT OR REPLACE INTO thermal_events VALUES (?,?,?)") { st in
                sqlite3_bind_double(st, 1, e.ts); sqlite3_bind_int64(st, 2, Int64(e.from)); sqlite3_bind_int64(st, 3, Int64(e.to))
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
            exec("DELETE FROM thermal_events WHERE ts < \(Double(cut) * 3600)")
            exec("DELETE FROM minutes WHERE minute < \((hour - 7 * 24) * 60)")
        }
    }

    // MARK: 其他表

    public func addSleep(start: Double, end: Double, wh: Double?, acStart: Bool, acEnd: Bool, darkWakes: Int?) {
        _ = lock.withLock {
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
        _ = lock.withLock {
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
            for t in ["hour_blocks", "hours", "app_hours", "app_exe_hours", "apps", "sleeps", "meta", "ignores", "minutes", "thermal_events"] { exec("DELETE FROM \(t)") }
            exec("VACUUM")
        }
        // 还没写盘的原始行和点也扔掉，不然下一次 flushRaw 会把清除前的数据写回来
        lock.withLock { rawBuffer = []; pointBuffer = [] }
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
    private var pointBuffer: [PointRow] = []

    public func appendRaw(_ r: PowerRow) { lock.withLock { rawBuffer.append(r) } }
    /// 5 秒点先进内存缓冲，随 flushRaw 批量写盘（pts-<小时>.jsonl）
    public func appendPoint(_ p: PointRow) { lock.withLock { pointBuffer.append(p) } }

    /// 把缓冲里的行追加到各自小时的分片文件；删掉 7 小时以前的分片
    public func flushRaw() {
        guard writable else { return }
        let (rows, pts): ([PowerRow], [PointRow]) = lock.withLock { defer { rawBuffer = []; pointBuffer = [] }; return (rawBuffer, pointBuffer) }
        append(rows, prefix: "raw", ts: \.ts)
        append(pts, prefix: "pts", ts: \.ts)
        let rawDir = dir.appendingPathComponent("raw")
        let keep = Int(Clock.wall / 3600) - 7
        for f in (try? FileManager.default.contentsOfDirectory(at: rawDir, includingPropertiesForKeys: nil)) ?? [] {
            if let h = Int(f.deletingPathExtension().lastPathComponent.dropFirst(4)), h < keep { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func append<T: Encodable>(_ rows: [T], prefix: String, ts: KeyPath<T, Double>) {
        let rawDir = dir.appendingPathComponent("raw")
        let enc = JSONEncoder()
        for (hour, group) in Dictionary(grouping: rows, by: { Int($0[keyPath: ts] / 3600) }) {
            let url = rawDir.appendingPathComponent("\(prefix)-\(hour).jsonl")
            var data = Data()
            for r in group { if let d = try? enc.encode(r) { data.append(d); data.append(0x0A) } }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
            }
        }
    }

    /// 读回最近的原始数据（启动时用）
    public func loadRaw(since t: Double) -> [PowerRow] { load(prefix: "raw", since: t, ts: \.ts) }
    public func loadPoints(since t: Double) -> [PointRow] { load(prefix: "pts", since: t, ts: \.ts) }

    private func load<T: Decodable>(prefix: String, since t: Double, ts: KeyPath<T, Double>) -> [T] {
        let rawDir = dir.appendingPathComponent("raw")
        let dec = JSONDecoder()
        let files = ((try? FileManager.default.contentsOfDirectory(at: rawDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix + "-") && (Int($0.deletingPathExtension().lastPathComponent.dropFirst(4)) ?? 0) >= Int(t / 3600) }
            .sorted { $0.path < $1.path }
        var out: [T] = []
        for f in files {
            guard let data = try? Data(contentsOf: f) else { continue }
            for line in data.split(separator: 0x0A) {
                if let r = try? dec.decode(T.self, from: line), r[keyPath: ts] >= t { out.append(r) }
            }
        }
        return out.sorted { $0[keyPath: ts] < $1[keyPath: ts] }
    }

    /// 分钟表 [from, to) 的行（分钟号 = 墙上时间 / 60）
    public func minutes(from: Int, to: Int) -> [Int: Minute] {
        var out: [Int: Minute] = [:]
        let dec = JSONDecoder()
        for r in query("SELECT minute, awake_s, level_max, payload FROM minutes WHERE minute >= \(from) AND minute < \(to)") {
            guard let m = r[0] as? Int64, let p = r[3] as? String, var x = try? dec.decode(Minute.self, from: Data(p.utf8)) else { continue }
            x.awake = (r[1] as? Double) ?? Double((r[1] as? Int64) ?? 0)
            x.levelMax = (r[2] as? Int64).map(Int.init)
            out[Int(m)] = x
        }
        return out
    }

    /// 库里最后一条热压力变化
    public func lastThermalEvent() -> ThermalEvent? {
        query("SELECT ts, from_level, to_level FROM thermal_events ORDER BY ts DESC LIMIT 1").compactMap { r -> ThermalEvent? in
            guard let ts = r[0] as? Double, let a = r[1] as? Int64, let b = r[2] as? Int64 else { return nil }
            return ThermalEvent(ts: ts, from: Int(a), to: Int(b))
        }.first
    }

    public func thermalEvents(since t: Double) -> [ThermalEvent] {
        query("SELECT ts, from_level, to_level FROM thermal_events WHERE ts >= \(t) ORDER BY ts").compactMap { r in
            guard let ts = r[0] as? Double, let a = r[1] as? Int64, let b = r[2] as? Int64 else { return nil }
            return ThermalEvent(ts: ts, from: Int(a), to: Int(b))
        }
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
                        d.apps[.init(hour: hour, src: src, app: "com.example.app\(a)", state: st, mode: 2)] = av
                        d.exes[.init(hour: hour, app: "com.example.app\(a)", exe: "exe\(st)", mode: 2)] = 0.01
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
