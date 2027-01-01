import AppKit
import CoreText

// A glass pane is reused as the stack moves. Only the focused card follows
// the full source snapshot. Compact cards compare their visible lines.
struct RunningReply: Equatable {
  let id:String
  let turn:String?
  let question:String?
  let height:CGFloat
  let scale:CGFloat
  let dark:Bool
  enum Style {case reply, summary, tool}
  let style:Style
  let lines:[String]
  let lastWidth:CGFloat
  let lastOrigin:CGFloat
  struct Body: Equatable {
    let text:String
    let itemID:String?
    let started:Date?
    let stream:ReplyStream?
  }
  let body:Body?

  init(_ row:Row,layout:PreviewLayout,pose:DeckPose,dark:Bool,follow:Bool=false){
    id=row.id
    turn=row.live?.turnID
    question=layout.question
    let height=pose.frame.height/pose.scale
    self.height=height
    scale=pose.scale
    self.dark=dark
    lastWidth=layout.lastWidth
    lastOrigin=layout.lastOrigin
    let follows=follow && layout.focus==nil && layout.running
    switch layout.progress {
    case .activity(let activity):
      style = .tool
      lines=[activity.label]
    case .recentTool(let activity):
      style = .tool
      lines=["刚刚 · "+activity.action]
    case .reasoningSummary(let text):
      style = .summary
      lines=Self.summaryLines(text,secondLine:layout.lineOpacity(1,height:height)>0,reserve:follows ? 12:0)
    case nil:
      style = .reply
      let count=layout.lines.indices.prefix {layout.lineOpacity($0,height:height)>0}.count
      var visible=Array(layout.lines.prefix(count))
      // The last line can contain the whole folded tail. Text beyond its
      // ellipsis must not restart a transition every time a token arrives.
      if let i=visible.indices.last, i==(layout.question == nil ? 4:2) {
        visible[i]=Self.fit(visible[i],width:i==4 ? layout.lastWidth:PreviewLayout.bodyWidth)
      }
      lines=visible
    }
    if follows {
      let text=style == .reply && row.live != nil ? row.liveMessage:lines.joined(separator:"\n")
      body=Body(text:text,itemID:turn==nil ? nil:row.live?.messageID,
                started:row.live?.started,stream:row.replyStream)
    } else {body=nil}
  }

  func followsSameTurn(as old:Self)->Bool {
    let adopted=old.turn != nil && body?.stream?.provisionalTurnID==old.turn &&
      body?.started==old.body?.started
    return body != nil && old.body != nil && id==old.id && (turn==old.turn || adopted) &&
    (turn != nil || body?.started==old.body?.started) && question==old.question &&
    height==old.height && scale==old.scale && dark==old.dark
  }

  // Run before starting the display link, so a status change can cancel
  // buffered text even when the old card is in the middle of a scroll.
  func updateFlow(_ flow:inout ReplyFlow?,from old:Self?,at now:Double,animated:Bool) {
    guard let body,style == .reply else {flow=nil;return}
    let same=old.map(followsSameTurn) ?? false
    if !same || flow==nil {
      flow=ReplyFlow(question:question != nil)
      // A tool or a public summary can temporarily cover an existing reply.
      if same,let previous=old?.body?.stream {
        flow?.receive(previous,at:now,animated:false)
      }
    }
    if let stream=body.stream {
      flow?.receive(stream,at:now,animated:animated && same)
    } else {
      flow?.receive(body.text,itemID:body.itemID,at:now,animated:animated && same)
    }
  }

  var statusEnd:CGPoint? {
    guard body != nil,style != .reply,let line=lines.last else{return nil}
    let font=style == .tool ? NSFont.systemFont(ofSize:12.5,weight:.medium):Self.summaryFont
    let width=(line as NSString).size(withAttributes:[.font:font]).width
    let y=PreviewLayout.lineY(lines.count-1,height:height,hasQuestion:question != nil)
    return CGPoint(x:min(PreviewLayout.right-5,PreviewLayout.left+width+5),y:y)
  }

  private static let summaryFont=NSFont.systemFont(ofSize:13)
  private static func summaryLines(_ text:String,secondLine:Bool,reserve:CGFloat)->[String] {
    let width=PreviewLayout.bodyWidth-1-reserve
    let string=NSAttributedString(string:"思考中 · "+text,attributes:[.font:summaryFont])
    let typesetter=CTTypesetterCreateWithAttributedString(string)
    let n=CTTypesetterSuggestLineBreak(typesetter,0,width)
    guard secondLine,n>0,n<string.length else{return [fit(string.string,width:width,font:summaryFont)]}
    let raw=string.string as NSString
    return [raw.substring(to:n).trimmingCharacters(in:.whitespaces),
            fit(raw.substring(from:n).trimmingCharacters(in:.whitespaces),width:width,font:summaryFont)]
  }

