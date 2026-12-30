import AppKit
import Darwin
import CryptoKit

struct KimiConnection: Equatable {
    var desktop = 0
    var cli = 0

    init(_ snapshot: MultiAgentSnapshot? = nil) {
        guard let status = snapshot?.statuses.first(where: { $0.provider == .kimi }),
              status.issue == nil else { return }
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
    let provider: AgentProvider = .kimi
    static let desktopBundles = ["com.moonshot.kimichat", "com.kimi.code.desktop"]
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
        var code = home.appendingPathComponent(".kimi-code", isDirectory: true)
        let hasOverride = override?.hasPrefix("/") == true
        if let override, override.hasPrefix("/") {
            code = URL(fileURLWithPath: override, isDirectory: true)
        }
        var roots = [code, home.appendingPathComponent(".kimi", isDirectory: true)].map {
            $0.appendingPathComponent("sessions", isDirectory: true)
        }
        if !hasOverride {
            roots.append(home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions",
                isDirectory: true
            ))
        }
        return roots
    }

    init(sessionRoots: [URL], now: @escaping () -> Date = Date.init,
         locateDesktop: @escaping (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) {
        self.locateDesktop = locateDesktop
        roots = sessionRoots
        self.now = now
    }

    func pollStream() throws -> [StreamedSession] {
        snapshotIssue = nil
        let date = now()
        var keep = [String: KimiReader]()
        var sessions = [String: StreamedSession]()
        var ambiguous = Set<String>()
        for root in roots {
            guard let directory = KimiDirectory(root: root) else { continue }
            let titles = KimiDirectory.desktopTitles(for: root)
            let projects = KimiDirectory.managedProjects(for: root)
            directory.visit { id, projectID, file, state in
                var state = state
                if let custom = state["custom"] as? KimiObject,
                   let key = custom["conversationKey"] as? String, !key.isEmpty,
                   let title = CardContent.name(titles[key] as? String) {
                    state["title"] = title
                }
                let key = file.path
                let reader = readers[key] ?? KimiReader()
                guard var item = reader.read(file, id: id, state: state, now: date)
                else {
                    if file.info.st_size > 0 { snapshotIssue = .partial }
                    return
                }
                if reader.usedCache { snapshotIssue = .partial }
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
        for id in ambiguous { sessions[id]?.session.registeredProject = nil }
        readers = keep
        return sessions.values.sorted(by: StreamedSession.recentFirst)
    }

    // Both clients share sessions. There is no verified per-session URL scheme.
    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        guard detail.provider == .kimi, Self.validID(detail.nativeID), detail.targetURL == nil else {
            completion(false)
            return
        }
        for bundleID in Self.desktopBundles {
            guard let app = locateDesktop(bundleID), app.isFileURL,
                  Bundle(url: app)?.bundleIdentifier == bundleID else { continue }
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { running, error in
                DispatchQueue.main.async { completion(error == nil && running?.bundleIdentifier == bundleID) }
            }
            return
        }
        completion(false)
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

    private func names() -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { return [] }
        guard let dir = fdopendir(copy) else { close(copy); return [] }
        defer { closedir(dir) }
        var names = [String]()
        while let entry = readdir(dir) {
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

    // Desktop task names are keyed by conversation, never by a shared folder.
    static func desktopTitles(for sessions: URL) -> KimiObject {
        let suffix = "/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions"
        guard sessions.path.hasSuffix(suffix) else { return [:] }
        let desktop = URL(fileURLWithPath: String(sessions.path.dropLast(suffix.count)))
            .appendingPathComponent("kimi-desktop/kimi-agent")
        guard let directory = KimiDirectory(root: desktop),
              let file = directory.file("conversation-titles.json"),
              file.info.st_size <= 8_388_608,
              let bytes = try? file.handle.read(upToCount: 8_388_609), bytes.count == file.info.st_size,
              let titles = try? JSONSerialization.jsonObject(with: bytes) as? KimiObject else { return [:] }
        return titles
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

    func visit(_ body: Visitor) {
        for name in names() {
            guard let folder = child(name) else { continue }
            if folder.isSession {
                folder.load(name, projectID: nil, body)
            } else {
                for id in folder.names() { folder.child(id)?.load(id, projectID: name, body) }
            }
        }
    }

    private func load(_ id: String, projectID: String?, _ body: Visitor) {
        guard KimiAdapter.validID(id) else { return }
        var state = KimiObject()
        if exists("state.json") {
            guard let source = file("state.json"), source.info.st_size <= 2_097_152,
                  let bytes = try? source.handle.read(upToCount: 2_097_153), bytes.count == source.info.st_size,
                  let object = try? JSONSerialization.jsonObject(with: bytes) as? KimiObject else { return }
            guard object["archived"] == nil || AgentLogFormat.flag(object["archived"]) else {return}
            state = object
            if state["archived"] as? Bool == true { return }
            if let archivedAt = state["archivedAt"], !(archivedAt is NSNull) { return }
            // Kimi Work creates a separate main-agent run to name each chat.
            // Filter before opening its wire, including for history searches.
            if let raw = state["custom"], !(raw is NSNull) {
                guard let custom = raw as? KimiObject else { return }
                if custom["sessionKind"] != nil || custom["owner"] as? String == "daimon" {
                    guard custom["sessionKind"] as? String == "conversation",
                          custom["agentId"] == nil || custom["agentId"] as? String == "main" else { return }
                }
            }
        }
        // Never descend into any sibling of agents/main, even for archived parents.
        let main = child("agents")?.child("main") ?? self
        if let source = main.file("wire.jsonl") ?? main.file("transcript.jsonl") {
            body(id, projectID, source, state)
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

    private(set) var usedCache = false
    private(set) var replies: ReplyStream?
    private var cursor = Cursor()
    private var stable: (version: Version, session: AgentSession)?

    func read(_ file: KimiFile, id: String, state: KimiObject, now: Date) -> AgentSession? {
        usedCache = false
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
                let isDesktopStore = file.path.contains("/kimi-desktop/")
                var result = wire.session(id: id, state: state, modified: before.modified, now: now)
                if isDesktopStore { result?.client = .desktop }
                replies = result?.phase == .running ? wire.replies : nil
                stable = result.map { (before, $0) }
                return result
            } catch is AgentLogFormat.Failure {
                cursor=Cursor()
                stable=nil
                replies=nil
                return nil
            } catch {
                // A concurrent truncate can cause a short read. Retry from
                // the last verified cursor, never from the partial candidate.
                continue
            }
        }
        guard let stable, stable.version.device == file.info.st_dev,
              stable.version.inode == file.info.st_ino else { return nil }
        usedCache = true
        var item = stable.session
        item.phase = item.phase.verifiedWait(since: item.updated, now: now)
        return item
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
                      batch.wants(id, client: file.path.contains("/kimi-desktop/") ? .desktop : item.client),
                      newest[id].map({ $0.0 < item.updated }) ?? true else { return }
                newest[id] = (item.updated, doc)
            }
        }
        for (id, result) in newest where !batch.cancelled() { batch.emit(id, result.1) }
    }
}
