import AppKit
import Darwin

enum JumpIssue: Error, Equatable {
    case invalidID, stale, missingDesktop, desktopRejected, notRunning, unverified, ambiguous
    case disconnected, unsupported, permission, timeout, missingPane, focusMismatch, unavailable, superseded

    case sourceUnavailable

    var silent: Bool { self == .sourceUnavailable || self == .superseded }

    var message: String {
        switch self {
        case .invalidID: return "Codex 会话编号无效"
        case .stale: return "会话已更新或移除，请重新选择"
        case .missingDesktop: return "找不到可打开会话的 Codex 桌面端"
        case .desktopRejected: return "系统未能将会话交给 Codex 桌面端"
        case .notRunning: return "没有找到仍在运行的原终端会话"
        case .disconnected: return "Codex CLI 未连接，无法定位原终端"
        case .unverified: return "无法确认这条会话对应的终端进程"
        case .ambiguous: return "存在多个匹配目标，无法确定原分屏"
        case .unsupported: return "当前终端不支持精确定位"
        case .permission: return "请在「隐私与安全性 → 自动化」中允许 Kajo 控制终端"
        case .timeout: return "定位原终端超时，请稍后重试"
        case .missingPane: return "原标签页或分屏已关闭或变更"
        case .focusMismatch: return "未能确认焦点已返回原分屏"
        case .unavailable: return "暂时无法打开会话，请刷新后重试"
        case .sourceUnavailable: return ""
        case .superseded: return "已切换到新的跳转请求"
        }
    }
}

enum TerminalHost: String, CaseIterable {
    case terminal = "com.apple.Terminal"
    case iterm = "com.googlecode.iterm2"
    case ghostty = "com.mitchellh.ghostty"

    var label: String {
        switch self {
        case .terminal: return "终端原标签页"
        case .iterm: return "iTerm2 原分屏"
        case .ghostty: return "Ghostty 原分屏"
        }
    }
}

// Adapted from the process identity and TTY checks in Agent Visor v2.9.3.
// Only inspect the current user's Codex executables, not shell arguments,
// environment variables, terminal text, or inferred project/title matches.
struct CodexTerminal: Equatable {
    struct ProcessID: Equatable {
        let pid: pid_t
        let birth: UInt64

        init(_ info: proc_bsdinfo) {
            pid = pid_t(info.pbi_pid)
            birth = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        }
    }
    let process: ProcessID
    let tty: String
    let host: TerminalHost
    let app: ProcessID
    let origin: String?

    static func validTTY(_ value: String) -> Bool {
        value.range(of: #"^/dev/tty[a-zA-Z0-9]{1,16}\z"#, options: .regularExpression) != nil
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var bsd = proc_bsdinfo()
        let n = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, n) == n,
              bsd.pbi_pid == UInt32(pid) else { return nil }
        return bsd
    }

    private static func frontTTY(_ bsd: proc_bsdinfo) -> String? {
        var name = [CChar](repeating: 0, count: 64)
        guard bsd.pbi_uid == getuid(), bsd.e_tdev != UInt32.max,
              bsd.pbi_pgid != 0, bsd.pbi_pgid == bsd.e_tpgid,
              devname_r(dev_t(bitPattern: bsd.e_tdev), S_IFCHR, &name, Int32(name.count)) != nil else { return nil }
        let path = "/dev/" + String(cString: name)
        return validTTY(path) ? path : nil
    }

