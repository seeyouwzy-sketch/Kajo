import AppKit
func boxAt(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat)->CGRect {CGRect(x:x,y:y,width:w,height:h)}
func circle(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat,_ c:NSColor){
  c.setFill();NSBezierPath(ovalIn:boxAt(x-radius,y-radius,2*radius,2*radius)).fill()
}
func textAt(_ s:String,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ font:CGFloat,_ c:NSColor,_ weight:NSFont.Weight = .regular,_ align:NSTextAlignment = .left){
  label(s,boxAt(x,y-10,w,20),font,weight,c,align:align)
}
func halo(_ p:CGPoint,_ r:CGFloat,_ c:NSColor){
  NSGradient(starting:c,ending:c.withAlphaComponent(0))!.draw(fromCenter:p,radius:0,toCenter:p,radius:r,options:[])
}
func icon(_ a:Int,_ x:CGFloat,_ y:CGFloat,_ d:CGFloat,_ ink:Ink) {
  AgentMark.icon(a,dark:ink.dark).draw(in:boxAt(x-d/2,y-d/2,d,d),from:.zero,operation:.sourceOver,fraction:0.94,respectFlipped:true,hints:nil)
}
func paintGroup(_ opacity:CGFloat=1,_ clip:CGRect?=nil,_ body:()->Void) {
  let context=NSGraphicsContext.current!.cgContext
  context.saveGState()
  if let clip {context.clip(to:clip)}
  if opacity<1 {context.setAlpha(max(0,opacity));context.beginTransparencyLayer(auxiliaryInfo:nil)}
  body()
  if opacity<1 {context.endTransparencyLayer()}
  context.restoreGState()
}
extension Studio {
  var neutral:NSColor {ink.color(0xF5F8FE,0x182130)}
  var hair:NSColor {ink.detail.withAlphaComponent(0.18)}
  var blue:NSColor {ink.tone(4)}
  var faint:NSColor {ink.detail.withAlphaComponent(ink.dark ? 0.88:0.96)}
  func empty(_ title:String="暂无当前会话"){
    let x=lab.isLive ? (Rack.width-300)/2:143
    bands.place(boxAt(x,207,300,76)){ [weak self] in
      guard let self else{return}
      textAt(title,x+10,245,280,16,self.ink.detail,.medium,.center)
    }
  }
}

// Keep the labels above the animated light, including at the trailing edge.
final class GlassFace:NSView {
  override var isFlipped:Bool {true}
  override func hitTest(_ point:NSPoint)->NSView? {nil}
  var origin=CGPoint.zero
  var paint:(()->Void)?
  override func draw(_ dirtyRect:NSRect) {
    paintGroup {
      NSGraphicsContext.current!.cgContext.translateBy(x:-origin.x,y:-origin.y)
      paint?()
    }
  }
}

