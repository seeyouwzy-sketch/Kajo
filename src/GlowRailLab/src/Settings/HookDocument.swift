import Foundation

/// Pure transformations. The manager owns path checks, the backup, and atomic writes.
struct HookDocument {
    typealias Object = [String: Any]
    let kind: ManagedConfigKind
    let command: String

    private static let agyKey = "kajo-session-sidebar"

    private func root(_ data: Data?) throws -> Object {
        guard let data, !data.isEmpty else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw ConfigPatchError.invalidExistingJSON(kind.providerName)
        }
        return object
    }

    private func dictionary(_ item: Any?) throws -> Object {
        guard let item else { return [:] }
        guard let result = item as? Object else { throw ConfigPatchError.invalidExistingJSON(kind.providerName) }
        return result
    }

    private func encoded(_ value: Object) throws -> Data {
        var data = try JSONSerialization.data(
            withJSONObject: value,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(10)
        return data
    }

    private func handler(_ event: String) -> Object {
        if kind == .grokWindowHooks { return ["command": command, "timeout": 2] }
        var result: Object = ["type": "command", "command": command, "timeout": kind.edition == nil ? 2 : 5]
        if kind == .codexHooks || kind == .zcodeHooks || (kind.edition != nil && event == "Notification") {
            result["async"] = true
        }
        return result
    }

    private func group(_ event: String) -> Object {
        var value: Object = ["hooks": [handler(event)]]
        if event == "Notification" {
            value["matcher"] =
                kind == .workBuddyHooks ? "permission_prompt|idle_prompt" : kind == .grokHooks
                ? "permission_prompt"
                : "permission_prompt|agent_needs_input|ask_user_question|document_review|browser_interaction|idle_prompt"
        } else if kind == .antigravityHooks {
            value["matcher"] = ".*"
        }
        return value
    }

    private func updateEvents(_ events: inout Object, adding: Bool) throws {
        for event in kind.events {
            guard adding || events[event] != nil else { continue }
            guard let existing = (events[event] ?? []) as? [Object] else {
                throw ConfigPatchError.invalidExistingJSON(kind.providerName + " · " + event)
            }
            let direct = kind == .grokWindowHooks || (kind == .antigravityHooks && event != "PostToolUse")
            var output = [Object]()
            for var item in existing {
                if direct {
                    if item["command"] as? String != command { output.append(item) }
                } else if let hooks = item["hooks"] as? [Object] {
                    let kept = hooks.filter { $0["command"] as? String != command }
                    if kept.count == hooks.count {
                        output.append(item)
                    } else if !kept.isEmpty {
                        item["hooks"] = kept
                        output.append(item)
                    }
                } else {
                    // Unknown future runner/group shapes cannot be safely rewritten.
                    throw ConfigPatchError.invalidExistingJSON(kind.providerName + " · " + event)
                }
            }
            if adding { output.append(direct ? handler(event) : group(event)) }
            if output.isEmpty && !existing.isEmpty { events.removeValue(forKey: event) } else { events[event] = output }
        }
    }

    func apply(to existing: Data?) throws -> Data {
        if kind == .kimiHooks { return try addingTOML(to: existing ?? Data()) }
        var document = try root(existing)
        if kind == .workBuddyHooks, document["disableAllHooks"] as? Bool == true {
            throw ConfigPatchError.writeFailed("请先在 WorkBuddy 中允许使用 Hook")
        }
        if kind.edition != nil || kind == .grokWindowHooks {
            if let version = document["version"] {
                guard let number = version as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    number.doubleValue == 1
                else { throw ConfigPatchError.invalidExistingJSON(kind.providerName) }
            } else {
                document["version"] = 1
            }
        }
        if kind == .antigravityHooks {
            guard document[Self.agyKey] == nil else {
                throw ConfigPatchError.writeFailed("已存在同名 Antigravity 配置，请先检查 kajo-session-sidebar")
            }
            var named = Object()
            try updateEvents(&named, adding: true)
            document[Self.agyKey] = named
        } else {
            var hooks = try dictionary(document["hooks"])
            if kind == .zcodeHooks {
                var events = try dictionary(hooks["events"])
                if let enabled = hooks["enabled"] {
                    guard let flag = enabled as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue
                    else {
                        throw ConfigPatchError.writeFailed("请先在 ZCode 中确认开启全局 Hooks，Kajo 不会代为启用其他规则")
                    }
                } else if !events.isEmpty {
                    throw ConfigPatchError.writeFailed("请先在 ZCode 中确认现有 Hooks 已启用")
                }
                try updateEvents(&events, adding: true)
                hooks["enabled"] = true
                hooks["events"] = events
            } else {
                try updateEvents(&hooks, adding: true)
            }
            document["hooks"] = hooks
        }
        return try encoded(document)
    }

    func strip(from data: Data, original: Data?) throws -> (data: Data, isEmpty: Bool) {
        if kind == .kimiHooks {
            let stripped = try withoutTOML(data)
            return (stripped, stripped.isEmpty)
        }
        var document = try root(data)
        let originalDoc = try root(original)
        let key = kind == .antigravityHooks ? Self.agyKey : "hooks"
        var hooks = try dictionary(document[key])
        if kind == .zcodeHooks {
            var events = try dictionary(hooks["events"])
            try updateEvents(&events, adding: false)
            let prior = try dictionary(originalDoc["hooks"])
            if events.isEmpty && prior["events"] == nil {
                hooks.removeValue(forKey: "events")
            } else {
                hooks["events"] = events
            }
            if events.isEmpty && prior["enabled"] == nil && hooks["enabled"] as? Bool == true {
                hooks.removeValue(forKey: "enabled")
            }
        } else {
            try updateEvents(&hooks, adding: false)
        }
        if hooks.isEmpty && originalDoc[key] == nil {
            document.removeValue(forKey: key)
        } else if document[key] != nil {
            document[key] = hooks
        }
        if kind.edition != nil || kind == .grokWindowHooks, originalDoc["version"] == nil, document["version"] as? Int == 1 {
            document.removeValue(forKey: "version")
        }
        return (try encoded(document), document.isEmpty)
    }

    // Kimi reads [[hooks]] at user scope. Append the literal section without
    // decoding or reserializing unrelated TOML values. Never remove an edited block.
    private static let start = "# >>> Kajo managed hooks"
    private static let end = "# <<< Kajo managed hooks"

    private func tomlBlock() throws -> Data {
        let quoted = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
            .replacingOccurrences(of: "\\/", with: "/")
        var text = "\n" + Self.start + "\n"
        for event in kind.events {
            text += "[[hooks]]\nevent = \"\(event)\"\ncommand = \(quoted)\ntimeout = 2\n"
        }
        return Data((text + Self.end + "\n").utf8)
    }

    // Accept ordinary tables, keys and arrays. Refuse ambiguous input rather
    // than risk appending a hook inside a multiline value or inline hooks table.
    private func appendable(_ text: String) -> Bool {
        var ends = [Character]()
        for line in text.split(whereSeparator: \.isNewline) {
            var quote: Character?
            var escaped = false
            var shape = ""
            for c in line {
                if let delimiter = quote {
                    if escaped {
                        escaped = false
                    } else if delimiter == "\"" && c == "\\" {
                        escaped = true
                    } else if c == delimiter {
                        quote = nil
                    }
                    continue
                }
                if c == "#" { break }
                if c == "\"" || c == "'" {
                    quote = c
                    shape.append("x")
                    continue
                }
                if c == "[" { ends.append("]") }
                if c == "{" { ends.append("}") }
                if c == "]" || c == "}" {
                    guard ends.popLast() == c else { return false }
                }
                if !c.isWhitespace { shape.append(c) }
            }
            if quote != nil { return false }
            if !shape.isEmpty && ends.isEmpty && !shape.hasPrefix("[") && !shape.hasSuffix("]") {
                guard let separator = shape.firstIndex(of: "="), separator != shape.startIndex,
                    shape.index(after: separator) != shape.endIndex
                else { return false }
            }
        }
        return ends.isEmpty
    }

    private func addingTOML(to data: Data) throws -> Data {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
            !text.contains(Self.start), !text.contains(Self.end), appendable(text),
            !text.contains("\"\"\""), !text.contains("'''"),
            text.range(
                of: #"(?m)^\s*(?:\[\s*["']?hooks["']?\s*(?:\]|\.)|["']?hooks["']?\s*[=.])"#, options: .regularExpression
            ) == nil
        else {
            throw ConfigPatchError.writeFailed("Kimi Code 配置结构不支持安全追加，原文件已保留")
        }
        return try data + tomlBlock()
    }

    private func withoutTOML(_ data: Data) throws -> Data {
        let block = try tomlBlock()
        var rest = data
        if let range = rest.range(of: block) { rest.removeSubrange(range) }
        guard rest.range(of: Data(Self.start.utf8)) == nil, rest.range(of: Data(Self.end.utf8)) == nil,
            rest.range(of: Data(command.utf8)) == nil
        else {
            throw ConfigPatchError.writeFailed("Kimi Code 的 Kajo 区块已被外部修改，请先核对。原文件和备份已保留")
        }
        return rest
    }
}
