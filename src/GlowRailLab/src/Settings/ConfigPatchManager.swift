import CryptoKit
import Darwin
import Foundation

struct ConfigLedgerEntry: Codable, Equatable {
    let id: String
    let provider: String
    let title: String
    let targetPath: String
    let summary: String
    let marker: String
    let appliedAt: Date
    let existedBefore: Bool
    let beforeSHA256: String?
    let afterSHA256: String
    let backupFile: String?
    let beforePreview: String
    let afterPreview: String
    // Reapplying after an external edit must never restore the older backup over it.
    var mergedUserEdits: Bool? = nil
    var ownedCommand: String? = nil
    var pluginFiles: [String:String]? = nil
}

enum ManagedConfigStatus: Equatable {
    case notApplied
    case applied(ConfigLedgerEntry)
    case appliedModifiedExternally(ConfigLedgerEntry)
    case missingAfterApply(ConfigLedgerEntry)

    var isActive: Bool {
        switch self {
        case .notApplied: return false
        case .applied, .appliedModifiedExternally, .missingAfterApply: return true
        }
    }

    var entry: ConfigLedgerEntry? {
        switch self {
        case .notApplied: return nil
        case .applied(let e), .appliedModifiedExternally(let e), .missingAfterApply(let e): return e
        }
    }

    var badge: String {
        switch self {
        case .notApplied: return "未修改"
        case .applied: return "已写入配置"
        case .appliedModifiedExternally: return "配置有新编辑"
        case .missingAfterApply: return "外部文件已移除"
        }
    }
}

enum ConfigPatchError: LocalizedError {
    case unsafeSymlink(String)
    case invalidExistingJSON(String)
    case invalidExecutablePath
    case corruptedLedger(String)
    case backupCorrupted(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsafeSymlink(let p): return "目标路径包含符号链接，已拒绝修改：\(p)"
        case .invalidExistingJSON(let p): return "原配置文件不是合法 JSON 结构，已拒绝覆盖：\(p)"
        case .invalidExecutablePath: return "无法定位有效的 Kajo 可执行文件路径"
        case .corruptedLedger(let p): return "配置账本已损坏，为防止丢失既有回退记录已停止写入：\(p)"
        case .backupCorrupted(let p): return "原始备份文件校验失败，已中止回退并保留现状：\(p)"
        case .writeFailed(let msg): return "写入或回退配置失败：\(msg)"
        }
    }
}

struct ConfigRevertOutcome: Equatable {
    let kind: ManagedConfigKind
    let mode: String
}

final class ConfigPatchManager {
    let home: URL
    private let supportRoot: URL
    let executablePath: String
    let now: () -> Date