private final class GlassInk:NSView {
  override var isFlipped:Bool {true}
  let face=GlassFace()
  var radius:CGFloat=0
  var tone:NSColor?
  var active=false
  var palette=Ink(dark:false)
  var recent=false
  var control=false
  private var glow:RunningGlow?
  private var attention:AttentionGlow?
  func setAttention(_ priority:FanPriority?,motion:Bool){
    guard let priority else{
      attention?.layer.removeFromSuperlayer();attention=nil
      return
    }
    let effect=attention ?? AttentionGlow()
    if effect.layer.superlayer==nil {layer?.insertSublayer(effect.layer,at:0)}
    attention=effect
    effect.layer.cornerRadius=radius
    effect.layer.masksToBounds=true
    effect.update(priority,ink:palette,motion:motion)
  }
  private var amber:CAGradientLayer?
  private var solid:Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
  }
  private func clearGlow(){
    glow?.layer.removeFromSuperlayer()
    glow=nil
  }
  override func viewDidHide(){
    super.viewDidHide()
    setAttention(nil,motion:false)
    clearGlow()
    setAmber(nil,size:.zero)
  }
  override func viewDidMoveToWindow(){
    super.viewDidMoveToWindow()
    if window==nil {clearGlow();setAmber(nil,size:.zero);setAttention(nil,motion:false)}
  }
  func setGlow(_ reply:RunningReply?,size:CGSize) {
    guard let reply,!control,!recent,!solid,!isHiddenOrHasHiddenAncestor else {
      clearGlow()
      return
    }
    let light=glow ?? RunningGlow()
    if light.layer.superlayer == nil {layer?.insertSublayer(light.layer,at:0)}
    glow=light
    light.update(reply,size:size,radius:radius,reduced:NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }
  // Keep only the extra moving light on a layer. The static tint and all
  // text remain readable even with motion or transparency disabled.
  func setAmber(_ duration:Double?,size:CGSize) {
    guard let duration,!control,!recent,!solid,!isHiddenOrHasHiddenAncestor else {
      amber?.removeFromSuperlayer();amber=nil
      return
    }
    let light=amber ?? CAGradientLayer()
    if light.superlayer==nil {layer?.insertSublayer(light,at:0)}
    amber=light
    light.frame=CGRect(origin:.zero,size:size)
    light.cornerRadius=radius
    light.masksToBounds=true
    light.type = .radial
    light.startPoint=CGPoint(x:1,y:0.48)
    light.endPoint=CGPoint(x:1-148/size.width,y:1)
    let tint=palette.cardGlow(2)
    light.colors=[0.72,0.32,0].map { tint.withAlphaComponent($0).cgColor }
    light.locations=[0,0.56,1]
    guard light.animation(forKey:"answer")?.duration != duration else{return}
    let wave=CABasicAnimation(keyPath:"opacity")
    wave.fromValue=0;wave.toValue=1;wave.duration=duration
    wave.beginTime=light.convertTime(Beacon.pulseStart,from:nil)
    wave.autoreverses=true;wave.repeatCount = .infinity
    wave.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
    light.add(wave,forKey:"answer")
  }
  private var replyView:RunningReplyView?
  func setReply(_ reply:RunningReply?,animated:Bool=false) {
    guard let reply else {
      replyView?.reset()
      replyView?.removeFromSuperview()
      replyView=nil
      return
    }
    if replyView==nil {
      let view=RunningReplyView(frame:bounds)
      view.autoresizingMask=[.width,.height]
      view.wantsLayer=true
      addSubview(view)
      replyView=view
    }
    replyView?.show(reply,animated:animated)
  }
  override func draw(_ dirtyRect:NSRect) {
    let muted=solid
    let dark=palette.dark,base=palette.glassBase
    if muted {
      base.setFill();bounds.fill()
    } else {
      // Small glass controls can invert against a bright or dark window.
      // Our hand-painted labels use fixed ink, so protect only the controls.
      let level:CGFloat=dark ? 0.21:recent ? 0.24:0.13
      (control ? palette.controlFill:base.withAlphaComponent(palette.clarity.opacity(level))).setFill();bounds.fill()
      if let tone {
        halo(CGPoint(x:bounds.maxX,y:bounds.midY),bounds.width*0.54,tone.withAlphaComponent(active ? 0.20:0.10))
      }
    }
    if !muted {GlassEdge.draw(bounds,radius:radius,dark:dark,offset:face.origin.y)}
  }
}

private final class DeckPane {
  let glass=sessionGlass(radius:0)
  let ink=GlassInk()
  init(){
    ink.wantsLayer=true
    ink.face.wantsLayer=true
    ink.face.autoresizingMask=[.width,.height]
    ink.addSubview(ink.face)
    if #available(macOS 26.0,*),let view=glass as? NSGlassEffectView {
      view.contentView=ink
    } else {
      ink.frame=glass.bounds;ink.autoresizingMask=[.width,.height]
      glass.addSubview(ink)
    }
  }
  func setRadius(_ radius:CGFloat){
    if #available(macOS 26.0,*),let view=glass as? NSGlassEffectView {
      if view.cornerRadius != radius {view.cornerRadius=radius}
    } else {glass.layer?.cornerRadius=radius}
  }
}

// AppKit can retain a compact pane's adaptive appearance after it grows.
// Keep that material out of the resting stack, without allocating per frame.
private final class GlassSlot {
  let regular=DeckPane()
  private var compact:DeckPane?
  private(set) var current:DeckPane
  init(in parent:NSView){
    current=regular
    parent.addSubview(regular.glass)
  }
  func select(compact shrinking:Bool)->DeckPane {
    if shrinking && compact==nil {
      let extra=DeckPane()
      regular.glass.superview?.addSubview(extra.glass,positioned:.above,relativeTo:regular.glass)
      compact=extra
    }
    let next=shrinking ? (compact ?? regular):regular
    if current !== next {
      hide()
      current=next
    }
    return current
  }
  func hide(){
    current.glass.isHidden=true
    current.ink.setAttention(nil,motion:false)
    current.ink.face.paint=nil
    current.ink.setReply(nil)
  }
}

