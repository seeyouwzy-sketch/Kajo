import AppKit
import WebKit

private func verifyFirstReply(_ check:(Bool,String)->Void) {
    let now=Date()
    for provider in AgentProvider.allCases {
      func card(_ message:String="",prompt:String?="你好哦",phase:AgentPhase = .running,
                activity:AgentActivity?=nil)->PreviewLayout {
        let row=AgentSession(provider:provider,id:"preview",client:.desktop,title:"你好",cwd:"",
                             turnID:"2",phase:phase,message:message,read:.unknown,started:now,
                             updated:now,prompt:prompt,activity:activity).row(now:now)
        return PreviewLayout(row,liveMode:true)
      }
      let waiting=card(),reply=card("可以。",activity:.reading)
      check(waiting.questionText=="你好哦" && waiting.activity == .processing && waiting.lines.isEmpty &&
            reply.questionText==waiting.questionText && reply.activity==nil && reply.lines==["可以。"],
            "first reply replaces status only: "+provider.rawValue)
      check(card("你好哦").lines==["你好哦"] && card(" <think>private</think> ").activity == .processing,
            "actual echo is a reply, hidden text is not")
      check(card(prompt:nil).activity == .processing && card(prompt:"你好").question==nil &&
            card(activity:.command).activity == .command,"title, prompt and activity are independent")
      for phase in [AgentPhase.completed,.approval,.question,.failed,.unknown,.interrupted] {
        check(card(phase:phase,activity:.reading).activity==nil,"no stale running hint on "+phase.rawValue)
      }
    }
    verifyRunningReply(check)
}

private func verifyDeckReading(_ check:(Bool,String)->Void) {
    func row(_ id:String,_ title:String="old")->Row {
      Row(id:id,title:title,dir:"",s:5,a:0,wait:0)
    }
    let old=[row("a"),row("b"),row("c")]
    let latest=[row("c"),row("a","new"),row("d"),row("e")]
    let top=DeckPose.anchor(at:0,count:old.count)
    guard let held=DeckReading(previous:old,incoming:latest,focus:"a",center:top) else {
      check(false,"hovered session still present");return
    }
    check(held.rows.map(\.id)==["a","c","d","e"] && held.rows.first?.title=="new",
          "hover refresh keeps order and live text, drops departed rows and appends arrivals")
    check(held.index==0 && DeckPose.anchor(at:0,count:held.rows.count,reading:held)==top,
          "an activity reorder cannot move the top card")
    check(DeckReading(previous:old,incoming:latest,focus:"b",center:top)==nil,
          "a session leaving the group releases its position")
    let middle=DeckPose.anchor(at:1,count:old.count)
    let fewer=DeckReading(previous:old,incoming:[row("c"),row("b")],focus:"b",center:middle)
    check(fewer?.index==0 && DeckPose.anchor(at:0,count:2,reading:fewer)==middle &&
          DeckPose.anchor(at:1,count:2,reading:fewer)==DeckPose.anchor(at:1,count:2),
          "a preceding removal keeps the center until the reader scrolls away")
    let single=DeckReading(previous:old,incoming:[row("a")],focus:"a",center:top)
    check(DeckPose.anchor(at:0,count:1,reading:single)==top,"single remaining card stays under pointer")
}

