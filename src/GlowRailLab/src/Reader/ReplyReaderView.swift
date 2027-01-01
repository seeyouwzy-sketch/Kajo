import AppKit

// Read-only, never a first responder. Studio owns the gestures so reaching
// the top or bottom cannot hand the remainder of a swipe to the deck.
final class ReplyReaderView:NSView {
  private final class ReturnButton:NSButton {
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
  }
  override var isFlipped:Bool {true}
  private let viewport=NSScrollView()
  private let document=NSTextView(frame:boxAt(0,0,PreviewLayout.bodyWidth,1))
  private let caret=ReplyCaret()
  private let thumb=CALayer()
  private let note=NSTextField(labelWithString:"仅显示已获取内容")
  let latest:NSButton=ReturnButton(title:"回到最新",target:nil,action:nil)
  private var textLayout:NSLayoutManager {document.layoutManager!}
  private var container:NSTextContainer {document.textContainer!}
  private var pitch:CGFloat=21
  private var dark=false
  private var animated=true
  private var partial=false
  private let running:Bool
  private let focus:SearchFocus?
  private var ink=Ink(dark:false)
  private var manuallyScrolled=false
  private var initialOffset:CGFloat=0
  private var hasNew=false
  private var reveal:Timer?
  private var target:String?
  private(set) var following=true
  var text:String {document.string}
  var offset:CGFloat {viewport.contentView.bounds.minY}
  var limit:CGFloat {max(0,document.frame.height-viewport.bounds.height)}
  var extent:CGFloat {
    // A static fifth line shares the timestamp and can already be truncated.
    let compact:CGFloat=pitch==21 ? 63:(running ? 95:76)
    return clamp((document.frame.height-compact)/168,0,1)
  }

  init(running:Bool,focus:SearchFocus?) {
    self.running=running
    self.focus=focus
    following=running
    super.init(frame:.zero)
    wantsLayer=true
    viewport.drawsBackground=false
    viewport.automaticallyAdjustsContentInsets=false
    viewport.hasVerticalScroller=false
    document.drawsBackground=false
    document.isEditable=false
    document.isSelectable=false
    document.isVerticallyResizable=false
    document.isHorizontallyResizable=false
    document.textContainerInset = .zero
    document.wantsLayer=true
    container.widthTracksTextView=false
    container.heightTracksTextView=false
    container.lineFragmentPadding=0
    container.containerSize=CGSize(width:PreviewLayout.bodyWidth-12,height:CGFloat.greatestFiniteMagnitude)
    viewport.documentView=document
    addSubview(viewport)
    layer?.addSublayer(thumb)
    latest.target=self;latest.action=#selector(returnToEnd)
    latest.isBordered=false
    latest.font = .systemFont(ofSize:11.5,weight:.medium)
    latest.image=NSImage(systemSymbolName:"arrow.down",accessibilityDescription:nil)
    latest.imagePosition = .imageLeading
    latest.isHidden=true
    note.isHidden=true
    note.font = .systemFont(ofSize:11.5)
    addSubview(note);addSubview(latest)
  }
  required init?(coder:NSCoder){fatalError()}
  override func hitTest(_ point:NSPoint)->NSView? {
    guard let hit=super.hitTest(point) else{return nil}
    if (focus?.count ?? 0)>1 && convert(point,from:superview).y>=bounds.height-32 {return nil}
    return hit===latest ? latest:self
  }

  func place(card:CGRect,question:Bool,ink:Ink,reduced:Bool) {
    self.ink=ink
    let top:CGFloat=question ? 76:45
    let nextPitch:CGFloat=question ? 21:19
    let shouldAnimate = !reduced
    let restyle=nextPitch != pitch || dark != ink.dark || animated != shouldAnimate
    pitch=nextPitch;dark=ink.dark;animated=shouldAnimate
    let box=boxAt(card.minX+PreviewLayout.left,card.minY+top,PreviewLayout.bodyWidth+16,card.height-top)
    let changed=box.size != frame.size
    if box != frame {frame=box}
    guard changed || restyle else{return}
    let prior = !running && !manuallyScrolled ? initialOffset:offset
    viewport.frame=boxAt(0,0,PreviewLayout.bodyWidth,bounds.height-(question ? 32:31))
    latest.frame=boxAt(-4,bounds.height-31,84,24)
    note.frame=boxAt(0,bounds.height-28,142,18)
    note.textColor=ink.muted
    thumb.backgroundColor=ink.detail.withAlphaComponent(0.45).cgColor
    if restyle && !text.isEmpty {
      let value=target ?? text
      stopReveal()
      setText(value,restyle:true)
    }
    seek(following ? limit:prior)
  }

  private func lineY(at index:Int)->CGFloat {
    let g=textLayout.glyphIndexForCharacter(at:index)
    return textLayout.lineFragmentRect(forGlyphAt:g,effectiveRange:nil).minY
  }

