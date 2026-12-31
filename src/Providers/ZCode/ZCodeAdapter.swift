import AppKit
import Foundation
import SQLite3

final class ZCodeAdapter: AgentAdapter {
    private(set) var snapshotIssue: SourceIssue?
    private(set) var confirmedHiddenIDs = Set<String>()
    let provider: AgentProvider = .zcode
    private let home: URL
    private let temporaryDirectory: URL
    private let clock: () -> Date
    private var sawPrimary = false
    // Only IDs cross reads. A rotating task index must not turn previously
    // managed (including archived) desktop tasks into standalone CLI rows.
    private let ownership = NSLock()
    private var indexedIDs: Set<String>?

    convenience init() {
        let path = ProcessInfo.processInfo.environment["ZCODE_HOME"] ?? ""
        self.init(home: path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zcode"))
    }

    // home is the ZCode data directory, not the user's home.
    init(home: URL, temporaryDirectory: URL = FileManager.default.temporaryDirectory,
         clock: @escaping () -> Date = Date.init) {
        self.home = home
        self.temporaryDirectory = temporaryDirectory
        self.clock = clock
    }

    func snapshot() throws -> [AgentSession] {
        snapshotIssue = nil
        confirmedHiddenIDs.removeAll()
        do { return try read(polling: true) }
        catch ZCodeStore.Failure.absent { if sawPrimary { snapshotIssue = .unavailable } }
        catch ZCodeStore.Failure.query { snapshotIssue = .incompatible }
        catch { snapshotIssue = .unavailable }
        return []
    }

    // Each operation checks a fresh snapshot. A failed query must not republish
    // old approvals, receipts or jump destinations.
    private func read(history: HistoryBatch? = nil, polling: Bool = false) throws -> [AgentSession] {
        let db = try ZCodeStore(home, "cli/db/db.sqlite", temporaryDirectory: temporaryDirectory)
        if polling { sawPrimary = true }
        var tasks = [String: ZCodeTask]()
        var blocked = Set<String>()
        var partial = false
        do {
            tasks = try ZCodeStore(home, "v2/tasks-index.sqlite", temporaryDirectory: temporaryDirectory).tasks()
            if polling { ownership.withLock { indexedIDs = Set(tasks.keys) } }
        } catch ZCodeStore.Failure.absent {
            if let previous = ownership.withLock({ indexedIDs }) {
                blocked = previous
                partial = true
            }
        }
        var hidden = Set(tasks.compactMap { $0.value.hidden ? $0.key : nil })
        let rows = try db.sessions(tasks, now: clock(), history: history, blocked: blocked,
                                   onPartial: { partial = true }, onHidden: { hidden.insert($0) })
        if polling {
            if partial { snapshotIssue = .partial }
            confirmedHiddenIDs = hidden.subtracting(rows.map(\.id))
        }
        return rows
    }

    // ZCode 3.6.5 handles workspace/open, with no session selector.
    static func link(_ cwd: String) -> URL? {
        guard cwd.hasPrefix("/"), cwd != "/", !cwd.contains("//"),
              !cwd.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              cwd.rangeOfCharacter(from: .controlCharacters) == nil,
              let encoded = cwd.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "zcode://workspace/open?path=" + encoded)
    }

    static func target(_ detail: LiveDetail, bundleID: String?) -> URL? {
        guard bundleID == "dev.zcode.app", detail.provider == .zcode,
              validID(detail.nativeID), let cwd = detail.cwd, let url = link(cwd),
              detail.targetURL == url.absoluteString else { return nil }
        return url
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        openVerified(detail) { completion($0 == nil) }
    }

    func openVerified(_ detail: LiveDetail, completion: @escaping (JumpIssue?) -> Void) {
        let app = URL(fileURLWithPath: "/Applications/ZCode.app")
        guard let target = Self.target(detail, bundleID: "dev.zcode.app"), let cwd = detail.cwd else {
            completion(.sourceUnavailable)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var directory: ObjCBool = false
            let valid = (try? self.read().contains {
                $0.id == detail.nativeID && $0.cwd == cwd && $0.client == detail.client
            }) == true && FileManager.default.fileExists(atPath: cwd, isDirectory: &directory) && directory.boolValue
            DispatchQueue.main.async {
                guard valid else { completion(.sourceUnavailable); return }
                guard app.resolvingSymlinksInPath().path == app.path,
                      Bundle(url: app)?.bundleIdentifier == "dev.zcode.app" else { completion(.unavailable); return }
                NSWorkspace.shared.open([target], withApplicationAt: app, configuration: .init()) { running, error in
                    DispatchQueue.main.async { completion(error == nil && running?.bundleIdentifier == "dev.zcode.app" ? nil : .unavailable) }
                }
            }
        }
    }
}

