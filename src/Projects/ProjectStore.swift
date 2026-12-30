import Foundation
import Darwin
import SQLite3

// All manager indexes share the same read-only file and SQLite safeguards.
enum ProjectStore {
    typealias Object = [String:Any]

    private static func file(_ url: URL) throws -> FileHandle {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw SourceIssue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_uid == getuid() else { throw SourceIssue.unavailable }
        return handle
    }

    static func document(_ url: URL) throws -> Object {
        let handle = try file(url)
        defer { try? handle.close() }
        let limit = 32 * 1024 * 1024
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit,
              let document = try JSONSerialization.jsonObject(with: data) as? Object else { throw SourceIssue.incompatible }
        return document
    }

    static func json(_ url: URL, list: String) throws -> [Object] {
        guard let values = try document(url)[list] as? [Any] else { throw SourceIssue.incompatible }
        return values.compactMap { $0 as? Object }
    }

    static func query(_ url: URL, _ layout: SQLiteLayout, _ sql: String, row: ([String?]) -> Void) throws {
        try file(url).close()
        guard let db = ReadOnlySQLiteConnection(url: url, busyTimeoutMs: 60) else { throw SourceIssue.unavailable }
        defer { db.close() }
        try SQLitePolicy.verify(db.handle,layout,url)
        var stmt: OpaquePointer?
        guard SQLitePolicy.prepare(db.handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SourceIssue.sqlite(db.handle)
        }
        defer { sqlite3_finalize(stmt) }
        let columns = 0..<sqlite3_column_count(stmt)
        while true {
            switch SQLitePolicy.step(stmt) {
            case SQLITE_ROW:
                row(columns.map { index in
                    guard let bytes = sqlite3_column_text(stmt, index) else { return nil }
                    let count = Int(sqlite3_column_bytes(stmt, index))
                    return String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8)
                })
            case SQLITE_DONE: return
            default: throw SourceIssue.sqlite(db.handle)
            }
        }
    }

    static func documents(_ url: URL, _ layout: SQLiteLayout, _ sql: String, strict: Bool = false) throws -> [String:Any] {
        var result = [String:Any]()
        var invalid = false
        try query(url, layout, sql) { values in
            guard let name = values[0], let value = values[1],
                  let decoded = try? JSONSerialization.jsonObject(with: Data(value.utf8)) else {
                invalid = true
                return
            }
            if result[name] != nil { invalid = true }
            result[name] = decoded
        }
        if strict && invalid { throw SourceIssue.incompatible }
        return result
    }
}
