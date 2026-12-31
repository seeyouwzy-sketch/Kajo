import AppKit
import Darwin
import CryptoKit

struct KimiConnection: Equatable {
    var desktop = 0
    var cli = 0

    init(_ snapshot: MultiAgentSnapshot? = nil) {
        guard let status = snapshot?.statuses.first(where: { $0.provider == .kimi }),
              !status.failed else { return }
        desktop = status.desktopCount
        cli = status.cliCount
    }

    var connected: Bool { desktop + cli > 0 }
    var caption: String {
        var parts = [String]()
        if desktop > 0 { parts.append("桌面只读同步 \(desktop) 条") }
        if cli > 0 { parts.append("CLI \(cli) 条") }
        return parts.joined(separator: " · ")
    }
}

final class KimiAdapter: AgentStream {
    private(set) var snapshotIssue: SourceIssue?
    private(set) var confirmedHiddenIDs = Set<String>()
    private var observedRoots = Set<URL>()
    let provider: AgentProvider = .kimi
    static let desktopBundle = "com.kimi.code.desktop"
    private let roots: [URL]
    private let now: () -> Date
    private let locateDesktop: (String) -> URL?
    private var readers = [String: KimiReader]()

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let override = getenv("KIMI_CODE_HOME").flatMap { String(validatingUTF8: $0) }
        self.init(sessionRoots: Self.locations(home: home, override: override))
    }

    static func locations(home: URL, override: String?) -> [URL] {
        let code = override.flatMap { path -> URL? in
            guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        } ?? home.appendingPathComponent(".kimi-code", isDirectory: true)
        return [code.appendingPathComponent("sessions", isDirectory: true)]
    }

    init(sessionRoots: [URL], now: @escaping () -> Date = Date.init,
         locateDesktop: @escaping (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) {
        self.locateDesktop = locateDesktop
        roots = sessionRoots
        self.now = now
    }

    func pollStream() throws -> [StreamedSession] {
        snapshotIssue = nil
        confirmedHiddenIDs.removeAll(keepingCapacity: true)
        let date = now()
        var keep = [String: KimiReader]()
        var sessions = [String: StreamedSession]()
        var ambiguous = Set<String>()
        for root in roots {
            guard let directory = KimiDirectory(root: root) else {
                if observedRoots.contains(root) { snapshotIssue = .partial }
                continue
            }
            observedRoots.insert(root)
            let projects = KimiDirectory.managedProjects(for: root)
            directory.visit(unreadable: { self.snapshotIssue = .partial },
                            hidden: { self.confirmedHiddenIDs.insert($0) }) { id, projectID, file, state in
                let key = file.path
                let reader = readers[key] ?? KimiReader()
                guard var item = reader.read(file, id: id, state: state, now: date)
                else {
                    // A newly rotated file can be empty while the session still
                    // exists. It cannot disprove an independently observed Hook.
                    snapshotIssue = .partial
                    return
                }
                keep[key] = reader
                if let projectID, ["projectId", "project_id"].allSatisfy({
                    state[$0] == nil || state[$0] as? String == projectID
                }) {
                    item.registeredProject = projects[projectID]
                }
                if let old = sessions[id]?.session {
                    if old.registeredProject != item.registeredProject { ambiguous.insert(id) }
                    if old.updated >= item.updated { return }
                }
                sessions[id] = StreamedSession(item, replies: reader.replies)
            }
        }
        confirmedHiddenIDs.subtract(sessions.keys)
        for id in ambiguous { sessions[id]?.session.registeredProject = nil }
        readers = keep
        return sessions.values.sorted(by: StreamedSession.recentFirst)
    }

    // The desktop protocol accepts exactly one path segment, with no query or fragment.
    static func link(_ id: String) -> URL? {
        guard validID(id), id.utf8.count <= 128, !id.contains(".") else { return nil }
        return URL(string: "kimi-code://sessions/\(id)")
    }

    static func desktopLink(_ id: String, state: KimiObject) -> URL? {
        guard state["id"] as? String == id, state["clientKind"] as? String == "desktop",
              (state["visibility"] as? [String])?.contains("desktop") == true else { return nil }
        return link(id)
    }

    // Recheck the state file after a click. Cached, archived, CLI and hook-only
    // rows cannot authorize a desktop jump or create a local read receipt.
    func target(_ detail: LiveDetail) -> URL? {
        guard detail.provider == provider, detail.client == .desktop,
              let url = Self.link(detail.nativeID), detail.targetURL == url.absoluteString else { return nil }
        var matches = 0
        for root in roots {
            KimiDirectory(root: root)?.visit(only: detail.nativeID) { id, _, _, state in
                if Self.desktopLink(id, state: state) == url { matches += 1 }
            }
        }
        return matches == 1 ? url : nil
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        openVerified(detail) { completion($0 == nil) }
    }

    func openVerified(_ detail: LiveDetail, completion: @escaping (JumpIssue?) -> Void) {
        guard detail.provider == provider, detail.client == .desktop,
              let url = Self.link(detail.nativeID), detail.targetURL == url.absoluteString
        else { completion(.sourceUnavailable); return }
        guard let app = locateDesktop(Self.desktopBundle), app.isFileURL,
              Bundle(url: app)?.bundleIdentifier == Self.desktopBundle
        else { completion(.unavailable); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let target = self.target(detail)
            DispatchQueue.main.async {
                guard target == url else { completion(.sourceUnavailable); return }
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { running, error in
                    DispatchQueue.main.async { completion(error == nil && running?.bundleIdentifier == Self.desktopBundle ? nil : .unavailable) }
                }
            }
        }
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix(".") && id.utf8.count <= 255 &&
            id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 }
    }
}

