import AppKit
import QuartzCore

struct SignalMix:Equatable {
  let total:Int, red:Int
  let soft:Bool
  init(_ rows:[Row]) {
    total=rows.count
    red=rows.filter{$0.s==3}.count
    soft = !rows.isEmpty && rows.allSatisfy { $0.live?.asyncQuestion != nil }
  }
  var mixed:Bool {red>0 && red<total}
  func target(_ failed:Bool)->CGPoint {
    CGPoint(x:mixed ? (failed ? 37:21):29,y:Entry.signalY)
  }
}

final class Beacon {
  static let pulseStart=CACurrentMediaTime()
  var amberDuration:Double {strength == 2 ? 0.83:1.05}
  let root=CALayer()
  var strength=1
  private let spill=FloatingPanel(CGSize(width:100,height:132))
  private let glow=CAGradientLayer(),wash=CALayer(),core=CAGradientLayer()
  private var profile = -1
  var haloVisible:Bool {spill.isVisible && spill.ignoresMouseEvents}
  func hide(){spill.orderOut(nil)}
  func position(rail:NSWindow,screen:NSRect,cap:CGFloat,topInset:CGFloat=0) {
    guard cap>0,strength>0 else {
      if spill.isVisible {spill.orderOut(nil)}
      return
    }
    let center=CGPoint(x:rail.frame.midX,y:rail.frame.maxY-22-topInset)
    let box=CGRect(x:clamp(center.x-50,screen.minX,screen.maxX-100),y:center.y-66,width:100,height:132).intersection(screen)
    guard !box.isNull else {spill.orderOut(nil);return}
    if spill.frame != box {spill.setFrame(box,display:false)}
    CATransaction.begin();CATransaction.setDisableActions(true)
    wash.position=CGPoint(x:center.x-box.minX,y:center.y-box.minY)
    wash.opacity=Float(cap/Entry.rise)
    CATransaction.commit()
    if !spill.isVisible {
      spill.level=NSWindow.Level(rawValue:rail.level.rawValue-2)
      spill.orderFrontRegardless()
    }
  }
  private let flame=CAGradientLayer(), light=CAGradientLayer(), spark=CAGradientLayer()
  private(set) var breathing=false
  init(){
    // The glow can spread beyond the capsule without taking mouse events.
    spill.ignoresMouseEvents=true;spill.acceptsMouseMovedEvents=false;spill.hasShadow=false
    let view=NSView(frame:CGRect(origin:.zero,size:spill.frame.size))
    view.wantsLayer=true;spill.contentView=view
    wash.bounds=CGRect(x:0,y:0,width:112,height:108)
    view.layer?.addSublayer(wash)
    glow.frame=wash.bounds
    glow.startPoint=CGPoint(x:0.32,y:0.5);glow.endPoint=CGPoint(x:0.68,y:0.5)
    glow.locations=[0,0.23,0.77,1]
    let falloff=CAGradientLayer()
    falloff.frame=glow.bounds;falloff.type = .radial
    falloff.startPoint=CGPoint(x:0.5,y:0.5);falloff.endPoint=CGPoint(x:1,y:1)
    falloff.locations=[0,0.32,0.44,0.66,1]
    falloff.colors=[1,0.98,0.72,0.26,0].map{NSColor.white.withAlphaComponent($0).cgColor}
    glow.mask=falloff;wash.addSublayer(glow)
    let box=CGRect(x:0,y:0,width:38,height:38)
    root.bounds=box;root.opacity=0
    root.cornerRadius=KajoCorners.radius(box);root.masksToBounds=true
    root.maskedCorners=[.layerMinXMinYCorner,.layerMaxXMinYCorner]
    let mask=CAGradientLayer()
    mask.frame=box;mask.locations=[0,0.28,0.55,0.82,1]
    mask.colors=[1,1,0.80,0.26,0].map{NSColor.white.withAlphaComponent($0).cgColor}
    root.mask=mask
    flame.frame=box;flame.startPoint=CGPoint(x:0,y:0.2);flame.endPoint=CGPoint(x:1,y:0.56)
    flame.locations=[0,0.34,0.69,1]
    root.addSublayer(flame)
    core.frame=box
    core.locations=[0,0.09,0.34,0.76,1]
    core.colors=[1,0.66,0.25,0,0].map{NSColor(srgbRed:1,green:0.96,blue:0.74,alpha:$0).cgColor}
    root.addSublayer(core)
    for g in [light,spark] {
      g.type = .radial;g.startPoint=CGPoint(x:0.5,y:0.5);g.endPoint=CGPoint(x:1,y:1)
      g.colors=[NSColor.white.cgColor,NSColor.white.withAlphaComponent(0).cgColor]
      root.addSublayer(g)
    }
    light.frame=CGRect(x:0,y:-11,width:38,height:28);light.opacity=0.56
    spark.bounds=CGRect(x:0,y:0,width:26,height:26);spark.opacity=0
  }
  func layout(_ stem:CGRect,cap:CGFloat){
    CATransaction.begin();CATransaction.setDisableActions(true)
    root.position=CGPoint(x:stem.midX,y:stem.minY+20)
    root.opacity=Float(cap/Entry.rise)
    CATransaction.commit()
  }
  func refresh(_ mix:SignalMix,ink:Ink,reduce:Bool,scale:CGFloat) {
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer{CATransaction.commit()}
    breathing=mix.total>0 && !mix.soft && !reduce
    let boosted=strength>0, high=strength==2
    if mix.total>0 {
      let gold=mix.soft ? rgb(0xFFC65B):boosted ? rgb(0xFFD326):rgb(0xFFB82E)
      let red=boosted ? rgb(0xFF253E):rgb(0xFF4054)
      let a=mix.red==mix.total ? red:gold,b=mix.red>0 ? red:gold
      flame.colors=[a,a,b,b].map{$0.cgColor}
      let left=mix.red==mix.total ? rgb(0xFF1032):rgb(0xFFAF00)
      let right=mix.red>0 ? rgb(0xFF1032):rgb(0xFFAF00)
      glow.colors=[left,left,right,right].map{$0.cgColor}
    }
    let next=strength*10+(mix.red>0 ? 1:0)+(breathing ? 2:0)+(mix.soft ? 4:0)
    if profile==next {return}
    profile=next
    for layer in [glow,core,flame,light] {layer.removeAllAnimations()}
    // Let the warm light meet the glass rim without a dark outline between them.
    root.transform=boosted && !mix.soft ? CATransform3DMakeScale(1.06,1.05,1):CATransform3DIdentity
    core.opacity=mix.soft ? 0.22:boosted ? 0.68:0
    glow.opacity=mix.soft ? (high ? 0.30:0.20):high ? 0.94:0.68
    flame.opacity=mix.soft ? 0.83:1
    light.opacity=mix.soft ? 0.26:0.56
    light.frame=boosted ? CGRect(x:-4,y:-9,width:46,height:34):CGRect(x:0,y:-11,width:38,height:28)
    if !breathing {cancel();return}
    let duration:Double=boosted ? (mix.red>0 ? (high ? 0.63:0.80):amberDuration):(mix.red>0 ? 1.05:1.4)
    func pulse(_ layer:CALayer,_ key:String,_ a:CGFloat,_ b:CGFloat) {
      if layer.animation(forKey:key)?.duration==duration {return}
      let anim=CABasicAnimation(keyPath:key)
      anim.fromValue=a;anim.toValue=b;anim.autoreverses=true;anim.duration=duration
      if mix.red==0 {anim.beginTime=layer.convertTime(Self.pulseStart,from:nil)}
      anim.repeatCount = .infinity;anim.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
      layer.add(anim,forKey:key)
    }
    if boosted {
      pulse(glow,"opacity",high ? 0.20:0.11,high ? 1:0.85)
      pulse(glow,"transform.scale",0.62,high ? 1.16:0.96)
      pulse(core,"opacity",0.08,high ? 1:0.86)
    }
    pulse(flame,"opacity",boosted ? 0.52:0.64,1)
    pulse(light,"position.x",13,25)
    pulse(light,"opacity",boosted ? 0.10:0.25,boosted ? 0.94:0.76)
    pulse(flame,"startPoint.x",-0.15,0.13)
  }
  func cancel(){spark.removeAllAnimations();wash.removeAllAnimations();glow.removeAnimation(forKey:"impact")}
  func flash(at point:CGPoint,time:Double){
    CATransaction.begin();CATransaction.setDisableActions(true)
    spark.position=CGPoint(x:point.x-10,y:14)
    let pop=CAKeyframeAnimation(keyPath:"opacity")
    pop.values=[0,1,0];pop.keyTimes=[0,0.16,1];pop.duration=0.55
    pop.beginTime=spark.convertTime(time-0.07,from:nil)
    spark.add(pop,forKey:"land")
    if strength>0 {
      let burst=CAKeyframeAnimation(keyPath:"transform.scale")
      burst.values=[1, strength==2 ? 1.22:1.15,1];burst.keyTimes=[0,0.27,1]
      burst.duration=0.66;burst.beginTime=wash.convertTime(time-0.07,from:nil)
      wash.add(burst,forKey:"land")
      let flare=CAKeyframeAnimation(keyPath:"opacity")
      flare.values=[0,1,0.96,0];flare.keyTimes=[0,0.10,0.38,1]
      flare.duration=0.84;flare.beginTime=glow.convertTime(time-0.06,from:nil)
      flare.isAdditive=true;glow.add(flare,forKey:"impact")
    }
    CATransaction.commit()
  }
}