  private static func fit(_ text:String,width:CGFloat,font:NSFont = .systemFont(ofSize:PreviewLayout.bodySize))->String {
    let attrs:[NSAttributedString.Key:Any]=[.font:font]
    let string=NSAttributedString(string:text,attributes:attrs)
    let typesetter=CTTypesetterCreateWithAttributedString(string)
    guard CTTypesetterSuggestClusterBreak(typesetter,0,width)<string.length else{return text}
    let available=width-("…" as NSString).size(withAttributes:attrs).width-1
    let length=CTTypesetterSuggestClusterBreak(typesetter,0,available)
    return (text as NSString).substring(to:length)+"…"
  }

  func canTransition(from old:Self)->Bool {
    id==old.id && turn==old.turn && question==old.question &&
    height==old.height && scale==old.scale && dark==old.dark && lastOrigin==old.lastOrigin &&
    (style != old.style || lines != old.lines)
  }

  enum Change:Equatable {
    case unchanged, append(Int), replace
  }

  func change(from old:Self,at i:Int)->Change {
    let before=old.lines.indices.contains(i) ? old.lines[i]:""
    let after=lines.indices.contains(i) ? lines[i]:""
    if style != old.style {return .replace}
    if before==after {return .unchanged}
    if after.hasPrefix(before) {
      // Canonically equal prefixes can have different UTF-16 lengths.
      return .append(after.prefix(before.count).utf16.count)
    }
    return .replace
  }

  func draw(from old:Self?,progress:CGFloat,ink:Ink){
    let rise=clamp((progress-0.33)/0.67,0,1)
    let incoming=1-(1-rise)*(1-rise)
    for i in 0..<max(lines.count,old?.lines.count ?? 0) {
      let y=PreviewLayout.lineY(i,height:height,hasQuestion:question != nil)
      let opacity=PreviewLayout.lineOpacity(i,y:y,height:height,hasQuestion:question != nil)
      let change=old.map{self.change(from:$0,at:i)} ?? .unchanged
      if change == .replace,let old,old.lines.indices.contains(i),progress<0.47 {
        old.paint(i,y:y,ink:ink,opacity:opacity*(1-pow(progress/0.47,2)))
      }
      guard lines.indices.contains(i) else{continue}
      switch change {
      case .unchanged:paint(i,y:y,ink:ink,opacity:opacity)
      case .replace:paint(i,y:y+2*(1-incoming),ink:ink,opacity:opacity*incoming)
      case .append(let prefix):
        let fade=1-pow(1-min(1,progress/0.8),2)
        paint(i,y:y,ink:ink,opacity:opacity,prefix:prefix,fade:fade)
      }
    }
  }

  private func paint(_ i:Int,y:CGFloat,ink:Ink,opacity:CGFloat,prefix:Int=0,fade:CGFloat=1) {
    guard opacity>0 else{return}
    let font:NSFont,color:NSColor
    switch style {
    case .tool:
      font = .systemFont(ofSize:12.5,weight:.medium)
      color=ink.color(0x00573E,0x8EF3C6)
    case .summary:
      font=Self.summaryFont
      color=ink.color(0x485E73,0xB9CCDB)
    case .reply:
      font = .systemFont(ofSize:i==0 ? 14:PreviewLayout.bodySize,weight:i==0 ? .medium:.regular)
      color=i==0 ? ink.title:ink.detail
    }
    let text=NSMutableAttributedString(string:lines[i],attributes:[
      .font:font,.foregroundColor:color.withAlphaComponent(opacity)])
    if fade<1 {
      // Draw a single shaped line so old letters do not move or dim on append.
      text.addAttribute(.foregroundColor,value:color.withAlphaComponent(opacity*fade),
                        range:NSRange(location:prefix,length:text.length-prefix))
    }
    let h=ceil(text.size().height)
    text.draw(in:boxAt(i==4 ? lastOrigin:PreviewLayout.left,y-h/2,i==4 ? lastWidth:PreviewLayout.bodyWidth,h+1))
  }
}

