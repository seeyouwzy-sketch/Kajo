import AppKit
import Darwin

// The only RPCs this transport can send are initialize and session/list.
// In particular, never load/resume a thread to obtain messages or tool events.
struct ACPIndex {
    typealias Object = [String: Any]
    struct Entry: Equatable {
        let id: String
        let cwd: String
        let title: String?
        let updated: Date?
    }
    enum Failure: Error {
        case unavailable, unsupported, incompatible, requiresLogin, timeout
        var message: String {
            switch self {
            case .unavailable: return "客户端不可用"
            case .unsupported: return "不支持只读列表"
            case .incompatible: return "响应无法核对"
            case .requiresLogin: return "客户端要求认证"
            case .timeout: return "客户端超时"
            }
        }
    }
    private static func token(_ raw: Any?) -> String? {
        guard let value = raw as? String, !value.isEmpty, value.utf8.count <= 4096,
            value.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return value
    }

    static func read(request: (String, Object) throws -> Object) throws -> [String: Entry] {
        let hello = try request(
            "initialize",
            [
                "protocolVersion": 1, "clientCapabilities": Object(),
                "clientInfo": ["name": "kajo", "version": "1"],
            ])
        guard let version = hello["protocolVersion"] as? NSNumber,
            CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1,
            let caps = hello["agentCapabilities"] as? Object,
            let sessions = caps["sessionCapabilities"] as? Object,
            sessions["list"] is Object
        else { throw Failure.unsupported }
        var args = Object()
        var seen = Set<String>()
        var result = [String: Entry]()
        for _ in 0..<64 {
            let response = try request("session/list", args)
            guard let entries = response["sessions"] as? [Object], entries.count <= 5000 else {
                throw Failure.incompatible
            }
            for row in entries {
                // The server's own listing is authoritative for CLI visibility.
                // Never add known subagents, archived, hidden or private records.
                if GrokData.excluded(row) || row["isHidden"] as? Bool == true ||
                    row["hidden"] as? Bool == true || row["isPrivate"] as? Bool == true ||
                    ["hidden","internal","private"].contains(row["visibility"] as? String ?? "") {continue}
                guard let id = token(row["sessionId"]), id.utf8.count <= 512,
                    let cwd = token(row["cwd"]), cwd.hasPrefix("/"),
                    row["title"] == nil || row["title"] is String || row["title"] is NSNull,
                    result[id] == nil
                else { throw Failure.incompatible }
                var updated: Date?
                if let raw = row["updatedAt"], !(raw is NSNull) {
                    guard let s = token(raw),
                        let stamp = try? Date(
                            s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: s.contains(".")))
                    else { throw Failure.incompatible }
                    updated = stamp
                }
                let title = CardContent.sessionTitle(row["title"] as? String)
                result[id] = Entry(id: id, cwd: cwd, title: title, updated: updated)
            }
            guard let raw = response["nextCursor"], !(raw is NSNull) else { return result }
            guard let cursor = token(raw), seen.insert(cursor).inserted else { throw Failure.incompatible }
            args["cursor"] = cursor
        }
        throw Failure.incompatible
    }

    // A successful session/list needs no local witness. Never infer project,
    // completion or read state from a title or a timestamp.
    static func include(_ index:[String:Entry], provider:AgentProvider, rows:inout [AgentSession], now:Date) {
        guard [.antigravity,.grok,.kimi,.minimax].contains(provider) else {return}
        merge(index,into:&rows)
        let known = Set(rows.map(\.id))
        for (id,item) in index where !known.contains(id) && item.id == id {
            guard TraeEdition.validID(id), id != ".", id != "..", !id.hasPrefix("window:"),
                GrokData.directory(item.cwd) != nil, item.updated ?? .distantPast <= now.addingTimeInterval(300)
            else { continue }
            rows.append(AgentSession(provider:provider,id:id,client:.cli,
                title:item.title ?? provider.rawValue + " CLI",cwd:item.cwd,turnID:nil,phase:.unknown,
                message:"",read:.unknown,started:nil,updated:item.updated ?? .distantPast))
        }
    }

    // Do not cross client or workspace boundaries when enriching native cards.
    static func merge(_ index: [String: Entry], into rows: inout [AgentSession]) {
        for i in rows.indices where rows[i].client == .cli {
            guard let item = index[rows[i].id], item.cwd == rows[i].cwd,
                let title = item.title, !title.isEmpty,
                let updated = item.updated, updated >= rows[i].updated.addingTimeInterval(-1),
                updated <= Date().addingTimeInterval(2)
            else { continue }
            rows[i].title = title
        }
    }
}

