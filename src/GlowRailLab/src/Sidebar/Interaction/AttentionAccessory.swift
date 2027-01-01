import AppKit

// A folded deck gets only the small window it paints, so the rest of the
// screen remains interactive. The same surface carries both transition directions.
final class AttentionAccessory:HoverView {
  unowned let lab:Lab
  let panel=FloatingPanel(.zero)
  private let glass=FanGlass(frame:.zero)
  private(set) var tiles=[FanTile]()
  private(set) var targetID:String?
  private var animation:CADisplayLink?
  private var transition:[(Row,FanPose,FanPose)]=[]
  private var opening=false
  private var began=0.0
  private var duration=0.0
  var animating:Bool {animation != nil}
  private var compact=CGRect.zero
  private var compactOrigin=CGPoint.zero
  private var folded:[FanTile] {
    let rows=lab.entry.groups[0]
    return rows.prefix(FanPose.limit).enumerated().map { i,row in
      FanTile(row:row,pose:.folded(i,count:rows.count,origin:compactOrigin,left:lab.position.left))
    }
  }

  init(_ lab:Lab) {
    self.lab=lab
    super.init(frame:.zero)
    panel.hasShadow=false
    panel.contentView=self
    addSubview(glass)
    panel.level=lab.panel.level
    panel.collectionBehavior=lab.rail.collectionBehavior
    panel.ignoresMouseEvents=lab.rail.ignoresMouseEvents
    onMove={ [weak self] p in
      guard let self,!self.animating,self.lab.active==nil,!self.lab.railMoving else{return}
      self.targetID=p.flatMap{point in self.tiles.last{$0.pose.contains(point)}?.row.id}
      self.lab.hover(self.targetID == nil ? nil:.urgent)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("需要介入")
  }
  required init?(coder:NSCoder){fatalError()}

  var head:CGPoint {
    CGPoint(x:lab.rail.frame.midX,y:lab.rail.frame.maxY-lab.entry.bookmarkInset-Entry.windowInset-20)
  }
  func panelFrame(_ size:CGSize)->CGRect {
    FanPlacement.panel(size,head:head,left:lab.position.left,in:lab.screen.visibleFrame,center:FanPlacement.center)
  }
  private func measure(){
    let left=lab.position.left
    let count=min(FanPose.limit,lab.entry.groups[0].count)
    var box=CGRect.null
    for i in 0..<count {
      box=box.union(FanPose.folded(i,count:count,origin:.zero,left:left).bounds)
    }
    guard !box.isNull else{return}
    let w=ceil(max(abs(box.minX),abs(box.maxX))-FanPlacement.inset)+3
    let size=CGSize(width:w,height:ceil(box.height)+6)
    let y=3-floor(box.minY)
    compactOrigin=CGPoint(x:left ? -FanPlacement.inset:w+FanPlacement.inset,y:y)
    compact=FanPlacement.panel(size,head:head,left:left,in:lab.screen.visibleFrame,center:y)
  }
  func sync(){
    guard !lab.railMoving,!lab.entry.groups[0].isEmpty,lab.entry.desiredCap>0 else{hide();return}
    if animating {
      if lab.entry.reduced || panel.frame != lab.panel.frame {finish()}
      return
    }
    guard lab.active==nil else{
      targetID=nil
      glass.show([],in:lab.attention)
      if panel.isVisible {panel.orderOut(nil)}
      return
    }
    measure()
    if panel.frame != compact {panel.setFrame(compact,display:false)}
    bounds=boxAt(0,0,compact.width,compact.height)
    panel.appearance=lab.rail.appearance
    tiles=folded.reversed()
    setAccessibilityHelp("共 \(lab.entry.groups[0].count) 张，悬停展开")
    render()
    if !panel.isVisible {panel.orderFrontRegardless()}
  }

  func animate(expanding:Bool){
    guard !lab.entry.groups[0].isEmpty,!lab.railMoving,!lab.entry.reduced,
          !displayCheck,!CommandLine.arguments.contains("--check-session-ui") else {sync();return}
    measure()
    let frame=lab.panel.frame
    guard frame.width>0 else{return}
    let scale=frame.width/Rack.width
    // A panel clamped against the menu bar can be offset from the rail.
    let small=folded.map{tile -> FanTile in
      var t=tile
      t.pose.pivot.x=(compact.minX+t.pose.pivot.x-frame.minX)/scale
      t.pose.pivot.y=(frame.maxY-compact.maxY+t.pose.pivot.y)/scale
      t.pose.scale/=scale
      return t
    }
    let big=lab.attention.fanTiles()
    let start=animating ? tiles:(expanding ? small:big)
    let end=expanding ? big:small
    let origin=small.first?.pose.pivot ?? .zero
    func hidden(_ pose:FanPose)->FanPose {
      var p=pose;p.alpha=0;p.pivot=origin;p.scale=0.035;return p
    }
    transition=start.map{tile in
      (tile.row,tile.pose,end.first{$0.row.id==tile.row.id}?.pose ?? hidden(tile.pose))
    }
    for tile in end where !start.contains(where:{$0.row.id==tile.row.id}){
      transition.append((tile.row,hidden(tile.pose),tile.pose))
    }
    opening=expanding
    lab.host.alphaValue=expanding ? 0:1
    panel.setFrame(frame,display:false)
    panel.appearance=lab.rail.appearance
    bounds=boxAt(0,0,Rack.width,560)
    duration=expanding ? 0.46:0.46*0.82
    began=CACurrentMediaTime()
    animation?.invalidate()
    let clock=displayLink(target:self,selector:#selector(step))
    animation=clock
    step()
    panel.orderFrontRegardless()
    clock.add(to:.main,forMode:.common)
  }
  @objc private func step(){
    let t=clamp((CACurrentMediaTime()-began)/duration,0,1)
    if t>=1 {finish();return}
    let f=CGFloat(1-pow(1-t,3.4)*(1+2.6*t))
    tiles=transition.map{FanTile(row:$0.0,pose:$0.1.between($0.2,f))}.sorted{$0.pose.depth>$1.pose.depth}
    render()
  }
  func finish(){
    guard animating else{return}
    let follow=opening && lab.active == .urgent
    hide()
    sync()
    if follow {
      lab.attention.update()
      let p=NSEvent.mouseLocation
      if lab.panel.frame.contains(p){
        lab.attention.track(lab.attention.convert(lab.panel.convertPoint(fromScreen:p),from:nil))
      }
      lab.hover(nil)
    }
  }
  func hide(){
    animation?.invalidate();animation=nil
    transition=[];tiles=[];targetID=nil
    glass.show([],in:lab.attention)
    lab.host.alphaValue=1
    if panel.isVisible {panel.orderOut(nil)}
  }
  func detach(){
    onMove=nil
    hide()
    panel.contentView=nil
  }
  private func render(){
    glass.frame=bounds
    glass.show(tiles,in:lab.attention)
  }
  override func mouseDown(with event:NSEvent){
    guard !animating else{return}
    let p=convert(event.locationInWindow,from:nil)
    targetID=tiles.last{$0.pose.contains(p)}?.row.id
    lab.show(.urgent,pin:true)
  }
  override func scrollWheel(with event:NSEvent){
    if lab.active==nil {lab.show(.urgent)}
    guard lab.active == .urgent else{return}
    finish()
    lab.attention.scrollWheel(with:event)
  }
}