// Keep the header, glass, footer and the rest of the deck out of animation ticks.
final class RunningReplyView:NSView {
  override var isFlipped:Bool {true}
  override func hitTest(_ point:NSPoint)->NSView? {nil}
  static let duration:CFTimeInterval=0.22
  private var current:RunningReply?
  private var previous:RunningReply?
  private var start:CFTimeInterval=0
  private var clock:CADisplayLink?
  private var flow:ReplyFlow?
  private let caret=ReplyCaret()
  private var animated=false

  func show(_ next:RunningReply,animated:Bool) {
    let allow=animated && window != nil && !isHiddenOrHasHiddenAncestor
    guard next != current || self.animated != allow else{return}
    let old=current
    let same=old.map(next.followsSameTurn) ?? false
    self.animated=allow
    current=next
    previous=nil
    // Transient tool labels and public summaries never become reply lines.
    if !same || !allow {
      layer?.removeAnimation(forKey:"status")
      caret.remove()
    }
    else if let old,(old.style != .reply || next.style != .reply),
            old.style != next.style || old.lines != next.lines {
      let fade=CATransition()
      fade.type = .fade;fade.duration=0.18
      layer?.add(fade,forKey:"status")
    }
    let now=CACurrentMediaTime()
    next.updateFlow(&flow,from:old,at:now,animated:allow)
    if allow,let old,old.body==nil && next.body==nil,next.canTransition(from:old) {
      previous=old
      start=now
    }
    if previous != nil || flow?.advance(at:now)==true {
      caret.remove()
      needsDisplay=true
      guard clock==nil else{return}
      let link=displayLink(target:self,selector:#selector(tick))
      link.add(to:.main,forMode:.common)
      clock=link
    } else {finish()}
  }

  func reset(){
    layer?.removeAnimation(forKey:"status")
    current=nil
    flow=nil
    finish()
  }
  private func finish(){
    clock?.invalidate();clock=nil
    previous=nil
    needsDisplay=true
    guard let current,let point=flow?.endPoint ?? current.statusEnd,let layer else{caret.remove();return}
    caret.place(in:layer,at:point,dark:current.dark,animated:animated)
  }
  override func viewDidHide(){
    super.viewDidHide()
    reset()
  }
  override func viewDidMoveToWindow(){
    super.viewDidMoveToWindow()
    if window==nil {reset()}
  }
  @objc private func tick(){
    if window==nil || isHiddenOrHasHiddenAncestor {reset();return}
    let now=CACurrentMediaTime()
    if flow?.advance(at:now) ?? (now-start<Self.duration) {needsDisplay=true}
    else {finish()}
  }
  override func draw(_ dirtyRect:NSRect){
    guard let current else{return}
    let now=CACurrentMediaTime(),ink=Ink(dark:current.dark)
    paintGroup {
      NSGraphicsContext.current?.cgContext.scaleBy(x:current.scale,y:current.scale)
      if let flow {
        let frame=flow.frame(at:now)
        if let p=flow.draw(frame,tone:ink.color(0x243A54,0xF0F4FC)),frame.writing {
          roundBox(boxAt(p.x-1.15,p.y-6.25,2.3,12.5),ink.color(0x00845D,0x8BF6C7))
        }
      } else {
        let t=clamp((now-start)/Self.duration,0,1)
        current.draw(from:previous,progress:t,ink:ink)
      }
    }
  }
}

// Keep a nonzero minimum opacity. The text layer need not redraw while idle.
final class ReplyCaret {
  let layer=CALayer()
  func remove() {
    layer.removeAllAnimations()
    layer.removeFromSuperlayer()
  }
  func place(in host:CALayer,at point:CGPoint,dark:Bool,animated:Bool) {
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer{CATransaction.commit()}
    if layer.superlayer !== host {host.addSublayer(layer)}
    layer.position=point
    layer.bounds=boxAt(0,0,2.3,12.5)
    layer.cornerRadius=1.15
    layer.backgroundColor=Ink(dark:dark).color(0x00845D,0x8BF6C7).cgColor
    guard animated else{layer.removeAllAnimations();return}
    if layer.animation(forKey:"blink")==nil {
      let pulse=CABasicAnimation(keyPath:"opacity")
      pulse.fromValue=1;pulse.toValue=0.38
      pulse.duration=0.48;pulse.autoreverses=true;pulse.repeatCount = .infinity
      pulse.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
      layer.add(pulse,forKey:"blink")
    }
  }
}
