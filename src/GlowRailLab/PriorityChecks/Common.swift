import Foundation
import SQLite3

// Built only by scripts/check-priority.sh. Every case receives an isolated
// writable root, no network access, and no access to the actual user home.
let qaRoot = URL(fileURLWithPath: CommandLine.arguments[0], isDirectory: false)
    .deletingLastPathComponent().appendingPathComponent("runtime", isDirectory: true)
let stamp = Date(timeIntervalSince1970: 1_799_999_000)
func stampAt(_ delta: Double) -> Date { stamp.addingTimeInterval(delta) }
private var failures = 0
private var checks = 0
func expect(_ test: Bool, _ name: String, _ note: String = "") {
    checks += 1
    if !test {
        failures += 1
        print("FAIL", name, note)
    }
    fflush(stdout)
}
func runPriorityAcceptance() {
    let scenario = CommandLine.arguments.last!
    dispatchPrecondition(condition: .onQueue(.main))
    guard CommandLine.arguments.contains("--offline"),
        ProcessInfo.processInfo.environment["KAJO_TEST_ROOT"] == qaRoot.path
    else { print("FAIL invalid fixture root"); exit(2) }
    let dir = qaRoot.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        switch scenario {
        case "short-hook": try batchCompletion()
        case "parallel-waits": try parallelWaits()
        case "storm": try storm()
        case "local-archive": try archiveCases(dir, rolling: false)
        case "local-missing": try archiveCases(dir, rolling: true)
        case "wire-conflict": try wireConflict(dir)
        case "join": try sourceFailure(dir)
        case "supersede": try supersede()
        case "managers": try managers()
        case "same-type": try sameTypeWaits()
        case "zero-wire": try zeroWire(dir)
        case "zcode-missing": try zcodeMissing(dir)
        case "busy": try busy(dir)
        case "interrupt": try interruptRead(dir)
        case "storage": try storage(dir)
        case "recovery": try recovery(dir)
        case "corrupt": try corrupt(dir)
        case "workbuddy": try workbuddy(dir)
        case "codex": try codex(dir)
        case "codex-items": try codexItems(dir)
        case "codex-active": try codexActive(dir)
        case "codex-preview": try codexActive(dir, previews: true)
        case "codex-recheck": try codexRecheck(dir)
        case "codex-preflight": try codexPreflight(dir)
        case "zcode": try zcode(dir)
        case "antigravity": try antigravity(dir)
        case "suspect": try suspect(dir)
        case "isolate": try isolate(dir)
        case "official": try official(dir)
        case "optional": try optional(dir)
        case "enhancement": try enhancement()
        case "receipt": try receipt()
        case "history": try history()
        case "lock": try lockCheck(dir)
        case "monitor": try monitor()
        default: print("FAIL unknown test", scenario); exit(2)
        }
    } catch {
        print("HARNESS_ERROR", scenario, String(describing: type(of: error)), (error as NSError).code)
        failures += 1
    }
    print(failures == 0 ? "PASS" : "FAIL", scenario, "checks", checks, "failures", failures)
    exit(failures == 0 && checks > 0 ? 0 : 1)
}
func writeSQL(_ file: URL, _ sql: String) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(file.path, &handle) == SQLITE_OK, let db = handle else { throw SourceIssue.unavailable }
    defer { sqlite3_close(db) }
    if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
        print("Fixture SQL", sqlite3_errcode(db))
        throw SourceIssue.unavailable
    }
}
func prepared(_ db: OpaquePointer, _ sql: String = "SELECT value FROM settings") -> OpaquePointer? {
    var pointer: OpaquePointer?
    return SQLitePolicy.prepare(db, sql, -1, &pointer, nil) == SQLITE_OK ? pointer : nil
}
func openVerified(_ file: URL, _ layout: SQLiteLayout = .projects) throws -> ReadOnlySQLiteConnection {
    guard let conn = ReadOnlySQLiteConnection(url: file) else { throw SourceIssue.unavailable }
    try SQLitePolicy.verify(conn.handle, layout, file)
    return conn
}
func readScalar(_ file: URL, _ layout: SQLiteLayout = .projects, _ sql: String = "SELECT value FROM settings") -> Int?
{
    guard let conn = try? openVerified(file, layout) else { return nil }
    defer { conn.close() }
    guard let stmt = prepared(conn.handle, sql) else { return nil }
    defer { sqlite3_finalize(stmt) }
    guard SQLitePolicy.step(stmt) == SQLITE_ROW else { return nil }
    return Int(sqlite3_column_int64(stmt, 0))
}
func makePulse(
    _ event: String, _ delta: Double, turn: String = "1", id: String = "session_probe", source: String = "kimi",
    fields: [String: Any] = [:], realtime: Bool = false
) throws -> HookPulse {
    var input: [String: Any] = [
        "hook_event_name": event, "session_id": id, "turn_id": turn, "agent_id": "main", "cwd": "/fixture",
        "prompt": "synthetic",
    ]
    if source == "kimi" { input["client_type"] = "kimi_code_desktop" }
    if event == "Stop" { input[source == "kimi" ? "response_text" : "last_assistant_message"] = "approved-response" }
    input.merge(fields) { _, new in new }
    let data = try JSONSerialization.data(withJSONObject: input)
    guard let pulse = ProviderHook.decode(source, data: data, now: realtime ? Date() : stampAt(delta)) else {
        throw SourceIssue.incompatible
    }
    return pulse
}
func item(
    _ provider: AgentProvider, _ phase: AgentPhase, _ delta: Double, turn: String = "1", id: String = "session_probe",
    read: ReadState = .unknown, body: String = "native", live: Bool = false
) -> AgentSession {
    let t = live ? Date() : stampAt(delta)
    return AgentSession(
        provider: provider, id: id, client: .desktop, title: "task", cwd: "/fixture", turnID: turn, phase: phase,
        message: body, read: read, started: live ? t : stamp, updated: t, prompt: "synthetic",
        waitingSince: phase.isWaiting ? t : nil)
}
final class Fixed: HistoryReading {
    let provider: AgentProvider
    var sourceIssue: SourceIssue?
    var snapshotIssue: SourceIssue?
    var items = [AgentSession]()
    var oldAnswer: String? = nil
    private let lock = NSLock()
    private var reads = 0
    var hits: Int { lock.withLock { reads } }
    init(_ p: AgentProvider) { provider = p }
    func snapshot() throws -> [AgentSession] {
        lock.withLock { reads += 1 }
        if let sourceIssue { throw sourceIssue }
        return items
    }
    func readHistory(_ batch: HistoryBatch) throws {
        if let sourceIssue { throw sourceIssue }
        for id in batch.sessions.keys {
            let doc = HistoryDocument()
            if let text = oldAnswer { doc.add("0", question: "old", reply: text) }
            batch.emit(id, doc)
        }
    }
}
