import Darwin
import Foundation

// Local stdio only. There is no listener, no file or process argument from the
// caller, and no authority over the host. Only the main turn start permits bounded user text.
struct KajoMiniMaxBridge {
    private typealias Object = [String: Any]
    private enum Phase { case initial, negotiating, ready }
    private var phase = Phase.initial
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let statuses = ["completed", "aborted", "error"]
    private static let maxLine = 64 * 1024

    private static let tool: Object = [
        "name": "refresh",
        "description": "Notify local Kajo of a main turn. Only turn.start may include the visible prompt.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "hook_event_name": ["type": "string", "enum": KajoPluginExport.desktopEvents] as Object,
                "sessionId": ["type": "string", "minLength": 1, "maxLength": 128] as Object,
                "turnId": ["type": "string", "minLength": 1, "maxLength": 256] as Object,
                "status": ["type": "string", "enum": statuses] as Object,
                "prompt": ["type": "string", "maxLength": 2048] as Object,
            ],
            "required": ["hook_event_name", "sessionId", "turnId"], "additionalProperties": false,
        ] as Object,
    ]

    private static func validID(_ id: Any?) -> Bool {
        if let s = id as? String { return (1...256).contains(s.utf8.count) }
        guard let n = id as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
        return n as? Int != nil
    }

    private static func validated(_ params: Object) -> Data? {
        guard params["name"] as? String == "refresh", let args = params["arguments"] as? Object,
            let name = args["hook_event_name"] as? String, KajoPluginExport.desktopEvents.contains(name),
            let session = args["sessionId"] as? String, MiniMaxAdapter.validID(session),
            let turn = args["turnId"] as? String, (1...256).contains(turn.utf8.count),
            turn.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
        else { return nil }
        // Reject subagent data and unexpected payloads before passing anything downstream.
        if name == "turn.complete" {
            guard args.count == 4, let status = args["status"] as? String, statuses.contains(status) else { return nil }
        } else if name == "turn.start", let prompt = args["prompt"] as? String {
            guard args.count == 4, prompt.utf16.count <= 2048 else {return nil}
        } else if args.count != 3 {
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: args)
    }

    mutating func handle(_ data: Data, notify: (Data) -> Bool) -> Data? {
        var id: Any = NSNull()
        func reply(_ result: Object) -> Data? {
            try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
        }
        func reject(_ code: Int, _ message: String) -> Data? {
            try? JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object,
            ])
        }
        guard data.count <= Self.maxLine,
            let request = try? JSONSerialization.jsonObject(with: data) as? Object
        else { return reject(-32700, "Parse error") }
        guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
            return reject(-32600, "Invalid request")
        }
        guard let rawID = request["id"] else {
            if method == "notifications/initialized", phase == .negotiating { phase = .ready }
            return nil
        }
        guard Self.validID(rawID) else { return reject(-32600, "Invalid request") }
        id = rawID
        let params = request["params"] as? Object ?? [:]
        switch method {
        case "ping": return reply([:])
        case "initialize":
            guard phase == .initial, let version = params["protocolVersion"] as? String else {
                return reject(-32602, "Invalid initialization")
            }
            phase = .negotiating
            return reply([
                "protocolVersion": Self.versions.contains(version) ? version : Self.versions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "kajo-minimax", "version": "1.0.0"],
            ])
        case "tools/list" where phase == .ready:
            return reply(["tools": [Self.tool]])
        case "tools/call" where phase == .ready:
            guard let event = Self.validated(params) else { return reject(-32602, "Invalid event") }
            let ok = notify(event)
            return reply(["isError": !ok, "content": [["type": "text", "text": ok ? "ok" : "ignored"]]])
        default: return reject(-32601, "Method unavailable")
        }
    }

    static func run() {
        var server = Self()
        var line = Data()
        var block = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(STDIN_FILENO, &block, block.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return }
            for byte in block.prefix(count) {
                if byte != 10 {
                    guard line.count < maxLine else { return }
                    line.append(byte)
                    continue
                }
                if var result = server.handle(line, notify: { ProviderHook.receive("minimax", data: $0) }) {
                    result.append(10)
                    do { try FileHandle.standardOutput.write(contentsOf: result) } catch { return }
                }
                line.removeAll(keepingCapacity: true)
            }
        }
    }
}
