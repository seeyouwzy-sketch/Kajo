import Foundation
import SQLite3
import Darwin

struct AntigravityNote {
    var available = false
    var title = ""
    var archived = false
    var viewed: Date?

    init(_ url: URL) {
        guard let file = try? AntigravityFile(url), file.stamp.size <= 65536,
              let bytes = try? file.handle.read(upToCount: 65537), bytes.count <= 65536,
              String(data: bytes, encoding: .utf8) != nil else { return }
        available = true
        // Lex strings and comments before interpreting field names. Octal escapes
        // consume at most three digits and represent bytes, not Unicode scalars.
        var input = bytes[...]
        var fields = ""
        var caption = [UInt8]()
        while let byte = input.popFirst() {
            if byte == 35 {
                input = input.drop(while: { $0 != 10 && $0 != 13 })
                fields.append(" ")
                continue
            }
            guard byte == 34 || byte == 39 else { fields.append(Character(UnicodeScalar(byte))); continue }
            var value = [UInt8]()
            while let b = input.popFirst(), b != byte {
                guard b == 92, let escape = input.popFirst() else { value.append(b); continue }
                switch escape {
                case 110, 114: value.append(10)
                case 116: value.append(9)
                case 48...55:
                    var n = Int(escape - 48)
                    for _ in 0..<2 {
                        guard let digit = input.first, (48...55).contains(digit) else { break }
                        n = 8 * n + Int(digit - 48)
                        input = input.dropFirst()
                    }
                    if let byte = UInt8(exactly: n) { value.append(byte) }
                default: value.append(escape)
                }
            }
            if fields.range(of: #"\btitle\s*:\s*$"#, options: .regularExpression) != nil {
                caption.append(contentsOf: value)
            }
            fields.append(" ")
        }
        title = AntigravityTurn.visible(String(decoding: caption, as: UTF8.self), user: true)
        archived = fields.range(of: #"\barchived\s*:\s*(true|1)\b"#, options: .regularExpression) != nil
        guard let range = fields.range(of: #"\blast_user_view_time\s*:?\s*[\{<][^}>]*[}>]"#, options: .regularExpression) else { return }
        let body = String(fields[range])
        func number(_ key: String) -> Double? {
            guard let r = body.range(of: "\\b\(key)\\s*:\\s*[0-9]+\\b", options: .regularExpression),
                  let raw = body[r].split(separator: ":").last else { return nil }
            return Double(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let nanos = number("nanos") ?? 0
        if let seconds = number("seconds"), seconds < 253402300800, nanos < 1e9 {
            viewed = Date(timeIntervalSince1970: seconds + nanos / 1e9)
        }
    }
}

struct AntigravityWAL {
    private static let prefix = "kajo-agy-wal-"
    private static let files: Set<String> = ["session.db", "session.db-wal", "session.db-shm", "session.db-journal"]
    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private let root: URL

    init(root: URL) {
        self.root = root
        let parent = Darwin.open(root.path, Self.flags)
        guard parent >= 0 else { return }
        defer { close(parent) }
        for name in antigravityEntries(parent) ?? [] where name.hasPrefix(Self.prefix) {
            let parts = name.dropFirst(Self.prefix.count).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, String(pid) == parts[0],
                  let uuid = UUID(uuidString: String(parts[1])), uuid.uuidString == parts[1].uppercased(),
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            Self.remove(name, from: parent)
        }
    }

    func nextDirectory() -> URL {
        root.appendingPathComponent("\(Self.prefix)\(getpid())-\(UUID().uuidString)")
    }

    // Never recurse into a matched directory. Refuse unexpected content,
    // links, foreign ownership or a replaced directory entry.
    private static func remove(_ name: String, from parent: Int32) {
        let fd = openat(parent, name, flags)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var original = stat()
        guard fstat(fd, &original) == 0, original.st_uid == geteuid(),
              let entries = antigravityEntries(fd) else { return }
        for entry in entries {
            var info = stat()
            guard files.contains(entry), fstatat(fd, entry, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid() else { return }
        }
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              original.st_dev == current.st_dev, original.st_ino == current.st_ino else { return }
        for entry in entries { _ = unlinkat(fd, entry, 0) }
        _ = unlinkat(parent, name, AT_REMOVEDIR)
    }
}

// Only the workspace, parent and timestamps are needed. Never select step_payload,
// permissions, generation data or executor state.
struct AntigravityMetadata {
    var hasDatabase = false
    var child = false
    var cwd: String?
    var created: Date?
    var updated: Date?
    var turnID: String?
    var waitingStep: Int?

    init?(_ url: URL, snapshots: AntigravityWAL) throws {
        guard let file = try AntigravityFile(url) else {
            return // A transcript can exist without a database.
        }
        hasDatabase = true
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        let wal = try AntigravityFile(walURL)
        if let wal, wal.stamp.size > 0 {
            // Even mode=ro may write the source SHM. Clone stable file descriptors
            // into a private directory and let SQLite rebuild only its own WAL index.
            let fm = FileManager.default
            let dir = snapshots.nextDirectory()
            guard mkdir(dir.path, 0o700) == 0 else { return nil }
            defer { try? fm.removeItem(at: dir) }
            let fd = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            guard fclonefileat(file.handle.fileDescriptor, fd, "session.db", 0) == 0,
                  fclonefileat(wal.handle.fileDescriptor, fd, "session.db-wal", 0) == 0,
                  load(dir.appendingPathComponent("session.db"), immutable: false, original:url) else { return nil }
        } else {
            guard file.stamp.size >= 100, load(url, immutable: true, original:url) else { return nil }
        }
        // Discard a racing checkpoint, WAL rotation or new writer, and retry on
        // the next monitor poll instead of publishing uncertain parentage.
        guard try AntigravityFile(url)?.stamp == file.stamp else { return nil }
        guard try AntigravityFile(walURL)?.stamp == wal?.stamp else { return nil }
    }

    private mutating func load(_ url: URL, immutable: Bool, original:URL) -> Bool {
        var db: OpaquePointer?
        defer { SQLitePolicy.close(db) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW
        let uri = url.absoluteString + (immutable ? "?mode=ro&immutable=1" : "?mode=ro")
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK else { return false }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1 << 20)
        guard let db, (try? SQLitePolicy.verify(db,.antigravity,original)) != nil else {return false}
        @discardableResult
        func first(_ query: String, _ consume: (OpaquePointer) -> Void) -> Bool {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard SQLitePolicy.prepare(db, query, -1, &statement, nil) == SQLITE_OK,
                  let statement else { return false }
            switch SQLitePolicy.step(statement) {
            case SQLITE_ROW: consume(statement)
            case SQLITE_DONE: break
            default: return false
            }
            return true
        }
        func blob(_ stmt: OpaquePointer) -> Proto {
            guard let bytes = sqlite3_column_blob(stmt, 0) else { return Proto([]) }
            return Proto(Array(UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))[...])
        }
        // Either table can identify a child. A damaged identity source
        // cannot be treated as proof that this is a visible main session.
        guard !SQLitePolicy.invalidTable(db, "parent_references"),
              !SQLitePolicy.invalidTable(db, "trajectory_metadata_blob") else { return false }
        if SQLitePolicy.hasTable(db, "parent_references"),
           !first("SELECT 1 FROM parent_references LIMIT 1", { _ in child = true }) { return false }
        if SQLitePolicy.hasTable(db, "trajectory_metadata_blob") {
            let readable = first("SELECT data FROM trajectory_metadata_blob LIMIT 1") { stmt in
                blob(stmt).visit { key, field in
                    switch key {
                    case 1: field.visit { k, v in
                        if k == 1 || k == 2 { cwd = cwd ?? v.localPath }
                    }
                    case 2: created = field.date
                    case 5: if !field.bytes.isEmpty { child = true }
                    case 7: cwd = cwd ?? field.localPath
                    default: break
                    }
                }
            }
            guard readable else { return false }
        }
        // Step timestamps, approval and the latest user step are independent
        // supplements. Failure here must not discard an admitted transcript.
        let fields = SQLitePolicy.columns(db, "steps")
        if fields.contains("metadata") {
            let status = fields.isSuperset(of: ["step_type", "status"]) ? ",idx,step_type,status" : ""
            first("SELECT metadata\(status) FROM steps ORDER BY idx DESC LIMIT 1") { stmt in
                if !status.isEmpty, (1...3).allSatisfy({ sqlite3_column_type(stmt, Int32($0)) == SQLITE_INTEGER }),
                   sqlite3_column_int64(stmt, 2) == 132, sqlite3_column_int64(stmt, 3) == 9 {
                    waitingStep = Int(sqlite3_column_int64(stmt, 1))
                }
                blob(stmt).visit { key, value in if key == 1 { updated = value.date } }
            }
        }
        if fields.contains("step_type") {
            first("SELECT idx FROM steps WHERE step_type=14 ORDER BY idx DESC LIMIT 1") {
                turnID = "step-\(sqlite3_column_int64($0, 0))"
            }
        }
        return true
    }
}

// Narrow protobuf wire reader. Lengths are bounded by the remaining slice.
private struct Proto {
    let bytes: ArraySlice<UInt8>
    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }

    var localPath: String? {
        guard let raw = String(bytes: bytes, encoding: .utf8), raw.hasPrefix("file:///"),
              let url = URL(string: raw), url.host?.isEmpty != false else { return nil }
        return url.path
    }

    var date: Date? {
        var seconds: UInt64 = 0, nanos: UInt64 = 0
        scan { key, value, _ in
            if key == 1 { seconds = value }
            if key == 2 { nanos = value }
        }
        guard seconds > 0, seconds < 253402300800, nanos < 1_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9)
    }

    func visit(_ consume: (UInt64, Proto) -> Void) {
        scan { key, _, data in if let data { consume(key, Proto(data)) } }
    }

    private func scan(_ consume: (UInt64, UInt64, ArraySlice<UInt8>?) -> Void) {
        var rest = bytes
        func varint() -> UInt64? {
            var result: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard let b = rest.popFirst(), shift < 63 || b <= 1 else { return nil }
                result |= UInt64(b & 127) << shift
                if b < 128 { return result }
            }
            return nil
        }
        while let tag = varint(), tag >= 8 {
            switch tag & 7 {
            case 0:
                guard let value = varint() else { return }
                consume(tag >> 3, value, nil)
            case 1: rest = rest.dropFirst(8)
            case 2:
                guard let n = varint(), n <= UInt64(rest.count) else { return }
                consume(tag >> 3, 0, rest.prefix(Int(n)))
                rest = rest.dropFirst(Int(n))
            case 5: rest = rest.dropFirst(4)
            default: return
            }
        }
    }
}