private struct ZCodeTask {
    var project: ProjectRoot?
    var title: String?
    var renamed = false
    var hidden = false
    var hasReceipt = false
    var unreadAt: Date?
    var status: String?
    var updated: Date?

    func read(for turn: ZCodeTurn) -> ReadState {
        guard hasReceipt else { return .unknown }
        guard let unreadAt else { return .read }
        guard let start = turn.started, unreadAt >= start else { return .unknown }
        return .unread
    }
}

private typealias ZRow = [String: String]

private extension Dictionary where Key == String, Value == String {
    func date(_ key: String) -> Date? {
        guard let raw = self[key], let ms = Int64(raw), ms > 0, ms < 253402300800000 else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }
}

private final class ZCodeStore {
    enum Failure: Error { case absent, unsafe, busy, query }
    private let db: OpaquePointer
    private let folder: URL

    // SQLite can write read marks into an existing SHM even with OPEN_READONLY.
    // Never give it a source path. Clone the database and WAL from pinned,
    // read-only descriptors and let SQLite rebuild the index in private.
    private static func localPath(_ url: URL) -> String {
        let path = url.path
        return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    private static func copy(_ source: Int32, to destination: String) throws {
        // APFS copy-on-write avoids copying a large history on every poll.
        if fclonefileat(source, AT_FDCWD, destination, 0) == 0 { return }
        let output = Darwin.open(destination, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
        guard output >= 0 else { throw Failure.unsafe }
        defer { Darwin.close(output) }
        guard fcopyfile(source, output, nil, UInt32(COPYFILE_DATA)) == 0 else { throw Failure.unsafe }
    }

    // SQLite can silently ignore an invalid WAL and present an older main
    // database. Reject that pair before copying it, especially for archives.
    // https://www.sqlite.org/fileformat2.html#checksum_algorithm
    private struct WALChecksum {
        let bigEndian: Bool
        var s0: UInt32 = 0
        var s1: UInt32 = 0

        mutating func add(_ words: [UInt32], _ range: Range<Int>) {
            var i = range.lowerBound
            while i < range.upperBound {
                let x = words[i], y = words[i+1]
                s0 = s0 &+ (bigEndian ? x.bigEndian : x.littleEndian) &+ s1
                s1 = s1 &+ (bigEndian ? y.bigEndian : y.littleEndian) &+ s0
                i += 2
            }
        }
    }

    // The two 48-byte WAL-index headers use native order (LE on macOS).
    // Only initialized, checksummed copies can attest to committed frames.
    private static func committedFrames(_ shm: Int32) throws -> off_t {
        var headers = [UInt32](repeating: 0, count: 24)
        let bytes = pread(shm, &headers, 96, 0)
        guard bytes >= 0 else { throw Failure.busy }
        var committed: off_t = 0
        for base in [0, 12] where bytes >= (base + 12) * 4 {
            guard headers[base].littleEndian == 3_007_000,
                  headers[base+3].littleEndian & 0xff == 1 else { continue }
            var checksum = WALChecksum(bigEndian: false)
            checksum.add(headers, base..<base+10)
            guard checksum.s0 == headers[base+10].littleEndian,
                  checksum.s1 == headers[base+11].littleEndian else { continue }
            committed = max(committed, off_t(headers[base+4].littleEndian))
        }
        return committed
    }

    private static func validateWAL(_ fd: Int32, size: off_t, main: Int32, shm: Int32) throws {
        let committed = try committedFrames(shm)
        if size == 0 {
            // macOS can retain both sidecars after a clean close. A nonzero
            // mxFrame is safe only when the completed checkpoint copied every
            // frame to main. Read nBackfill at byte 96, never nBackfillAttempted.
            // https://www.sqlite.org/walformat.html#the_mxframe_field
            if committed == 0 { return }
            var backfilled: UInt32 = 0
            guard pread(shm, &backfilled, 4, 96) == 4,
                  off_t(backfilled.littleEndian) == committed else { throw Failure.busy }
            return
        }
        var words = [UInt32](repeating: 0, count: 8)
        var encodedSize: UInt16 = 0
        guard size >= 32, pread(fd, &words, 32, 0) == 32,
              pread(main, &encodedSize, 2, 16) == 2 else { throw Failure.busy }
        let magic = words[0].bigEndian
        let pageSize = words[2].bigEndian
        let mainPageSize: UInt32 = encodedSize.bigEndian == 1 ? 65536 : UInt32(encodedSize.bigEndian)
        let frameSize = Int(pageSize) + 24
        guard magic == 0x377f0682 || magic == 0x377f0683,
              words[1].bigEndian == 3_007_000, (512...65536).contains(pageSize),
              pageSize.nonzeroBitCount == 1, pageSize == mainPageSize,
              (size - 32) % off_t(frameSize) == 0 else { throw Failure.busy }

        var checksum = WALChecksum(bigEndian: magic == 0x377f0683)
        checksum.add(words, 0..<6)
        guard checksum.s0 == words[6].bigEndian, checksum.s1 == words[7].bigEndian else { throw Failure.busy }

        // Reuse one page buffer. Each frame extends the preceding checksum
        // with its first 8 bytes and page data, excluding salts and checksums.
        var frame = [UInt32](repeating: 0, count: frameSize / 4)
        var offset: off_t = 32
        var valid: off_t = 0
        while offset < size {
            guard pread(fd, &frame, frameSize, offset) == frameSize else { throw Failure.busy }
            // A checkpoint can leave whole frames from an earlier generation.
            if frame[2] != words[4] || frame[3] != words[5] { break }
            checksum.add(frame, 0..<2)
            checksum.add(frame, 6..<frame.count)
            guard checksum.s0 == frame[4].bigEndian, checksum.s1 == frame[5].bigEndian else { throw Failure.busy }
            valid += 1
            offset += off_t(frameSize)
        }
        guard valid >= committed else { throw Failure.busy }
    }

    private static func stage(_ path: String, in folder: URL) throws -> Bool {
        let flags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY
        let main = Darwin.open(path, flags)
        guard main >= 0 else {
            if errno == ENOENT { throw Failure.absent }
            throw Failure.unsafe
        }
        defer { Darwin.close(main) }
        func metadata(_ fd: Int32) throws -> stat {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.unsafe }
            return info
        }
        func unchanged(_ name: String, _ before: stat) -> Bool {
            var after = stat()
            return lstat(name, &after) == 0 && before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
                before.st_size == after.st_size && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
                before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        }
        func sidecar(_ suffix: String) throws -> Bool {
            var info = stat()
            if lstat(path + suffix, &info) != 0 {
                guard errno == ENOENT else { throw Failure.unsafe }
                return false
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.unsafe }
            return true
        }

        func checkJournal() throws {
            guard try sidecar("-journal") else { return }
            let fd = Darwin.open(path + "-journal", flags)
            guard fd >= 0 else { throw Failure.busy }
            defer { Darwin.close(fd) }
            let size = try metadata(fd).st_size
            if size == 0 { return } // TRUNCATE
            var header = [UInt8](repeating: 0, count: 28)
            let count = pread(fd, &header, header.count, 0)
            guard count >= 8 else { throw Failure.busy }
            let magic: [UInt8] = [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7]
            if header.starts(with: magic) { throw Failure.busy }
            // PERSIST clears the header at commit. Before the first sync a
            // writer may have zero magic but a populated nonce and page size.
            guard header.prefix(count).allSatisfy({ $0 == 0 }) else { throw Failure.busy }
        }

        let before = try metadata(main)
        let hasWAL = try sidecar("-wal")
        let hasSHM = try sidecar("-shm")
        try checkJournal()
        guard !hasWAL || hasSHM else { throw Failure.busy }
        let wal = hasWAL ? Darwin.open(path + "-wal", flags) : -1
        defer { if wal >= 0 { Darwin.close(wal) } }
        if hasWAL && wal < 0 { throw Failure.busy }
        let walBefore = hasWAL ? try metadata(wal) : nil
        if let walBefore {
            let shm = Darwin.open(path + "-shm", flags)
            guard shm >= 0 else { throw Failure.busy }
            defer { Darwin.close(shm) }
            _ = try metadata(shm)
            try validateWAL(wal, size: walBefore.st_size, main: main, shm: shm)
        }
        let output = folder.appendingPathComponent("snapshot.sqlite").path
        try copy(main, to: output)
        if let walBefore {
            try copy(wal, to: output + "-wal")
            guard unchanged(path + "-wal", walBefore) else { throw Failure.busy }
        }
        // Drop a torn pair if a checkpoint, replacement or append raced us.
        try checkJournal()
        guard try sidecar("-wal") == hasWAL,
              try sidecar("-shm") == hasSHM, unchanged(path, before) else { throw Failure.busy }
        return hasWAL
    }

    init(_ home: URL, _ relative: String, temporaryDirectory: URL) throws {
        guard home.isFileURL, temporaryDirectory.isFileURL else { throw Failure.unsafe }
        let temp = Self.localPath(temporaryDirectory)
        let folder = URL(fileURLWithPath: temp).appendingPathComponent("kajo-zcode-" + UUID().uuidString)
        guard mkdir(folder.path, 0o700) == 0 else { throw Failure.unsafe }
        var handle: OpaquePointer?
        do {
            let hasWAL = try Self.stage(Self.localPath(home.appendingPathComponent(relative)), in: folder)
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_URI
            let file = folder.appendingPathComponent("snapshot.sqlite")
            let path = hasWAL ? file.path : file.absoluteString + "?immutable=1"
            guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle,
                  sqlite3_exec(handle, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN", nil, nil, nil) == SQLITE_OK
            else { throw Failure.query }
            do {
                try SQLitePolicy.verify(handle, relative == "cli/db/db.sqlite" ? .zcode : .zcodeTasks, home.appendingPathComponent(relative))
            } catch { throw Failure.query }
            self.db = handle
            self.folder = folder
        } catch {
            SQLitePolicy.close(handle)
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    deinit {
        SQLitePolicy.close(db)
        try? FileManager.default.removeItem(at: folder)
    }

    // All table and column names come from constants below, never from records.
    func rows(_ sql: String, _ values: [String] = [], through last: ((ZRow) -> Bool)? = nil) throws -> [ZRow] {
        var stmt: OpaquePointer?
        let code = SQLitePolicy.prepare(db, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        func failure(_ rc: Int32) -> Failure { rc == SQLITE_BUSY || rc == SQLITE_LOCKED ? .busy : .query }
        guard code == SQLITE_OK, let stmt else { throw failure(code) }
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw Failure.query }
        }
        var result = [ZRow]()
        while true {
            let rc = SQLitePolicy.step(stmt)
            if rc == SQLITE_DONE { return result }
            guard rc == SQLITE_ROW else { throw failure(rc) }
            var row = ZRow()
            for i in 0..<sqlite3_column_count(stmt) {
                guard let bytes = sqlite3_column_text(stmt, i) else { continue }
                let count = Int(sqlite3_column_bytes(stmt, i))
                guard count <= 2_097_152, let value = String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8),
                      !value.isEmpty, !value.contains("\0") else { continue }
                row[String(cString: sqlite3_column_name(stmt, i))] = value
            }
            result.append(row)
            if last?(row) == true { return result }
        }
    }

    func columns(_ table: String) -> Set<String> {
        SQLitePolicy.columns(db, table)
    }

    // Only the desktop task index describes named projects. CLI project IDs
    // describe repositories and must never be joined to this table.
    private func namedProjects() throws -> [ZRow] {
        try rows("""
            WITH linked AS (
                SELECT task_id, project_id FROM tasks
                GROUP BY task_id
                HAVING count(*)=1 AND host_id='local' AND archived=0 AND deleted=0
                   AND coalesce(cli_deleted,0)=0 AND project_id IS NOT NULL AND project_id!=''
            ), named AS (
                SELECT project_id, name FROM projects
                GROUP BY project_id
                HAVING count(*)=1 AND host_id='local' AND deleted=0 AND deleted_at IS NULL
                   AND name_overridden=1
            ), roots AS (
                SELECT project_id, root_path FROM project_roots WHERE is_primary=1
                GROUP BY project_id HAVING count(*)=1
            )
            SELECT linked.task_id, named.name, roots.root_path FROM linked
            JOIN named USING (project_id) JOIN roots USING (project_id)
            """)
    }

    func tasks() throws -> [String: ZCodeTask] {
        var result = [String: ZCodeTask]()
        let fields = columns("tasks")
        guard fields.contains("task_id") else { throw Failure.query }
        let names = ["task_id","title","title_overridden","archived","deleted","cli_deleted","unread_at","task_status","updated_at"]
        let local = fields.contains("host_id") ? " WHERE host_id IS NULL OR host_id='local'" : ""
        for row in try rows("SELECT " + names.filter(fields.contains).joined(separator: ",") + " FROM tasks" + local) {
            guard let id = row["task_id"] else { continue }
            var task = result[id] ?? ZCodeTask()
            let renamed = row["title_overridden"] == "1"
            if let title = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty, renamed || task.title == nil {
                task.title = title
                task.renamed = renamed
            }
            if ["archived","deleted","cli_deleted"].contains(where: { row[$0] == "1" }) { task.hidden = true }
            if fields.contains("unread_at") {
                if let receipt = row.date("unread_at") {
                    task.hasReceipt = true
                    task.unreadAt = max(receipt, task.unreadAt ?? .distantPast)
                } else if row["unread_at"] == nil || row["unread_at"] == "0" {
                    task.hasReceipt = true
                }
            }
            if task.updated == nil || (row.date("updated_at") ?? .distantPast) >= (task.updated ?? .distantPast) {
                task.updated = row.date("updated_at")
                task.status = row["task_status"]
            }
            result[id] = task
        }
        // Missing optional tables or columns disable membership only.
        if fields.isSuperset(of: ["project_id","host_id","archived","deleted","cli_deleted"]),
           SQLitePolicy.hasTable(db, "projects"), SQLitePolicy.hasTable(db, "project_roots"),
           let projects = try? namedProjects() {
            for row in projects {
                guard let id = row["task_id"] else { continue }
                result[id]?.project = ProjectRoot(row["root_path"], name: row["name"])
            }
        }
        return result
    }

    func sessions(_ tasks: [String: ZCodeTask], now: Date, history: HistoryBatch?, blocked: Set<String>,
                  onPartial: () -> Void, onHidden: (String) -> Void) throws -> [AgentSession] {
        let fields = columns("session")
        guard fields.contains("id"), !fields.isDisjoint(with: ["time_created","time_updated"]) else { throw Failure.query }
        let links = columns("session_task_link")
        let unverifiedLinks = SQLitePolicy.invalidTable(db, "session_task_link")
        if unverifiedLinks { onPartial() }
        let linked = links.isSuperset(of: ["child_session_id","parent_session_id"])
            ? "(SELECT parent_session_id FROM session_task_link WHERE child_session_id=s.id LIMIT 1)" : "NULL"
        let messages = columns("message")
        guard messages.contains("session_id") else { throw Failure.query }
        let said = " WHERE EXISTS (SELECT 1 FROM message WHERE session_id=s.id)"
        let names = ["id","title","title_source","directory","path","parent_id","task_type","time_created","time_updated","time_archived","time_deleted"]
        let selection = names.filter(fields.contains).joined(separator: ",")
        let transcript = ZCodeTranscript(self, messages: messages, full: history != nil)
        var result = [AgentSession]()
        var seen = Set<String>()
        for row in try rows("SELECT \(selection), \(linked) AS linked FROM session s" + said) {
            guard let id = row["id"], seen.insert(id).inserted, tasks[id]?.hidden != true else { continue }
            if row.date("time_archived") != nil || row.date("time_deleted") != nil {
                onHidden(id)
                continue
            }
            guard !blocked.contains(id) else { continue }
            guard let at = [row.date("time_created"),row.date("time_updated")].compactMap({ $0 }).max(),
                  now.timeIntervalSince(at) <= 30 * 86400 else { continue }
            let kind = row["task_type"] ?? ""
            if !["interactive","fork","workflow_parent"].contains(kind) {
                if unverifiedLinks { continue }
                if let parent = row["parent_id"] ?? row["linked"], parent != id { continue }
            }
            let task = tasks[id]
            if let history {
                if history.wants(id, client: task == nil ? .cli : .desktop) {
                    try? transcript.readHistory(id, batch: history)
                }
                continue
            }
            let own = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let useTask = task?.renamed == true || row["title_source"] == "default" || ["","Untitled session","New session"].contains(own)
            let preferred = useTask ? task?.title : own
            let title = CardContent.name(preferred) ?? (try? transcript.firstRequest(id)) ?? ""
            let cwd = row["directory"] ?? row["path"] ?? ""
            let turn = transcript.latest(id, task: task, now: now)
            let updated = turn.updated ?? at
            let stale = turn.phase == .running && now.timeIntervalSince(updated) > 900
            result.append(AgentSession(provider: .zcode, id: id, client: task == nil ? .cli : .desktop,
                title: String(title.prefix(512)), cwd: cwd, turnID: turn.id,
                phase: stale ? .unknown : turn.phase.verifiedWait(since: updated, now: now), message: turn.message, read: task?.read(for: turn) ?? .unknown,
                started: turn.started, updated: updated, targetURL: ZCodeAdapter.link(cwd)?.absoluteString,
                prompt: turn.prompt, activity: turn.activity, registeredProject: task?.project))
        }
        return result.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated }
    }
}

private struct ZCodeTurn {
    var id: String?
    var phase = AgentPhase.unknown
    var message = ""
    var activity: AgentActivity?
    var prompt: String?
    var started: Date?
    var updated: Date?

