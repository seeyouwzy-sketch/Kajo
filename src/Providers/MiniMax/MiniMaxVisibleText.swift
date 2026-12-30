import Foundation

// Display messages may mix plain text and XML-like internal blocks. Parse only
// the known private wrappers so ordinary comparisons and Markdown remain intact.
enum MiniMaxVisibleText {
    private static let privateTags: Set<String> = [
        "think", "thinking", "reasoning", "reasoningcontent", "analysis", "thought", "thoughts",
        "tool", "toolcall", "toolcalls", "toolresult", "toolresults", "tooluse", "toolresponse",
        "tooloutput", "toolinput", "toolcode", "functioncall", "functioncalls", "functionresult",
        "invoke", "parameter"
    ]

    static func extract(_ text: String) -> String { extract(text, full: false) }
    static func extract(_ text: String, full: Bool) -> String {
        guard text.contains("<") else { return trim(text, full: full) }
        let bytes = Array(text.utf8)
        var visible = [UInt8]()
        var stack = [String]()
        var i = 0
        while i < bytes.count {
            guard bytes[i] == 60 else { // <
                if stack.isEmpty { visible.append(bytes[i]) }
                i += 1
                continue
            }
            var cursor = i + 1
            let closing = cursor < bytes.count && bytes[cursor] == 47
            if closing { cursor += 1 }
            let start = cursor
            while cursor < bytes.count {
                let byte = bytes[cursor]
                guard (65...90).contains(byte) || (97...122).contains(byte) ||
                        byte == 45 || byte == 95 || byte == 58 else { break }
                cursor += 1
            }
            let name = String(decoding: bytes[start..<cursor], as: UTF8.self)
                .lowercased().split(separator: ":").last.map { $0.filter { $0 != "_" && $0 != "-" } } ?? ""
            guard privateTags.contains(name) else {
                if cursor == bytes.count && name.count >= 3 && privateTags.contains(where: { $0.hasPrefix(name) }) {
                    break
                }
                if stack.isEmpty { visible.append(bytes[i]) }
                i += 1
                continue
            }

            // Attribute values may contain '>'. Incomplete tags suppress the tail.
            var quote: UInt8?
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if let delimiter = quote {
                    if byte == delimiter { quote = nil }
                } else if byte == 34 || byte == 39 {
                    quote = byte
                } else if byte == 62 { break }
                cursor += 1
            }
            if closing && stack.isEmpty { visible.removeAll() } // missing opening fragment
            guard cursor < bytes.count else { break }
            if closing {
                if stack.last == name { stack.removeLast() }
            } else if bytes[cursor - 1] != 47 {
                stack.append(name)
            }
            i = cursor + 1
        }
        return trim(String(decoding: visible, as: UTF8.self), full: full)
    }

    private static func trim(_ text: String, full: Bool) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return full ? clean : String(clean.prefix(4000))
    }
}