// Open relative to pinned directory descriptors so a rename or link swap cannot
// redirect a subsequent read. Never enumerate outside the two session levels.
private final class KimiDirectory {
    let fd: Int32
    let path: String
    private static let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK

    convenience init?(root: URL) {
        guard root.isFileURL, !root.pathComponents.contains(".."),
              !root.pathComponents.contains(where: { $0.lowercased() == "credentials" }) else { return nil }
        // macOS uses these system aliases for temporary directories.
        let path = root.path
        let absolute = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        self.init(fd: Darwin.open(absolute, Self.flags | O_DIRECTORY), path: absolute)
    }

    private init?(fd: Int32, path: String) {
        guard fd >= 0 else { return nil }
        self.fd = fd
        self.path = path
    }

    deinit { close(fd) }

    private func child(_ name: String) -> KimiDirectory? {
        KimiDirectory(fd: openat(fd, name, Self.flags | O_DIRECTORY), path: path + "/" + name)
    }

    private func names(_ unreadable: () -> Void) -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { unreadable(); return [] }
        guard let dir = fdopendir(copy) else { close(copy); unreadable(); return [] }
        defer { closedir(dir) }
        var names = [String]()
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { unreadable() }
                break
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if !name.hasPrefix("."), !["credentials", "agents", "subagents", "sub-agents"].contains(name.lowercased()) {
                names.append(name)
            }
        }
        return names.sorted()
    }

    private func exists(_ name: String) -> Bool {
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 || errno != ENOENT
    }

    private func file(_ name: String) -> KimiFile? {
        let descriptor = openat(fd, name, Self.flags)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            close(descriptor)
            return nil
        }
        return KimiFile(handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true),
                        path: path + "/" + name, info: info)
    }

    // Kimi Code v2 stores sessions under sessions/<projectId>/<sessionId>.
    // This key is local to this home. Never match against cwd or additionalDirs.
    static func managedProjects(for sessions: URL) -> [String: ProjectRoot] {
        guard sessions.lastPathComponent == "sessions",
              let directory = KimiDirectory(root: sessions.deletingLastPathComponent()),
              let file = directory.file("projects.json"), file.info.st_size <= 8_388_608,
              let bytes = try? file.handle.read(upToCount: 8_388_609), bytes.count == file.info.st_size,
              let index = try? JSONSerialization.jsonObject(with: bytes) as? KimiObject,
              index["schema_version"] as? Int == 2,
              let projects = index["projects"] as? [String: KimiObject],
              let removed = index["deleted_project_ids"] as? [String] else { return [:] }
        let deleted = Set(removed)
        var named = [String: ProjectRoot]()
        for (id, entry) in projects where !deleted.contains(id) && entry["kind"] as? String == "managed" {
            // create() uses basename(root) when no name was supplied.
            guard let project = ProjectRoot(entry["root"] as? String, name: entry["name"] as? String),
                  project.name != (project.path as NSString).lastPathComponent else { continue }
            named[id] = project
        }
        return named
    }

    private var isSession: Bool {
        exists("agents") || exists("state.json") || exists("wire.jsonl") || exists("transcript.jsonl")
    }

    typealias Visitor = (String, String?, KimiFile, KimiObject) -> Void

    func visit(only target: String? = nil, unreadable: () -> Void = {}, hidden: (String) -> Void = { _ in },
               _ body: Visitor) {
        for name in names(unreadable) {
            guard let folder = child(name) else {
                if errno != ENOTDIR && errno != ENOENT { unreadable() }
                continue
            }
            if folder.isSession {
                if target == nil || target == name { folder.load(name, nil, unreadable, hidden, body) }
            } else if let target {
                folder.child(target)?.load(target, name, unreadable, hidden, body)
            } else {
                for id in folder.names(unreadable) {
                    guard let child = folder.child(id) else {
                        if errno != ENOTDIR && errno != ENOENT { unreadable() }
                        continue
                    }
                    child.load(id, name, unreadable, hidden, body)
                }
            }
        }
    }

    private func load(_ id: String, _ projectID: String?, _ unreadable: () -> Void,
                      _ hidden: (String) -> Void, _ body: Visitor) {
        guard KimiAdapter.validID(id) else { return }
        var state = KimiObject()
        if exists("state.json") {
            guard let source = file("state.json"), source.info.st_size <= 2_097_152,
                  let bytes = try? source.handle.read(upToCount: 2_097_153), bytes.count == source.info.st_size,
                  let object = try? JSONSerialization.jsonObject(with: bytes) as? KimiObject,
                  object["id"] == nil || object["id"] as? String == id,
                  object["version"] == nil || AgentLogFormat.number(object["version"]) == 2,
                  object["archived"] == nil || AgentLogFormat.flag(object["archived"]),
                  object["hidden"] == nil || AgentLogFormat.flag(object["hidden"])
            else { unreadable(); return }
            state = object
            if state["archived"] as? Bool == true || state["hidden"] as? Bool == true ||
                ["archivedAt", "parentId", "parent_id"].contains(where: { state[$0] != nil && !(state[$0] is NSNull) }) {
                hidden(id)
                return
            }
            if let visibility = state["visibility"] {
                guard let clients = visibility as? [String] else { unreadable(); return }
                guard !Set(clients).isDisjoint(with: ["desktop", "cli"]) else { hidden(id); return }
            }
        }
        // Never descend into any sibling of agents/main, even for archived parents.
        let main = child("agents")?.child("main") ?? self
        if let source = main.file("wire.jsonl") ?? main.file("transcript.jsonl") {
            body(id, projectID, source, state)
        } else if !state.isEmpty || main.exists("wire.jsonl") || main.exists("transcript.jsonl") {
            unreadable()
        }
    }
}