    private static func owners() throws -> [proc_bsdinfo] {
        let size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard size > 0, size < 4_194_304 else { throw JumpIssue.unverified }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride + 128)
        let count = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0.baseAddress, Int32($0.count))
        }
        guard count > 0, Int(count) < pids.count * MemoryLayout<pid_t>.stride else { throw JumpIssue.unverified }
        var name = [CChar](repeating: 0, count: 64)
        return pids.prefix(Int(count) / MemoryLayout<pid_t>.stride).compactMap { pid in
            guard proc_name(pid, &name, UInt32(name.count)) == 5, String(cString: name) == "codex",
                  let bsd = info(pid), frontTTY(bsd) != nil else { return nil }
            return bsd
        }
    }

    private static func host(of process: proc_bsdinfo) throws -> (TerminalHost, ProcessID) {
        var pid = pid_t(process.pbi_ppid)
        for _ in 0..<32 {
            // Terminal.app inserts a root-owned login process. Only its
            // parent PID is needed to reach the user's GUI application.
            var link = proc_bsdshortinfo()
            let n = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &link, n) == n,
                  link.pbsi_pid == UInt32(pid) else { break }
            if link.pbsi_uid == getuid(), let identity = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
               let app = TerminalHost(rawValue: identity), let parent = info(pid), parent.pbi_uid == getuid() {
                return (app, ProcessID(parent))
            }
            pid = pid_t(link.pbsi_ppid)
        }
        throw JumpIssue.unsupported
    }

    private static func descriptors(_ pid: pid_t) throws -> [proc_fdinfo] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0, size < 1_048_576 else { throw JumpIssue.unverified }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var entries = [proc_fdinfo](repeating: .init(), count: Int(size) / stride + 32)
        let bytes = entries.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0, Int(bytes) < entries.count * stride else { throw JumpIssue.unverified }
        return Array(entries.prefix(Int(bytes) / stride))
    }

    private static func listener(_ pid: pid_t, _ entry: proc_fdinfo) -> String? {
        guard entry.proc_fdtype == PROX_FDTYPE_SOCKET else { return nil }
        var socket = socket_fdinfo()
        let n = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDSOCKETINFO, &socket, n) == n,
              socket.psi.soi_kind == SOCKINFO_TCP, socket.psi.soi_proto.pri_tcp.tcpsi_state == TCPS_LISTEN
        else { return nil }
        let tcp = socket.psi.soi_proto.pri_tcp.tcpsi_ini
        guard let raw = UInt16(exactly: tcp.insi_lport), raw > 0 else { return nil }
        let port = UInt16(bigEndian: raw)
        if socket.psi.soi_family == AF_INET,
           tcp.insi_laddr.ina_46.i46a_addr4.s_addr == INADDR_LOOPBACK.bigEndian {
            return "http://127.0.0.1:\(port)"
        }
        if socket.psi.soi_family == AF_INET6,
           withUnsafeBytes(of: tcp.insi_laddr.ina_6, { $0.elementsEqual(withUnsafeBytes(of: in6addr_loopback, Array.init)) }) {
            return "http://[::1]:\(port)"
        }
        return nil
    }

    // Older, standalone versions of Codex write their own rollout. Accept only
    // a unique open writer of this exact file, never a read-only history viewer.
    private static func legacyWriter(_ pid: pid_t, _ fds: [proc_fdinfo], home: URL, id: String) -> Bool {
        let root = home.resolvingSymlinksInPath().appendingPathComponent("sessions").path + "/"
        let paths = fds.compactMap { entry -> String? in
            guard entry.proc_fdtype == PROX_FDTYPE_VNODE else { return nil }
            var file = vnode_fdinfowithpath()
            let n = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDVNODEPATHINFO, &file, n) == n,
                  file.pfi.fi_openflags & UInt32(FWRITE) != 0 else { return nil }
            let path = withUnsafeBytes(of: file.pvip.vip_path) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard path.hasPrefix(root), path.hasSuffix(".jsonl"),
                  (path as NSString).lastPathComponent.hasPrefix("rollout-") else { return nil }
            return path
        }
        return paths.count == 1 && paths[0].hasSuffix("-\(id).jsonl")
    }

    static func locate(id: String, home: URL) throws -> CodexTerminal {
        guard UUID(uuidString: id) != nil else { throw JumpIssue.invalidID }
        let processes = try owners()
        guard !processes.isEmpty else { throw JumpIssue.notRunning }
        var byOrigin = [String: [proc_bsdinfo]]()
        var writers = [proc_bsdinfo]()
        for process in processes {
            let pid = pid_t(process.pbi_pid)
            guard let entries = try? descriptors(pid) else { continue }
            let endpoints = entries.compactMap { listener(pid, $0) }
            if endpoints.count == 1 {
                byOrigin[endpoints[0], default: []].append(process)
            } else if endpoints.isEmpty && legacyWriter(pid, entries, home: home, id: id) {
                writers.append(process)
            }
        }
        var origin: String?
        if !byOrigin.isEmpty {
            do { origin = try CodexTUI.origin(for: id, home: home) }
            catch JumpIssue.notRunning where !writers.isEmpty { /* standalone CLI */ }
        }
        let matches = writers + (origin.flatMap { byOrigin[$0] } ?? [])
        guard let process = matches.first else { throw origin == nil ? JumpIssue.unverified : JumpIssue.notRunning }
        guard let tty = frontTTY(process) else { throw JumpIssue.unverified }
        guard matches.count == 1 else { throw JumpIssue.ambiguous }
        let (host, app) = try host(of: process)
        let target = CodexTerminal(process: ProcessID(process), tty: tty, host: host, app: app, origin: origin)
        guard target.isCurrent else { throw JumpIssue.stale }
        return target
    }

    var isCurrent: Bool {
        guard let live = Self.info(process.pid), ProcessID(live) == process,
              Self.frontTTY(live) == tty, let owner = Self.info(app.pid)
        else { return false }
        return owner.pbi_uid == getuid() && ProcessID(owner) == app
    }
}
