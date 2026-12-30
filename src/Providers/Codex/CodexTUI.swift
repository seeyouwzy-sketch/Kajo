import AppKit
import CryptoKit
import Darwin
import Foundation

// Same identity evidence as Agent Visor v2.9.3, providers/codex-tui-client.ts.
// Ask the already running local server about its TUI client. No subscribe,
// resume, tool invocation, server launch, or connection to the reported URL.
enum CodexTUI {
    typealias Request = (String, [String: Any]) throws -> [String: Any]

    static func origin(for id: String, home: URL) throws -> String {
        let socket = try CodexControlSocket(home: home)
        defer { socket.closeConnection() }
        _ = try socket.call("initialize", [
            "clientInfo": ["name": "kajo-terminal-locator", "version": "1"],
            "capabilities": ["experimentalApi": true]
        ])
        try socket.send(["method": "initialized"])
        return try origin(for: id, request: socket.call)
    }

    static func origin(for id: String, request: Request) throws -> String {
        guard UUID(uuidString: id) != nil else { throw JumpIssue.invalidID }
        let loaded = try request("thread/loaded/list", ["limit": 128])
        guard let ids = loaded["data"] as? [String], ids.count <= 128,
              loaded["nextCursor"] is NSNull || loaded["nextCursor"] == nil,
              Set(ids).count == ids.count, ids.allSatisfy({UUID(uuidString: $0) != nil})
        else { throw JumpIssue.unverified }
        guard ids.contains(id) else { throw JumpIssue.notRunning }

        func clients(_ thread: String) throws -> [String] {
            let page = try request("mcpServerStatus/list", [
                "serverName": "codex_tui", "threadId": thread, "limit": 100, "detail": "toolsAndAuthOnly"
            ])
            guard let rows = page["data"] as? [[String: Any]],
                  page["nextCursor"] is NSNull || page["nextCursor"] == nil else { throw JumpIssue.unverified }
            let tui = rows.filter { $0["name"] as? String == "codex_tui" }
            let connected = try tui.compactMap { row -> String? in
                guard row["runtimeStatus"] as? String == "connected" else { return nil }
                guard let origin = row["httpOrigin"] as? String else { throw JumpIssue.unverified }
                return origin
            }
            if thread == id, !tui.isEmpty, connected.isEmpty { throw JumpIssue.disconnected }
            return connected
        }
        let origins = try clients(id)
        guard let origin = origins.first else { throw JumpIssue.unverified }
        guard origins.count == 1 else { throw JumpIssue.ambiguous }
        // A TUI with multiple independent roots can be showing another thread.
        // Child agents share the parent's terminal and are not selectable cards.
        for other in ids where other != id {
            guard try clients(other).contains(origin) else { continue }
            let read = try request("thread/read", ["threadId": other, "includeTurns": false])
            guard let thread = read["thread"] as? [String:Any], thread["id"] as? String == other,
                  let parent = thread["parentThreadId"] as? String, UUID(uuidString: parent) != nil
            else { throw JumpIssue.ambiguous }
        }
        return origin
    }
}

// The desktop may have its own server even when the CLI daemon uses the
// same database. An expired attachment must not redirect us to that daemon.
private struct DesktopAttachment: Decodable {
    let owner: String
    let desktop, bridge, backend: pid_t

    static func endpoint(home: URL) throws -> (URL, String, pid_t)? {
        let user = FileManager.default.homeDirectoryForCurrentUser
        guard home.standardizedFileURL.path == user.appendingPathComponent(".codex").path else { return nil }
        let dir = user.appendingPathComponent("Library/Application Support/PocketX/state")
        let path = dir.appendingPathComponent("desktop.json").path
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw JumpIssue.unverified }
        let file = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_mode & 0o077 == 0,
              let data = try file.read(upToCount:4097), data.count <= 4096,
              let link = try? JSONDecoder().decode(Self.self, from:data), link.owner == "desktop",
              [link.desktop,link.bridge,link.backend].allSatisfy({ pid in
                  var bsd = proc_bsdinfo()
                  let n = Int32(MemoryLayout<proc_bsdinfo>.size)
                  return pid > 1 && proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&bsd,n) == n && bsd.pbi_uid == getuid()
              }),
              NSRunningApplication(processIdentifier:link.desktop)?.bundleIdentifier == "com.openai.codex"
        else { throw JumpIssue.unverified }
        return (dir, "desktop-\(link.bridge).sock", link.backend)
    }
}

// RFC 6455 over AF_UNIX. Navigation and monitoring use independent short-lived
// connections on background queues, each with a single deadline and byte budget.
final class CodexControlSocket {
    struct OversizedFrame: Error {}
    struct UnsupportedParameters: Error {}
    private var fd: Int32 = -1
    private let deadline: TimeInterval
    var needsRenewal:Bool { remaining < 1_100_000 || deadline - ProcessInfo.processInfo.systemUptime < 0.25 }
    private var serial = 0
    private var buffer = Data()
    static let readBudget = 2 * 1024 * 1024
    private var remaining = CodexControlSocket.readBudget
    var received:Int {Self.readBudget - remaining}

