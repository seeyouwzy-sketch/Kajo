import AppKit
import CoreText

// A deck considers at most six neighbouring rows. Keep two more across
// a direction change. Store the original value before hover and buttons
// adjust the copy for this frame.
struct PreviewCache {
  private struct Entry {
    let row:Row
    let liveMode:Bool
    let layout:PreviewLayout
  }
  private var entries=[Entry]()
  static let capacity=8

  mutating func layout(_ row:Row,liveMode:Bool,folderLink:String?,focus:SearchFocus?)->PreviewLayout {
    if let i=entries.firstIndex(where:{$0.row.id==row.id}) {
      let entry=entries[i]
      if entry.liveMode==liveMode,entry.row==row,
         entry.layout.folderLink==folderLink,entry.layout.focus==focus {
        return entry.layout
      }
      entries.remove(at:i)
    }
    let layout=PreviewLayout(row,liveMode:liveMode,folderLink:folderLink,focus:focus)
    if entries.count==Self.capacity {entries.removeFirst()}
    entries.append(Entry(row:row,liveMode:liveMode,layout:layout))
    return layout
  }
}

// A long question or folded tail occupies a single line. Preserve the full
// font metrics, including fallback fonts outside the visible fragment. Leave
// truncation, colour and subpixel positioning to the normal AppKit renderer.
final class PreviewLabel {
  private let text:String
  private let size:CGFloat
  private lazy var line=measure()
  private static let directional=try? NSRegularExpression(pattern:#"[\p{bc=R}\p{bc=AL}\p{Bidi_Control}]"#)

  init?(_ string:String?,size:CGFloat) {
    guard let string,!string.isEmpty else{return nil}
    text=firstDisplayLine(string)
    self.size=size
  }

  private func measure()->(text:String,height:CGFloat) {
    let font=NSFont.systemFont(ofSize:size)
    let style=NSMutableParagraphStyle()
    style.alignment = .left
    style.lineBreakMode = .byTruncatingTail
    let full=NSAttributedString(string:text,attributes:[.font:font,.paragraphStyle:style])
    let bounds=full.size()
    let height=ceil(bounds.height)
    // Keep a full line of shaping context beyond the widest card. A bidi
    // suffix can reorder visible glyphs, so always draw that input intact.
    let width=PreviewLayout.bodyWidth
    guard bounds.width>2*width,let directional=Self.directional,
          directional.firstMatch(in:text,range:NSRange(location:0,length:full.length))==nil
    else{return (text,height)}
    let typesetter=CTTypesetterCreateWithAttributedString(full)
    let end=CTTypesetterSuggestClusterBreak(typesetter,0,2*width)
    guard end>0,end<full.length else{return (text,height)}
    let prefix=full.attributedSubstring(from:NSRange(location:0,length:end))
    return (prefix.size().width>width+size ? prefix.string:text,height)
  }

  func draw(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ color:NSColor) {
    label(width<=PreviewLayout.bodyWidth ? line.text:text,boxAt(x,y-10,width,20),
          size,.regular,color,measuredHeight:line.height)
  }
}
