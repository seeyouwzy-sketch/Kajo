import AppKit

func verifyAttentionFan(_ check:(Bool,String)->Void){
  check(Studio.scrollPointsPerCard == 210,"precise Cover Flow distance")
  let low=AttentionGlow.sample(true,0),high=AttentionGlow.sample(true,0.5)
  check(low.alpha<high.alpha && low.radius.width<high.radius.width &&
        low.point.y<high.point.y && high.point.y<45 && AttentionGlow.period==4.2,
        "upper corner expands, brightens and drifts")
  let effect=AttentionGlow()
  for kind in [FanPriority.failure,.blocking,.asynchronous,.failure] {
    for motion in [true,false] {
      effect.update(kind,ink:Ink(dark:true),motion:motion)
      let layers=effect.layer.sublayers ?? []
      check(layers.count==2 && layers.allSatisfy{($0.animation(forKey:"breath") != nil) == (motion && kind != .asynchronous)},
            "only failures and blocking prompts breathe when motion is allowed")
    }
  }
  let anchor=FanPlacement.origin(left:true)
  let near=FanPose.spread(1,count:20,origin:anchor,left:true)
  let far=FanPose.spread(2,count:20,origin:anchor,left:true)
  check(near.scale==0.475 && near.pivot.x==65 && near.pivot.y==209 &&
        abs(near.angle + .pi*14/180)<0.0001,"tuned near card")
  check(abs(far.scale-0.388)<0.0001 && far.pivot.x==34 && far.pivot.y==212 &&
        abs(far.angle + .pi*34/180)<0.0001,"tuned outer card")
  let work=boxAt(0,0,472,560)
  for n in [1,2,3,4,5,6,10,20,30] {
    for i in 0..<n {
      let slots=(0..<n).map{FanPose.slot($0,around:CGFloat(i),count:n)}
      check(slots.filter{abs($0)<=2}.count==min(n,5) && slots[i]==0,"distinct covers at rest")
      if n>=3 {
        check(slots[(i+n-1)%n] == -1 && slots[(i+1)%n]==1,"cyclic neighbours")
      }
    }
    for i in 0..<min(5,n){
      let mini=FanPose.folded(i,count:n,origin:.zero,left:true)
      if n>=5 {check(abs(mini.angle + CGFloat(i)*5 * .pi/180)<0.0001,"five degree fan")}
      check(mini.contains(CGPoint(x:mini.bounds.midX,y:mini.bounds.midY)),"folded hit")
    }
    for step in -249...249 {
      let d=CGFloat(step)/100
      let l=FanPose.spread(d,count:n,origin:anchor,left:true)
      let r=FanPose.spread(d,count:n,origin:FanPlacement.origin(left:false),left:false)
      if l.alpha<0.01 {continue}
      check(abs(l.bounds.minX+r.bounds.maxX-work.width)<0.001 && l.angle == -r.angle,"mirrored fan")
      check(work.contains(l.bounds) && work.contains(r.bounds),"moving fan within canvas")
      if l.alpha>0.5 {
        check(l.contains(l.rect.centerPoint.applying(l.transform)) &&
              !l.contains(CGPoint(x:l.bounds.minX,y:l.bounds.minY)),"rotated inverse hit")
      }
    }
  }
  for screen in [boxAt(0,0,1512,900),boxAt(-1280,35,1280,720),boxAt(400,-410,450,410)] {
    for left in [true,false] {
      for y in [screen.minY+20,screen.midY,screen.maxY-20] {
        let head=CGPoint(x:left ? screen.minX+33:screen.maxX-33,y:y)
        let frame=FanPlacement.panel(work.size,head:head,left:left,in:screen,center:280)
        check(screen.contains(frame) && (left ? frame.minX>head.x:frame.maxX<head.x),"fan clamps inward")
      }
    }
  }
  print("PASS attention fan geometry, mirrored hit testing, cyclic slots and 210 pt scrolling")
}

private extension CGRect {
  var centerPoint:CGPoint {CGPoint(x:midX,y:midY)}
}