final class GlassPool:NSView {
  private lazy var morph=SearchMorph(frame:.zero)
  // Called immediately after placing the header, before any cards.
  func searchHeader(field:NSTextField?,title:String,count:String,result:String,
                    folderWidth:CGFloat?=nil,buttons:[NSView]=[]) {
    morph.sync(in:self,panes:pool.prefix(used).map{$0.current.glass}+buttons,
               field:field,ink:palette,title:title,count:count,result:result,folderWidth:folderWidth)
  }
  override var isFlipped:Bool {true}
  private var pool=[GlassSlot]()
  private var used=0
  private var palette=Ink(dark:false)
  private var recent=false
  private let control:Bool
  var visibleCount:Int {used}
  static func covers(_ point:CGPoint,in rect:CGRect,radius:CGFloat)->Bool {
    rect.contains(point) && KajoCorners.path(rect,radius:radius).contains(point)
  }
  func covers(_ point:CGPoint)->Bool {
    guard !isHidden, control || frame.contains(point) else{return false}
    let local=CGPoint(x:point.x-frame.minX,y:point.y-frame.minY)
    return pool.prefix(used).contains { slot in
      let pane=slot.current
      return Self.covers(local,in:pane.glass.frame,radius:pane.ink.radius)
    }
  }
  init(clipped:Bool){
    control = !clipped
    super.init(frame:.zero)
    wantsLayer=true
    layer?.masksToBounds=clipped
  }
  required init?(coder:NSCoder){fatalError()}
  func begin(_ rect:CGRect,_ ink:Ink,_ isRecent:Bool){
    if frame != rect {frame=rect}
    used=0;palette=ink;recent=isRecent
  }
  func place(_ rect:CGRect,tone:NSColor?=nil,active:Bool=false,scale:CGFloat=1,
             opacity:CGFloat=1,asCard:Bool=false,
             attention:FanPriority?=nil,breathing:Bool=false,
             reply:RunningReply?=nil,reading:Bool=false,animateReply:Bool=false,amber:Double?=nil,paint:@escaping ()->Void){
    guard opacity>0.001 else{return}
    if used==pool.count {pool.append(GlassSlot(in:self))}
    let pane=pool[used].select(compact:!control && rect.height<DeckPose.smallestRestingHeight)
    used+=1
    let local=rect.offsetBy(dx:-frame.minX,dy:-frame.minY)
    let radius=KajoCorners.radius(rect,scale:scale)
    if pane.glass.frame != local {pane.glass.frame=local}
    pane.setRadius(radius);pane.ink.radius=radius
    pane.glass.isHidden=false
    pane.glass.alphaValue=opacity
    let ink=pane.ink
    ink.face.origin=rect.origin;ink.tone=tone;ink.active=active
    ink.palette=palette;ink.recent=recent;ink.control=control && !asCard
    ink.setGlow(reply,size:rect.size)
    ink.setAttention(attention,motion:breathing)
    ink.setAmber(amber,size:rect.size)
    ink.setReply(reading ? nil:reply,animated:animateReply)
    ink.face.paint=paint;ink.face.needsDisplay=true;ink.needsDisplay=true
  }
  override func draw(_ dirtyRect:NSRect){
    for slot in pool.prefix(used) {
      let p=slot.current
      if p.glass.alphaValue==0 {continue}
      let r=p.ink.radius
      let cut=KajoCorners.path(p.glass.frame,radius:r)
      paintGroup(p.glass.alphaValue){
        let mask=NSBezierPath(rect:bounds)
        mask.append(cut);mask.windingRule = .evenOdd;mask.addClip()
        let shadow=NSShadow()
        shadow.shadowColor=palette.glassShadow.withAlphaComponent(p.ink.active ? 0.33:0.23)
        shadow.shadowOffset=CGSize(width:0,height:-4);shadow.shadowBlurRadius=p.ink.active ? 12:8
        shadow.set();NSColor.black.setFill();cut.fill()
      }
    }
  }
  func end(){
    needsDisplay=true
    for slot in pool.dropFirst(used) {slot.hide()}
  }
}