private struct KimiFile {
    let handle: FileHandle
    let path: String
    let info: stat
}

// The cursor only describes complete lines. A possibly unterminated last
// record belongs to the displayed snapshot, never to the next append.
private final class KimiReader {
    private struct Cursor {
        var offset = 0
        var prefix: SHA256.Digest?
        var wire = KimiWire()
    }

    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let mtime: Int
        let mtimeNS: Int
        let ctime: Int
        let ctimeNS: Int

        init?(_ fd: Int32) {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_nlink == 1,
                  info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = Int(info.st_size)
            mtime = info.st_mtimespec.tv_sec
            mtimeNS = info.st_mtimespec.tv_nsec
            ctime = info.st_ctimespec.tv_sec
            ctimeNS = info.st_ctimespec.tv_nsec
        }

        var modified: Date {
            Date(timeIntervalSince1970: Double(mtime) + Double(mtimeNS) / 1e9)
        }
    }

    private(set) var replies: ReplyStream?
    private var cursor = Cursor()

    func read(_ file: KimiFile, id: String, state: KimiObject, now: Date) -> AgentSession? {
        let fd = file.handle.fileDescriptor
        // Allocate once per scan, not once per chunk or per cached session.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65536, alignment: 16)
        defer { buffer.deallocate() }
        for _ in 0..<3 {
            guard let before = Version(fd) else { break }
            var candidate = cursor
            do {
                let (wire, digest) = try scan(fd, size: before.size, buffer: buffer, cursor: &candidate)
                // Verify all bytes, including the uncommitted tail. Metadata alone
                // can miss same-size edits on filesystems with coarse timestamps.
                guard Version(fd) == before,
                      try hashPrefix(fd, count: before.size, buffer: buffer).finalize() == digest,
                      Version(fd) == before else { continue }
                cursor = candidate
                let result = wire.session(id: id, state: state, modified: before.modified, now: now)
                replies = result?.phase == .running ? wire.replies : nil
                return result
            } catch is AgentLogFormat.Failure {
                cursor=Cursor()
                replies=nil
                return nil
            } catch {
                // A concurrent truncate can cause a short read. Retry from
                // the last verified cursor, never from the partial candidate.
                continue
            }
        }
        // A concurrently rewritten file is not evidence for the previous
        // approval. A subsequent poll will re-read a stable version.
        replies = nil
        return nil
    }

    private func readChunk(_ fd: Int32, at offset: Int, remaining: Int,
                           buffer: UnsafeMutableRawBufferPointer) throws -> UnsafeRawBufferPointer {
        var count: Int
        repeat {
            count = pread(fd, buffer.baseAddress, min(buffer.count, remaining), off_t(offset))
        } while count < 0 && errno == EINTR
        guard count > 0 else { throw CocoaError(.fileReadUnknown) }
        return UnsafeRawBufferPointer(start: buffer.baseAddress, count: count)
    }

    private func hashPrefix(_ fd: Int32, count: Int, buffer: UnsafeMutableRawBufferPointer) throws -> SHA256 {
        var hash = SHA256()
        var position = 0
        while position < count {
            let chunk = try readChunk(fd, at: position, remaining: count - position, buffer: buffer)
            hash.update(bufferPointer: chunk)
            position += chunk.count
        }
        return hash
    }

    private func scan(_ fd: Int32, size: Int, buffer: UnsafeMutableRawBufferPointer,
                      cursor: inout Cursor) throws -> (KimiWire, SHA256.Digest) {
        var hash = SHA256()
        if let prefix = cursor.prefix, cursor.offset <= size {
            hash = try hashPrefix(fd, count: cursor.offset, buffer: buffer)
            if hash.finalize() != prefix {
                cursor = Cursor()
                hash = SHA256()
            }
        } else {
            cursor = Cursor()
        }
        var position = cursor.offset
        var line = Data()
        var oversized = false
        while position < size {
            let chunk = try readChunk(fd, at: position, remaining: size - position, buffer: buffer)
            // Bound Foundation temporaries from decoding many JSON objects too.
            try autoreleasepool {
                var start = 0
                while start < chunk.count {
                    let bytes = chunk.baseAddress!.advanced(by: start)
                    let newline = memchr(bytes, 10, chunk.count - start)
                    let length = newline.map { bytes.distance(to: UnsafeRawPointer($0)) } ?? (chunk.count - start)
                    if line.count + length > 2_097_152 {
                        if line.first==123 {throw AgentLogFormat.Failure.incompatible}
                        oversized = true
                    }
                    if !oversized { line.append(bytes.assumingMemoryBound(to: UInt8.self), count: length) }
                    guard newline != nil else { break }
                    if !oversized,let row=try AgentLogFormat.kimi.decode(line) {try cursor.wire.consumeRecord(row)}
                    line.removeAll(keepingCapacity: true)
                    oversized = false
                    start += length + 1
                }
                if start > 0 {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: chunk[..<start]))
                    cursor.offset = position + start
                    cursor.prefix = hash.finalize()
                }
                if start < chunk.count {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: chunk[start...]))
                }
            }
            position += chunk.count
        }
        var final = cursor.wire
        if !oversized,let row=try AgentLogFormat.kimi.decode(line,final:true) {try final.consumeRecord(row)}
        return (final, hash.finalize())
    }
}

extension KimiAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws {
        var newest = [String: (Date, HistoryDocument)]()
        let clock = now()
        for root in roots {
            guard let directory = KimiDirectory(root: root) else { continue }
            directory.visit { id, _, file, state in
                guard batch.wants(id) else { return }
                let doc = HistoryDocument()
                var wire = KimiWire()
                wire.history = doc
                do {
                    try HistoryLines.scan(file.path, document:doc, format:.kimi, cancelled:batch.cancelled) {row,_ in
                        try wire.consumeRecord(row)
                    }
                } catch {return}
                wire.flushHistory()
                let modified = Date(timeIntervalSince1970: Double(file.info.st_mtimespec.tv_sec))
                guard let item = wire.session(id: id, state: state, modified: modified, now: clock),
                      batch.wants(id, client: item.client),
                      newest[id].map({ $0.0 < item.updated }) ?? true else { return }
                newest[id] = (item.updated, doc)
            }
        }
        for (id, result) in newest where !batch.cancelled() { batch.emit(id, result.1) }
    }
}
