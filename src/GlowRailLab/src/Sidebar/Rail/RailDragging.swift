import AppKit

struct RailDrag {
  let lane:Lane
  let start:CGPoint
  let grab:CGPoint
  let caughtX:CGFloat?
  var sampleTime:TimeInterval
  var velocity:CGFloat=0
  var center:CGPoint?
  var destination:NSScreen?
  var restore:Lane?
}

extension Lab {
  var railMoving:Bool {snap != nil || drag?.center != nil || drag?.caughtX != nil}

  func pressRail(_ lane:Lane,at point:CGPoint,time:TimeInterval) {
    quota.dismiss()
    panelExit.cancel()
    hoverWork?.cancel()
    over=nil
    let caughtX=snap == nil ? nil:rail.frame.minX
    let restore=snap?.restore
    stopSnap()
    drag=RailDrag(lane:lane,start:point,
                  grab:CGPoint(x:point.x-rail.frame.midX,y:point.y-rail.frame.midY-quota.extraHeight/2),
                  caughtX:caughtX,sampleTime:time,restore:restore)
  }

  func moveRail(to point:CGPoint,time:TimeInterval) {
    guard var gesture=drag else{return}
    if gesture.center==nil {
      guard hypot(point.x-gesture.start.x,point.y-gesture.start.y)>=5 else{return}
      if pinned {gesture.restore=active}
      if active != nil {show(nil)}
      cancelFlight()
      entry.settle()
    }
    if displays?.preferences.choice != .all {
      gesture.destination=NSScreen.screens.first{$0.frame.contains(point)} ?? gesture.destination
    }
    let next=CGPoint(x:point.x-gesture.grab.x,y:point.y-gesture.grab.y)
    let dt=time-gesture.sampleTime
    if dt>0.08 {gesture.velocity=0}
    else if dt>0,let previous=gesture.center,next.x != previous.x {
      let speed=(next.x-previous.x)/max(dt,0.004)
      gesture.velocity+=min(1,dt/0.025)*(speed-gesture.velocity)
    } else if dt>0 {gesture.velocity*=exp(-45*dt)}
    gesture.sampleTime=time
    gesture.center=next
    drag=gesture
    placeRail()
  }

  func releaseRail(at point:CGPoint,time:TimeInterval,over key:Lane?) {
    moveRail(to:point,time:time)
    guard let gesture=drag else{return}
    drag=nil
    guard let center=gesture.center else {
      if gesture.caughtX != nil {
        startSnap(velocity:0,restore:key == gesture.lane ? key:gesture.restore)
      } else if key==gesture.lane {over=key;toggle(gesture.lane)}
      else {hover(nil)}
      return
    }
    let destination=gesture.destination ?? screen!
    let next=RailPosition(dropping:center,in:destination.visibleFrame)
    displays?.recordDrop(self,on:destination,at:next)
    screen=destination
    position=next
    startSnap(velocity:gesture.velocity,restore:gesture.restore)
  }

  private func startSnap(velocity:CGFloat,restore:Lane?) {
    let target=position.rail(in:screen.visibleFrame,height:entry.windowHeight).minX
    let x=rail.frame.minX
    snap=RailSnap(from:x,to:target,left:position.left,velocity:velocity,start:CACurrentMediaTime(),restore:restore)
    guard !entry.reduced,abs(x-target)>=1 else{finishSnap();return}
    let clock=entry.displayLink(target:self,selector:#selector(tickSnap))
    snapClock=clock
    clock.add(to:.main,forMode:.common)
  }

  @objc private func tickSnap(){
    guard let snap else{return}
    if CACurrentMediaTime()-snap.start>=snap.duration {finishSnap()}
    else {placeRail()}
  }

  private func stopSnap(){
    snapClock?.invalidate()
    snapClock=nil
    snap=nil
  }

  func finishSnap(){
    guard let snap else{return}
    stopSnap()
    placeRail()
    if let lane=snap.restore {show(lane,pin:true)}
  }

  func relocate(to destination:NSScreen) {
    quota.dismiss()
    let restore=drag?.restore ?? snap?.restore
    stopSnap()
    drag=nil
    panelExit.cancel()
    hoverWork?.cancel();over=nil
    cancelFlight()
    screen=destination
    guard data != nil else{return}
    entry.settle()
    if !pinned && active != nil {show(nil)}
    layoutPanel()
    if testing {deck.update()}
    entry.refresh()
    if let restore {show(restore,pin:true)}
  }

  func dismiss(){
    fan?.detach()
    stopSnap()
    drag=nil
    panelExit.cancel()
    hoverWork?.cancel()
    cancelFlight()
    quota.owner=nil
    quota.observe([])
    entry.detach()
    closeFolder(returning:false)
    if archive.search != nil {endSearch()}
    for v in [studio,archive,attention,marked] {v.stop();v.removeFromSuperview()}
    panel.orderOut(nil)
    rail.orderOut(nil)
  }
}
