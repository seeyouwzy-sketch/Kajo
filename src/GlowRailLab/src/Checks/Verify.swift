import AppKit
import WebKit
extension Lab {
  func mark(_ name:String) {
    check(rail.isVisible && backdrop?.isVisible==true,"screen")
    if active != nil {check(panel.isVisible,"open")}
    print("HEIGHT",rail.frame.height,"TIME",CACurrentMediaTime())
    print("SHOT",name,entry.groups.map{$0.count},active?.name ?? "folded",testing ? deck.state.x:flow.state.x)
    fflush(stdout)
  }
  func runChecks(){
    if positionCheck {
      show(.current)
      let v=flow
      for i in AgentMark.names.indices {
        for dark in [false,true] {self.check(AgentMark.icon(i,dark:dark).isValid,"brand")}
      }
      let centerID=v.rows[12].id
      func verify(_ name:String,_ band:DotGrid.Band,_ rank:Int){
        self.check(self.entry.focus==DotFocus(.init(band,rank)),"focus "+name)
        let index=Int(v.state.x.rounded())+2
        self.check(self.entry.grid.slots[v.rows[index].id] == .init(band,rank),"identity "+name)
        let visible=v.rows[(index-2)...(index+2)]
        self.check(v.signals.ids==Set(visible.map(\.id)),"five session signals")
        for row in visible {
          self.check(v.signals.isRunning(row.id)==(DotGrid.Band(row.s) == .running),"signal identity")
        }
        self.mark(name)
      }
      after(0.55){verify("blue",.unread,2)}
      after(1.32){v.wheelInput(3,precise:true,restart:true)}
      after(2.02){verify("lastBlue",.unread,5)}
      after(2.70){
        v.perform("scrub",3.5)
        if !v.reduced {
          self.check(abs(self.entry.focus.weight(.unread,5)-0.5)<0.001 && abs(self.entry.focus.weight(.running,0)-0.5)<0.001,"crossfade")
        }
      }
      after(2.84){self.mark("fraction")}
      after(3.28){v.perform("park",4)}
      after(3.60){verify("firstGreen",.running,0)}
      after(4.39){v.wheelInput(6,precise:true,restart:true)}
      after(5.12){verify("green",.running,6)}
      after(5.81){self.show(nil);self.check(v.signals.ids.isEmpty,"no hidden animations");self.check(self.entry.focus==DotFocus(),"hide")}
      after(6.15){self.toggle(.current)}
      after(6.61){verify("resume",.running,6)}
      after(7.28){
        self.web.callAsyncJavaScript("document.getElementById('which').value=id; finishOne()",arguments:["id":centerID],in:nil,in:.page,completionHandler:nil)
      }
      after(9.74){
        self.check(v.rows[12].id==centerID,"same session")
        verify("completed",.unread,6)
      }
      after(10.5){v.perform("park",9);verify("preceding",.running,5)}
      after(11.17){v.perform("park",11);verify("following",.running,6)}
      after(11.96){self.show(.recent);self.check(self.entry.focus==DotFocus(),"recent unchanged")}
      after(12.23){self.show(.current);self.web.evaluateJavaScript("preset(18)")}
      after(13.07){v.perform("park",12);verify("compact",.running,0)}
      after(13.70){self.web.evaluateJavaScript("darkMode=false;draw()")}
      after(14.48){self.mark("light")}
      after(15.15){self.show(.recent)}
      after(15.64){self.mark("recent")}
      after(16.23){self.show(.current); self.web.evaluateJavaScript("darkMode=true;preset(24)")}
      after(17.10){
        self.check(self.entry.grid.blue==3 && self.entry.grid.green==20,"mixed preset")
        self.check(v.rows.prefix(5).map(\.a)==[0,1,2,3,4],"brand assignment")
        verify("mixed",.unread,2)
      }
      after(17.82){v.wheelInput(1,precise:true,restart:true)}
      after(18.66){verify("mixedRun",.running,0)}
      after(19.20){self.web.evaluateJavaScript("preset(18)")}
      after(19.85){self.show(.urgent);self.check(self.entry.focus==DotFocus(),"urgent unchanged")}
      after(20.15){
        print("PASS dot focus, lane isolation, slow crossing, resume, completion, interleaved order and dense grid")
        fflush(stdout);NSApp.terminate(nil)
      }
      return
    }
    if spacing {
      func verifyRows(_ b:Int,_ g:Int,_ name:String) {
        let grid=self.entry.grid
        self.check(grid.blue==b && grid.green==g && self.entry.fieldHeight==grid.fieldHeight,"settled rows")
        self.check(self.entry.waitingForLight==nil && self.entry.hole==nil,"settled transition")
        let distance=grid.end(.running)!.y-grid.end(.unread)!.y
        self.check(distance>=22.999,"gap")
        print("GAP",distance,"COMPACT",grid.compact)
        self.mark(name)
      }
      after(0.72){verifyRows(6,17,"reference")}
      after(1.55){self.web.evaluateJavaScript("finishOne()")}
      after(3.70){verifyRows(7,16,"completion")}
      after(4.45){self.web.evaluateJavaScript("preset(18)")}
      after(5.20){verifyRows(14,16,"capacity")}
      after(6.0){self.web.evaluateJavaScript("preset(19)")}
      after(6.78){verifyRows(8,22,"overflow")}
      after(7.65){self.web.evaluateJavaScript("preset(21)")}
      after(8.48){verifyRows(3,3,"small")}
      after(9.38){NSApp.terminate(nil)}
      return
    }
    if CommandLine.arguments.contains("--compare") {
      let original=rail.frame
      for (i,level) in [0,1,2].enumerated() {
        let start=Double(i)*3.5
        after(start+0.02) {
          self.web.evaluateJavaScript("var el=document.getElementById('intensity'); el.value='\(level)'; el.dispatchEvent(new Event('change'))")
        }
        after(start+0.45){
          self.check(self.entry.beacon.strength==level && self.rail.frame==original,"level and anchor")
          self.check(self.entry.beacon.haloVisible==(level>0),"outside glow")
          self.mark("level"+String(level))
        }
      }
      after(11.0){NSApp.terminate(nil)}
      return
    }
    if CommandLine.arguments.contains("--heights"){
      for (i,n) in [18,15,17,16,13,15].enumerated(){
        let t=0.36+1.18*Double(i)
        after(t){self.web.evaluateJavaScript("preset(\(n))")}
        after(t+0.88){
          self.mark("h"+String(n))
          print("CHECK",self.entry.grid.windowHeight,self.entry.fieldHeight,self.rail.frame)
          self.check(self.entry.grid.fieldHeight+64+self.entry.desiredCap==self.rail.frame.height,"window height")
        }
      }
      after(7.4){NSApp.terminate(nil)}
      return
    }
    if quarter {after(0.7){self.mark("quarter")};after(2.4){NSApp.terminate(nil)};return}
    if exercise {exerciseInput();return}
    if CommandLine.arguments.contains("--samples") {
      show(.current)
      for (k,x) in [0.0,0.25,0.50,0.75,1.0].enumerated(){
        after(0.55+Double(k)*1.08){self.flow.perform("scrub",x)}
        after(0.90+Double(k)*1.08){self.mark("p"+String(k))}
      }
      after(6.02){NSApp.terminate(nil)}
      return
    }
    if record || CommandLine.arguments.contains("--beams") {
      after(0.75){self.mark("record")}
      let top=rail.frame.maxY,ids=entry.groups[1].map(\.id)
      let recent=history.count
      func resolveFirst(){
        let v=self.flow,point=CGPoint(x:380,y:AttentionLayout.firstCenter)
        v.track(point)
        for t in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
          let e=NSEvent.mouseEvent(with:t,location:v.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:self.panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
          if t == .leftMouseDown {v.mouseDown(with:e)} else {v.mouseUp(with:e)}
        }
      }
      self.check(self.rail.frame.height==149,"start height")
      func screenPoint(_ p:CGPoint)->CGPoint {
        self.rail.convertPoint(toScreen:self.entry.convert(p,to:nil))
      }
      let blue=screenPoint(entry.marker(.unread,0)),green=screenPoint(entry.marker(.running,0))
      let clock=screenPoint(CGPoint(x:29,y:entry.divider+21))
      self.check(entry.marker(.unread,0).y-entry.stem.minY==52,"warm spacing")
      self.check(entry.hit(CGPoint(x:29,y:54)) == .urgent && entry.hit(CGPoint(x:29,y:60)) == .current,"separate hover regions")
      after(1.85){self.hover(.urgent)}
      after(2.35){
        self.check(self.active == .urgent && self.flow.rows.count==2,"two urgent")
        self.mark("mixed")
        self.hover(nil)
      }
      after(2.52){self.hoverWork?.cancel();self.flow.track(CGPoint(x:380,y:AttentionLayout.firstCenter))}
      after(3.40){resolveFirst()}
      after(4.05){
        self.check(self.active == .urgent && self.flow.rows.count==1 && self.flow.rows[0].s==3,"red only")
        self.mark("red")
      }
      after(4.98){resolveFirst()}
      after(5.73){
        self.check(self.active==nil && self.rail.frame.height==119 && self.rail.frame.maxY==top-30 && !self.panel.isVisible,"collapse")
        self.check(self.entry.hit(CGPoint(x:29,y:Entry.signalY))==nil && self.entry.groups[1].map(\.id)==ids && self.history.count==recent,"no ghost or read")
        self.check(self.entry.marker(.unread,0).y-self.entry.stem.minY==22,"quiet spacing")
        self.check(self.entry.hit(CGPoint(x:29,y:58)) == .current,"resting glass hover")
        self.check(screenPoint(self.entry.marker(.unread,0))==blue && screenPoint(self.entry.marker(.running,0))==green && screenPoint(CGPoint(x:29,y:self.entry.divider+21))==clock,"stationary grid and clock")
        self.check(!self.entry.beacon.haloVisible,"no residual halo");self.mark("quiet")
      }
      after(6.15){self.hover(.current)}
      after(6.72){self.mark("current");self.check(self.active == .current,"current")}
      after(7.35){self.hover(.recent)}
      after(8.36){self.mark("recent");self.check(self.active == .recent,"recent")}
      after(8.68){self.hover(nil)}
      after(9.43){self.web.evaluateJavaScript("arrival(0)")}
      after(10.18){
        if !self.entry.reduced {self.check(self.edge.destination==screenPoint(CGPoint(x:29,y:41)),"gold landing")}
      }
      after(12.24){
        if !self.entry.reduced {self.check(self.edge.destination==screenPoint(CGPoint(x:37,y:41)),"red landing")}
        self.check(screenPoint(self.entry.marker(.unread,0))==blue,"stationary on return")
      }
      after(11.14){self.mark("gold");self.check(self.rail.frame.maxY==top && self.active==nil,"restored cap")}
      after(11.52){self.web.evaluateJavaScript("arrival(3)")}
      after(13.40){self.mark("both");self.hover(.urgent)}
      after(14.11){
        self.check(self.active == .urgent && SignalMix(self.flow.rows).mixed,"mixed again")
        self.mark("reopen")
      }
      after(16.38){NSApp.terminate(nil)}
      return
    }
    after(0.8){self.mark("entry")}
    after(1.65){self.hover(.urgent)}
    after(2.32){self.check(self.active == .urgent,"urgent hover");self.mark("urgent")}
    after(3.3){self.hover(.current)}
    after(3.96){self.check(self.active == .current,"current hover");self.mark("current")}
    after(4.85){self.hover(.recent)}
    after(5.53){self.check(self.active == .recent,"recent hover");self.mark("recent")}
    after(6.4){self.show(.current);self.web.evaluateJavaScript("darkMode=false;draw()")}
    after(7.06){self.mark("light")}
    after(7.95){self.show(.urgent);self.web.evaluateJavaScript("preset(5)")}
    after(8.56){self.mark("many")}
    after(9.44){self.show(nil);self.web.evaluateJavaScript("preset(10)")}
    after(10.14){self.check(self.entry.groups[0].isEmpty,"quiet");self.check(!self.entry.beacon.haloVisible,"no residual halo");self.mark("quiet")}
    var old:NSImage?
    after(10.95){
      let wall=self.backdrop!.contentView as! NSImageView
      old=wall.image;wall.image=nil
      self.backdrop!.backgroundColor=NSColor(white:0.97,alpha:1)
      self.show(.current)
    }
    after(11.6){self.mark("bright")}
    after(12.4){
      (self.backdrop!.contentView as! NSImageView).image=old
      self.web.evaluateJavaScript("darkMode=true;preset(13)")
    }
    after(13.21){self.flow.perform("park",10)}
    after(13.55){self.mark("long")}
    after(14.6){self.flow.perform("scrub",10.5)}
    after(15.06){self.mark("half")}
    after(15.96){self.show(nil);self.web.evaluateJavaScript("counts[0][0]++;manual();refresh()")}
    after(16.92){self.check(self.entry.hasNew,"urgent signal");self.show(.urgent)}
    after(17.52){self.mark("fresh")}
    after(18.54){NSApp.terminate(nil)}
  }
  func exerciseInput(){
    var sequence=[Row]()
    for i in 0..<46 {
      let status=i==45 ? 7:4+i%3
      sequence.append(Row(id:"id"+String(i),title:"",dir:"",s:status,a:0,wait:0))
    }
    let mapped=DotGrid(sequence)
    for band in DotGrid.Band.allCases {
      let same=sequence.filter{DotGrid.Band($0.s)==band}
      for (rank,row) in same.enumerated(){
        check(mapped.slots[row.id] == .init(band,rank*mapped.count(band)/same.count),"compressed mapping")
      }
    }
    check(mapped.slots["id45"]==nil,"unknown unmarked")
    let mix=SignalMix(entry.groups[0])
    check(mix.total==5 && mix.red==1 && mix.mixed && mix.target(true).x>mix.target(false).x,"dual tone")
    check(SignalMix([]).total==0 && entry.beacon.breathing == !entry.reduced,"zero and breath")
    let large=SignalMix(Array(repeating:entry.groups[0][0],count:29)+[entry.groups[0].last!])
    check(large.mixed && large.target(true)==mix.target(true),"stable red")
    let beacon=Beacon()
    beacon.refresh(mix,ink:entry.ink,reduce:true,scale:2)
    check(!beacon.breathing,"reduced motion")
    let all=data.visible
    check(Arrival.changed(from:all,to:all)==nil && Arrival.changed(from:[],to:all)?.row.s==3,"priority")
    check(Arrival.changed(from:[],to:[all.first!])?.row.s==0 && Arrival.changed(from:[],to:[entry.groups[1][0]])?.row.s==4,"colours")
    for blue in 0...99 {
      for green in 0...198 {
        let grid=DotGrid(unread:blue,running:green)
        check((144...242).contains(grid.windowHeight),"height limit")
        check(grid.green+grid.blue==min(30,blue+green),"capacity")
        check((blue==0)==(grid.blue==0) && (green==0)==(grid.green==0),"minority")
        if !grid.compressed {check(blue==grid.blue && green==grid.green,"counts")}
        if let top=grid.end(.unread),let bottom=grid.end(.running) {
          check(bottom.y-top.y>=22.999,"visible separation")
          for scale:CGFloat in [1,2] {
            let center=(bottom.y*scale).rounded()/scale
            let clearance=center-top.y-grid.blueRadius-(grid.compact ? 3.125:4.275)
            check(clearance>=14.45,"pixel-aligned clearance")
          }
        }
        for band in DotGrid.Band.allCases {
          var last:CGPoint?
          for i in 0..<grid.count(band) {
            let point=grid.point(band,i)
            check(Entry.gridBounds.contains(point) && point.y<=grid.divider-16 && point.y>=78,"inside")
            if let last,i%3==0 {
              check((band == .unread ? point.y-last.y:last.y-point.y)>8,"growth direction")
            }
            last=point
          }
          check(last==grid.end(band),"landing slot")
        }
      }
    }
    let shadow=Row(id:"hidden",title:"",dir:"",s:7,a:0,wait:0)
    check(DotGrid([shadow]).unknown==1 && DotGrid([shadow]).green==0,"unknown")
    print("PASS 19900 blue/green combinations, margins, empty, minority, overflow")
    for n in 0..<1000 {
      let x=CGFloat(n)/1000
      let poses=(0..<6).map{Rack.pose(CGFloat($0)-x)}
      for j in 1..<6 {
        check(poses[j].y-poses[j-1].y>60,"space for two lines")
      }
      for j in 1..<5 {
        let v=(poses[j].y-Rack.pose(CGFloat(j)-x-0.001).y)*1000
        check(v>65 && v<100,"continuous velocity")
      }
    }
    print("PASS dual tone, reduced motion, new events, 1000 fractional steps")
    check(entry.groups.map{$0.count}==[5,15,7],"groups")
    check(entry.groups[0].allSatisfy{$0.urgent} && entry.groups[1].allSatisfy{!$0.urgent},"split")
    check(entry.hit(CGPoint(x:29,y:Entry.signalY)) == .urgent && entry.hit(CGPoint(x:29,y:122)) == .current && entry.hit(CGPoint(x:29,y:entry.divider+21)) == .recent,"three hit surfaces")
    check(["clock.arrow.circlepath","chevron.right"].allSatisfy{NSImage(systemSymbolName:$0,accessibilityDescription:nil) != nil},"symbols")
    print("PASS group counts, split, symbols, hit regions")
    hover(.urgent)
    after(0.45){
      self.check(self.active == .urgent && self.flow.nearest(at:CGPoint(x:118,y:AttentionLayout.firstCenter))==0,"urgent hits")
      self.hover(.current)
    }
    after(0.92){
      let v=self.flow
      self.check(self.active == .current && self.history.count==7,"hover has no side effects")
      for j in 0...10 {
        v.perform("park",CGFloat(j))
        self.check(self.entry.focus==DotFocus(self.entry.grid.slots[v.rows[j+2].id]),"focus follows row")
        for k in 0..<5 {
          self.check(v.nearest(at:CGPoint(x:236,y:Rack.card(k).midY))==j+k,"item hit")
        }
      }
      v.perform("park",0)
      v.wheelInput(0.41,precise:true,restart:true,tracking:true)
    }
    after(1.23){
      self.check(self.flow.state.goal==0.41,"no snap on a slow gesture")
      self.flow.perform("park",10)
      self.hover(nil)
    }
    after(1.80) {
      self.check(!self.panel.isVisible && self.active==nil,"leave closes")
      self.toggle(.current)
      self.check(self.pinned && self.flow.state.x==10,"resume")
      self.hover(nil)
    }
    after(2.25){
      self.check(self.active == .current,"pin")
      let v=self.flow, row=v.rows[12]
      func click(_ t:NSEvent.EventType)->NSEvent {
        NSEvent.mouseEvent(with:t,location:v.convert(CGPoint(x:236,y:250),to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:self.panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
      }
      for _ in 0..<2 {v.mouseDown(with:click(.leftMouseDown));v.mouseUp(with:click(.leftMouseUp))}
      self.check(self.history.count==8 && self.history.first?.id==row.id,"recent update dedup")
      self.show(.recent)
      self.check(self.flow.rows[0].id==row.id,"recent order")
      self.show(.urgent)
      self.show(.current)
      self.check(v.state.x==10 && v.rows[12].id==row.id,"13th preserved across lanes")
      print("PASS click, pin, delayed collapse, 55 hit targets, history dedup, 13th restored")
      v.perform("park",0)
      v.wheelInput(0.9,precise:true,restart:true)
    }
    after(3.45){
      self.check(self.flow.state.x==1 && !self.flow.watching,"wheel settle")
      self.show(nil)
      self.web.evaluateJavaScript("counts[0][0]++;manual();refresh()")
    }
    after(4.12){
      self.check(self.entry.hasNew && self.active==nil,"closed new")
      if !self.entry.reduced {self.check(self.edge.destination != nil,"edge reached")}
      self.show(.urgent)
      self.check(self.flow.highlight != nil,"urgent highlight")
      self.show(.current);self.check(self.flow.state.x==1,"restored current")
      self.web.evaluateJavaScript("preset(15)")
    }
    after(4.95){
      self.check(self.flow.rows.isEmpty,"empty")
      self.show(nil);self.show(.urgent);self.check(self.active==nil,"empty urgent")
      self.web.evaluateJavaScript("preset(12)")
    }
    after(5.85){
      self.show(.urgent);self.check(self.flow.rows.count==1,"single urgent")
      print("PASS wheel settling, no auto-expand, new request, empty, single")
      fflush(stdout);NSApp.terminate(nil)
    }
  }
}