// Start a local stdio interface only for a CLI the user explicitly selected.
// No remote host, workspace argument, config import, token discovery or consent
// RPC. Constrain the process to local IPC and a disposable scratch directory.
final class ACPProcess {
    typealias Object = ACPIndex.Object
    typealias Failure = ACPIndex.Failure
    private let child = Process()
    private let input = Pipe(), output = Pipe()
    private var rest = Data()
    private var serial = 0, budget = 4 << 20
    private var deadline: TimeInterval = 0
    private func call(_ method: String, _ params: Object) throws -> Object {
        guard method == "initialize" || method == "session/list" else { throw Failure.unsupported }
        serial += 1
        var data = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": serial, "method": method, "params": params,
        ])
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
        while true {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timeout }
            if let nl = rest.firstIndex(of: 10) {
                let line = rest[..<nl]
                defer { rest.removeSubrange(...nl) }
                guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? Object,
                    obj["jsonrpc"] as? String == "2.0"
                else { throw Failure.incompatible }
                if obj["method"] != nil && obj["id"] == nil { continue }
                guard let n = obj["id"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                    n.doubleValue == Double(serial)
                else { throw Failure.incompatible }
                if let error = obj["error"] as? Object {
                    let message = (error["message"] as? String ?? "").lowercased()
                    if message.contains("authenticat") || message.contains("login") || error["code"] as? Int == -32000 {
                        throw Failure.requiresLogin
                    }
                    throw Failure.unavailable
                }
                guard let result = obj["result"] as? Object else { throw Failure.incompatible }
                return result
            }
            let fd = output.fileHandleForReading.fileDescriptor
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = max(1, Int32((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
            guard poll(&p, 1, remaining) > 0 else { throw Failure.timeout }
            var block = [UInt8](repeating: 0, count: 16384)
            let count = Darwin.read(fd, &block, block.count)
            guard count > 0 else { throw Failure.unavailable }
            guard count <= budget else { throw Failure.incompatible }
            rest.append(contentsOf: block.prefix(count))
            budget -= count
        }
    }

    func list(_ executable: URL, arguments: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser)
        throws -> [String: ACPIndex.Entry]
    {
        let fm = FileManager.default
        let scratch = ConfigPatchManager.defaultSupportRoot(home: home).appendingPathComponent(
            "ACP/" + UUID().uuidString, isDirectory: true)
        let expected = home.resolvingSymlinksInPath().path + "/Library/Application Support/Kajo/ACP/"
        guard scratch.resolvingSymlinksInPath().path.hasPrefix(expected) else { throw Failure.unavailable }
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let dir = scratch.resolvingSymlinksInPath()
        guard dir.path.hasPrefix(expected),
            !dir.path.contains("\"") && !dir.path.contains("\\")
        else { throw Failure.unavailable }
        let policy = """
            (version 1)
            (allow default)
            (deny network*)
            (allow network-bind network-inbound (local ip "localhost:*"))
            (allow network-outbound (remote ip "localhost:*"))
            (deny file-write* (require-all (require-not (subpath (param "TEMP"))) (require-not (literal "/dev/null"))))
            """
        child.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        child.arguments = ["-D", "TEMP=" + dir.path, "-p", policy, executable.path] + arguments
        child.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin", "HOME": home.path,
            "TMPDIR": dir.path, "TERM": "dumb", "NO_COLOR": "1",
        ]
        child.currentDirectoryURL = dir
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if child.isRunning { child.terminate() }
        }
        deadline = ProcessInfo.processInfo.systemUptime + 5
        return try ACPIndex.read(request: call)
    }
}