    static func status(_ raw: String?) -> AgentPhase {
        switch raw?.lowercased() {
        case "running","in_progress","pending","tool-calls","tool_calls": return .running
        case "stop","completed","success","done","end_turn","length": return .completed
        case "approval","waiting_for_approval","permission_required","pending_approval","awaiting_permission": return .approval
        case "question","waiting_for_input","awaiting_input","askuserquestion": return .question
        case "error","failed","failure","content-filter": return .failed
        case "interrupted","aborted","canceled","cancelled","aborterror","messageabortederror": return .interrupted
        default: return .unknown
        }
    }
}

private struct ZCodeTranscript {
    let store: ZCodeStore
    let messagesSQL: String?
    let firstMessagesSQL: String?
    let partsSQL: String?
    let usageSQL: String?
    let scopeParts: Bool

    init(_ db: ZCodeStore, messages: Set<String>, full: Bool = false) {
        store = db
        let parts = db.columns("part")
        let usage = db.columns("turn_usage")
        func order(_ columns: Set<String>, message: Bool) -> String {
            var keys = ["sequence","time_created","id"].filter(columns.contains)
            if message && !columns.contains("sequence") { keys.insert("rowid", at: 0) }
            return keys.map { $0 + " DESC" }.joined(separator: ",")
        }
        func times(_ columns: Set<String>) -> String {
            ["time_created","time_updated"].filter(columns.contains).map { ", " + $0 }.joined()
        }

        // A non-public flag anywhere vetoes a visible flag elsewhere. Apply
        // this before selecting the body, to both messages and their parts.
        let visible = ["$", "$.metadata", "$.semantics"].flatMap { prefix in
            ["visibility", "uiVisibility"].map { key in
                "lower(trim(coalesce(data->>'\(prefix).\(key)','visible'))) IN ('visible','public','user','user-visible','ui','ui-only','both')"
            }
        }.joined(separator: " AND ")

        // Project only lifecycle metadata and public text. Never return reasoning,
        // tool input/output, error bodies or model context from SQLite.
        let projection = messages.isSuperset(of: ["id","session_id","data"]) ? """
            SELECT id\(times(messages)), data->>'$.role' AS role,
              data->>'$.anchor.turnId' AS turn, data->>'$.parentID' AS parent, data->>'$.time.created' AS created,
              data->>'$.time.completed' AS completed, data->>'$.finish' AS finish,
              data->>'$.error.name' AS error_name, json_type(data,'$.error') AS error_type,
              json_type(data,'$.semantics') AS semantics,
              data->>'$.semantics.kind' AS kind, data->>'$.semantics.origin' AS origin
            FROM message WHERE session_id=? AND CASE WHEN json_valid(data) THEN
              json_type(data)='object' AND json_type(data,'$.role')='text'
              AND data->>'$.role' IN ('user','assistant') AND \(visible) AND CASE WHEN json_type(data,'$.semantics')='object' THEN
                data->>'$.semantics.uiVisibility'='visible' AND data->>'$.semantics.kind' IS NOT 'timeline_event'
              ELSE data->>'$.synthetic' IS NOT 1 END
            ELSE 0 END
            """ : nil
        let ordering = order(messages, message: true)
        messagesSQL = projection.map { $0 + " ORDER BY " + ordering }
        firstMessagesSQL = projection.map {
            $0 + " AND CASE WHEN json_valid(data) THEN data->>'$.role'='user' ELSE 0 END ORDER BY "
                + ordering.replacingOccurrences(of: " DESC", with: " ASC") + " LIMIT 8"
        }
        scopeParts = parts.contains("session_id")
        let session = scopeParts ? " AND session_id=?" : ""
        let body = full ? "data->>'$.text'" : "substr(data->>'$.text',1,2048)"
        partsSQL = parts.isSuperset(of: ["id","message_id","data"]) ? """
            SELECT data->>'$.type' AS type\(times(parts)),
              CASE WHEN data->>'$.type'='text' AND json_type(data,'$.text')='text'
                THEN \(body) END AS body,
              data->>'$.state.status' AS status, data->>'$.tool' AS tool, data->>'$.callID' AS call,
              data->>'$.reason' AS reason, data->>'$.state.time.end' AS ended,
              data->>'$.time.end' AS finished, data->>'$.time.start' AS started
            FROM part WHERE message_id=?\(session) AND CASE WHEN json_valid(data) THEN
              json_type(data)='object' AND json_type(data,'$.type')='text'
              AND data->>'$.type' IN ('text','tool','step-finish') AND data->>'$.synthetic' IS NOT 1
              AND \(visible)
            ELSE 0 END ORDER BY \(order(parts, message: false))
            """ : nil
        let names = ["turn_id","status","started_at","completed_at","cancelled_by_user"].filter(usage.contains)
        usageSQL = usage.isSuperset(of: ["session_id","turn_id","started_at","status"])
            ? "SELECT \(names.joined(separator: ",")) FROM turn_usage WHERE session_id=? ORDER BY started_at DESC LIMIT 1" : nil
    }