func verifyDeckBounds(_ check: (Bool, String) -> Void) {
    if bundled {
      let panel=try? String(contentsOf:resources.appendingPathComponent("panel.html"),encoding:.utf8)
      check(panel?.contains("--kajo-radius:\(Int(KajoCorners.maximum))px")==true,"simulator uses the native radius")
    }
    for (width,height,expected):(CGFloat,CGFloat,CGFloat) in [
      (450,171,25),(300,76,25),(40,180,20),(40,40,20),(380,50,25),
      (145,38,19),(164,38,19),(60,30,15),(416,26,13),(20,12,6),(0,0,0)
    ] {
      check(KajoCorners.radius(boxAt(0,0,width,height))==expected,"glass radius follows the short side")
    }
    for d:CGFloat in [-1,-0.5,0,0.5,1,2] {
      let pose=DeckPose(d,anchor:260)
      check(KajoCorners.radius(pose.frame,scale:pose.scale)==25*pose.scale,"scaled card radius")
    }
    for dark in [false,true] {
      let ink=Ink(dark:dark)
      check(ink.project==rgb(dark ? 0xD8D8D8:0x555555) &&
            ink.projectHover==rgb(dark ? 0xFFFFFF:0x222222),"neutral project label and hover")
    }
    let cardBox=boxAt(11,170,450,171), bandBox=boxAt(34,360,145,38)
    func inside(_ x:CGFloat,_ y:CGFloat)->Bool {
      [cardBox,bandBox].contains { GlassPool.covers(CGPoint(x:x,y:y),in:$0,radius:KajoCorners.radius($0)) }
    }
    check(inside(235,250) && inside(90,379),"card and running capsule retain hover")
    check(!inside(275,435) && !inside(90,350) && !inside(275,379),"transparent deck and gaps release hover")
    check(!inside(12,171) && !inside(35,361),"transparent corners release hover")
    check(HoverExit.delay==0.38,"shared hover exit delay")
    verifyFirstReply(check)
    verifyDeckReading(check)
    let now = Date()
    for separator in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}"] {
      let message = "一\n二\n三\n四\n五\(separator)六\u{2028}七"
      let row = AgentSession(provider: .codex, id: "multiline", client: .desktop,
                             title: " \n标题  \(separator)后续内容", cwd: "", turnID: nil,
                             phase: .completed, message: message, read: .read, started: nil, updated: now).row(now: now)
      check(row.title == "标题", "card title uses the first visible line")
      check(PreviewLayout(row, liveMode: true).lines == ["一", "二", "三", "四", "五 六 七"],
            "preview keeps body lines and folds overflow into the last line")
    }
    let long = String(repeating: "检查布局", count: 12)
    func card(_ project:String?,_ prompt:String?) -> Row {
      var row=AgentSession(provider:.kimi,id:"preview",client:.cli,title:long,cwd:"/tmp",turnID:"one",
                   phase:.completed,message:"一\n二\n三\n四\n五",read:.unread,started:nil,updated:now,
                   prompt:prompt).row(now:now)
      if let project {
        row.project=ProjectBinding(path:"/sample/managed",name:project,agent:"Kimi Code",managers:[],kettuID:nil)
      }
      return row
    }
    let layout=PreviewLayout(card(long,"会挤吗？"+long),liveMode:true)
    check(layout.titleWidth == 220 && layout.projectWidth == 130 &&
          layout.projectX-PreviewLayout.titleX-layout.titleWidth == 20,"long title and folder have independent bounds")
    check(layout.questionText == "会挤吗？" && layout.lines == ["一","二","三","四 五"] &&
          PreviewLayout.questionX+layout.questionWidth <= layout.projectX-20,"short question and reply stay separate")
    check(layout.lineOpacity(3,height:171)==1 && layout.lineOpacity(3,height:119)==0 &&
          layout.lastOrigin==PreviewLayout.left && layout.lastOrigin+layout.lastWidth+14+layout.stampWidth==PreviewLayout.right,
          "fourth reply line uses only the free footer on the front card")
    let linkedRow=card(long,"测试项目入口")
    var link=PreviewLayout(linkedRow,liveMode:true,folderLink:long)
    let needle="验收项目"
    let focus=SearchFocus(term:needle,hit:nil,index:0,count:1,fragments:false)
    let matching=PreviewLayout(linkedRow,liveMode:true,folderLink:long+needle,focus:focus)
    check(link.visibleProject.hasSuffix("…") && matching.visibleProject.contains(needle) &&
          link.projectTextWidth==ceil((link.visibleProject as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium)]).width),
          "truncated and search-matched project names keep their measured underline")
    let hit=link.folderRect
    check(PreviewLayout.right==428 && hit?.maxX==434 && hit?.minY==16 &&
          hit?.height==30 && hit?.midY==PreviewLayout.agentIcon.midY,
          "project and footer use 22pt insets with 16pt project hit margins")
    link.folderHot=true
    check(link.folderRect==hit && link.visibleTitle==layout.visibleTitle &&
          layout.folderRect==nil,"hover preserves layout and labels without a link are inert")
    let plain=PreviewLayout(card(nil,long),liveMode:true)
    check(plain.titleWidth == 370 && plain.question == nil && plain.lines.count == 5,
          "empty folder restores title width and duplicate prompt restores body space")
    check(card("项目","一 二 三 四 五。").live?.prompt == nil && card("项目","<system>hidden").live?.prompt == nil,
          "no duplicate or system question")
    check(ProjectRoot("/work/other",name:"指定项目")?.name == "指定项目" &&
          ProjectRoot("/work/项目",name:nil) == nil && ProjectRoot("/work/项目",name:"  ") == nil &&
          ProjectRoot("/work/项目",name:UUID().uuidString) == nil,
          "registered project requires its own display name")
    check(CardContent.request("# Files mentioned by the user:\ncontext\n# My request:\n核对间距") == "核对间距" &&
          CardContent.firstRequest("你好！") == nil,"prompt wrappers and greeting do not become names")
    for i in 0...400 {
      let d=CGFloat(i)/100-2
      for drag:CGFloat in [0,55,104,294] {
        let pose=DeckPose(d,anchor:260,shift:drag)
        check(pose.frame.maxX<=466.01 && pose.frame.minX>=0,"no hard right crop")
      }
    }
}