    static func defaultSupportRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Kajo", isDirectory: true)
    }

    static func defaultExecutablePath() -> String {
        let installed = "/Applications/Kajo.app/Contents/MacOS/Kajo"
        if FileManager.default.isExecutableFile(atPath: installed) { return installed }
        return URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         supportRoot: URL? = nil,
         executablePath: String? = nil,
         now: @escaping () -> Date = Date.init) {
        self.home = Self.normalize(home)
        self.supportRoot = Self.normalize(supportRoot ?? Self.defaultSupportRoot(home: self.home))
        self.executablePath = executablePath ?? Self.defaultExecutablePath()
        self.now = now
    }

    private static func normalize(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            return URL(fileURLWithPath: "/private" + path, isDirectory: true)
        }
        return URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath)
    }

    var ledgerURL: URL { supportRoot.appendingPathComponent("config-ledger.json", isDirectory: false) }
    var backupsDir: URL { supportRoot.appendingPathComponent("config-backups", isDirectory: true) }

    var isLedgerCorrupted: Bool {
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return false }
        return (try? loadLedgerStrict()) == nil
    }

    func loadLedgerStrict() throws -> [ConfigLedgerEntry] {
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return [] }
        let data: Data
        do { data = try Data(contentsOf: ledgerURL) }
        catch { throw ConfigPatchError.corruptedLedger(ledgerURL.path) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode([ConfigLedgerEntry].self, from: data) }
        catch { throw ConfigPatchError.corruptedLedger(ledgerURL.path) }
    }

    func loadLedger() -> [ConfigLedgerEntry] {
        (try? loadLedgerStrict()) ?? []
    }

    func saveLedger(_ entries: [ConfigLedgerEntry]) throws {
        try FileManager.default.createDirectory(at: supportRoot, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(entries)
        data.append(0x0A)
        try ensureNoSymlinks(from:supportRoot,to:ledgerURL)
        try data.write(to: ledgerURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:ledgerURL.path)
    }

    func activeCount() -> Int {
        loadLedger().filter { ManagedConfigKind(rawValue: $0.id) != nil }.count
    }

    func status(for kind: ManagedConfigKind) -> ManagedConfigStatus {
        let ledger = loadLedger()
        guard let entry = ledger.first(where: { $0.id == kind.rawValue }) else {
            return .notApplied
        }
        let target = kind.targetURL(home: home)
        guard FileManager.default.fileExists(atPath: target.path) else {
            return .missingAfterApply(entry)
        }
        if kind.plugin != nil {
            guard let owned=entry.pluginFiles, (try? verifyFiles(at:target,expected:owned)) != nil else {
                return .appliedModifiedExternally(entry)
            }
            return .applied(entry)
        }
        guard let current = try? readTarget(target) else {
            return .appliedModifiedExternally(entry)
        }
        if Self.sha256Hex(current) == entry.afterSHA256 {
            return .applied(entry)
        }
        return .appliedModifiedExternally(entry)
    }

    private func command(_ kind: ManagedConfigKind) -> String {
        "'\(executablePath)' \(kind.marker)"
    }

    private func document(_ kind: ManagedConfigKind, _ entry: ConfigLedgerEntry? = nil) -> HookDocument {
        let prior=entry?.ownedCommand ?? entry.flatMap { $0.marker.hasPrefix("'") ? $0.marker : nil }
        return HookDocument(kind:kind, command:prior ?? command(kind))
    }

    func readTarget(_ target: URL) throws -> Data {
        try ensureNoSymlinks(from: home, to: target)
        let fd=Darwin.open(target.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else {throw ConfigPatchError.writeFailed("无法读取原配置")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? handle.close()}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_uid==getuid(),
              info.st_nlink==1,info.st_size>=0,info.st_size<=4<<20 else {
            throw ConfigPatchError.writeFailed("目标须为当前用户的普通配置文件，且不超过 4 MiB")
        }
        let data=try handle.read(upToCount:Int(info.st_size)+1) ?? Data()
        guard data.count==info.st_size else {throw ConfigPatchError.writeFailed("读取时配置已变更，请重新检查")}
        return data
    }

    // Only Kajo's generated stanza belongs in the ledger UI. Agent settings
    // can contain unrelated private data. The byte-exact backup stays separate.
    private func preview(_ kind: ManagedConfigKind) -> String {
        if let plugin=kind.plugin {return "本地插件 · "+plugin.title}
        guard let bytes=try? document(kind).apply(to:nil) else {return "无法预览"}
        return String(decoding:bytes,as:UTF8.self)
    }

    func previewDiff(for kind: ManagedConfigKind) -> (before: String, after: String) {
        let target=kind.targetURL(home:home)
        let status=status(for:kind)
        if let entry=status.entry {
            let before=entry.existedBefore ? "原始配置已备份，其他内容隐藏。" : "原文件不存在"
            if case .missingAfterApply = status {return (before,"当前文件已不存在")}
            let modified = status == .appliedModifiedExternally(entry)
            let notice = modified ? "文件有新编辑，请定位文件核对当前规则。\n" : ""
            let rules = entry.ownedCommand == nil ? "旧版账本。更新规则时将使用以下配置。\n"+preview(kind) : entry.afterPreview
            return (before,notice+rules)
        }
        let before = FileManager.default.fileExists(atPath:target.path)
          ? "保留已有配置。这里只展示 Kajo 将添加的规则。" : "启用后将新建文件。"
        return (before,preview(kind))
    }

    private func backup(_ entry:ConfigLedgerEntry) throws -> Data? {
        guard entry.existedBefore else { return nil }
        guard let name=entry.backupFile, name == "\(entry.id).bak",
              name == (name as NSString).lastPathComponent else { throw ConfigPatchError.backupCorrupted(entry.id) }
        let url=backupsDir.appendingPathComponent(name)
        try ensureNoSymlinks(from:supportRoot,to:url)
        guard let data=try? Data(contentsOf:url), Self.sha256Hex(data)==entry.beforeSHA256 else {
            throw ConfigPatchError.backupCorrupted(url.path)
        }
        return data
    }

    @discardableResult
    func apply(_ kind: ManagedConfigKind) throws -> ConfigLedgerEntry {
        guard executablePath.hasPrefix("/"), !executablePath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), !executablePath.contains("'") else {
            throw ConfigPatchError.invalidExecutablePath
        }
        if let plugin=kind.plugin {return try install(plugin, for:kind)}
        let target = kind.targetURL(home: home)
        try ensureNoSymlinks(from: home, to: target)

        let fm = FileManager.default
        let existed = fm.fileExists(atPath: target.path)
        let originalData: Data? = existed ? try readTarget(target) : nil
        let existingPermissions: NSNumber? = existed
            ? (try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)
            : nil

        let previousLedger = try loadLedgerStrict()
        var ledger = previousLedger
        let existingEntry = ledger.first(where: { $0.id == kind.rawValue })
        var source=originalData
        var keepEdits=false
        if let entry=existingEntry {
            guard entry.targetPath==target.path else {throw ConfigPatchError.corruptedLedger(ledgerURL.path)}
            guard let current=originalData else {throw ConfigPatchError.writeFailed("原文件已由外部删除，请先回退记录")}
            let prior=try backup(entry)
            keepEdits=entry.mergedUserEdits==true || Self.sha256Hex(current) != entry.afterSHA256
            source = keepEdits ? try document(kind,entry).strip(from:current,original:prior).data : prior
        }
        let patchedData = try document(kind).apply(to:source)
        if let entry=existingEntry,patchedData==originalData,Self.sha256Hex(patchedData)==entry.afterSHA256 {
            return entry // Preserve the event timestamp and Codex trust on a second click.
        }
        guard patchedData.count <= 4 << 20 else { throw ConfigPatchError.writeFailed("写入后将超过 4 MiB，无法安全更新") }
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try ensureNoSymlinks(from: home, to: target)

        // Persist backup and ledger BEFORE touching the external file so an unwritable
        // or corrupted ledger can never leave an untracked external modification behind.
        var backupFileName = existingEntry?.backupFile
        let existedBefore = existingEntry?.existedBefore ?? existed
        let beforeHash = existingEntry?.beforeSHA256 ?? originalData.map(Self.sha256Hex)
        let beforePreview = existedBefore ? "原配置已备份" : "原文件不存在"
        var createdBackupURL: URL?

        if existingEntry == nil, let originalData {
            try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
            let name = "\(kind.rawValue).bak"
            let backupURL = backupsDir.appendingPathComponent(name, isDirectory: false)
            try ensureNoSymlinks(from:supportRoot,to:backupURL)
            try originalData.write(to: backupURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            backupFileName = name
            createdBackupURL = backupURL
        }

        let entry = ConfigLedgerEntry(
            id: kind.rawValue,
            provider: kind.providerName,
            title: kind.title,
            targetPath: target.path,
            summary: kind.summary,
            marker: kind == .codexHooks ? "'\(executablePath)' \(kind.marker)" : kind.marker,
            appliedAt: now(),
            existedBefore: existedBefore,
            beforeSHA256: beforeHash,
            afterSHA256: Self.sha256Hex(patchedData),
            backupFile: backupFileName,
            beforePreview: beforePreview,
            afterPreview: preview(kind),
            mergedUserEdits: keepEdits,
            ownedCommand: command(kind)
        )
        ledger.removeAll { $0.id == kind.rawValue }
        ledger.append(entry)
        do {
            try saveLedger(ledger)
        } catch {
            if let createdBackupURL { try? fm.removeItem(at: createdBackupURL) }
            throw error
        }

        do {
            try ensureNoSymlinks(from:home,to:target)
            if let originalData {
                guard try readTarget(target) == originalData else {throw ConfigPatchError.writeFailed("写入前配置已变更，请重试")}
                if patchedData != originalData {try patchedData.write(to:target,options:.atomic)}
            } else {
                try patchedData.write(to:target,options:.withoutOverwriting)
            }
            if let perms = existingPermissions {
                try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: target.path)
            } else if !existed {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
        } catch {
            try? saveLedger(previousLedger)
            if let createdBackupURL { try? fm.removeItem(at: createdBackupURL) }
            throw error
        }
        return entry
    }

    @discardableResult
    func revert(_ kind: ManagedConfigKind) throws -> ConfigRevertOutcome {
        var ledger = try loadLedgerStrict()
        guard let index = ledger.firstIndex(where: { $0.id == kind.rawValue }) else {
            return ConfigRevertOutcome(kind: kind, mode: "无需回退")
        }
        let entry = ledger[index]
        let target = kind.targetURL(home: home)
        let fm = FileManager.default
        guard entry.targetPath == target.path, entry.backupFile == nil || entry.backupFile == kind.rawValue+".bak" else {
            throw ConfigPatchError.corruptedLedger(ledgerURL.path)
        }
        let mode: String

        if let plugin=kind.plugin {
            try uninstall(plugin, entry:entry, at:target)
            mode="已移除 Kajo 插件，保留其他文件"
        } else if !fm.fileExists(atPath: target.path) {
            mode = "目标文件已不存在，已清理账本记录"
        } else {
            try ensureNoSymlinks(from: home, to: target)
            let currentData = try readTarget(target)
            let prior=try backup(entry)
            if entry.mergedUserEdits != true && Self.sha256Hex(currentData) == entry.afterSHA256 {
                if let backupData=prior {
                    let perms = try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber
                    try backupData.write(to: target, options: .atomic)
                    if let perms { try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: target.path) }
                    mode = "已逐字节恢复原始文件"
                } else {
                    try fm.removeItem(at: target)
                    mode = "已删除 Kajo 新建的配置文件"
                }
            } else {
                // External edits detected: strip only Kajo-managed entries and keep user edits intact.
                let stripped = try document(kind,entry).strip(from: currentData, original:prior)
                if stripped.isEmpty && !entry.existedBefore {
                    try fm.removeItem(at: target)
                    mode = "外部编辑过，已摘除 Kajo 条目并清理空文件"
                } else {
                    let perms = try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber
                    try stripped.data.write(to: target, options: .atomic)
                    if let perms { try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: target.path) }
                    mode = "保留外部新编辑，仅精确移除 Kajo Hook 条目"
                }
            }
        }

        ledger.remove(at: index)
        try saveLedger(ledger)
        if let name = entry.backupFile {
            try? fm.removeItem(at: backupsDir.appendingPathComponent(name, isDirectory: false))
        }
        return ConfigRevertOutcome(kind: kind, mode: mode)
    }

    @discardableResult
    func revertAll() throws -> [ConfigRevertOutcome] {
        _ = try loadLedgerStrict()
        var outcomes = [ConfigRevertOutcome]()
        for kind in ManagedConfigKind.allCases where status(for: kind).isActive {
            outcomes.append(try revert(kind))
        }
        return outcomes
    }

    func ensureNoSymlinks(from base: URL, to target: URL) throws {
        let basePath = Self.normalize(base).path
        var baseInfo=stat()
        if lstat(basePath,&baseInfo)==0 && baseInfo.st_mode & S_IFMT == S_IFLNK {
            throw ConfigPatchError.unsafeSymlink(basePath)
        }
        let targetPath = Self.normalize(target).path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        guard targetPath.hasPrefix(prefix) else {
            throw ConfigPatchError.unsafeSymlink(targetPath)
        }
        let rel = String(targetPath.dropFirst(prefix.count))
        var current = basePath
        for component in rel.split(separator: "/") {
            current += "/" + component
            var info = stat()
            if lstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK {
                throw ConfigPatchError.unsafeSymlink(current)
            }
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum KajoHookRecorder {
    private static let maxInputBytes = 1 << 20
    private static let maxLogBytes = 4 << 20
    private static let allowedKeys: Set<String> = [
        "source", "hook_event_name", "event", "type", "kind",
        "session_id", "sessionId", "native_session_id",
        "turn_id", "turnId", "request_id", "requestId",
        "tool_use_id", "toolUseId", "call_id", "tool_name", "tool",
        "notification_type", "notificationType",
        "status", "state", "outcome", "stop_reason", "reason", "is_error",
        "workspace_roots", "workspace", "cwd",
        "title", "prompt", "message", "last_assistant_message", "error", "question",
        "atMs", "timestamp_ms", "timestamp", "time", "event_id", "agent"
    ]

    private static func sanitize(_ raw: [String: Any]) -> [String: Any] {
        var clean = [String: Any]()
        for (k, v) in raw where allowedKeys.contains(k) {
            if let s = v as? String {
                let limit = k == "last_assistant_message" ? 32768 : (["message","error","question"].contains(k) ? 2048 : 512)
                clean[k] = String(s.prefix(limit))
            } else if let arr = v as? [String], k == "workspace_roots" {
                clean[k] = Array(arr.prefix(4).map { String($0.prefix(1024)) })
            } else if let d = v as? [String: Any], k == "agent" {
                if let id = d["id"] as? String { clean[k] = ["id": String(id.prefix(64))] }
            } else if v is NSNumber || v is Bool {
                clean[k] = v
            }
        }
        return clean
    }

    private static func hasSymlinkComponent(from base: URL, to target: URL) -> Bool {
        let normBase = base.standardizedFileURL.path
        let normTarget = target.standardizedFileURL.path
        let prefix = normBase.hasSuffix("/") ? normBase : normBase + "/"
        guard normTarget.hasPrefix(prefix) else { return true }
        var current = normBase
        var info = stat()
        if lstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK { return true }
        for comp in normTarget.dropFirst(prefix.count).split(separator: "/") {
            current += "/" + comp
            if lstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK { return true }
        }
        return false
    }

    static func runCLI(edition rawEdition: String,
                       stdin: Data = FileHandle.standardInput.readData(ofLength: maxInputBytes + 1),
                       supportRoot: URL = ConfigPatchManager.defaultSupportRoot(),
                       now: Date = Date()) -> Bool {
        if rawEdition == "codex" { return CodexHook.receive(stdin) }
        guard let edition = TraeEdition(rawValue: rawEdition),
              !stdin.isEmpty, stdin.count <= maxInputBytes,
              let rawObject = try? JSONSerialization.jsonObject(with: stdin) as? [String: Any] else {
            return false
        }
        var object = sanitize(rawObject)
        object["source"] = edition.rawValue
        if object["atMs"] == nil && object["timestamp_ms"] == nil && object["timestamp"] == nil && object["time"] == nil {
            object["atMs"] = Int64(now.timeIntervalSince1970 * 1000)
        }
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return false
        }
        line.append(0x0A)
        guard line.count <= maxInputBytes else { return false }

        let hooksDir = supportRoot.appendingPathComponent("hooks", isDirectory: true)
        let logURL = hooksDir.appendingPathComponent("\(edition.rawValue).jsonl", isDirectory: false)
        guard !hasSymlinkComponent(from: supportRoot, to: logURL) else { return false }
        do {
            try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
            guard !hasSymlinkComponent(from: supportRoot, to: logURL) else { return false }
            let fd = Darwin.open(logURL.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            var st = stat()
            if fstat(fd, &st) == 0, (st.st_mode & S_IFMT) != S_IFREG { return false }
            let written = line.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base, raw.count)
            }
            guard written == line.count else { return false }
            if fstat(fd, &st) == 0, st.st_size > maxLogBytes {
                trimLog(at: logURL)
            }
            return true
        } catch {
            return false
        }
    }

    private static func trimLog(at url: URL) {
        guard let data = try? Data(contentsOf: url), data.count > maxLogBytes else { return }
        let start = data.count / 2
        if let newline = data[start...].firstIndex(of: 0x0A) {
            let tail = Data(data[(newline + 1)...])
            try? tail.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
