import AppKit

func verifyDisplayPlacement(_ check:(Bool,String)->Void) {
  verifyRailSnap(check)
  let ids=["primary","portrait","other"]
  let fixed=DisplayChoice.fixed("portrait")
  check(DisplayChoice.primary.targets(in:ids)==["primary"],"primary by default")
  check(fixed.targets(in:ids)==["portrait"] && fixed.targets(in:["other"])==["other"],"fallback")
  check(fixed.targets(in:[])==[] && DisplayChoice.all.targets(in:ids)==ids,"all screens or none")
  check(fixed.targets(in:Array(ids.reversed()))==["portrait"],"fixed after reorder")
  let areas=[
    CGRect(x:0,y:56,width:1512,height:893),
    CGRect(x:72,y:982,width:1440,height:2560),
    CGRect(x:-960,y:-1030,width:960,height:990),
    CGRect(x:127,y:-600,width:450,height:410)
  ]
  for a in areas {
    for x in [a.minX,a.maxX] {
      for y in [a.minY-100,a.minY,a.midY,a.maxY,a.maxY+100] {
        let pos=RailPosition(dropping:CGPoint(x:x,y:y),in:a)
        for h:CGFloat in [109,171,288] {
          let rail=pos.rail(in:a,height:h)
          let panel=pos.panel(in:a,beside:rail,size:CGSize(width:Rack.width,height:560))
          let safe=a.insetBy(dx:0,dy:RailPosition.margin)
          check(safe.contains(rail) && safe.contains(panel),"inside display work area")
          check(pos.left==(x==a.minX) && (pos.left ? panel.minX==rail.maxX-5:panel.maxX==rail.minX+5),"opens inward")
          check(a.contains(pos.rail(in:a,height:h,dragging:CGPoint(x:x,y:y))),"bounded drag")
        }
      }
    }
  }
  let right=DeckPose(-1.1,anchor:260,shift:100)
  let left=DeckPose(-1.1,anchor:260,shift:100,onLeft:true)
  check(abs(left.frame.minX+right.frame.maxX-Rack.width)<0.001 && left.frame.minY==right.frame.minY,"mirrored card path")
  let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer {try? FileManager.default.removeItem(at:dir)}
  let url=dir.appendingPathComponent("displays.json")
  check(DisplayPreferences.read(from:url)==DisplayPreferences(),"no settings on first launch")
  let p=RailPosition(dropping:.zero,in:areas[0])
  for choice in [DisplayChoice.primary,fixed,.all] {
    let expected=DisplayPreferences(choice:choice,positions:["portrait":p])
    do {try expected.save(to:url)} catch {check(false,"save positions")}
    check(DisplayPreferences.read(from:url)==expected,"restore display preferences")
  }
}

private func verifyRailSnap(_ check:(Bool,String)->Void){
  let area=CGRect(x:-1512,y:0,width:1512,height:900)
  for left in [true,false] {
    let side:CGFloat=left ? 1:-1
    let target=left ? area.minX+4:area.maxX-62
    let drag=RailSnap.dragX(target+side*20,in:area)
    check(abs(drag-target)<20 && abs(drag-target)>10,"slight attraction close to edge")
    check(RailSnap.dragX(target+side*150,in:area)==target+side*150,"free outside capture zone")
    for gap:CGFloat in [-4,1,8,30,120,670] {
      let from=target+side*gap
      for v:CGFloat in [-5000,0,3500] {
        let m=RailSnap(from:from,to:target,left:left,velocity:v,start:0)
        check(m.x(at:0)==from && m.x(at:m.duration)==target,"no jump on release or landing")
        check(m.duration<0.5,"bounded settling time")
        if gap>0 {
          let half=(m.x(at:m.approach/2)-target)*side
          check(half<gap && half > -4,"visible approach")
        }
        let peak=(m.x(at:m.approach)-target)*side
        let rebound=(m.x(at:m.approach+m.release*0.6)-target)*side
        check(peak<0 && peak >= -4 && rebound>0 && rebound < -peak,"one damped rebound")
        for i in 0...120 {
          let x=m.x(at:Double(i)*m.duration/120)
          check(x>=area.minX && x+RailPosition.width<=area.maxX,"snap stays on display")
        }
      }
    }
  }
}

