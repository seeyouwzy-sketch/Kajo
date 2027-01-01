import AppKit

// Exercise refreshes that reuse a session ID while its preview or actions change.
func verifyScrollRefresh(_ check:(Bool,String)->Void) {
  let now=Date(timeIntervalSince1970:1_800_000_000)
  func session(_ message:String, turn:String="one", prompt:String="内容有更新吗？",
               phase:AgentPhase = .completed)->AgentSession {
    AgentSession(provider:.codex,id:"scroll",client:.desktop,title:"滚动测试",cwd:"/example/deck",
                 turnID:turn,phase:phase,message:message,read:.unknown,started:now,updated:now,
                 prompt:prompt)
  }
  var cache=PreviewCache()
  let a=session("上一条回复").row(now:now)
  let b=session("新回复").row(now:now)
  func preview(_ row:Row,_ focus:SearchFocus?=nil)->PreviewLayout {
    cache.layout(row,liveMode:true,folderLink:"Deck",focus:focus)
  }
  var hovered=preview(a)
  hovered.folderHot=true
  hovered.lastOrigin+=88
  let reset=preview(a)
  check(!reset.folderHot && reset.lastOrigin==PreviewLayout.left,"hover state is local to a frame")
  check(preview(b).lines==["新回复"],"replace text in the same turn")
  let next=session("新回复",prompt:"还有哪些问题？").row(now:now)
  check(preview(next).questionText=="还有哪些问题？","question invalidates preview")
  let later=session("新回复").row(now:now.addingTimeInterval(65))
  check(preview(b).stamp != preview(later).stamp,"minute change invalidates stamp")
  let running=session("",phase:.running).row(now:now)
  check(preview(running).running && !preview(b).running,"phase invalidates preview")
  func focus(_ reply:String,_ index:Int)->SearchFocus {
    let hit=HistoryHit(key:"hit",question:"历史",reply:reply,date:now)
    return SearchFocus(term:"定位",hit:hit,index:index,count:2,fragments:false)
  }
  check(preview(b,focus("定位甲",0)).lines==["定位甲"],"first search hit")
  let hit=preview(b,focus("定位乙",1))
  check(hit.lines==["定位乙"] && hit.focus?.index==1 && hit.lineMatches.first?.first?.length==2,
        "new search result at the same key")
  check(preview(b).lines==["新回复"],"leaving search restores reply")
  check(cache.layout(b,liveMode:true,folderLink:nil,focus:nil).folderRect==nil,"no stale folder link")
  check(cache.layout(b,liveMode:false,folderLink:nil,focus:nil).question==nil,"independent simulator preview")

  let model=LiveProjection()
  var links=ProjectLinks()
  func feed(_ s:AgentSession,_ seconds:Double,_ dark:Bool=false)->Feed? {
    model.feed(MultiAgentSnapshot(sessions:[s],statuses:[]),projects:links,dark:dark,
               now:now.addingTimeInterval(seconds))
  }
  let active=session("计算",phase:.running)
  guard let first=feed(active,0),let row=first.visible.first else {check(false,"first snapshot");return}
  check(first.replace && first.preparedFolders?.projectForID[row.id]==nil && row.folder.isEmpty,"cwd alone has no project")
  check(feed(active,1)==nil && feed(active,60)?.visible.first?.minutes==1,"skip duplicate, refresh minute")
  links.codex.assignments["scroll"]=ProjectRoot("/example/other",name:"Other")
  check(feed(active,61)?.preparedFolders?.projectForID[row.id]?.path=="/example/other","project-only refresh")
  check(feed(active,62,true)?.dark==true,"appearance-only refresh")
  let completed=session("完成")
  guard let finish=feed(completed,63),let done=finish.visible.first,done.live != nil
  else {check(false,"running to completed");return}
  check(!finish.replace && done.blue,"completion delivered once")
  model.recordJump(session("旧回执",turn:"older").row(now:now),issue:nil)
  check(feed(completed,64)?.visible.first?.blue==true,"stale receipt leaves completion pending")
  model.recordJump(done,issue:nil)
  check(feed(completed,65)?.visible.first?.s==8 && feed(completed,66)==nil,"current receipt clears completion")

  let timer = LiveProjection()
  let question = AsyncQuestion(id:"Q/0",title:"选择预览",askedAt:now)
  let open = AgentSession(provider:.codex,id:"q",client:.desktop,title:"预览",cwd:"",turnID:"t",
                          phase:.running,message:"继续中",read:.read,started:now,updated:now,asyncQuestion:question)
  func waitRow(_ seconds:Double, dark:Bool=false)->Row? {
    timer.feed(MultiAgentSnapshot(sessions:[open],statuses:[]),projects:ProjectLinks(),dark:dark,
               now:now.addingTimeInterval(seconds))?.visible.first
  }
  check(waitRow(0)?.stamp(liveMode:true)=="刚刚" && waitRow(59.9,dark:true)?.waiting=="刚刚" &&
        waitRow(60,dark:true)?.stamp(liveMode:true)=="已等 1 分钟" && waitRow(61,dark:true)==nil &&
        waitRow(120,dark:true)?.stamp(liveMode:true)=="已等 2 分钟",
        "fresh waits advance on their own minute boundaries even after an unrelated refresh")
  for phase in [AgentPhase.approval,.question] {
    let item=session("",phase:phase)
    let start=item.row(now:now.addingTimeInterval(59))
    let minute=item.row(now:now.addingTimeInterval(60))
    check(preview(start).stamp==start.status+" · 刚刚" && preview(minute).stamp==start.status+" · 已等 1 分钟",
          "blocking wait retains the action and never shows zero minutes")
  }
  check(Row(id:"sim",title:"示例",dir:"",s:1,a:0,wait:0).stamp=="刚刚","fresh simulated wait label")
  print("PASS scroll preview invalidation, shared projection and ordered receipts")
}

