import AppKit
import CoreText

// A search changes the ink on the card, never the Row used by actions and read receipts.
struct SearchFocus: Equatable {
    let term: String
    let hit: HistoryHit?
    let index: Int
    let count: Int
    let fragments: Bool

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    func stamp(_ current: String) -> String {
        guard let hit else { return current }
        let status = current.components(separatedBy: " · ").first ?? current
        guard let date = hit.date else { return status }
        return status + " · " + Self.time.string(from: date)
    }

    func body(_ current: String) -> String {
        let source: String
        if let hit { source = hit.reply.isEmpty ? hit.question ?? "" : hit.reply }
        else { source = current }
        guard let text = HistoryText(term).excerpt(source) else { return source }
        return text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    var counter: String { "\(index + 1) / \(count)" + (fragments ? " 条" : "") }
    var counterWidth: CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        return ceil((counter as NSString).size(withAttributes: [.font: font]).width) + 6
    }
}

enum SearchInk {
    // Keep matching and UTF-16 offsets on the exact same displayed string.
    static func ranges(_ text: String, term: String) -> [NSRange] {
        guard !term.isEmpty else { return [] }
        var found = [NSRange]()
        let input = text as NSString
        var start = 0
        while start < input.length {
            let range = input.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                    range: NSRange(location: start, length: input.length - start), locale: .current)
            guard range.location != NSNotFound, range.length > 0 else { break }
            found.append(range)
            start = NSMaxRange(range)
        }
        return found
    }

    // Ranges stay in UTF-16 while a long match is split between display lines.
    static func clipped(_ matches: [NSRange], to source: NSRange, inset: Int = 0) -> [NSRange] {
        matches.compactMap {
            let part = NSIntersectionRange($0, source)
            guard part.length > 0 else { return nil }
            return NSRange(location: part.location - source.location + inset, length: part.length)
        }
    }

    struct Fragment {
        let text: String
        let source: NSRange
        let inset: Int
    }

    // When a late match would be hidden by the normal ellipsis, move the
    // excerpt to it. Never cut a composed character in half.
    static func fit(_ text: String, term: String, width: CGFloat, font: NSFont) -> Fragment {
        var offset = 0
        var inset = 0
        func piece(_ text: String, suffix: Int = 0) -> Fragment {
            let count = max(0, text.utf16.count - inset - suffix)
            return Fragment(text: text, source: NSRange(location: offset, length: count), inset: inset)
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        guard (text as NSString).size(withAttributes: attrs).width > width else { return piece(text) }
        let ellipsis = ("…" as NSString).size(withAttributes: attrs).width
        let limit = max(1, width - ellipsis - 2)
        var candidate = text
        if let match = text.localizedStandardRange(of: term),
           (String(text[..<match.upperBound]) as NSString).size(withAttributes: attrs).width > limit {
            var start = match.lowerBound
            for _ in 0..<8 where start > text.startIndex {
                let prior = text.index(before: start)
                let prefix = String(text[prior..<match.upperBound])
                if (prefix as NSString).size(withAttributes: attrs).width + ellipsis > limit { break }
                start = prior
            }
            if start > text.startIndex {
                offset = start.utf16Offset(in: text)
                inset = 1
                candidate = "…" + text[start...]
            }
        }
        let attr = NSAttributedString(string: candidate, attributes: attrs)
        guard attr.size().width > width else { return piece(candidate) }
        let n = CTTypesetterSuggestClusterBreak(CTTypesetterCreateWithAttributedString(attr), 0, limit)
        guard n > 0, n < attr.length, let end = String.Index(utf16Offset: n, in: candidate).samePosition(in: candidate)
        else { return piece(candidate) }
        return piece(String(candidate[..<end]) + "…", suffix: 1)
    }

    static func draw(_ raw: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat, ink: Ink,
                     color: NSColor, weight: NSFont.Weight, align: NSTextAlignment, term: String, matches: [NSRange],
                     matchColor: NSColor? = nil) {
        guard width > 0 else { return }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let fragment = fit(raw, term: term, width: width, font: font)
        let text = fragment.text
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let metrics = line.size()
        let left = align == .right ? x + width - metrics.width : x
        paintGroup(1, boxAt(x, y - 15, width, 31)) {
            line.draw(at: CGPoint(x: left, y: y - ceil(metrics.height) / 2))
            let ct = CTLineCreateWithAttributedString(line)
            let accent = matchColor ?? ink.searchMatch.withAlphaComponent(color.alphaComponent)
            for range in clipped(matches, to: fragment.source, inset: fragment.inset) {
                let a = CTLineGetOffsetForStringIndex(ct, range.location, nil)
                let b = CTLineGetOffsetForStringIndex(ct, NSMaxRange(range), nil)
                roundBox(boxAt(left + min(a,b), y + ceil(size * 0.53) + 1, abs(b-a), 1.5), accent)
            }
        }
    }
}