extension Lab {
  func verifyPair(){
    if CommandLine.arguments.contains("--sections"){verifySections();return}
    if CommandLine.arguments.contains("--probe"){probe();return}
    if CommandLine.arguments.contains("--first-bar"){verifyFirstBar();return}
    if CommandLine.arguments.contains("--bars"){verifyBars();return}
    if CommandLine.arguments.contains("--glass"){verifyGlass();return}
    if CommandLine.arguments.contains("--clarity"){verifyClarity();return}
    let v=studio,h=archive
    verifyDeckBounds(check)
    for i in AgentMark.names.indices {
      for dark in [true,false] {
        let im=AgentMark.icon(i,dark:dark)
        let rep=NSBitmapImageRep(data:im.tiffRepresentation!)!
        check(im.isValid && rep.hasAlpha,"brand")
        for x in [1,rep.pixelsWide-2] {
          for y in [1,rep.pixelsHigh-2] {
            check(rep.colorAt(x:x,y:y)!.alphaComponent<0.03,"transparent "+AgentMark.names[i])
          }
        }
      }
    }
    let blue=v.pending.map(\.id),green=v.running.map(\.id)
    let firstSummary=v.pending[0].preview.0;let previous=history.map(\.id)
    check(blue.count==3 && green.count==20,"preset")
    check(h.ink.dark==v.ink.dark && h.neutral==v.neutral,"history follows active theme")
    check(v.pending[0].stamp=="1 min 前" && v.running[0].stamp=="运行中 · 11 分钟" && history[0].stamp=="2 min 前查看","time labels")
    for r in [v.pending[0],v.running[0],history[0]] {
      let layout=PreviewLayout(r)
      check(layout.lines.count==5,"five lines "+r.title)
      let width=(layout.lines[4] as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:PreviewLayout.bodySize)]).width
      check(width<=layout.lastWidth,"last line fits "+r.title)
    }
    func assertZone(_ g:Bool){
      self.check(v.shown && v.green==g && v.items.allSatisfy{$0.blue != g},"exclusive group")
      self.check(v.zones.contains{if case .row=$0.1{return true};return false},"visible cover")
      self.check(v.items.allSatisfy{self.entry.stem.contains(v.spot($0.id))},"all markers inside")
    }
    func move(_ deck:Studio,_ dx:CGFloat,_ dy:CGFloat) {
      let id=deck.current!.id
      guard let box=deck.zones.last(where:{$0.1 == .row(id)})?.0 else{self.check(false,"missing target");return}
      let p=CGPoint(x:box.midX,y:box.midY)
      self.check(deck.hitAction(p) == .row(id),"hit "+id)
      deck.startPoint=p;deck.pressed = .row(id);deck.startX=deck.state.x
      let q=CGPoint(x:p.x+dx,y:p.y+dy);deck.drag(to:q);deck.release(at:q)
    }
    show(.current,pin:true)
    after(0.48){assertZone(false);self.mark("bars")}
    after(1.58){v.slow=true;v.command("forward")}
    after(2.62){self.mark("second")}
    after(3.32){v.command("forward")}
    after(4.32){self.check(v.index==2 && v.pending.count==3,"browse");self.mark("thirdCard");v.slow=false}
    after(5.10){v.railMove(v.spot(green[0]))}
    after(5.66){assertZone(true);self.mark("running")}
    after(6.46){v.slow=true;move(v,115,2)}
    after(7.32){
      self.check(v.current?.id==green[1] && v.running.count==20 && self.history.map(\.id)==previous,"green safe")
      v.slow=false;self.mark("greenNext")
    }
    after(8.18){self.show(.recent,pin:true)}
    after(8.52){
      self.check(h.shown && !v.shown && h.current?.id==previous[0] && self.entry.focus==DotFocus(),"history")
      self.mark("recent")
    }
    after(9.38){h.slow=true;h.wheel(-1,precise:false)}
    after(10.49){self.mark("past")}
    after(11.22){move(h,136,4)}
    after(12.06){
      self.check(h.index==2 && self.history.map(\.id)==previous,"history right push")
      h.slow=false;self.show(.current,pin:true)
      self.check(v.current?.id==green[1],"restore green")
      v.selectGroup(false);self.check(v.current?.id==blue[0],"pending starts at newest")
      v.command("first")
    }
    after(13.06){move(v,113,3)}
    after(13.7){
      self.check(v.pending.map(\.id)==Array(blue.dropFirst()),"signed exactly one")
      self.check(self.history[0].id==blue[0] && self.history[0].preview.0==firstSummary && self.history[0].viewedState==4,"viewed preview")
      self.show(.recent);self.check(h.current?.id==previous[2],"history resume on insertion")
      h.command("first")
    }
    after(14.69){self.mark("receipt")}
    after(15.52){self.show(.current);v.selectGroup(true);self.web.evaluateJavaScript("finishOne()")}
    after(17.86){
      self.check(v.pending.count==3 && v.running.count==19 && v.pending.contains{$0.id==green.last!},"finish")
      self.check(v.current?.id==green[1],"completion leaves reading position")
      self.web.evaluateJavaScript("arrival(0);arrival(3)")
    }
    after(18.55){self.check(self.entry.cap==Entry.rise,"cap");self.show(.urgent)}
    after(19.10){self.mark("urgent")}
    after(19.70){
      self.show(.current);v.selectGroup(false)
    }
    after(20.19){move(v,41,2);self.check(v.outgoing==nil,"short drag cancels")}
    after(20.69){move(v,94,-102);self.check(v.outgoing==nil,"diagonal browse")}
    after(21.3){
      self.check(v.pending.count==3 && v.index==1,"drag position")
      self.show(nil);self.show(.current)
      self.check(v.index==0,"reopened pending starts at newest")
      self.web.evaluateJavaScript("preset(15)")
    }
    after(21.81){self.check(v.items.isEmpty,"empty");self.web.evaluateJavaScript("preset(10)")}
    after(22.23){assertZone(true);self.web.evaluateJavaScript("preset(20)")}
    after(22.75){assertZone(false);self.web.evaluateJavaScript("preset(19)")}
    after(23.3){
      for g in [false,true] {
        v.selectGroup(g);v.aim(v.state.limit,immediate:true);v.displayIfNeeded()
        assertZone(g)
        self.check(self.screen.visibleFrame.contains(self.rail.frame),"bounds")
      }
      self.web.evaluateJavaScript("preset(24);$('theme').click()")
    }
    after(24.1){self.mark("light")}
    after(24.8){
      print("PASS hybrid rail / three decks / restoration / non-destructive swipe / read one / history / \(AgentMark.names.count) transparent logos / empty / overflow / light")
      fflush(stdout);exit(0)
    }
  }
}