// No monitor, external sessions or real answers. Run the normal animation clocks.
extension DisplayController {
  func verifyFanWindows(){
    func check(_ ok:Bool,_ label:String){if !ok {print("FAIL fan:",label);fflush(stdout);exit(3)}}
    func pump(_ time:Double){RunLoop.current.run(until:Date().addingTimeInterval(time))}
    guard let screen=NSScreen.screens.first else{exit(3)}
    reconcile([screen])
    guard let lab=rails[screen.railID],let fan=lab.fan else{exit(3)}
    for window in [lab.rail!,lab.panel!,fan.panel] {window.ignoresMouseEvents=true}
    let deck=lab.attention
    let now=Date()
    func row(_ id:Int,_ phase:AgentPhase,soft:Bool=false)->Row{
      var questions=CodexQuestions()
      if soft {questions.add(id:"sample",items:[["title":"选择预览","options":["列表","网格"]]],at:now)}
      return AgentSession(provider:.codex,id:"fan-\(id)",client:.desktop,title:"预览任务 \(id)",cwd:"",
        turnID:"sample",phase:phase,message:"离线示例内容，检查卡片轮转和优先级。",read:.unread,
        started:now,updated:now.addingTimeInterval(-Double(id*60)),prompt:"检查布局",
        asyncQuestion:questions.pending(at:now)).row(now:now)
    }
    let mixed=[row(1,.running,soft:true),row(2,.approval),row(3,.question),row(4,.failed),row(5,.running,soft:true)]
    let many=(1...20).map{row($0,$0%2==0 ? .approval:.failed)}
    func feed(_ rows:[Row],_ dark:Bool=true){
      receive(Feed(visible:rows,dark:dark,closed:true,replace:false,slow:false))
    }
    func settle(_ deck:Studio){
      deck.settle=CACurrentMediaTime()-0.01
      for _ in 0..<20 {deck.lastTick=CACurrentMediaTime()-0.06;deck.tick()}
    }
    for left in [true,false] {
      lab.position.left=left
      feed(mixed,left)
      check(fan.panel.isVisible && fan.tiles.count==5 && lab.active==nil,"five visible on arrival")
      check(fan.tiles.reversed().map{FanPriority($0.row)} == [.failure,.blocking,.blocking,.asynchronous,.asynchronous],"priority order")
      let tile=fan.tiles.last!
      let p=tile.pose.rect.centerPoint.applying(tile.pose.transform)
      fan.onMove?(p)
      pump(0.2)
      check(lab.active == .urgent && (deck.reduced || fan.animating),"hover starts opening")
      pump(0.5)
      check(lab.panel.isVisible && !fan.panel.isVisible && lab.host.alphaValue==1 &&
            deck.current?.s==3 && deck.wings.count==4 && deck.stack.visibleCount==1,"animated handoff")
      // The exposed tip must select the wing, not the window behind it.
      let near=deck.wings.first{$0.pose.depth==1 && $0.pose.angle*(left ? 1:-1)<0}!
      let tip=CGPoint(x:left ? 409:-409,y:0).applying(near.pose.transform)
      check(deck.hitAction(tip) == .row(near.row.id),"frontmost angled card hit")
      deck.startPoint=tip;deck.pressed=deck.hitAction(tip);deck.release(at:tip)
      settle(deck)
      check(deck.current?.id==near.row.id,"side click moves focus")
      lab.show(nil);pump(0.46)
      check(!lab.panel.isVisible && fan.panel.isVisible && !fan.animating && fan.tiles.count==5,"collapse back to miniatures")
      feed(many,left)
      check(fan.tiles.count==5 && deck.items.count==20 && fan.tiles.allSatisfy{$0.row.s==3},"sort before truncating")
      lab.show(.urgent,pin:true)
      pump(0.55)
      var visited=Set<String>()
      for _ in 0..<20 {
        visited.insert(deck.current!.id)
        deck.wheel(-210,precise:true);settle(deck)
      }
      check(visited.count==20 && deck.index==0,"scroll all 20 including wrap")
      deck.wheel(210,precise:true);settle(deck)
      check(deck.index==19,"reverse wrap")
      deck.wheel(-105,precise:true)
      let value=deck.state.x
      feed(many,left)
      check(deck.state.x==value && (deck.reduced || abs(value-19.5)<0.001),"preserve mid-scroll on refresh")
      settle(deck)
      lab.show(nil)
      feed([],left)
      check(!fan.panel.isVisible && !fan.animating && lab.active==nil,"empty removes fan even during fold")
    }
    feed(Array(mixed.prefix(2)))
    lab.show(.urgent,pin:true)
    fan.finish()
    for i in [1,0] {
      deck.wheel(-1,precise:false);settle(deck)
      check(deck.index==i,"two-card wheel cycles both ways")
    }
    lab.show(nil)
    let others=(1...4).flatMap{[row($0,.completed),row($0+4,.running)]}
    feed(others)
    lab.show(.current,pin:true)
    for green in [false,true] {
      lab.studio.selectGroup(green)
      lab.studio.wheel(-210,precise:true);settle(lab.studio)
      check(lab.studio.index==1 && lab.studio.green==green,"blue/green one pitch")
    }
    lab.show(nil)
    let recent=(1...4).map{Row(id:"recent-\($0)",title:"离线测试",dir:"",s:8,a:0,wait:0)}
    lab.archive.configure(recent,reset:true)
    lab.show(.recent,pin:true)
    lab.archive.wheel(-210,precise:true);settle(lab.archive)
    check(lab.archive.index==1,"recent one pitch")
    reconcile([])
    check(!fan.panel.isVisible && fan.panel.contentView==nil,"release folded panel when display disappears")
    print("PASS native attention hover, fold, removal, side selection, full 20-card scroll, blue, green and recent")
    fflush(stdout);exit(0)
  }
}
