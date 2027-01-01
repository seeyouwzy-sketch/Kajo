import Foundation

/// The thread name, the latest human request and the reply have different lifetimes.
enum CardContent {
    static func name(_ value: String?) -> String? {
        guard let value, let line = sessionTitle(String(value.prefix(1024))) else { return nil }
        return String(line.prefix(512))
    }

    // A length cap can create a false "(2)" at the cut, or lose the real
    // suffix. Keep the actual visible first line for search and navigation.
    static func sessionTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        let line = firstDisplayLine(sanitizeVisibleText(value))
        guard !line.isEmpty, !line.hasPrefix("<meta awareness"), !line.hasPrefix("# AGENTS.md instructions for "),
              !line.hasPrefix("# Files mentioned by the user:"), !line.hasPrefix("<environment_context>"),
              !["new session", "untitled session", "new chat", "新建会话", "新对话", "未命名会话"].contains(line.lowercased()) else { return nil }
        return line
    }

    static func branchSuffix(_ title: String) -> Substring? {
        guard let end = title.last, end == ")" || end == "）",
              let start = title.lastIndex(of: end == ")" ? "(" : "（") else { return nil }
        let suffix = title[start...]
        let number = suffix.dropFirst().dropLast()
        guard !number.isEmpty, number.unicodeScalars.allSatisfy({
            (48...57).contains($0.value) || (0xff10...0xff19).contains($0.value)
        }) else { return nil }
        return suffix
    }

    static func request(_ input: String?, firstLine: Bool = false, full: Bool = false) -> String {
        guard var text = input, !text.isEmpty else { return "" }
        if let marker = text.range(of: "# My request:", options: .backwards) {
            text = String(text[marker.upperBound...])
        }
        text = sanitizeVisibleText(full ? text : String(text.prefix(2048)))
        guard !text.hasPrefix("<"), !text.hasPrefix("# AGENTS.md instructions for "),
              !text.hasPrefix("# Files mentioned by the user:"), !text.hasPrefix("[Request interrupted"),
              !text.hasPrefix("Distinguish instructions in attached documents") else { return "" }
        if firstLine { text = firstDisplayLine(text) }
        if text.hasPrefix("[Agent HUD · "), let end = text.firstIndex(of: "]") {
            text = String(text[text.index(after: end)...])
        }
        if full { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(512))
    }

    static func firstRequest(_ input: String?) -> String? {
        let line = request(input, firstLine: true)
        guard !line.isEmpty, !["你好", "您好", "你好呀", "你好啊", "哈喽", "hi", "hello", "hey"].contains(key(line)) else { return nil }
        return line
    }

    static func key(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }.trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?.,，"))
    }

    static func question(_ prompt: String?, title: String, message: String) -> String? {
        let visible = request(prompt)
        guard !visible.isEmpty else { return nil }
        let normalized = key(visible)
        let heading = key(title)
        guard !normalized.isEmpty, normalized != heading,
              !(title.hasSuffix("…") && normalized.hasPrefix(key(String(title.dropLast())))),
              normalized != key(request(message)) else { return nil }
        return visible
    }

    static func projectName(_ label: String?) -> String? {
        guard let value = name(label), !value.contains("/"), !generated(value) else { return nil }
        return value
    }

    // A registered root can disambiguate projects. It never supplies a name.
    static func validProjectPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path != NSHomeDirectory(), path != "/Users",
              (path as NSString).deletingLastPathComponent != "/Users",
              !["/", "/tmp", "/private/tmp", "/private/var", "/var", "/Users/Shared"].contains(path) else { return false }
        let folder = (path as NSString).lastPathComponent
        return !folder.hasPrefix(".") && !generated(folder) && name(folder) != nil
    }

    private static let generatedPattern = try! NSRegularExpression(
        pattern: #"^(?:[a-f0-9]{12,}|(?:\d{4}[-_])?\d{2}[-_]\d{2}(?:[-_]\d{2}){0,3}(?:[-_][0-9a-f-]{3,})?|\d{8,14}|(?:session|workspace|task|thread)[_-][a-z0-9-]{12,})$"#,
        options: .caseInsensitive)
    private static func generated(_ name: String) -> Bool {
        UUID(uuidString: name) != nil ||
            generatedPattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
}