extension Lab {
  func verifyBars(){
    let v=studio
    var done=v.running.last!.id
    func screenPoint(_ p:CGPoint)->CGPoint{
      self.rail.convertPoint(toScreen:self.entry.convert(p,to:nil))
    }
    var origin:CGPoint?
    func verify(_ index:Int,transfer:Bool,arrived:Bool){
      self.check(self.landing==nil,"no point or ring")
      self.check(v.pending.indices.contains(index) && (!transfer || v.pending[index].id==done),"new slot")
      if self.entry.reduced {self.check(self.edge.barLayer==nil && self.entry.waitingForLight==nil,"reduced");return}
      if transfer {self.check(v.railFrame.count==v.rail.running,"count released")}
      guard let layer=self.edge.barLayer else{self.check(false,"no bar");return}
      let rect=v.blueRect(index)
      let point=screenPoint(v.spot(v.pending[index].id))
      self.check(self.edge.destination==point && self.edge.departure==(transfer ? origin:nil),"flight endpoints")
      self.check(self.edge.barIndex==index && layer.bounds.size==rect.size && layer.cornerRadius==rect.height/2,"exact bar geometry")
      let center=CGPoint(x:self.edge.panel.frame.minX+layer.position.x,y:self.edge.panel.frame.minY+layer.position.y)
      self.check(abs(center.x-point.x)<0.01 && abs(center.y-point.y)<0.01,"overlay position")
      self.check((self.entry.waitingForLight==nil)==arrived,"reveal")
      if arrived {
        guard let actual=layer.presentation() else{self.check(false,"not rendered");return}
        self.check(actual.opacity>0.6 && abs(actual.frame.width-rect.width)<0.05 && abs(actual.frame.height-rect.height)<0.05,"rendered size")
      }
    }
    func settled(){
      self.check(self.entry.waitingForLight==nil && self.edge.barLayer==nil && self.edge.barIndex==nil && self.landing==nil,"clear")
    }
    show(nil)
    after(0.42){self.mark("start")}
    after(1.24){
      origin=screenPoint(v.railFrame.releasePoint(onLeft:self.position.left))
      self.web.evaluateJavaScript("finishOne()")
    }
    after(1.98){verify(3,transfer:true,arrived:false)}
    after(3.76){verify(3,transfer:true,arrived:true);self.mark("converted")}
    after(4.25){
      settled()
      self.web.evaluateJavaScript("arrival(4)")
    }
    after(4.94){verify(4,transfer:false,arrived:false)}
    after(6.08){verify(4,transfer:false,arrived:true);self.mark("direct")}
    after(6.82){settled();self.mark("end")}
    after(8.20){self.show(.current);self.web.evaluateJavaScript("arrival(4)")}
    after(8.65){v.aim(5,immediate:true)}
    after(10.06){
      verify(5,transfer:false,arrived:true)
      self.check(v.blueRect(5).width==28,"selected width")
      self.web.evaluateJavaScript("arrival(4)")
    }
    after(10.40){self.web.evaluateJavaScript("arrival(4)")}
    after(10.74){verify(7,transfer:false,arrived:false)}
    after(12.26){verify(7,transfer:false,arrived:true)}
    after(12.98){
      settled()
      // A session started before newer blue arrivals keeps its earlier rank.
      done=v.running.last!.id
      origin=screenPoint(v.railFrame.releasePoint(onLeft:self.position.left))
      self.web.evaluateJavaScript("finishOne()")
    }
    after(15.49){
      self.check(v.pending.count==9,"inserted among existing bars")
      verify(3,transfer:true,arrived:true)
    }
    after(16.28){
      settled()
      print("PASS blue arrival, green transfer, exact bar, selection, cancellation, fade, stable middle insertion")
      fflush(stdout);exit(0)
    }
  }
}