  override func viewDidMoveToWindow(){
    super.viewDidMoveToWindow()
    if window==nil {stopReveal()}
  }
  private func stopReveal() {
    reveal?.invalidate();reveal=nil;target=nil
  }
  // Only reveal a newly appended suffix. Backfill, replacements, and a
  // user reading earlier paragraphs must never replay a whole response.
  func display(_ value:String,partial:Bool,live:Bool) {
    self.partial=partial
    if target==value {updateControls();return}
    stopReveal()
    let base=text
    guard running,live,animated,following,extent==1,!isHiddenOrHasHiddenAncestor,
          !base.isEmpty,value.hasPrefix(base),value != base else {
      setText(value);return
    }
    let added=value.dropFirst(base.count)
    let length=added.count
    let duration=min(0.72,0.034*Double(length))
    let start=CACurrentMediaTime()
    target=value
    let timer=Timer(timeInterval:1/30,repeats:true){[weak self] timer in
      guard let self else{timer.invalidate();return}
      let ratio=(CACurrentMediaTime()-start)/duration
      if ratio>=1 || !self.following {
        self.stopReveal()
        self.setText(value)
      } else {
        self.setText(base+added.prefix(Int(ceil(Double(length)*ratio))))
      }
    }
    reveal=timer
    RunLoop.main.add(timer,forMode:.common)
  }
  private func setText(_ value:String,restyle:Bool=false) {
    guard restyle || value != text else {updateControls();return}
    let old=text as NSString, next=value as NSString
    let append = !restyle && old.length>0 && next.range(of:old as String,options:[.anchored,.literal]).location==0
    var y=offset
    var anchor:Int?
    // Backfill can insert whole messages above the viewport. Track the
    // visible character, including its sub-line offset, across the insertion.
    if manuallyScrolled,!following,!append,old.length>0,textLayout.numberOfGlyphs>0 {
      let glyph=textLayout.glyphIndex(for:CGPoint(x:1,y:y+1),in:container)
      let idx=textLayout.characterIndexForGlyph(at:min(glyph,textLayout.numberOfGlyphs-1))
      let needle=old.substring(with:old.rangeOfComposedCharacterSequences(for:
        NSRange(location:idx,length:min(40,old.length-idx))))
      let suffix=next.range(of:old as String,options:[.backwards,.anchored,.literal])
      let match=suffix.location != NSNotFound ? idx+suffix.location:next.range(of:needle,options:.literal).location
      if match != NSNotFound && match<next.length {anchor=match;y-=lineY(at:idx)}
    }
    let style=NSMutableParagraphStyle()
    style.minimumLineHeight=pitch;style.maximumLineHeight=pitch
    let font=NSFont.systemFont(ofSize:PreviewLayout.bodySize)
    let attrs:[NSAttributedString.Key:Any]=[
      .font:font,.paragraphStyle:style,.baselineOffset:floor((pitch-font.ascender+font.descender)/2),
      .foregroundColor:ink.color(0x243A54,0xF0F4FC)]
    let start=append ? old.length:0
    document.textStorage?.replaceCharacters(in:NSRange(location:start,length:old.length-start),
      with:NSAttributedString(string:next.substring(from:start),attributes:attrs))
    let matches=focus.map { SearchInk.ranges(value,term:$0.term) } ?? []
    for range in matches {
      document.textStorage?.addAttributes([.underlineStyle:NSUnderlineStyle.single.rawValue,
        .underlineColor:ink.searchMatch],range:range)
    }
    textLayout.ensureLayout(for:container)
    let height=max(pitch,ceil(textLayout.usedRect(for:container).maxY))
    document.setFrameSize(CGSize(width:PreviewLayout.bodyWidth,height:height))
    if let anchor {y+=lineY(at:anchor)}
    if !running && !manuallyScrolled {
      initialOffset=matches.first.map{lineY(at:$0.location)-pitch} ?? 0
      y=initialOffset
    }
    if running && !following && !restyle && !value.hasSuffix(old as String) {hasNew=true}
    if running,textLayout.numberOfGlyphs>0,let layer=document.layer {
      let end=textLayout.lineFragmentUsedRect(forGlyphAt:textLayout.numberOfGlyphs-1,effectiveRange:nil)
      caret.place(in:layer,at:CGPoint(x:min(end.maxX+5,PreviewLayout.bodyWidth-4),y:end.midY),
                  dark:dark,animated:animated)
    } else {caret.remove()}
    seek(following ? limit:y)
  }

  func scroll(_ dy:CGFloat) {
    if dy != 0 {manuallyScrolled=true}
    seek(offset-dy)
  }
  func restoreStart(){seek(running ? limit:0)}
  @objc func returnToEnd(){seek(limit)}
  private func seek(_ target:CGFloat) {
    let y=clamp(target,0,limit)
    viewport.contentView.scroll(to:CGPoint(x:0,y:y))
    viewport.reflectScrolledClipView(viewport.contentView)
    following=running && y>=limit-1
    if following {hasNew=false}
    updateControls()
  }
  private func updateControls(){
    latest.isHidden = !running || following
    latest.title=hasNew ? "有新内容":"回到最新"
    latest.contentTintColor=hasNew ? Ink(dark:dark).tone(5):Ink(dark:dark).detail
    note.isHidden = !partial || (running && !following) || (focus?.count ?? 0)>1
    let height=viewport.bounds.height
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer{CATransaction.commit()}
    thumb.isHidden=limit<=1
    if limit>1 {
      let h=max(18,height*height/document.frame.height)
      thumb.frame=boxAt(PreviewLayout.bodyWidth+12,(height-h)*offset/limit,2.5,h)
      thumb.cornerRadius=1.25
    }
  }
}
