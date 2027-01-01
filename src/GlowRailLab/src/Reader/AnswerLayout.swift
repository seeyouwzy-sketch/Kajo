import AppKit
import CoreText

// Measured in the same 450 pt coordinates as PreviewLayout. Only the
// foreground card grows. The document scrolls before it can cross the deck.
struct AnswerLayout {
    struct Option {
        let frame: CGRect
        let lines: [String]
    }
    let target: CodexAnswerTarget
    let badge: String?
    let stamp: String?
    let status: CodexAnswer.Status?
    let question: [String]
    let compact: Bool
    let height: CGFloat
    let viewport: CGRect
    let documentHeight: CGFloat
    let options: [Option]
    let other: CGRect?
    let input: CGRect?
    let footerY: CGFloat
    var scrolls: Bool { documentHeight > viewport.height }
    static let maxHeight: CGFloat = 364

    private static func measure(_ value: String, size: CGFloat) -> CGFloat {
        ceil((value as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:.medium)]).width)
    }

    // Match the fonts used for drawing. Explicit breaks and wide clusters
    // matter, so character counts cannot decide whether quick replies fit.
    private static func lines(_ text: String, width: CGFloat, question: Bool) -> [String] {
        let raw = text.trimmingCharacters(in:.whitespacesAndNewlines) as NSString
        let normal = NSFont.systemFont(ofSize:13.5,weight:question ? .regular:.medium)
        func setter(_ font: NSFont) -> CTTypesetter {
            CTTypesetterCreateWithAttributedString(NSAttributedString(string:raw as String,attributes:[.font:font]))
        }
        let body = setter(normal)
        let first = question ? setter(.systemFont(ofSize:14,weight:.medium)) : body
        var start = 0, result = [String]()
        while start < raw.length {
            let n = CTTypesetterSuggestLineBreak(result.isEmpty ? first : body,start,width - 1)
            let count = n > 0 ? n : raw.rangeOfComposedCharacterSequence(at:start).length
            let line = raw.substring(with:NSRange(location:start,length:count))
            result.append(line.trimmingCharacters(in:.whitespacesAndNewlines))
            start += count
        }
        return result
    }

    init(target: CodexAnswerTarget, hasPrompt: Bool, hasProject: Bool, wait: String,
         custom: Bool, status: CodexAnswer.Status?) {
        self.target = target
        self.status = status
        let form = target.form
        let bodyTop: CGFloat = hasPrompt ? 78 : 52
        let lines = Self.lines(form.title,width:PreviewLayout.bodyWidth,question:true)
        question = lines
        let textHeight = CGFloat(lines.count) * 21
        let widths = form.options.map { max(68,Self.measure($0,size:12.6)+30) }
        let label = "可稍后答"
        let full = label+" · "+wait
        let right = hasProject ? full : wait
        let rightWidth = Self.measure(right,size:12) + (hasProject ? 14 : 3)
        let space = widths.reduce(CGFloat(76)) { $0 + $1 + 8 }
        compact = !custom && !widths.isEmpty && bodyTop + textHeight <= 122 &&
            form.options.allSatisfy { $0.rangeOfCharacter(from:.newlines) == nil } &&
            space + 12 + rightWidth <= PreviewLayout.bodyWidth
        let locked = status?.locked == true
        badge = locked || hasProject ? nil : (compact ? label : full)
        stamp = locked ? nil : hasProject ? full : (compact ? wait : nil)
        let feedback: CGFloat = status == nil ? 0 : 23

        if compact {
            var x: CGFloat = 2
            let y = 126 - bodyTop
            options = widths.enumerated().map { i, w in
                defer { x += w+8 }
                return Option(frame:boxAt(x,y,w,32),lines:[form.options[i]])
            }
            other = boxAt(x,y,76,32)
            input = nil
            documentHeight = y + 33
            viewport = boxAt(20,bodyTop,410,documentHeight)
            height = 171 + feedback
            footerY = 142
        } else {
            var y = textHeight + 12
            options = form.options.map { text in
                let rows = Self.lines(text,width:314,question:false)
                let h = max(38,CGFloat(rows.count)*19+16)
                defer { y += h + 6 }
                return Option(frame:boxAt(0,y,410,h),lines:rows)
            }
            other = nil
            documentHeight = y
            let h = min(Self.maxHeight,max(171,bodyTop+y+53+feedback))
            height = h
            let bottom = h - 51 - feedback
            viewport = boxAt(20,bodyTop,410,bottom-bodyTop-2)
            let inputWidth = hasProject ? 410 - rightWidth - 20 : 410
            input = boxAt(20,bottom,inputWidth,35)
            footerY = bottom + 17.5
        }
    }

    func extending(_ frame: CGRect, in clip: CGRect) -> CGRect {
        let y = min(frame.minY,clip.maxY - 8 - height)
        return boxAt(frame.minX,max(clip.minY+6,y),frame.width,height)
    }
}