extension Lab {
  func verifyGlass() {
    let v=studio
    show(.current,pin:true)
    func verify(_ dark:Bool,_ stage:String){
      self.check(v.shown && v.ink.dark==dark,"theme")
      self.check(v.stack.visibleCount>=2 && v.bands.visibleCount==2,"separate cards")
      for glass in v.stack.subviews+v.bands.subviews where !glass.isHidden {
        let isCard=glass.superview === v.stack
        let radius=KajoCorners.radius(glass.bounds,scale:isCard ? glass.bounds.width/450:1)
        let actual:CGFloat
        if #available(macOS 26.0,*) {
          self.check((glass as? NSGlassEffectView)?.contentView != nil,"native content")
          actual=(glass as? NSGlassEffectView)?.cornerRadius ?? -1
        } else {actual=glass.layer?.cornerRadius ?? -1}
        self.check(abs(actual-radius)<0.01,"native cards and both status sizes use the shared radius")
      }
      let center=v.zones.last{$0.1 == .row(v.current!.id)}!.0
      self.check(v.hitTest(CGPoint(x:center.midX,y:center.midY))===v,"input still reaches deck")
      self.mark(stage)
    }
    func paper(_ dark:Bool){
      guard let host=self.backdrop?.contentView else{return}
      let page=NSView(frame:host.bounds)
      page.wantsLayer=true
      page.layer?.backgroundColor=(dark ? rgb(0x0C1017):NSColor.white).cgColor
      for i in 0..<28 {
        let line=NSTextField(labelWithString:"  \(i+1)   SessionSidebar    \(i%2==0 ? "正在运行    ·    核对保存记录" : "已完成    ·    等待查看")     11 min    —    模拟会话")
        line.frame=CGRect(x:8,y:CGFloat(i)*22,width:host.bounds.width-16,height:20)
        line.font=NSFont.monospacedSystemFont(ofSize:14,weight:.regular)
        line.textColor=dark ? .white:.black
        page.addSubview(line)
      }
      host.addSubview(page)
    }
    after(0.56){verify(true,"night")}
    after(1.58){v.slow=true;v.command("forward")}
    after(2.95){v.command("back")}
    after(4.26){self.web.evaluateJavaScript("$('theme').click()")}
    after(4.96){verify(false,"day")}
    after(5.92){v.command("forward")}
    after(7.22){v.selectGroup(true)}
    after(8.06){verify(false,"dayRunning")}
    after(9.92){paper(true)}
    after(10.62){verify(false,"overBlack")}
    after(11.18){paper(false)}
    after(11.88){verify(false,"overWhite")}
    after(12.32){self.web.evaluateJavaScript("$('theme').click()")}
    after(13.04){verify(true,"nightWhite")}
    after(13.60){paper(true)}
    after(14.31){verify(true,"nightBlack")}
    after(15.05){
      print("PASS glass / native views / hit testing / dark and light on wallpaper and text")
      fflush(stdout);exit(0)
    }
  }
}