// Opt-in read-only check. The panels are never ordered on screen. Measure
// input + one display-link callback, independently of rasterisation and GPU.
func checkLiveScroll() {
  let adapter=MultiAgentAdapter(adapters:AdapterRegistry.makeLiveAdapters())
  let (snapshot,projects)=adapter.snapshotWithProjects(ProjectIndexes().snapshot())
  let now=Date()
  let sessions=LocalCompletionTracker().reconcile(snapshot,now:now)
  measureScroll(projects.rows(sessions,now:now))
}

func measureScroll(_ rows:[Row]) {
  guard liveMode,let screen=NSScreen.screens.first else {exit(2)}
  let lab=Lab()
  lab.start(on:screen)
  defer {lab.dismiss()}
  lab.entry.onResize=nil
  lab.active = .current
  let deck=lab.studio
  lab.host.addSubview(deck)
  lab.host.frame=boxAt(0,0,472,560)
  deck.frame=lab.host.bounds
  lab.data=Feed(visible:rows,dark:true,closed:false,replace:true,slow:false)
  lab.regroup()
  lab.entry.beacon.strength=0
  let group=lab.entry.groups[1]
  deck.configure(group,reset:true)
  let grid=DotGrid(group)
  deck.prepareRail(RailLayout(grid.unread,grid.running,unknown:grid.unknown),event:nil,transfer:false,reset:true)
  lab.entry.setGrid(grid)
  print("rows=\(rows.count) reducedMotion=\(deck.reduced)")
  for green in [false,true] {
    deck.stop()
    deck.green=green
    deck.restore(nil)
    let name=green ? "running":"pending"
    guard deck.items.count>1 else {print("\(name) cards=\(deck.items.count) skipped");continue}
    deck.zoneTime=0
    deck.pointer=CGPoint(x:195,y:241)
    deck.update()
    deck.reading=DeckReading(previous:deck.items,incoming:deck.items,focus:deck.items[0].id,center:nil)
    let end=CGFloat(deck.items.count-1)
    var samples=[Double]()
    for i in 0..<188 {
      autoreleasepool {
        let step=(CGFloat(i)*0.422).truncatingRemainder(dividingBy:2*end)
        let target=end-abs(end-step)
        let delta=(deck.state.goal-target)*Studio.scrollPointsPerCard
        let start=CACurrentMediaTime()
        deck.wheel(delta,precise:true)
        deck.tick()
        let ms=(CACurrentMediaTime()-start)*1000
        if i>=12 {samples.append(ms)}
      }
    }
    samples.sort()
    let mean=samples.reduce(0,+)/Double(samples.count)
    let p95=samples[Int(ceil(Double(samples.count)*0.95))-1]
    let over60=samples.filter{$0>1000.0/60}.count
    let over120=samples.filter{$0>1000.0/120}.count
    print("\(name) cards=\(deck.items.count) n=\(samples.count) meanMs=\(mean) p95Ms=\(p95) over8ms=\(over120) over16ms=\(over60)")
  }
}

// Compare a cached preview to the original unabridged AppKit line, using a
// memory-only bitmap. This catches changed ellipses, baselines and fallback fonts.
func verifyPreviewDrawing(_ check:(Bool,String)->Void) {
  let width=900,height=68
  guard let g=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:4*width,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
  else {check(false,"preview bitmap context");return}
  NSGraphicsContext.saveGraphicsState()
  defer {NSGraphicsContext.restoreGraphicsState()}
  NSGraphicsContext.current=NSGraphicsContext(cgContext:g,flipped:true)
  g.translateBy(x:0,y:CGFloat(height));g.scaleBy(x:2,y:-2)
  func image(_ scale:CGFloat,_ paint:()->Void)->Data {
    g.clear(CGRect(x:0,y:0,width:width,height:height))
    g.saveGState();g.scaleBy(x:scale,y:scale)
    paint()
    g.restoreGState()
    return Data(bytes:g.data!,count:4*width*height)
  }
  let prefix=String(repeating:"分支标题",count:20)
  for w:CGFloat in [245,315,345] {
    let frame=boxAt(6,1,w,26)
    let a=image(1){SessionTitle.draw(prefix+"（2）",frame,16.5,.black)}
    let b=image(1){SessionTitle.draw(prefix+"（3）",frame,16.5,.black)}
    check(a != b && a.contains{$0 != 0} && b.contains{$0 != 0},"numbered titles have distinct pixels")
  }
  for phrase in ["短问句？", "中文 English 123，换行前的段落。", "👩🏽‍💻 e\u{301} 🇨🇳 ﬁ ✨", "رقم 123 שלום", "初始行\n第二行"] {
    let text=phrase=="短问句？" ? phrase:String(repeating:phrase,count:24)
    for size:CGFloat in [13,13.5] {
      let line=PreviewLabel(text,size:size)!
      for (w,s) in [(CGFloat(221.6),CGFloat(0.79)),(PreviewLayout.bodyWidth,1),(292,0.964)] {
        let color=rgb(0x435368,s)
        let original=image(s){textAt(text,6,15.25,w,size,color)}
        let cached=image(s){line.draw(6,15.25,w,color)}
        check(cached==original && cached.contains{$0 != 0},"cached preview pixels, scale and truncation")
      }
    }
  }
}