// Uses real NSScreen geometry and native windows with synthetic rows only.
// No source monitor, real preferences, global input events or session actions.
extension DisplayController {
  func verifyDisplayWindows(){
    let screens=NSScreen.screens
    func expect(_ condition:Bool,_ name:String) {
      if !condition {print("FAIL displays:",name);fflush(stdout);exit(3)}
    }
    guard let primary=screens.first else{expect(false,"no screen");return}
    func feed(_ state:Int)->Feed {
      let rows=[state,6,0,8].enumerated().map{i,s in
        Row(id:"display-test-\(i)",title:"显示器测试",dir:"",s:s,a:0,wait:1)
      }
      return Feed(visible:rows,dark:true,closed:true,replace:false,slow:false)
    }
    let menu=NSMenu()
    installMenu(in:menu)
    reconcile()
    receive(feed(6))
    expect(rails.count==1 && rails[primary.railID]?.rail.isVisible==true,"single primary")
    func choose(_ index:Int,fromCapsule:Bool=false){
      guard let sub=menu.items.first?.submenu else{expect(false,"display menu");return}
      expect(sub.items.filter{!$0.isSeparatorItem}.count==screens.count+1,"dynamic menu")
      let choices=fromCapsule ? (sub.copy() as! NSMenu):sub
      choices.performActionForItem(at:index)
    }
    func send(_ lab:Lab,_ kind:NSEvent.EventType,_ point:CGPoint){
      let location=lab.rail.convertPoint(fromScreen:point)
      let e=NSEvent.mouseEvent(with:kind,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
        windowNumber:lab.rail.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
      lab.rail.sendEvent(e)
    }
    func move(_ lab:Lab,_ end:CGPoint){
      let start=lab.rail.convertPoint(toScreen:lab.entry.convert(lab.studio.railFrame.center,to:nil))
      send(lab,.leftMouseDown,start)
      expect(lab.drag != nil,"native event reaches capsule")
      send(lab,.leftMouseDragged,end)
      expect(lab.drag?.center != nil,"drag begins")
      send(lab,.leftMouseUp,end)
      expect(lab.drag==nil && lab.active==nil,"drag does not click")
    }
    if screens.count>1 {
      let second=screens[1]
      reconcile(Array(screens.reversed()))
      expect(rails.count==1 && rails[screens.last!.railID] != nil,"follows new primary")
      reconcile()
      choose(1,fromCapsule:true)
      expect(rails.count==1 && rails[second.railID] != nil,"fixed screen")
      reconcile([primary])
      expect(rails[primary.railID] != nil && preferences.choice == .fixed(second.railID),"fallback retains target")
      reconcile()
      expect(rails[second.railID]?.rail.isVisible==true,"restore after reconnect")
      let lab=rails[second.railID]!
      move(lab,CGPoint(x:primary.frame.midX,y:primary.frame.midY))
      expect(rails[primary.railID]===lab && preferences.choice == .primary,"drag between displays")
      if !lab.entry.reduced {expect(lab.snap != nil,"cross-display snap")}
    }
    choose(screens.count+1)
    expect(rails.count==screens.count && preferences.choice == .all,"one rail per display")
    for (i,s) in screens.enumerated(){
      let lab=rails[s.railID]!,a=s.visibleFrame
      if !lab.entry.reduced {
        let side:CGFloat=i%2==0 ? 1:-1
        let drop=CGPoint(x:a.midX-side*75,y:a.midY)
        move(lab,drop)
        guard let snap=lab.snap else{expect(false,"animated drop");return}
        let startX=lab.rail.frame.minX
        expect(abs(startX-snap.target)>50 && startX==snap.x(at:snap.start),"release stays at cursor")
        var samples=Set<CGFloat>()
        let deadline=Date().addingTimeInterval(1.2)
        while lab.snap != nil && Date()<deadline {
          RunLoop.current.run(until:Date().addingTimeInterval(0.006))
          samples.insert(lab.rail.frame.minX)
          expect(a.contains(lab.rail.frame) && lab.active==nil,"moving rail stays on screen without opening")
        }
        expect(lab.snapClock==nil && lab.rail.frame.minX==snap.target,"display link stops after docking")
        expect(samples.count>4 && samples.contains(where:{($0-snap.target)*side<0}),"intermediate frames and compression")
        print("PASS snap screen \(i+1), distinct positions \(samples.count), travel \(Int(abs(startX-snap.target))) pt")
        move(lab,drop)
        let caught=lab.rail.frame
        send(lab,.leftMouseDown,CGPoint(x:caught.midX,y:caught.midY))
        expect(lab.snapClock==nil && lab.rail.frame==caught,"interrupt at visible position")
        let shifted=CGPoint(x:caught.midX+30,y:caught.midY)
        send(lab,.leftMouseDragged,shifted)
        expect(lab.rail.frame.minX==caught.minX+30,"re-grab follows pointer")
        send(lab,.leftMouseUp,shifted)
        lab.finishSnap()
      }
      for left in [true,false,i%2==0] {
        let point=CGPoint(x:left ? a.minX+1:a.maxX-1,y:left ? a.maxY-1:a.minY+1)
        move(lab,point)
        lab.finishSnap()
        expect(lab.position.left==left && a.contains(lab.rail.frame),"snaps within display")
        expect(left ? lab.rail.frame.maxY==a.maxY-8:lab.rail.frame.minY==a.minY+8,"top and bottom margins")
        expect(!lab.entry.beacon.haloVisible && lab.fan?.panel.isVisible==true &&
          a.contains(lab.fan!.panel.frame),"folded attention cards stay on screen without halo")
        let click=lab.rail.convertPoint(toScreen:lab.entry.convert(lab.studio.railFrame.center,to:nil))
        send(lab,.leftMouseDown,click)
        send(lab,.leftMouseUp,click)
        expect(lab.pinned && lab.active == .current,"click still pins")
        for lane in Lane.allCases where lane != .marked {
          lab.show(lane,pin:true)
          expect(lab.panel.isVisible && a.contains(lab.panel.frame),"expanded window inside screen")
          expect(left ? lab.panel.frame.midX>lab.rail.frame.midX:lab.panel.frame.midX<lab.rail.frame.midX,"opens inward")
          expect(rails.values.filter{$0.active != nil}.count==1,"independent hover state")
        }
        let p=CGPoint(x:lab.rail.frame.midX,y:lab.rail.frame.midY)
        send(lab,.leftMouseDown,p)
        send(lab,.leftMouseDragged,CGPoint(x:a.midX,y:a.midY))
        expect(abs(lab.rail.frame.midX-a.midX)<=1 && !lab.panel.isVisible,"free drag collapses cards")
        send(lab,.leftMouseUp,point)
        if lab.snap != nil {expect(!lab.panel.isVisible,"wait for docking before opening")}
        lab.finishSnap()
        expect(lab.pinned && lab.active == .recent && lab.panel.isVisible,"restore pinned deck after drop")
        lab.show(nil)
      }
    }
    let old=preferences
    select(.primary)
    select(.all)
    expect(preferences==old && rails.values.allSatisfy{$0.position==old.positions[$0.screen.railID]},"per-screen placement")
    receive(feed(4))
    for lab in rails.values {
      expect(lab.studio.pending.count==1,"shared update")
      if lab.entry.reduced {continue}
      let area=lab.screen.visibleFrame,frame=lab.edge.panel.frame
      expect(area.contains(frame) && (lab.position.left ? frame.minX==area.minX:frame.maxX==area.maxX),"edge origin")
      guard let from=lab.edge.departure,let to=lab.edge.destination else{expect(false,"transfer");return}
      expect(lab.position.left ? from.x<to.x:from.x>to.x,"departure faces screen edge")
      expect(frame.contains(to),"arrival inside overlay")
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+1.0) { [self] in
      for lab in rails.values where !lab.entry.reduced {
        let spot=lab.studio.spot("display-test-0")
        let target=lab.rail.convertPoint(toScreen:lab.entry.convert(spot,to:nil))
        expect(lab.edge.destination==target,"final bar position after resize")
      }
      receive(feed(6))
      for lab in rails.values where !lab.entry.reduced {
        lab.entry.settle()
        let rim=lab.studio.rail.rim(onLeft:lab.position.left)
        let target=lab.rail.convertPoint(toScreen:lab.entry.convert(rim,to:nil))
        expect(lab.edge.destination==target,"incoming light meets ring on docked side")
      }
      reconcile([])
      expect(rails.isEmpty,"remove all windows")
      print("PASS native display menu, drag, pin, bounds, independent panels, fallback and edge transfer, screens=\(screens.count)")
      fflush(stdout);exit(0)
    }
  }
}