extension Lab {
  func verifyClarity(){
    for baseline:CGFloat in [0.08,0.13,0.21,0.24,0.52,0.58] {
      let floor:CGFloat=baseline>0.5 ? 0.40:0
      let values=(0...100).map{GlassClarity(CGFloat($0)).opacity(baseline,minimum:floor)}
      check(values[70]==baseline && values[0]>values[100],"preserve baseline")
      check(zip(values,values.dropFirst()).allSatisfy{$0 >= $1},"continuous control")
    }
    show(.current,pin:true)
    let id=studio.current!.id
    func input(_ n:Int){
      self.web.evaluateJavaScript("document.getElementById('clarity').value=\(n);document.getElementById('clarity').dispatchEvent(new Event('input',{bubbles:true}))")
    }
    func expect(_ value:CGFloat){
      self.check(self.entry.ink.clarity.value==value && self.surface.ink.clarity.value==value,"rail and urgent")
      self.check(self.archive.ink.clarity.value==value && self.studio.ink.clarity.value==value,"current and recent")
    }
    after(0.6){expect(70);self.mark("baseline")}
    after(1.35){input(0)}
    after(1.84){expect(0);self.mark("dense")}
    after(2.58){input(100)}
    after(3.06){expect(100);self.mark("clear")}
    after(3.81){self.web.evaluateJavaScript("$('theme').click()")}
    after(4.35){
      expect(100);self.check(!self.studio.ink.dark && self.studio.current?.id==id,"theme and identity")
      self.mark("clearLight")
    }
    after(5.0){self.show(.recent,pin:true);input(32)}
    after(5.5){expect(32);self.mark("archive")}
    after(6.2){self.web.evaluateJavaScript("$('glassDefault').click()")}
    after(6.66){
      expect(70);self.check(self.archive.shown,"reset preserves lane")
      self.show(nil);input(88)
    }
    after(7.08){
      expect(88);self.check(self.active==nil,"remain closed")
      self.show(.current,pin:true);self.web.evaluateJavaScript("$('reset').click()")
    }
    after(7.80){
      expect(70)
      print("PASS native slider / both themes / history / no position change / folded / reset")
      fflush(stdout);exit(0)
    }
  }
}

