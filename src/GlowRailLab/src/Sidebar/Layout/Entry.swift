import AppKit

enum Lane:Int,CaseIterable {
  case urgent, current, recent, marked
  var name:String {["需要介入","当前会话","最近查看","已标记"][rawValue]}
  var empty:String {["没有需要介入的会话","暂无当前会话","暂无查看记录","暂无已标记会话"][rawValue]}
}

class HoverView:NSView {
  override var isFlipped:Bool {true}
  var onMove:((CGPoint?)->Void)?
  private var area:NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area {removeTrackingArea(area)}
    let new=NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited,.mouseMoved],owner:self,userInfo:nil)
    area=new;addTrackingArea(new)
  }
  override func mouseEntered(with event:NSEvent) {mouseMoved(with:event)}
  override func mouseMoved(with event:NSEvent) {onMove?(convert(event.locationInWindow,from:nil))}
  override func mouseExited(with event:NSEvent) {onMove?(nil)}
  override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
}

final class Entry:HoverView {
  weak var studio:Studio?
  var custom:Bool {studio != nil}
  static let size=CGSize(width:58,height:DotGrid.maxHeight+112)
  // Extend only the glass above the fixed dot grid, in both resting states.
  static let topPadding:CGFloat=22
  static let glassTop=DotGrid.firstRowY-topPadding
  static let rise:CGFloat=30
  static let signalY=glassTop-rise/2
  static let windowInset:CGFloat=8
  var hasBookmarks:Bool {groups.indices.contains(Lane.marked.rawValue) && !groups[Lane.marked.rawValue].isEmpty}
  private(set) var bookmarkPose=BookmarkPose.closed
  private(set) var bookmarkMotion:BookmarkMotion?
  private let glassMask=CAShapeLayer()
  private let material=GlassHost(frame:.zero)
  var bookmarkSpace:CGFloat {hasBookmarks || bookmarkMotion != nil ? BookmarkPose.distance:0}
  var bookmarkRect:CGRect {bookmarkPose.bulb(stem)}
  var bookmarkInset:CGFloat=0
  var viewOffset:CGFloat {Self.windowInset-stem.minY+bookmarkInset}
  private(set) var cap:CGFloat=0
  private var startCap:CGFloat=0
  var desiredCap:CGFloat {groups[0].isEmpty ? 0:Self.rise}
  var windowHeight:CGFloat {stem.height+2*Self.windowInset+bookmarkSpace}
  static let gridBounds=CGRect(x:9,y:DotGrid.top,width:40,height:DotGrid.maxHeight)
  private var capsule:NSView!
  private var runners=[Runner]()
  private let rim=RunningRim()
  private var link:CADisplayLink?
  private var begin:Double=0
  private var startHeight:CGFloat=DotGrid.maxHeight
  private(set) var fieldHeight:CGFloat=DotGrid.maxHeight
  var divider:CGFloat {DotGrid.top+fieldHeight}
  var stem:CGRect {
    let top=Self.glassTop-cap
    return CGRect(x:9,y:top,width:40,height:divider+42-top)
  }
  var onResize:(()->Void)?
  var hole:Int? {didSet{updateMarkers()}}
  var waitingForLight:Arrival? {didSet{updateMarkers()}}
  private var tip:NSView.ToolTipTag?
  func marker(_ band:DotGrid.Band,_ i:Int)->CGPoint {
    var p=grid.point(band,i)
    if band == .running {p.y+=fieldHeight-grid.fieldHeight}
    return p
  }
  func updateBookmark(animate:Bool) {
    let now=CACurrentMediaTime()
    if animate && !reduced && window?.isVisible==true {
      let motion=BookmarkMotion(opening:hasBookmarks,at:now,continuing:bookmarkMotion)
      bookmarkMotion=motion
      bookmarkPose=motion.pose(at:now)
    } else {finishBookmark()}
  }
  private func finishBookmark() {
    bookmarkMotion=nil
    bookmarkPose=hasBookmarks ? .open:.closed
  }
  func setGrid(_ next:DotGrid) {
    grid=next
    link?.invalidate();link=nil
    startHeight=fieldHeight;startCap=cap
    if let studio {
      resize(studio.railFrame.height,desiredCap)
      guard studio.motion != nil || bookmarkMotion != nil else{return}
    } else if !reduced && window?.isVisible==true && (fieldHeight != next.fieldHeight || cap != desiredCap) {
      begin=CACurrentMediaTime()+(hole==nil ? 0:EdgeLight.transfer)
    } else {resize(next.fieldHeight,desiredCap);return}
    let clock=displayLink(target:self,selector:#selector(resizeTick))
    clock.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:60,preferred:60)
    clock.add(to:.main,forMode:.common);link=clock
  }
  @objc private func resizeTick(){
    if let studio {
      studio.stepRail()
      let height=studio.railFrame.height.rounded()
      let now=CACurrentMediaTime()
      let animating=bookmarkMotion != nil
      if let motion=bookmarkMotion {
        if reduced || motion.finished(at:now) {finishBookmark()}
        else {bookmarkPose=motion.pose(at:now)}
      }
      if animating || fieldHeight != height {resize(height,desiredCap)}else{updateMarkers()}
      if studio.motion==nil && bookmarkMotion==nil {link?.invalidate();link=nil}
      return
    }
    let t=reduced ? 1:clamp((CACurrentMediaTime()-begin)/0.34,0,1)
    let f=t*t*(3-2*t)
    resize((startHeight+(grid.fieldHeight-startHeight)*f).rounded(),(startCap+(desiredCap-startCap)*f).rounded())
    if t>=1 {link?.invalidate();link=nil}
  }
  private func resize(_ height:CGFloat,_ rise:CGFloat) {
    cap=rise
    fieldHeight=height
    if checking && height==grid.fieldHeight && cap==desiredCap {print("SETTLED",height,CACurrentMediaTime());fflush(stdout)}
    onResize?()
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer {CATransaction.commit()}
    // Extend the view upwards. Keep the coordinates of all existing landing targets.
    frame=CGRect(x:0,y:viewOffset-bookmarkSpace,width:58,height:stem.maxY+Self.windowInset+bookmarkSpace)
    bounds.origin.y = -bookmarkSpace
    // Both lobes sample the same glass. Switching to a small separate
    // NSGlassEffectView at the break changes its adaptive tint abruptly.
    let envelope=boxAt(stem.minX,stem.minY-bookmarkPose.travel,stem.width,stem.height+bookmarkPose.travel)
    material.frame=envelope.offsetBy(dx:0,dy:viewOffset)
    capsule.frame=material.bounds
    if bookmarkPose.waist<20 {
      glassMask.frame=material.bounds
      glassMask.path=bookmarkPose.contour(stem.offsetBy(dx:-envelope.minX,dy:-envelope.minY)).cgPath
      material.layer?.mask=glassMask
    } else if material.layer?.mask != nil { material.layer?.mask=nil }
    beacon.layout(stem,cap:cap)
    if let tip {removeToolTip(tip)}
    if custom {tip=nil}else{tip=addToolTip(CGRect(x:9,y:Self.glassTop,width:40,height:divider-Self.glassTop),owner:self,userData:nil)}
    updateMarkers()
  }
  private(set) var focus=DotFocus()
  func follow(_ a:String?,_ b:String?,_ t:CGFloat){
    let next=DotFocus(a.flatMap{grid.slots[$0]},b.flatMap{grid.slots[$0]},t)
    guard next != focus else{return}
    focus=next
    CATransaction.begin();CATransaction.setDisableActions(true)
    applyFocus()
    CATransaction.commit()
  }
  private func applyFocus(){
    for (i,runner) in runners.enumerated() {
      let weight=focus.weight(.running,i)
      runner.root.opacity=Float(focus.opacity(weight))
      let scale=1-0.16*weight
      runner.root.transform=CATransform3DMakeScale(scale,scale,1)
    }
    needsDisplay=true
  }
  private var incoming:DotGrid.Slot? {
    guard let event=waitingForLight,event.addsDot else{return nil}
    return grid.slots[event.row.id]
  }
  private func updateMarkers() {
    needsDisplay=true
    guard let layer else{return}
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer{CATransaction.commit()}
    if let studio {
      rim.update(studio.railFrame,ink:ink,reduced:reduced,scale:window?.backingScaleFactor ?? 2)
      return
    }
    let count=grid.green
    let reserved=incoming
    while runners.count>count {runners.removeLast().root.removeFromSuperlayer()}
    while runners.count<count {
      let runner=Runner();runners.append(runner);layer.addSublayer(runner.root)
    }
    // Keep the gap clear while resizing. Count a new blue row only on landing.
    let visibleBlue=grid.blue-(reserved == .init(.unread,grid.blue-1) ? 1:0)
    let top=visibleBlue>0 ? grid.point(.unread,visibleBlue-1).y+DotGrid.bandSpacing:DotGrid.firstRowY
    for (i,runner) in runners.enumerated() {
      let slot=i+(i >= (hole ?? Int.max) ? 1:0)
      let p=marker(.running,slot)
      runner.root.isHidden=p.y+0.001<top || reserved == .init(.running,i)
      runner.place(p,ink:ink,compact:grid.compact,reduce:reduced,scale:window?.backingScaleFactor ?? 2)
    }
    applyFocus()
  }
  var ink=Ink(dark:true) {
    didSet {
      if oldValue.dark != ink.dark || capsule?.appearance == nil {
        capsule?.appearance=NSAppearance(named:ink.dark ? .darkAqua:.aqua)
      }
    }
  }
  var groups=[[Row]](repeating:[],count:3)
  var selected:Lane?
  var hasNew=false
  var pinned=false
  weak var owner:Lab?
  let beacon=Beacon()
  var reduced:Bool {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}
  var grid=DotGrid()
  var onReduce:(()->Void)?
  func attach(_ host:NSView){
    capsule=sessionGlass(radius:KajoCorners.radius(stem))
    material.wantsLayer=true
    material.addSubview(capsule)
    host.addSubview(material)
    frame=host.bounds
    wantsLayer=true
    host.addSubview(self)
    layer?.addSublayer(beacon.root)
    if custom {layer?.addSublayer(rim.layer)}
    NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(displayOptionsChanged),name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    setAccessibilityElement(true);setAccessibilityRole(.group)
  }
  @objc(view:stringForToolTip:point:userData:)
  func counts(_ view:NSView,tag:Int,point:NSPoint,context:UnsafeMutableRawPointer?)->String {
    grid.summary
  }
  func covers(_ p:CGPoint)->Bool {
    bounds.contains(p) && bookmarkPose.contour(stem).contains(p)
  }
  func hit(_ p:CGPoint)->Lane? {
    if hasBookmarks && bookmarkPose.gap>0 && bookmarkRect.contains(p) {return .marked}
    guard bounds.contains(p),p.y>=stem.minY-4,p.y<stem.maxY else{return nil}
    if p.y<Self.glassTop {return desiredCap>0 ? .urgent:nil}
    return p.y<divider ? .current:.recent
  }
  override func mouseDown(with e:NSEvent) {
    guard let window,let key=hit(convert(e.locationInWindow,from:nil)) else{return}
    owner?.pressRail(key,at:window.convertPoint(toScreen:e.locationInWindow),time:e.timestamp)
  }
  override func mouseUp(with e:NSEvent){
    guard let window else{return}
    owner?.releaseRail(at:window.convertPoint(toScreen:e.locationInWindow),time:e.timestamp,
                       over:hit(convert(e.locationInWindow,from:nil)))
  }
  override func rightMouseDown(with e:NSEvent){
    if let displays=owner?.displays {
      owner?.hoverWork?.cancel()
      displays.showChoices(for:e,on:self)
      return
    }
    if hit(convert(e.locationInWindow,from:nil)) == .current,let r=studio?.current,r.blue {studio?.push(r.id)}
  }
  override func scrollWheel(with e:NSEvent){
    if selected != nil {studio?.lab.deck.scrollWheel(with:e)}
  }
  override func mouseDragged(with e:NSEvent){
    guard let window else{return}
    owner?.moveRail(to:window.convertPoint(toScreen:e.locationInWindow),time:e.timestamp)
  }
  func settle(){
    guard let studio else{return}
    link?.invalidate();link=nil
    finishBookmark()
    studio.settleRail()
    resize(studio.railFrame.height,desiredCap)
  }
  func detach(){
    link?.invalidate();link=nil
    finishBookmark()
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    beacon.hide()
    owner=nil
    studio=nil
    onMove=nil
  }
  @objc private func displayOptionsChanged(){
    refresh()
    owner?.deck.update()
  }
  @objc func refresh(){
    let mix=SignalMix(groups[0])
    let fan=owner?.fan != nil
    beacon.root.isHidden=fan
    beacon.refresh(mix,ink:ink,reduce:fan || reduced || (owner?.isLive == true && beacon.strength==0),scale:window?.backingScaleFactor ?? 2)
    if reduced {onReduce?();if link != nil {resizeTick()}}
    updateMarkers()
    setAccessibilityHelp("等待 \(mix.total-mix.red) 条，失败 \(mix.red) 条。"+(custom ? grid.counts:grid.summary))

    needsDisplay=true
    setAccessibilityLabel(Lane.allCases.filter{$0 != .marked || hasBookmarks}.map{($0 == .recent && studio?.lab?.isLive == true ? "最近会话":$0.name)+" \(groups[$0.rawValue].count)"}.joined(separator:"，"))
  }
  override func draw(_ rect:NSRect) {
    let solid=NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let clockTint=ink.color(0x1752AE,0xBAE2FF)
    let body=bookmarkPose.body(stem)
    let tint=ink.color(0xF2F5F9,0x1D232E,solid ? 1:ink.clarity.opacity(ink.dark ? 0.57:0.52,minimum:0.40))
    let border=ink.color(0x456180,0xFAFBFF,ink.dark ? 0.22:0.24)
    if bookmarkPose.gap==0 && bookmarkPose.waist<20 {
      let shape=bookmarkPose.contour(stem)
      paintGroup {
        shape.addClip()
        tint.setFill();shape.fill()
        border.setStroke();shape.lineWidth=2.6;shape.stroke()
        if !solid {
          NSColor.white.withAlphaComponent(ink.dark ? 0.22:0.52).setStroke()
          shape.lineWidth=1.4;shape.stroke()
          GlassEdge.draw(body,radius:20,dark:ink.dark,offset:0)
        }
      }
    } else {
      func surface(_ rect:CGRect) {
        roundBox(rect.insetBy(dx:1.2,dy:1.2),tint)
        border.setStroke();KajoCorners.path(rect,inset:1).stroke()
        if !solid {GlassEdge.draw(rect,radius:KajoCorners.radius(rect),dark:ink.dark,offset:0)}
      }
      surface(body)
      if bookmarkPose.gap>0 {surface(bookmarkRect)}
    }
    if bookmarkPose.opacity>0 {
      let a=bookmarkPose.opacity
      let tone=selected == .marked ? clockTint:ink.title
      let point=CGPoint(x:bookmarkRect.midX,y:bookmarkRect.midY)
      paintGroup(a) {
        // Draw the soft shadow alone while the glyph comes into focus.
        if a<0.98 {
          let shadow=NSShadow()
          shadow.shadowOffset=CGSize(width:64,height:0)
          shadow.shadowBlurRadius=4*(1-a)
          shadow.shadowColor=tone
          shadow.set()
        }
        Mark.draw(selected == .marked ? "bookmark.fill":"bookmark",
                  at:CGPoint(x:point.x-(a<0.98 ? 64:0),y:point.y),size:18*(0.84+0.16*a),tone:tone)
      }
    }
    if owner?.fan != nil,cap>0,!groups[0].isEmpty {
      let mix=SignalMix(groups[0])
      let a=mix.red==mix.total ? rgb(0xFF9090):mix.soft ? rgb(0xFFF0A1):rgb(0xFFB320)
      let b=mix.red>0 ? rgb(0xFF5469):mix.soft ? rgb(0xFFE980):rgb(0xFFAC08)
      let mid=CGPoint(x:stem.midX,y:stem.minY)
      paintGroup {
        KajoCorners.path(stem,inset:1).addClip()
        let g=NSGradient(colors:[a.blended(withFraction:0.38,of:b) ?? a,b.withAlphaComponent(0.76),b.withAlphaComponent(0)])!
        g.draw(from:mid,to:CGPoint(x:mid.x,y:mid.y+35),options:[])
        halo(CGPoint(x:stem.minX+3,y:mid.y+3),32,a)
        if mix.total>FanPose.limit {
          textAt(String(mix.total),stem.minX,mid.y+14,stem.width,12.5,rgb(0x371F17),.bold,.center)
        }
      }
    }
    if let studio {studio.drawRail()} else {
    let c=ink.tone(4),r=grid.blueRadius
    let halo=NSGradient(starting:c.withAlphaComponent(0.39),ending:c.withAlphaComponent(0))!
    let reserved=incoming
    for i in 0..<grid.blue where reserved != .init(.unread,i) {
      let p=grid.point(.unread,i)
      guard p.y<divider-10 else{continue}
      let weight=focus.weight(.unread,i)
      let radius=r-0.45*weight
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current?.cgContext.setAlpha(focus.opacity(weight))
      halo.draw(fromCenter:p,radius:0,toCenter:p,radius:7,options:[])
      circle(p.x,p.y,radius,c)
      NSGraphicsContext.restoreGraphicsState()
      if weight>0 {focus.outline(p,band:.unread,weight:weight,compact:grid.compact,ink:ink)}
    }
    for (i,runner) in runners.enumerated() where !runner.root.isHidden {
      let weight=focus.weight(.running,i)
      if weight>0 {focus.outline(runner.root.position,band:.running,weight:weight,compact:grid.compact,ink:ink)}
    }
    if grid.compressed {roundBox(CGRect(x:22,y:divider-8,width:14,height:1.6),ink.detail.withAlphaComponent(0.65))}
    }
    roundBox(CGRect(x:17,y:divider,width:24,height:0.8),ink.detail.withAlphaComponent(0.43))
    Mark.draw("clock.arrow.circlepath",at:CGPoint(x:29,y:divider+21),size:21,tone:selected == .recent ? clockTint:ink.title)
  }
}
