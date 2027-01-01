import AppKit

// Only shorten a numbered title in the view. The model retains its full
// search string, accessible name and native session ID.
enum SessionTitle {
    static func fit(_ title: String, width: CGFloat, font: NSFont, term: String = "") -> String {
        guard let suffix = CardContent.branchSuffix(title) else { return title }
        func measure(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        guard measure(title) > width else { return title }
        let tag = String(suffix)
        let available = width - measure(tag)
        guard available >= 0 else { return measure("…") <= width ? "…" : "" }
        guard measure("…" + tag) <= width else { return tag }

        let head = String(title[..<suffix.startIndex])
        let fragment = SearchInk.fit(head, term: term, width: available, font: font)
        let compact = fragment.text + tag
        // A match may cross the opening bracket, or need more space than
        // the excerpt with its surrounding context. Prefer the match then.
        if !term.isEmpty, !compact.localizedStandardContains(term),
           let match = title.localizedStandardRange(of: term), match.lowerBound < suffix.startIndex {
            let prefix = match.lowerBound == title.startIndex ? "" : "…"
            let text = match.upperBound < suffix.startIndex
                ? String(title[match]) + "…" + tag : String(title[match.lowerBound...])
            if measure(prefix + text) <= width { return prefix + text }
        }
        return measure(compact) <= width ? compact : "…" + tag
    }

    static func draw(_ title: String, _ frame: CGRect, _ size: CGFloat, _ color: NSColor) {
        let text = fit(title, width: frame.width, font: .systemFont(ofSize: size, weight: .semibold))
        label(text, frame, size, .semibold, color)
    }
}