extension Lab {
  func verifySections() {
    let h=archive,first=history[0].id
    func header(_ pool:GlassPool,_ dark:Bool){
      let views=pool.subviews.filter{!$0.isHidden}
      let nav=pool===self.attention.bands && self.attention.items.count>1
      self.check(views.count==(nav ? 2:1) && views.contains{$0.frame==SectionHeader.frame},"shared header geometry")
      self.check(pool.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua])==(dark ? .darkAqua:.aqua),"header appearance")
    }
    func historyCard(_ dark:Bool,_ name:String){
      self.check(h.shown && h.ink.dark==dark && h.current?.id==first,"theme and selection")
      self.check(h.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua])==(dark ? .darkAqua:.aqua),"archive appearance")
      header(h.bands,dark)
      self.mark(name)
    }
    let v=attention
    func urgent(_ dark:Bool,_ count:Int,_ name:String){
      self.check(v.shown && v.items.count==count && v.ink.dark==dark,"urgent and theme")
      header(v.bands,dark)
      self.check(self.surface.isHidden && v.stack.visibleCount+v.wings.count==min(5,count),"separate glass cards and fan")
      self.check(v.hitAction(CGPoint(x:100,y:39)) == .first,"return to first")
      self.check(v.hitAction(CGPoint(x:180,y:39)) == .collapse,"collapse by count")
      self.check(v.hitAction(CGPoint(x:100,y:65)) == nil,"gap not a row")
      self.check(self.screen.visibleFrame.contains(self.panel.frame),"on screen")
      self.mark(name)
    }
    func click(_ point:CGPoint) {
      v.track(point)
      for t in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
        let e=NSEvent.mouseEvent(with:t,location:v.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:self.panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        if t == .leftMouseDown {v.mouseDown(with:e)} else {v.mouseUp(with:e)}
      }
    }
    func resolve(){
      let row=v.current!
      let frame=v.zones.last{$0.1 == .row(row.id)}!.0
      v.track(CGPoint(x:frame.midX,y:frame.midY))
      guard let button=v.zones.last(where:{$0.1 == .resolve(row.id)})?.0 else{self.check(false,"hover action");return}
      click(CGPoint(x:button.midX,y:button.midY))
      v.track(nil)
    }
    show(.recent,pin:true)
    after(0.60){historyCard(true,"recent-dark")}
    after(1.30){self.web.evaluateJavaScript("$('theme').click()")}
    after(1.95){historyCard(false,"recent-light")}
    after(2.6){self.web.evaluateJavaScript("preset(25)")}
    after(3.0){self.show(.current,pin:true)}
    after(3.55){self.mark("pending")}
    after(4.24){self.show(.urgent,pin:true)}
    after(4.84){
      self.check(v.current?.s==3 && v.items.last?.s==0 && PreviewLayout(v.items.last!).lines.count==5,"red first, yellow preview retained")
      urgent(false,15,"red-first")
    }
    after(5.54){v.dragSwipe(v.current!.id,108);v.finishSwipe()}
    after(6.26){
      self.check(v.index==1 && v.current?.s==3 && self.history.count==7,"right swipe browses")
      urgent(false,15,"red")
    }
    after(6.96){v.aim(1.47,immediate:true)}
    after(7.40){urgent(false,15,"middle")}
    after(8.13){v.aim(14,immediate:true)}
    after(8.60){urgent(false,15,"tail")}
    after(9.28){
      click(CGPoint(x:175,y:39))
      self.check(self.active==nil,"collapse")
      self.show(.urgent,pin:true)
      self.check(v.index==0,"reopen at highest priority")
      v.aim(14,immediate:true)
    }
    after(9.96){click(CGPoint(x:100,y:39))}
    after(10.56){
      self.check(v.index==0,"return to first")
      self.web.evaluateJavaScript("$('theme').click()")
    }
    after(11.10){urgent(true,15,"attention-dark")}
    after(11.8){resolve()}
    after(12.4){
      self.check(v.items.count==14 && v.current?.s==3 && self.history.count==7,"resolve only one")
      self.web.evaluateJavaScript("preset(21)")
    }
    after(13.04){resolve()}
    after(13.66){urgent(true,1,"single")}
    after(14.35){resolve()}
    after(15.03){
      self.check(self.active==nil && v.items.isEmpty,"last resolved")
      self.show(.recent,pin:true)
      self.check(h.shown && h.ink.dark && self.history.count==7,"back to history")
      print("PASS both themes / shared capsule / mixed stack / right swipe / fold / resolve / empty")
      fflush(stdout);exit(0)
    }
  }
}
