import AppKit
import QuartzCore

final class TextFlowView:HoverView {
  var lane:Lane = .current
  var onResolve:((Row)->Void)?
  private var hoverRow:Int?
  private var pressedID:String?
  func track(_ point:CGPoint?){
    guard lane == .urgent else{return}
    let index=point.flatMap(nearest)
    if index != hoverRow {hoverRow=index;needsDisplay=true}
  }
  private func actionBox(_ i:Int)->CGRect {
    CGRect(x:346,y:AttentionLayout.row(i,offset:state.x).midY-13.5,width:79,height:27)
  }
  var onView:((Row)->Void)?
  var paneHeight:CGFloat {
    if rows.isEmpty {return 126}
    return lane == .urgent ? AttentionLayout.list(rows.count).maxY+10 : Rack.panelHeight(rows.count)
  }
  override var isFlipped:Bool {true}
  var rows=[Row]()
  var ink=Ink(dark:true)
  var compact=false
  var slow=false
  let signals=CardSignals()
  private var typeCache=[String:NSImage]()
  var onPosition:((CGFloat,Int,Bool)->Void)?
  var onCollapse:(()->Void)?
  var onExpand:(()->Void)?
  var onLabel:((String)->Void)?
  var state=ScrollState()
  var reduced:Bool {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}
  private var link:CADisplayLink?
  private var last:Double=0,reported:Double=0
  private var settle:DispatchWorkItem?
  private var wheel=false, wheelGoal:CGFloat=0
  private var drag:(y:CGFloat,x:CGFloat,time:Double,velocity:CGFloat)?
  private var dragged=false
  private var waitingIndex = -1
  private var tour:(start:Double,from:CGFloat,to:CGFloat)?
  private(set) var ticks=0
  private(set) var painted=[Int:Pose]()
  private(set) var singleSource:String?
  private var urgentCount=0
  private var fold:Fold?
  private(set) var highlight:Fold.Request?
  private(set) var attention:Int?
  private var first:Int {Int(state.x.rounded(.toNearestOrEven))}
  private var highestHidden:Int {min(first,urgentCount)}
  var watching:Bool {link != nil}
  var onCenter:((String?,String?,CGFloat)->Void)?
  private func reportCenter() {
    guard let onCenter else{return}
    guard !compact,!rows.isEmpty else {onCenter(nil,nil,0);return}
    // Match Rack.slot, including the inset of stacks shorter than five.
    let center=state.x+CGFloat(2-max(0,5-rows.count)/2)
    let i=Int(floor(center))
    let f=center-CGFloat(i)
    let t=reduced ? (f<0.5 ? 0.0:1.0) : clamp((f-0.28)/0.44,0,1)
    onCenter(rows[i].id,rows.indices.contains(i+1) ? rows[i+1].id:nil,t*t*(3-2*t))
  }
  private func stopInput(){
    settle?.cancel();settle=nil;wheel=false;tour=nil;drag=nil;dragged=false
  }
  func configure(_ feed:Feed) {
    stopInput();hoverRow=nil;pressedID=nil
    if feed.replace {
      fold=feed.closed ? Fold(feed.visible,first:0):nil
    } else if feed.closed && !compact {
      fold=Fold(rows,first:first)
    }
    let anchor=fold?.position ?? ReadingPosition(rows,first:first)
    let fresh=fold?.newAttention(in:feed.visible)
    attention=feed.closed ? fresh:nil
    let reopening=compact && !feed.closed && !feed.replace
    ink=Ink(dark:feed.dark);compact=feed.closed;slow=feed.slow
    typeCache.removeAll(keepingCapacity:true)
    rows=feed.visible
    state.limit=CGFloat(max(0,rows.count-5))
    let prior=feed.replace ? 0:anchor.restoredFirst(in:rows)
    if feed.replace || compact {highlight=nil}
    if reopening,let i=fresh {
      highlight=Fold.Request(rows[i])
      state.jump(CGFloat(lane == .urgent ? i:i-2))
      onLabel?("新"+rows[i].status+" · "+rows[i].title+" · "+rows[i].agent)
    } else {
      state.jump(CGFloat(prior))
      if reopening && rows.count>5 {
        let item=rows[first+2]
        onLabel?("继续浏览 · "+item.title+" · "+item.agent)
      }
    }
    if !compact {fold=nil}
    waitingIndex = -1
    singleSource=Set(rows.map(\.a)).count==1 ? rows.first?.agent:nil
    urgentCount=rows.filter(\.urgent).count
    display(true)
    updateAccessibility()
  }
  private func updateAccessibility(){
    setAccessibilityElement(true);setAccessibilityRole(.list)
    removeAllToolTips()
    let count=rows.count
    if compact {
      setAccessibilityLabel("展开，\(count) 条模拟会话，需处理 \(urgentCount) 条")
      addToolTip(CGRect(x:0,y:0,width:58,height:103),owner:self,userData:nil)
      return
    }
    let names=rows.dropFirst(first).prefix(5).map{$0.title+"，"+$0.detail}.joined(separator:"。")
    setAccessibilityLabel("\(count) 条模拟会话，"+(lane == .current && count>5 ? "显示第\(first+1)至\(first+5)条，":"")+names)
    addToolTip(lane == .urgent ? SectionHeader.frame:CGRect(x:60,y:5,width:345,height:35),owner:self,userData:nil)
    for i in 0..<min(count,5) {
      let k=i+max(0,(5-count)/2)
      let box=lane == .urgent ? AttentionLayout.row(i):Rack.card(k).offsetBy(dx:0,dy:-Rack.shift(count))
      addToolTip(box,owner:self,userData:nil)
    }
  }
  @objc(view:stringForToolTip:point:userData:)
  func help(_ view:NSView,tag:Int,point:NSPoint,context:UnsafeMutableRawPointer?)->String {
    if compact {
      if let i=attention {return "展开 · 新"+rows[i].status+" · "+rows[i].title}
      return "展开 · 需处理 \(urgentCount) 条"
    }
    if lane == .urgent && SectionHeader.frame.contains(point) {
      if point.x>=SectionHeader.countStart {return "收起光轨"}
      let source=rows.count>5 ? "第 \(first+1)–\(first+5) 条，共 \(rows.count) 条":singleSource
      return [source,"回到首组"].compactMap{$0}.joined(separator:" · ")
    }
    if lane != .urgent && point.y<41 {return point.x>=370 ? "收起光轨":"回到首组"}
    guard let i=nearest(at:point) else{return ""}
    let row=rows[i]
    return (highlight==Fold.Request(row) ? "新增 · ":"")+row.status+"  ·  "+row.agent+"\n"+row.title+(row.dir.isEmpty ? "":"\n"+row.dir)
  }
  private func display(_ now:Bool=false) {
    needsDisplay=true
    let time=CACurrentMediaTime()
    reportCenter()
    if lane == .current {
      signals.sync(parent:layer,rows:rows,first:state.x,closed:compact,ink:ink,reduce:reduced,scale:window?.backingScaleFactor ?? 2)
    }
    if now || time-reported>0.048 {
      reported=time;onPosition?(state.x,rows.count,tour != nil)
    }
  }
  func nearest(at p:CGPoint)->Int? {
    if lane == .urgent {
      guard AttentionLayout.viewport(rows.count).contains(p) else{return nil}
      let i=Int(floor((p.y-AttentionLayout.rowsTop)/AttentionLayout.stride+state.x))
      guard rows.indices.contains(i) else{return nil}
      return i
    }
    let p=CGPoint(x:p.x,y:p.y+Rack.shift(rows.count))
    guard !compact,Rack.viewport.contains(p) else{return nil}
    for i in Rack.range(state.x,rows.count) {
      let slot=Rack.slot(i,first:state.x,count:rows.count)
      let pose=Rack.pose(slot,reduce:reduced)
      if pose.alpha>0.4 && abs(p.y-pose.y)<36*pose.scale && abs(p.x-Rack.width/2)<213*pose.scale {return i}
    }
    return nil
  }
  override func draw(_ dirtyRect:NSRect) {
    painted.removeAll(keepingCapacity:true)
    guard !compact else{return}
    let n=rows.count
    if n==0 {
      label(lane.empty,CGRect(x:40,y:43,width:392,height:40),16,.medium,ink.title,align:.center)
      Mark.draw("chevron.right",at:CGPoint(x:402,y:30),size:14,tone:ink.detail)
      return
    }
    if lane == .urgent {drawAttention();return}
    NSGraphicsContext.saveGraphicsState()
    let shadow=NSShadow()
    shadow.shadowColor=ink.color(0xFFFFFF,0x080F1E,0.96);shadow.shadowBlurRadius=3
    shadow.shadowOffset=CGSize(width:0,height:-1);shadow.set()
    let title=lane.name
    let heading=lane == .current ? title:title+"  ·  "+String(n)
    let white=rgb(0xFFFFFF,0.98)
    let headingInk=ink.dark ? white:ink.title
    label(heading,CGRect(x:74,y:10,width:295,height:27),14,.semibold,headingInk)
    Mark.draw("chevron.right",at:CGPoint(x:391,y:24),size:14,tone:headingInk)
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current?.cgContext.translateBy(x:0,y:-Rack.shift(n))
    NSBezierPath(rect:Rack.viewport).addClip()
    let phase=pow(sin(CGFloat.pi*state.x),2)
    for i in Rack.range(state.x,n) {
      let slot=Rack.slot(i,first:state.x,count:n)
      let whereAt=Rack.pose(slot,reduce:reduced)
      guard whereAt.alpha>0.001 else{continue}
      painted[i]=whereAt
      let row=rows[i]
      if typeCache[row.id]==nil {
        if typeCache.count>40 {typeCache.removeAll(keepingCapacity:true)}
        typeCache[row.id]=TypeLayer.make(row,ink:ink)
      }
      TypeLayer.draw(typeCache[row.id]!,pose:whereAt,ink:ink,phase:phase)
    }
    NSGraphicsContext.restoreGraphicsState()
    if n>5 && lane == .recent {
      let percent=CGFloat(5)/CGFloat(n)
      let track:CGFloat=56
      let span=max(10,percent*track)
      let x=(bounds.width-track)/2
      let y=bounds.height-21
      roundBox(CGRect(x:x-0.5,y:y-0.5,width:track+1,height:4),rgb(0x081527,0.48))
      roundBox(CGRect(x:x,y:y,width:track,height:3),white.withAlphaComponent(0.33))
      roundBox(CGRect(x:x+(track-span)*state.x/state.limit,y:y,width:span,height:3),white)
    }
  }
  private func drawAttention() {
    let rule=ink.detail.withAlphaComponent(0.23)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect:AttentionLayout.viewport(rows.count)).addClip()
    for i in Rack.range(state.x,rows.count) {
      let area=AttentionLayout.row(i,offset:state.x)
      let y=area.minY
      let row=rows[i]
      let isNew=highlight==Fold.Request(row)
      painted[i]=Pose(y:y+33,scale:1,alpha:1)
      NSGraphicsContext.saveGraphicsState()
      KajoCorners.path(area.insetBy(dx:3,dy:1)).addClip()
      LightWash.draw(row.s,in:area,ink:ink,fresh:isNew)
      NSGraphicsContext.restoreGraphicsState()
      icon(row.a,58,y+33,21,ink)
      let source=row.folder
      let detail=[source,row.waiting].filter{!$0.isEmpty}.joined(separator:"   ·   ")
      let hover=hoverRow==i
      if hover {
        let button=actionBox(i)
        roundBox(button,ink.title.withAlphaComponent(0.12))
        label("模拟处理",button,12.5,.medium,ink.title,align:.center)
      }
      SessionTitle.draw(row.title,CGRect(x:81,y:y+(detail.isEmpty ? 21:9),width:hover ? 245:315,height:24),16.5,ink.title)
      label(detail,CGRect(x:81,y:y+34,width:hover ? 245:315,height:21),12.5,.regular,ink.detail)
      if i<rows.count-1 {roundBox(CGRect(x:47,y:area.maxY-0.5,width:370,height:0.5),rule)}
    }
    NSGraphicsContext.restoreGraphicsState()
  }
  func wake() {
    if link != nil {return}
    if !state.active && tour==nil {display(true);updateAccessibility();return}
    last=CACurrentMediaTime()
    let clock=displayLink(target:self,selector:#selector(step))
    clock.preferredFrameRateRange=CAFrameRateRange(minimum:30,maximum:120,preferred:120)
    clock.add(to:.main,forMode:.common)
    link=clock
  }
  @objc private func step() {
    let t=CACurrentMediaTime(),dt=t-last
    last=t;ticks+=1
    if reduced {
      tour=nil
      state.jump(state.goal.rounded())
    } else if let play=tour {
      let duration=(slow ? 6.2:2.65)*Double(abs(play.to-play.from))/6+0.26
      let u=CGFloat(min(1,(t-play.start)/duration))
      state.jump(play.from+(play.to-play.from)*u*u*(3-2*u))
      if u>=1 {tour=nil}
    } else {
      state.tick(dt,omega:wheel ? (slow ? 27:65):(slow ? 9:26))
    }
    let finished = !state.active && tour==nil
    display(finished)
    if finished {
      link?.invalidate();link=nil;updateAccessibility()
    }
  }
  func perform(_ op:String,_ x:CGFloat=0) {
    if op=="speed" {slow=x>0;return}
    guard !compact else{return}
    highlight=nil
    let wasPlaying=tour != nil
    stopInput()
    if op=="scrub" || op=="park" {
      state.jump(reduced ? x.rounded():x);display(true)
      if op=="park" {updateAccessibility()}
      return
    }
    var target=state.goal.rounded()
    switch op {
    case "forward":target=floor(state.goal+0.0001)+1
    case "back":target=ceil(state.goal-0.0001)-1
    case "first":target=0
    case "end":target=state.limit
    case "cancel":target=state.x.rounded()
    case "next":
      let list=rows.indices.filter{rows[$0].urgent}
      guard let i=list.first(where:{$0>waitingIndex}) ?? list.first else{return}
      waitingIndex=i;target=CGFloat(i-2);highlight=Fold.Request(rows[i])
      onLabel?("\(i+1) · "+rows[i].title+"  /  "+rows[i].agent+" · "+rows[i].status)
    case "play":
      if wasPlaying {target=state.x.rounded()}
      else if reduced {target=state.x>=state.limit ? 0:state.x.rounded()+1}
      else {
        let end=state.x>=state.limit-0.01 ? max(0,state.limit-6) : min(state.limit,state.x.rounded()+6)
        tour=(CACurrentMediaTime(),state.x,end);display(true);wake();return
      }
    default:return
    }
    state.aim(target,reduce:reduced);wake()
  }
  func wheelInput(_ amount:CGFloat,precise:Bool,restart:Bool,tracking:Bool=false) {
    guard state.limit>0 else{return}
    highlight=nil
    if restart || !wheel {wheelGoal=state.x}
    tour=nil
    settle?.cancel()
    if !precise {
      wheel=false;perform(amount>0 ? "forward":"back");return
    }
    wheel=true
    wheelGoal=clamp(wheelGoal+amount,0,state.limit)
    state.aim(wheelGoal,reduce:reduced);wake()
    guard !tracking else{return}
    let work=DispatchWorkItem{[weak self] in
      guard let self,self.wheel else{return}
      self.wheel=false
      self.state.aim(self.wheelGoal.rounded(),reduce:self.reduced);self.wake()
    }
    settle=work
    DispatchQueue.main.asyncAfter(deadline:.now()+0.116,execute:work)
  }
  override func scrollWheel(with e:NSEvent) {
    guard !compact else{return}
    let finger=e.phase,coast=e.momentumPhase
    let finished=finger.contains(.ended) || finger.contains(.cancelled) || coast.contains(.ended)
    guard e.scrollingDeltaY != 0 || (wheel && finished) else{return}
    let tracked=e.hasPreciseScrollingDeltas && (!finger.isEmpty || !coast.isEmpty)
    wheelInput(-e.scrollingDeltaY/81,precise:e.hasPreciseScrollingDeltas,
      restart:finger.contains(.began),tracking:tracked && !finished)
  }
  override func mouseDown(with e:NSEvent) {
    if compact {onExpand?();return}
    let hit=convert(e.locationInWindow,from:nil)
    if lane == .urgent {
      if SectionHeader.frame.contains(hit) {
        if hit.x>=SectionHeader.countStart {onCollapse?()} else {perform("first")}
        return
      }
      guard AttentionLayout.viewport(rows.count).contains(hit) else{return}
    } else if hit.y<41 {
      guard hit.x>=60 && hit.x<=428 else{return}
      if hit.x>=370 {onCollapse?()} else {perform("first")}
      return
    }
    pressedID=nil
    if lane == .urgent,let i=nearest(at:hit),hoverRow==i,actionBox(i).contains(hit) {
      pressedID=rows[i].id
    }
    highlight=nil
    stopInput();state.jump(state.x)
    drag=(e.locationInWindow.y,state.x,e.timestamp,0)
    display(true)
  }
  override func mouseDragged(with e:NSEvent) {
    guard let d=drag else{return}
    let delta=(e.locationInWindow.y-d.y)/81
    guard dragged || abs(delta)>0.035 else{return}
    dragged=true
    let pos=clamp(d.x+delta,0,state.limit)
    let velocity=0.65*d.velocity+0.35*(pos-state.x)/CGFloat(max(0.008,e.timestamp-d.time))
    drag=(d.y,d.x,e.timestamp,velocity)
    state.jump(reduced ? pos.rounded():pos);display()
  }
  override func mouseUp(with e:NSEvent) {
    guard let d=drag else{return}
    drag=nil
    if dragged {
      let coast:CGFloat=reduced || e.timestamp-d.time>0.10 ? 0:clamp(d.velocity*0.095,-3,3)
      state.aim((state.x+coast).rounded(),reduce:reduced)
    } else if let i=nearest(at:convert(e.locationInWindow,from:nil)) {
      if let id=pressedID {
        pressedID=nil
        if rows[i].id==id,actionBox(i).contains(convert(e.locationInWindow,from:nil)) {onResolve?(rows[i])}
        return
      }
      onView?(rows[i])
      state.aim(lane == .urgent ? state.x.rounded():CGFloat(i-2),reduce:reduced)
      onLabel?("\(i+1) · "+rows[i].title+"  /  "+rows[i].origin+" · "+rows[i].status)
    } else {state.aim(state.x.rounded(),reduce:reduced)}
    wake()
  }
}