    private func isPrompt(_ line: ZRow) -> Bool {
        line["role"] == "user" && (line["semantics"] != "object" ||
            (line["origin"] == "real_user" && ["user_prompt","slash_command"].contains(line["kind"] ?? "")))
    }

    func readHistory(_ session: String, batch: HistoryBatch) throws {
        guard let messagesSQL, let partsSQL else { return }
        let doc = HistoryDocument()
        var anchors = [String: String]()
        var current: String?
        for row in try store.rows(messagesSQL, [session]).reversed() {
            if batch.cancelled() { return }
            guard let id = row["id"] else { continue }
            let question = isPrompt(row)
            guard question || row["role"] == "assistant" else { continue }
            let key: String
            if question {
                key = row["turn"] ?? id
                current = key
            } else if let anchor = row["turn"] {
                key = anchor
            } else if let parent = row["parent"] {
                key = anchors[parent] ?? id
                if anchors[parent] == nil { doc.fragments = true }
            } else {
                key = current ?? id
                if current == nil { doc.fragments = true }
            }
            anchors[id] = key
            let parts = try store.rows(partsSQL, scopeParts ? [id, session] : [id])
            let text = parts.reversed().compactMap { $0["body"] }.joined(separator: "\n")
            doc.add(key, question: question ? text : nil, reply: question ? nil : text,
                    at: row.date("created") ?? row.date("time_created"))
        }
        batch.emit(session, doc)
    }