    init(home: URL, desktop: Bool = false, timeout: TimeInterval? = nil) throws {
        deadline = ProcessInfo.processInfo.systemUptime + (timeout ?? (desktop ? 0.18 : 1.5))
        let attached = desktop ? try DesktopAttachment.endpoint(home:home) : nil
        let dir = attached?.0 ?? home.resolvingSymlinksInPath().appendingPathComponent("app-server-control")
        let url = dir.appendingPathComponent(attached?.1 ?? "app-server-control.sock").resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().path
        func checked(_ path: String, _ kind: mode_t) throws -> stat {
            var s = stat()
            guard lstat(path, &s) == 0, s.st_uid == getuid(),
                  s.st_mode & S_IFMT == kind, s.st_mode & 0o077 == 0 else { throw JumpIssue.unverified }
            return s
        }
        _ = try checked(dir.path, S_IFDIR)
        let daemon = URL(fileURLWithPath: "/private/tmp/codex-daemon-\(getuid())").resolvingSymlinksInPath()
        guard parent == dir.path || parent == daemon.path else { throw JumpIssue.unverified }
        _ = try checked(parent, S_IFDIR)
        let identity = try checked(url.path, S_IFSOCK)
        var address = sockaddr_un()
        let bytes = Array(url.path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw JumpIssue.unverified }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var yes: Int32 = 1
        guard fd >= 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0
        else { throw JumpIssue.unverified }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else { throw JumpIssue.unverified }
            try wait(POLLOUT)
        }
        var uid: uid_t = 0, gid: gid_t = 0
        let after = try checked(url.path, S_IFSOCK)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              after.st_dev == identity.st_dev, after.st_ino == identity.st_ino else { throw JumpIssue.unverified }
        if desktop {
            var peer: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
            var name = [CChar](repeating:0,count:64)
            guard getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&peer,&size) == 0, peer > 1,
                  attached.map({ $0.2 == peer }) ?? true,
                  proc_name(peer,&name,UInt32(name.count)) == 5, String(cString:name) == "codex"
            else { throw JumpIssue.unverified }
        }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let headers = ["GET /rpc HTTP/1.1", "Host: localhost", "Upgrade: websocket", "Connection: Upgrade",
                       "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: \(key)", "", ""]
        try write(Data(headers.joined(separator: "\r\n").utf8))
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil {
            guard buffer.count < 8192 else { throw JumpIssue.unverified }
            try receive()
        }
        guard let boundary = buffer.range(of: end), boundary.lowerBound <= 8192 else { throw JumpIssue.unverified }
        let lines = String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        buffer.removeSubrange(..<boundary.upperBound)
        let challenge = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let accept = Data(Insecure.SHA1.hash(data: Data(challenge.utf8))).base64EncodedString()
        guard lines.first?.hasPrefix("HTTP/1.1 101 ") == true,
              lines.contains(where: { $0.lowercased().hasPrefix("sec-websocket-accept:") &&
                  $0.dropFirst(21).trimmingCharacters(in: .whitespaces) == accept })
        else { throw JumpIssue.unverified }
    }

    deinit { closeConnection() }
    func closeConnection() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    private func wait(_ events: Int32) throws {
        var p = pollfd(fd: fd, events: Int16(events), revents: 0)
        let ms = Int32((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
        guard ms > 0, poll(&p, 1, ms) > 0, p.revents & p.events != 0 else { throw JumpIssue.timeout }
    }

    private func write(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(POLLOUT)
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard n > 0 else { throw JumpIssue.unverified }
                offset += n
            }
        }
    }

    private func receive() throws {
        try wait(POLLIN)
        var bytes = [UInt8](repeating: 0, count: 8192)
        let n = Darwin.read(fd, &bytes, bytes.count)
        guard n > 0, n <= remaining else { throw JumpIssue.unverified }
        remaining -= n
        buffer.append(contentsOf: bytes.prefix(n))
    }

    private func take(_ n: Int) throws -> Data {
        while buffer.count < n { try receive() }
        defer { buffer.removeFirst(n) }
        return Data(buffer.prefix(n))
    }

    func send(_ object: [String: Any]) throws {
        try frame(0x81, JSONSerialization.data(withJSONObject: object))
    }

    private func frame(_ code: UInt8, _ body: Data) throws {
        guard body.count <= 65535 else { throw JumpIssue.unverified }
        let n = body.count
        var data = Data([code])
        if n < 126 { data.append(128 | UInt8(n)) }
        else { data.append(contentsOf: [254, UInt8(n >> 8), UInt8(n & 255)]) }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        data.append(contentsOf: mask)
        data.append(contentsOf: body.enumerated().map { $1 ^ mask[$0 % 4] })
        try write(data)
    }

    func call(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        serial += 1
        try send(["id": serial, "method": method, "params": params])
        for _ in 0..<64 {
            let head = try take(2)
            guard head[1] < 128 else { throw JumpIssue.unverified }
            var n = UInt64(head[1])
            if n >= 126 { n = try take(n == 126 ? 2 : 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
            guard n <= 1_048_576 else { throw OversizedFrame() }
            let body = try take(Int(n))
            if head[0] == 0x89, n <= 125 { try frame(0x8A, body); continue }
            guard head[0] == 0x81,
                  let message = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            else { throw JumpIssue.unverified }
            guard message["method"] == nil, let id = message["id"] as? NSNumber,
                  CFGetTypeID(id) != CFBooleanGetTypeID(), id as? Int == serial else { continue }
            if let code=(message["error"] as? [String:Any])?["code"] as? Int,
               code == -32600 || code == -32602 {throw UnsupportedParameters()}
            guard message["error"] == nil, let result = message["result"] as? [String: Any] else { throw JumpIssue.unverified }
            return result
        }
        throw JumpIssue.unverified
    }
}