struct Arrival {
  let row:Row
  let addsDot:Bool
  private static func priority(_ row:Row) -> Int {
    if row.live?.asyncQuestion != nil {return 0}
    switch row.s {
    case 3: return 6
    case 0: return 5
    case 2: return 4
    case 1: return 3
    case 4: return 2
    default: return 1
    }
  }
  static func changed(from old:[Row],to new:[Row],preferences:SessionPreferences = SessionPreferences())->Arrival? {
    let existing=Dictionary(uniqueKeysWithValues:old.map{($0.id,Fold.Request($0))})
    var selected:Arrival?
    for r in new where r.s<7 && r.suppressArrival != true && preferences.allowsReminder(for:r) {
      let prev=existing[r.id]
      let stateChanged = prev?.status != r.s
      let newRequest = (r.urgent || r.s == 4) && r.live?.turnID != nil && prev != Fold.Request(r)
      guard stateChanged || newRequest else { continue }
      if let prev, DotGrid.Band(r.s) == .running {
        if DotGrid.Band(prev.status) == .running {continue}
        // Answering a non-blocking question does not start another task.
        if prev.questionID != nil && prev.turnID == r.live?.turnID {continue}
        if r.live?.provider == .codex, prev.turnID != nil, prev.turnID == r.live?.turnID,
           prev.status == 0 || prev.status == 2 {continue}
      }
      let change=Arrival(row:r,addsDot:false)
      if let best=selected {
        if priority(r) > priority(best.row) { selected=change }
      } else {
        selected=change
      }
    }
    guard let event=selected,let band=DotGrid.Band(event.row.s) else{return selected}
    return Arrival(row:event.row,addsDot:DotGrid(new).count(band)>DotGrid(old).count(band))
  }
}