    func firstRequest(_ session: String) throws -> String? {
        guard let firstMessagesSQL, let partsSQL else { return nil }
        for row in try store.rows(firstMessagesSQL, [session]) where isPrompt(row) {
            guard let id = row["id"] else { continue }
            let parts = try store.rows(partsSQL, scopeParts ? [id, session] : [id])
            if let first = CardContent.firstRequest(parts.reversed().compactMap { $0["body"] }.joined(separator: " ")) {
                return first
            }
        }
        return nil
    }

    func latest(_ session: String, task: ZCodeTask?, now: Date) -> ZCodeTurn {
        // Sequence orders events, not turns. Stop the SQLite cursor at the
        // newest human prompt, regardless of how many late events precede it.
        let lines = messagesSQL.flatMap { try? store.rows($0, [session], through: isPrompt) } ?? []
        let prompt = lines.last.flatMap { isPrompt($0) ? $0 : nil }
        let usage = usageSQL.flatMap { try? store.rows($0, [session]).first }
        let promptStart = prompt?.date("created") ?? prompt?.date("time_created")
        let usageStart = usage?.date("started_at")
        let newerUsage = usage?["turn_id"] != nil && usage?["turn_id"] != prompt?["turn"] &&
            (prompt == nil || (usageStart ?? .distantPast) > (promptStart ?? .distantFuture))
        var turn = ZCodeTurn()
        turn.id = newerUsage ? usage?["turn_id"] : prompt?["turn"]
        if turn.id == nil { turn.id = lines.lazy.compactMap { $0["turn"] }.first }
        if turn.id == nil { turn.id = prompt?["id"] }
        turn.started = newerUsage ? usageStart : promptStart
        var foundPhase = false
        var resolvedCalls = Set<String>()
        var waiting = Set<AgentPhase>()
        for line in lines {
            guard let id = line["id"], let role = line["role"], role == "assistant" || role == "user" else { continue }
            let created = line.date("created") ?? line.date("time_created")
            if let anchor = line["turn"] {
                guard anchor == turn.id else { continue }
            } else {
                // Pre-anchor databases rely on the prompt boundary and parent.
                if newerUsage && (created ?? .distantPast) < (turn.started ?? .distantPast) { continue }
                if let parent = line["parent"], let prompt, parent != prompt["id"] { continue }
            }
            let parts = partsSQL.flatMap { try? store.rows($0, scopeParts ? [id, session] : [id]) } ?? []
            if isPrompt(line), !newerUsage {
                turn.prompt = parts.reversed().compactMap { $0["body"] }.joined(separator: " ")
            }
            if role == "assistant", turn.message.isEmpty {
                let text = parts.lazy.compactMap { $0["body"]?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                turn.message = String((text ?? "").prefix(4000))
            }
            // Both queries walk newest first. Only a later terminal event
            // for this exact call can consume an earlier pending request.
            for part in parts where role == "assistant" && part["type"] == "tool" {
                let status = ZCodeTurn.status(part["status"])
                if let call = part["call"] {
                    if resolvedCalls.contains(call) { continue }
                    if [.completed,.failed,.interrupted].contains(status) {
                        resolvedCalls.insert(call)
                        continue
                    }
                }
                if let request = requestPhase(part, status) {
                    let requestTime = part.date("time_updated") ?? part.date("started") ??
                        part.date("time_created") ?? line.date("time_updated") ?? created
                    waiting.insert(request.verifiedWait(since: requestTime, now: now))
                    if let call = part["call"] { resolvedCalls.insert(call) }
                } else if !foundPhase, turn.activity == nil, part["ended"] == nil,
                          ["running", "in_progress"].contains(part["status"]?.lowercased() ?? "") {
                    turn.activity = .tool(part["tool"])
                }
            }
            if !foundPhase && (role == "assistant" || isPrompt(line)) {
                foundPhase = true
                let dates = [created,line.date("completed"),line.date("time_updated")] +
                    parts.flatMap { p in ["ended","finished","started","time_created","time_updated"].map { p.date($0) } }
                turn.updated = dates.compactMap { $0 }.max()
                turn.phase = role == "user" ? .running : phase(line, parts)
            }
        }
        if !turn.phase.isTerminal {
            if waiting.contains(.approval) { turn.phase = .approval }
            else if waiting.contains(.question) { turn.phase = .question }
            else if waiting.contains(.unknown) && turn.phase.isWaiting { turn.phase = .unknown }
        }
        var runningUsage = false
        if let usage, let start = usageStart, let usageID = usage["turn_id"],
           usageID == turn.id || (turn.id == nil && start >= (turn.started ?? .distantPast)) {
            turn.id = usageID
            turn.started = turn.started ?? start
            let status = usage["cancelled_by_user"] == "1" ? AgentPhase.interrupted : ZCodeTurn.status(usage["status"])
            runningUsage = status == .running
            if status != .unknown && (!runningUsage || turn.phase == .unknown) {
                turn.phase = status
            }
            turn.updated = max(turn.updated ?? start, usage.date("completed_at") ?? start)
        }
        if let task {
            let status = ZCodeTurn.status(task.status)
            let newer = (task.updated ?? .distantPast) >= (turn.updated ?? .distantPast)
            // Task timestamps can reflect the late completion of another
            // turn. A prompt establishes the new turn before usage is written.
            let request = status == .approval || status == .question
            let scoped = prompt != nil || runningUsage
            let refine = newer && turn.phase == .running && status != .running && (request || !scoped)
            if status != .unknown && (turn.phase == .unknown || refine) {
                turn.phase = status
                turn.updated = task.updated ?? turn.updated
            }
        }
        return turn
    }

    private func requestPhase(_ part: ZRow, _ status: AgentPhase) -> AgentPhase? {
        if status == .approval || status == .question { return status }
        guard status == .running else { return nil }
        switch part["tool"]?.lowercased() {
        case "askuserquestion","question","ask_user_question": return .question
        case "exitplanmode","permission","requestapproval": return .approval
        default: return nil
        }
    }

    private func phase(_ line: ZRow, _ parts: [ZRow]) -> AgentPhase {
        if let error = line["error_type"], error != "null" {
            return ZCodeTurn.status(line["error_name"]) == .interrupted ? .interrupted : .failed
        }
        let finish = ZCodeTurn.status(line["finish"] ?? parts.first { $0["type"] == "step-finish" }?["reason"])
        if finish != .unknown && finish != .running { return finish }
        if finish == .running || line.date("completed") == nil { return .running }
        return .completed
    }
}

extension ZCodeAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws {
        _ = try? read(history: batch)
    }
}
