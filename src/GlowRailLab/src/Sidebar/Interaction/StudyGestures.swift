import AppKit
extension Studio {
  static let scrollPointsPerCard:CGFloat=210
  func hitAction(_ p:CGPoint)->Action? {
    if cardControls.contains(p),let id=current?.id {return .row(id)}
    if let hit=zones.last(where:{$0.0.contains(p)}) {return hit.1}
    if usesFan,let tile=wings.last(where:{$0.pose.contains(p)}) {return .row(tile.row.id)}
    return nil
  }
  var overCard:Bool {
    switch pointer.flatMap(hitAction) {
    case .row,.folder:return true
    default:return false
    }
  }
  func track(_ p:CGPoint?){
    pointer=p
    // A group transition can finish between display ticks. Resolve the
    // resting card and its geometry before arming the hover delay.
    defer {
      if lab.isLive {
        cardControls.track(p,in:self)
        reader.track(p,canStart:current.map{under == .row($0.id)} ?? false)
      }
    }
    let next=p.flatMap(hitAction)
    if reading != nil && !overCard && !reader.active && !answerControls.editing {endReading();update()}
    if lab.isLive && startPoint==nil {jumpTips.track(p)}
    guard next != under else{return}
    under=next;hoverDelay?.cancel()
    if case .group(let g)=next,g != green {
      let work=DispatchWorkItem{[weak self] in
        guard let self,self.under == .group(g),self.startPoint==nil else{return}
        self.selectGroup(g)
      }
      hoverDelay=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.145,execute:work)
    }
    if shown {composeDeck()}
  }
  func railMove(_ point:CGPoint?){
    guard let p=point,p.x>8,p.x<51,startPoint==nil else{return}
    let delta=p.y-railFrame.line
    if abs(delta)>4 {selectGroup(delta>0)}
  }
  func wheel(_ d:CGFloat,precise:Bool){
    if reader.active,let view=reader.view {view.scroll(precise ? d:d*21);return}
    reader.cancelDwell()
    cardControls.hideActions()
    guard !items.isEmpty,outgoing==nil,d != 0 else{return}
    if lab.isLive && items.count==1 {return}
    if precise {
      let v=state.bounded(state.goal-d/Self.scrollPointsPerCard)
      if lab.isLive && !moving && v==state.x {return}
      aim(v,immediate:!slow,precise:true)
    }else if usesFan && items.count==2 {
      aim(1-state.goal.rounded())
    }else{aim(state.goal.rounded()+(d>0 ? -1:1))}
  }
  func dragSwipe(_ id:String,_ x:CGFloat){
    guard outgoing==nil else{return}
    if lab.isLive && (items.count==1 || reader.active) {return}
    reader.reset()
    playing=false;lastIndex = -1
    swipeID=id;returning=false;swipe=clamp(x,0,300)
    update()
  }
  func finishSwipe(){
    guard let id=swipeID,outgoing==nil else{return}
    if swipe>=82 {
      if lab.isLive {advancePast(id)} else {push(id)}
    }
    else if reduced {clearSwipe();update()}
    else {returning=true;update()}
  }
  override func scrollWheel(with e:NSEvent){
    if usesFan {lab.fan?.finish()}
    if let page=lab.folderPage {
      if page.reader.active {page.scrollWheel(with:e)}
      else if page.previewID==nil {page.scroll.scrollWheel(with:e)}
      return
    }
    if answerControls.scrollBody(e) || answerControls.editing {return}
    guard outgoing==nil,startPoint==nil else{return}
    if e.window===window {pointer=convert(e.locationInWindow,from:nil)}
    let dx=e.scrollingDeltaX,dy=e.scrollingDeltaY
    if e.momentumPhase.isEmpty && (e.phase.contains(.began) || e.phase.isEmpty) {readerGesture=false}
    if reader.active,let view=reader.view {
      readerGesture=true
      view.scroll(e.hasPreciseScrollingDeltas ? dy:dy*21)
      return
    }
    if readerGesture {return}
    reader.cancelDwell()
    cardControls.hideActions()
    defer {if lab.isLive && !moving && swipeID==nil {reader.track(pointer)}}
    if e.phase.contains(.began) {axis=nil;clearSwipe()}
    if e.phase.contains(.cancelled) {axis=nil;clearSwipe();update();return}
    if e.phase.contains(.ended) {
      if axis == .x {finishSwipe()}
      axis=nil;return
    }
    if !e.momentumPhase.isEmpty {
      if abs(dy)>abs(dx) {wheel(dy,precise:true)}
      return
    }
    if axis==nil && max(abs(dx),abs(dy))>0 {
      axis=abs(dx)>abs(dy)*1.55 ? .x:.y
    }
    if axis == .x {
      guard e.window===window,e.hasPreciseScrollingDeltas,!e.phase.isEmpty else{axis=nil;return}
      let target:String?
      if let id=swipeID {target=id}
      else if case .row(let id)=hitAction(convert(e.locationInWindow,from:nil)){target=id}
      else {target=nil}
      if let target {dragSwipe(target,swipe+(lab.position.left ? -dx:dx))}
    }else if dy != 0 {wheel(dy,precise:e.hasPreciseScrollingDeltas)}
    if e.phase.isEmpty {axis=nil}
  }
  override func mouseDown(with e:NSEvent){
    if usesFan && (moving || lab.fan?.animating==true) {return}
    guard outgoing==nil else{return}
    if answerControls.editing {answerControls.finishEditing();return}
    reader.cancelDwell()
    cardControls.hideActions()
    clearSwipe();axis=nil;hoverDelay?.cancel()
    startPoint=convert(e.locationInWindow,from:nil);startX=reader.active ? reader.view?.offset ?? 0:state.x
    pressed=startPoint.flatMap(hitAction)
  }
  func drag(to b:CGPoint){
    guard let a=startPoint,outgoing==nil else{return}
    let dx=b.x-a.x,dy=b.y-a.y
    if axis==nil && hypot(dx,dy)>5 {axis=abs(dx)>abs(dy)*1.4 ? .x:.y}
    if reader.active,let view=reader.view {
      if axis == .y {view.scroll(view.offset-startX+dy)}
      return
    }
    if axis == .x,case .row(let id)=pressed {dragSwipe(id,lab.position.left ? -dx:dx)}
    else if axis == .y {aim(usesFan ? startX+dy/119:startX-dy/95,immediate:true)}
  }
  override func mouseDragged(with e:NSEvent){drag(to:convert(e.locationInWindow,from:nil))}
  func release(at b:CGPoint){
    defer{startPoint=nil;pressed=nil;axis=nil}
    guard let a=startPoint else{return}
    if reader.active && axis != nil {return}
    if axis == .x {finishSwipe()}
    else if axis == .y {aim(state.x.rounded())}
    else if hypot(b.x-a.x,b.y-a.y)<5,let key=pressed,key==hitAction(b) {
      switch key {
      case .row(let id):
        if usesFan,id != current?.id,let i=items.firstIndex(where:{$0.id==id}) {
          aim(state.x+FanPose.slot(i,around:state.x,count:items.count))
        } else {open(id)}
      case .fanStep(let d):
        if items.count>1 {aim(state.cyclic ? state.goal.rounded()+CGFloat(d):CGFloat(1-index))}
      case .folder(let id,let project):
        guard shown,lab.folders.projectForID[id]==project else{return}
        lab.openFolder(project)
      case .group(let g):selectGroup(g)
      case .first:aim(0)
      case .collapse:lab.show(nil)
      case .search:lab.beginSearch()
      case .closeSearch:lab.endSearch()
      case .resolve(let id):
        guard !lab.isLive else{return}
        guard lane == .urgent,shown,!moving,let row=items.first(where:{$0.id==id && $0.urgent}) else{return}
        lab.resolveMock(row)
      }
    }
  }
  override func mouseUp(with e:NSEvent){release(at:convert(e.locationInWindow,from:nil))}
  override func rightMouseDown(with e:NSEvent){
    if case .row(let id)=hitAction(convert(e.locationInWindow,from:nil)){
      if usesFan && (moving || current?.id != id) {return}
      if lab.isLive {open(id)} else {push(id)}
    }
  }
}