extension Lab {
  func cancelFlight() {
    flightID=nil
    edge.stop();entry.beacon.cancel();entry.hole=nil
    landing?.root.removeFromSuperlayer();landing=nil
    entry.waitingForLight=nil
  }
  func launch(_ event:Arrival,origin:CGPoint?) {
    // An asynchronous question may appear while other work continues.
    // Leave its steady signal alone, including on the first frame.
    guard event.row.live?.asyncQuestion == nil else{return}
    flightID=event.row.id
    let current = !event.row.urgent
    let radius:CGFloat=5.15
    let band=DotGrid.Band(event.row.s)
    let spot:CGPoint
    if current {
      guard let slot=entry.grid.slots[event.row.id] else{return}
      spot=entry.custom ? studio.spot(event.row.id):entry.grid.point(slot.band,slot.index)
    } else {spot=SignalMix(entry.groups[0]).target(event.row.s==3)}
    let blueBar=entry.custom && event.row.blue ? studio.blueSlot(event.row.id).map{(index:$0,size:studio.blueRect($0).size)}:nil
    var point=rail.convertPoint(toScreen:entry.convert(spot,to:nil))
    if entry.custom && !checking {
      // The capsule may grow up as well as down near the bottom of the display.
      // The incoming light must land in the final layout, not the first animation frame.
      let height=entry.windowHeight+studio.rail.height-entry.fieldHeight
      let finalBox=position.rail(in:screen.visibleFrame,height:height)
      point.y+=finalBox.maxY-rail.frame.maxY
    }
    let reduced=entry.reduced
    let gather=entry.custom && band == .running
    let epoch:Double
    if entry.custom,let motion=studio.motion,origin != nil {
      epoch=motion.start+RailMotion.release+EdgeLight.transfer
    } else {
      epoch=(gather ? studio.motion?.start:nil) ?? (CACurrentMediaTime()+(origin==nil ? 0:EdgeLight.transfer))
    }
    let boost=current ? (sessions.reminders == .strong ? 1:0):entry.beacon.strength
    let color=boost>0 && !current ? rgb(event.row.s==3 ? 0xFF3448:0xFFBB1A):entry.ink.tone(event.row.s)
    if checking {print("FLIGHT",epoch,event.row.id)}
    if !reduced {
      if current && !gather {entry.waitingForLight=event}
      edge.panel.level=rail.level
      edge.converge(in:screen.visibleFrame,onLeft:position.left,along:rail,to:point,radius:0,
                    color:color,important:!current,boost:boost,since:epoch,from:origin,mint:entry.ink.tone(6),bar:blueBar)
    }
    if gather {return}
    if !current {
      if !reduced {entry.beacon.flash(at:spot,time:epoch+EdgeLight.contact)}
      return
    }
    if blueBar != nil {
      // No circular ring or point flash on the bar rail. The persistent
      // marker takes over beneath the flash; a cancelled flight owns nothing.
      if let bar=edge.barLayer {
        after(max(0,epoch+EdgeLight.barContact-CACurrentMediaTime())){[weak self,weak bar] in
          guard let self,let bar,self.edge.barLayer === bar else{return}
          self.entry.waitingForLight=nil
          if checking {print("LAND BAR",CACurrentMediaTime(),event.row.id);fflush(stdout)}
        }
      } else {entry.waitingForLight=nil}
      return
    }
    let ring=LandingRing(on:entry.layer!,color:color,time:epoch,duration:2.22,moving:!reduced,reduced:reduced,primary:true)
    ring.place(at:spot,radius:radius,onLeft:position.left,scale:rail.backingScaleFactor)
    landing=ring
    if origin != nil {
      after(EdgeLight.transfer){[weak self,weak ring] in
        guard let self,let ring,self.landing === ring else{return}
        self.entry.hole=nil
      }
    }
    if current && !reduced {
      let core=CALayer()
      core.frame=CGRect(x:radius-3.1,y:radius-3.1,width:6.2,height:6.2)
      core.cornerRadius=3.1;core.backgroundColor=NSColor.white.cgColor
      core.shadowColor=color.cgColor;core.shadowOpacity=1;core.shadowRadius=4;core.shadowOffset = .zero
      core.opacity=0
      ring.root.addSublayer(core)
      let flash=CAKeyframeAnimation(keyPath:"opacity")
      flash.values=[0,1,0.88,0];flash.keyTimes=[0,0.13,0.32,1]
      flash.duration=0.42;flash.beginTime=core.convertTime(epoch+EdgeLight.contact-0.045,from:nil)
      core.add(flash,forKey:"spark")
      // Use the same animation clock for the new fill and the converging tips.
      let fill=CALayer()
      let r=band == .unread ? entry.grid.blueRadius:4.3
      fill.frame=CGRect(x:radius-r,y:radius-r,width:2*r,height:2*r)
      fill.cornerRadius=r;fill.backgroundColor=color.withAlphaComponent(band == .running ? 0:1).cgColor
      ring.root.insertSublayer(fill,below:core)
      let reveal=CABasicAnimation(keyPath:"opacity")
      reveal.fromValue=0;reveal.toValue=1;reveal.duration=0.04
      reveal.beginTime=fill.convertTime(epoch+EdgeLight.contact-0.02,from:nil)
      reveal.fillMode = .backwards
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self,weak ring] in
        guard let self,let ring,self.landing === ring else{return}
        self.entry.waitingForLight=nil
        if checking {print("LAND",CACurrentMediaTime(),event.row.id)}
      }
      fill.add(reveal,forKey:"arrived")
      CATransaction.commit()
    }
    after(reduced ? 0.75:2.26+(origin==nil ? 0:EdgeLight.transfer)){[weak self,weak ring] in
      guard let self,let ring,self.landing === ring else{return}
      ring.root.removeFromSuperlayer();self.landing=nil
    }
  }
}
