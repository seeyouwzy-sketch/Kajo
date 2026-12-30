import Darwin
import Foundation
import SQLite3

extension SourceIssue {
    static func sqlite(_ db: OpaquePointer?) -> SourceIssue {
        switch sqlite3_errcode(db) {
        case SQLITE_ERROR, SQLITE_SCHEMA, SQLITE_CORRUPT, SQLITE_NOTADB: return .incompatible
        default: return .unavailable
        }
    }
}

/// Opens an external SQLite database in strict zero-side-effect read-only mode.
/// - No WAL: opens with `immutable=1` so SQLite never creates `-wal`/`-shm` files
///   (even for cleanly closed WAL-mode databases).
/// - Active WAL + SHM: opens with `readonly_shm=1` and wraps `xShmMap` to return
///   `SQLITE_READONLY` so neither cross-process nor same-process readers ever
///   modify SHM read-mark bytes (e.g., offset 104).
/// - Rejects symlinks, special files, and rollback hot journals.
final class ReadOnlySQLiteConnection {
    enum FileKind { case missing, regular, unsafe }

    let url: URL
    let handle: OpaquePointer
    private var methods: UnsafeMutablePointer<sqlite3_io_methods>?
    private var closed = false

    static func fileStatus(_ path: String) -> FileKind {
        var info = stat()
        if lstat(path, &info) != 0 {
            return errno == ENOENT ? .missing : .unsafe
        }
        return (info.st_mode & S_IFMT) == S_IFREG ? .regular : .unsafe
    }

    init?(url: URL, busyTimeoutMs: Int32 = 200, rechecking: Bool = false) {
        guard rechecking || SQLitePolicy.allowed else { return nil }
        let path = url.path
        guard Self.fileStatus(path) == .regular else { return nil }
        let wal = Self.fileStatus(path + "-wal")
        let shm = Self.fileStatus(path + "-shm")
        let journal = Self.fileStatus(path + "-journal")
        guard wal != .unsafe, shm != .unsafe, journal == .missing else { return nil }
        // If a live WAL exists without SHM, refuse creating SHM in the source directory.
        if wal == .regular && shm == .missing { return nil }

        let mode = wal == .missing ? "immutable=1" : "readonly_shm=1"
        let uri = URL(fileURLWithPath: path).absoluteString + "?mode=ro&" + mode
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { SQLitePolicy.close(db) }
            return nil
        }

        if wal == .regular {
            var file: UnsafeMutablePointer<sqlite3_file>?
            guard sqlite3_file_control(db, "main", SQLITE_FCNTL_FILE_POINTER, &file) == SQLITE_OK,
                  let file, let original = file.pointee.pMethods, original.pointee.iVersion == 3,
                  original.pointee.xShmMap != nil else {
                SQLitePolicy.close(db)
                return nil
            }
            let table = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 2)
            table.initialize(repeating: original.pointee, count: 2)
            table.pointee.xShmMap = { file, page, size, _, output in
                guard let map = file?.pointee.pMethods?[1].xShmMap else { return SQLITE_IOERR }
                let result = map(file, page, size, 0, output)
                return result == SQLITE_OK ? SQLITE_READONLY : result
            }
            file.pointee.pMethods = UnsafePointer(table)
            self.methods = table
        }

        sqlite3_busy_timeout(db, busyTimeoutMs)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 16 * 1024 * 1024)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY;",
                           nil, nil, nil) == SQLITE_OK else {
            SQLitePolicy.close(db)
            if let methods = self.methods {
                methods.deinitialize(count: 2)
                methods.deallocate()
                self.methods = nil
            }
            return nil
        }
        self.url = url
        self.handle = db
    }

    func close() {
        guard !closed else { return }
        closed = true
        SQLitePolicy.close(handle)
        if let methods {
            methods.deinitialize(count: 2)
            methods.deallocate()
            self.methods = nil
        }
    }

    deinit {
        close()
    }
}
