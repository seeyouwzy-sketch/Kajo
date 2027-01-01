import AppKit

private func sampleRow(_ id:String, _ state:Int, age:Int=1, provider:AgentProvider = .codex) -> Row {
  let phase:AgentPhase = state == 0 ? .approval:state == 3 ? .failed:state == 5 ? .running:.completed
  let now=Date()
  var row=AgentSession(provider:provider,id:id,client:.desktop,title:"检查会话卡片 \(id)",cwd:"",
    turnID:"turn",phase:phase,message:"离线示例回复，确认正文与底部操作各自有足够的显示空间。",
    read:state==4 || state==3 ? .unread:.read,started:now,updated:now.addingTimeInterval(-Double(age*60)),
    prompt:"如何保留查询前的位置？").row(now:now)
  row.project=ProjectBinding(path:"/sample/KajoLab",name:"KajoLab",agent:provider.rawValue,managers:[],kettuID:nil)
  return row
}

func verifySessionPreferences(_ check:(Bool,String)->Void) {
  let a=sampleRow("one",8,age:1439), b=sampleRow("two",8,age:1440)
  let run=sampleRow("one",5,provider:.kimi), failed=sampleRow("failure",3)
  let approve=sampleRow("approval",0), blue=sampleRow("done",4)
  let rows=[failed,approve,run,blue,b,a]
  var p=SessionPreferences()
  check(p.recentRange == .day && p.reminders == .standard && p.bookmarks.isEmpty,"clean defaults")
  check(p.recentRows(in:rows).map(\.id)==[a.id],"24-hour boundary")
  for term in ["  会话卡片  ","kajolab","保留查询","示例回复"] {
    check(p.recentRows(in:rows,query:term).map(\.id)==[a.id,b.id],"search fields and range")
  }
  check(p.recentRows(in:rows,query:"TWO").map(\.id)==[b.id],"search an older result")
  for range in RecentRange.allCases {
    p.recentRange=range
    let boundary=range.rawValue*60
    check(range.includes(sampleRow("near",8,age:max(0,boundary-1))) &&
      range.includes(sampleRow("far",8,age:boundary)) == (range == .unlimited),"range cutoff")
  }
  for row in [approve,a,blue,b,run] { p.toggleBookmark(row.id) }
  check(p.markedRows(in:rows).map(\.id)==[run.id,b.id,blue.id,a.id,approve.id],"mark order across states and providers")
  let updated=sampleRow("one",4,provider:.kimi)
  check(p.markedRows(in:[updated]).first?.blue == true && p.bookmarks.count==5,"fresh state, retain absent providers")
  p.toggleBookmark(a.id)
  p.block(failed.id)
  check(p.bookmarks.contains(run.id) && !p.bookmarks.contains(a.id),"provider-specific unmark")
  check(Arrival.changed(from:[],to:rows,preferences:p)?.row.id==approve.id,"block before priority")
  check(Arrival.changed(from:[],to:[failed],preferences:p)==nil,"blocked failure")
  p.reminders = .quiet
  check(Arrival.changed(from:[],to:rows,preferences:p)==nil,"quiet includes urgent")
  p.reminders = .focus
  check(Arrival.changed(from:[],to:[blue,run],preferences:p)==nil &&
        Arrival.changed(from:[],to:rows,preferences:p)?.row.id==approve.id,"focus exceptions")
  p.reminders = .strong
  check(Arrival.changed(from:[],to:[blue,run],preferences:p)?.row.id==blue.id,"strong preserves priority")
  let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let file=folder.appendingPathComponent("sessions.json")
  defer {try? FileManager.default.removeItem(at:folder)}
  do {
    check(SessionPreferences.read(from:file)==SessionPreferences() && !FileManager.default.fileExists(atPath:file.path),"no first-run write")
    let old=Data(#"{"bookmarks":["Kimi/test"],"muted":["Kimi/test"],"reminders":"focus","recentRange":72}"#.utf8)
    let upgraded=try JSONDecoder().decode(SessionPreferences.self,from:old)
    check(upgraded.bookmarks==["Kimi/test"] && upgraded.reminders == .focus &&
          upgraded.recentRange == .threeDays && upgraded.blocked.isEmpty,"old mute is never promoted to a block")
    try p.save(to:file)
    let data=try String(contentsOf:file,encoding:.utf8)
    check(SessionPreferences.read(from:file)==p && !data.contains("KajoLab") && !data.contains("示例") &&
          !data.contains("卡片"),"preferences round trip without content")
  } catch {check(false,"preferences persistence")}
  p.unblock(failed.id)
  p.block(run.id)
  p.toggleBookmark(run.id)
  let raw=Feed(visible:rows,dark:false,closed:true,replace:true,slow:false,preparedFolders:SessionFolders(rows))
  let filtered=raw.excluding(p.blocked,reapplying:true)
  check(!p.bookmarks.contains(run.id) && !filtered.replace && filtered.visible.contains(a) &&
        !filtered.visible.contains(run) && filtered.preparedFolders?.projectForID[run.id]==nil &&
        raw.visible.count==rows.count,"filter one provider in the shared feed and prepared index")
  p.unblock(run.id,restoringBookmarkAt:0)
  check(p.bookmarks.first==run.id && raw.excluding(p.blocked).visible==rows,"undo restores mark rank")
  let uuid=UUID().uuidString
  let canonical=sampleRow(uuid.lowercased(),8)
  let native=sampleRow(uuid,5)
  let peer=sampleRow(uuid,5,provider:.kimi)
  p.block(canonical.id)
  let next=Feed(visible:[native,peer],dark:false,closed:true,replace:false,slow:false)
  check(next.excluding(p.blocked).visible==[peer] && !p.allowsReminder(for:native) &&
        p.allowsReminder(for:peer),"index and native IDs agree without crossing providers")
  verifyBookmarkMotion(check)
  print("PASS search, ranges, bookmark motion, blocking, migration and local persistence")
}

private func verifyBookmarkMotion(_ check:(Bool,String)->Void) {
  let open=BookmarkMotion(opening:true,at:0)
  let close=BookmarkMotion(opening:false,at:0)
  let stem=boxAt(9,26,40,174)
  check(open.pose(at:0) == .closed && open.pose(at:0.5) == .open &&
        close.pose(at:0.3) == .closed,"bookend contours")
  check(open.pose(at:0.2).waist>open.pose(at:0.3).waist && open.pose(at:0.3).gap==0 &&
        open.pose(at:0.35).gap>0 && close.pose(at:0.017).waist>0 &&
        close.pose(at:0.05).opacity<0.1,"pinch, separation and early fusion")
  for i in 0...60 {
    let time=Double(i)/120
    let sample=open.pose(at:time)
    let path=sample.contour(stem)
    check(abs(path.bounds.minY-(stem.minY-sample.travel))<0.01 &&
          abs(path.bounds.maxY-stem.maxY)<0.01 && path.bounds.width<=40.01 &&
          path.contains(CGPoint(x:stem.midX,y:stem.midY)),"bounded liquid contour")
    let mid=CGPoint(x:stem.midX,y:stem.minY+20-sample.travel/2)
    if sample.gap>0 {check(!path.contains(mid),"clear gap between separate lobes")}
    else if sample.waist>0.1 {check(path.contains(mid),"bridge stays connected")}
    let reverse=BookmarkMotion(opening:false,at:time,continuing:open).pose(at:time)
    check(abs(sample.travel-reverse.travel)<0.01 && abs(sample.waist-reverse.waist)<0.01 &&
          abs(sample.gap-reverse.gap)<0.01,"reverse without jumping")
  }
}

extension DisplayController {
  // Real AppKit views and controls, only fixture rows. No monitor, disk preferences,
  // external client, or system-wide events are involved.
  func verifySessionWindows() {
    func expect(_ condition:Bool,_ label:String) {
      if !condition {print("FAIL session UI:",label);fflush(stdout);exit(3)}
    }
    guard let screen=NSScreen.screens.first else {expect(false,"missing display");return}
    let menu=NSMenu()
    installMenu(in:menu)
    expect(menu.item(withTitle:"设置…") != nil,"menu")
    select(.all)
    reconcile()
    let rows=[sampleRow("recent",8),sampleRow("next",8,age:32),sampleRow("older",8,age:1780),
              sampleRow("build",5),sampleRow("done",4),sampleRow("approval",0)]
    func deliver(_ rows:[Row]) {
      receive(Feed(visible:rows,dark:false,closed:true,replace:false,slow:false))
    }
    deliver(rows)
    guard let lab=rails[screen.railID] else {expect(false,"missing rail");return}
    func pump(_ t:TimeInterval){RunLoop.current.run(until:Date().addingTimeInterval(t))}
    func click(_ view:NSView,_ point:CGPoint) {
      let window=view.window!
      for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
        let e=NSEvent.mouseEvent(with:type,location:view.convert(point,to:nil),modifierFlags:[],
          timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
          eventNumber:1,clickCount:1,pressure:1)!
        window.sendEvent(e)
      }
    }
    lab.show(.recent,pin:true)
    let deck=lab.archive
    func buttons()->[NSButton]{deck.subviews.compactMap{$0 as? NSButton}.filter{!$0.isHidden}.sorted{$0.frame.minX<$1.frame.minX}}
    expect(deck.items.count==2 && !lab.entry.hasBookmarks && buttons().isEmpty,"initial recent deck")
    deck.aim(1,immediate:true)
    let anchor=deck.current!.id
    click(deck,CGPoint(x:229,y:39))
    guard let search=deck.search else {expect(false,"search hit target");return}
    pump(0.05)
    guard let editor=search.field.currentEditor() as? NSTextView else {expect(false,"search key input");return}
    editor.insertText("OLDER",replacementRange:NSRange(location:0,length:0))
    expect(deck.items.map(\.id)==[rows[2].id],"native editor filtering")
    deliver(rows)
    expect(deck.items.count==1 && deck.search === search,"search survives a refresh")
    editor.selectAll(nil)
    editor.insertText("unmatched",replacementRange:NSRange(location:NSNotFound,length:0))
    expect(deck.items.isEmpty && deck.hitAction(CGPoint(x:413,y:39)) == .closeSearch,"zero results can exit")
    let fixtures = FixtureHistory()
    search.worker = HistoryWorker(makeReaders: { [fixtures] })
    func replaceSearch(_ value: String) {
      editor.selectAll(nil)
      editor.insertText(value,replacementRange:NSRange(location:NSNotFound,length:0))
    }
    replaceSearch("检索")
    replaceSearch("四张图")
    pump(0.38)
    expect(!search.loading && deck.items.map(\.id)==[rows[2].id] && fixtures.requests==1,
           "old-only hit beyond day, single card and debounce")
    func pager(_ name: String) -> NSButton? {buttons().first { $0.toolTip == name }}
    guard let forward=pager("下一轮匹配"), let back=pager("上一轮匹配"), let row=deck.current else {
      expect(false,"history controls available")
      return
    }
    let first=search.focus(row)
    let firstLayout=PreviewLayout(row,liveMode:true,focus:first)
    expect(first?.counter=="1 / 2" && first?.hit?.key=="two" &&
           firstLayout.lines.first?.contains("四张图")==true && firstLayout.question=="比较一下最初的构图。",
           "newest match in long answer, correct paired question")
    let arrows=[back,forward]
    expect(arrows.allSatisfy {deck.hitTest($0.superview!.convert(CGPoint(x:$0.frame.midX,y:$0.frame.midY),to:deck.superview)) === $0},
           "pager buttons take precedence over card")
    let center=CGPoint(x:(back.frame.maxX+forward.frame.minX)/2,y:forward.frame.midY)
    expect(deck.hitTest(deck.convert(center,to:deck.superview)) === deck.cardControls.counter,
           "counter does not open a session")
    click(deck,center)
    expect(search.focus(row)?.index==0 && deck.search === search,"counter does not advance")
    forward.performClick(nil)
    deliver(rows)
    pump(0.08)
    expect(search.focus(row)?.counter=="2 / 2" && search.focus(row)?.hit?.question?.contains("四张图")==true &&
           deck.current?.live == rows[2].live && deck.search === search && deck.current?.id == row.id,
           "turn selection survives refresh without changing read or open target")
    back.performClick(nil)
    expect(search.focus(row)?.index==0 && deck.current?.live?.read == .read,"previous match")
    replaceSearch("检索")
    pump(0.3)
    expect(search.focus(row)?.count==1 && pager("下一轮匹配")==nil && fixtures.requests==1,
           "single match clears pager and reuses in-memory history")
    replaceSearch("KajoLab")
    pump(0.3)
    expect(deck.items.count==3 && search.focus(row)?.count==0 && buttons().allSatisfy{$0.toolTip != "下一轮匹配"},
           "project hit has no phantom turn")
    replaceSearch("四张图")
    editor.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
    pump(0.22)
    expect(deck.search==nil && deck.current?.id==anchor && lab.pinned && !lab.panel.isKeyWindow,"escape restores position and releases keyboard")
    func hoverFront(_ card:Studio)->[NSButton] {
      let tray=card.cardControls.tray
      let id=card.current!.id
      let box=card.zones.last{$0.1 == .row(id)}!.0
      card.track(CGPoint(x:box.midX,y:box.midY))
      pump(0.19)
      expect(tray.isHidden,"brief hover is quiet")
      pump(0.37)
      let actions=tray.subviews.compactMap{$0 as? NSButton}.sorted{$0.frame.minX<$1.frame.minX}
      expect(!tray.isHidden && actions.count==2 && tray.frame.maxY<=box.minY &&
             tray.frame.maxX<=box.maxX && tray.frame.minX>box.midX,"two actions outside top right")
      expect(!card.zones.contains { $0.0.intersects(tray.frame) },"tray clears the neighbouring cards and headers")
      card.track(CGPoint(x:tray.frame.midX,y:box.minY-1))
      pump(0.16)
      expect(!tray.isHidden,"crossing the glass gap preserves actions")
      for b in actions {
        let p=b.convert(CGPoint(x:b.bounds.midX,y:b.bounds.midY),to:card)
        card.track(p)
        expect(b.title.isEmpty && b.image != nil && card.hitTest(card.convert(p,to:card.superview))===b,
               "icon hit separate from card and project")
      }
      return actions
    }
    let actions=hoverFront(deck)
    expect(actions.map(\.toolTip)==["标记","屏蔽此会话"],"icon descriptions")
    actions[0].performClick(nil)
    expect(sessions.bookmarks==[anchor],"mark current")
    pump(0.55)
    for rail in rails.values {
      let entry=rail.entry, rect=entry.bookmarkRect
      let point=CGPoint(x:rect.midX,y:rect.midY)
      expect(entry.hit(point) == .marked && entry.hit(CGPoint(x:29,y:Entry.signalY)) == .urgent,"separate urgent and bookmark")
      expect(entry.convert(rect,to:nil).minY>0 && entry.convert(rect,to:nil).maxY<rail.rail.frame.height,"bookmark fits")
      expect(entry.bookmarkMotion==nil && entry.bookmarkPose == .open,"split settles across displays")
      expect(rail.archive.items.count==2 && rail.marked.current?.id==anchor && rail.studio.pending.count==1,"mark retains lane")
    }
    deck.track(nil)
    expect(deck.cardControls.tray.isHidden,"no idle controls even when marked")
    let badge=lab.entry.bookmarkRect
    click(lab.entry,CGPoint(x:badge.midX,y:badge.midY))
    expect(lab.active == .marked && lab.deck.current?.id==anchor,"bookmark entry click")
    let markedActions=hoverFront(lab.deck)
    expect(markedActions[0].toolTip=="取消标记","marked deck action")
    markedActions[0].performClick(nil)
    expect(!lab.entry.hasBookmarks && lab.active==nil,"unmark last")
    pump(0.29)
    expect(lab.entry.bookmarkMotion==nil && lab.entry.bookmarkPose == .closed,"fusion settles while panel closed")
    lab.show(.recent,pin:true)
    let hide=hoverFront(deck)
    hide[0].performClick(nil)
    hide[1].performClick(nil)
    expect(sessions.blocked==[anchor] && sessions.bookmarks.isEmpty && deck.current?.id==rows[0].id &&
           deck.cardControls.tray.isHidden && blockNotice?.id==anchor,"block removes mark and advances")
    for rail in rails.values {
      expect(rail.archive.items.count==1 && rail.folders.projectForID[anchor]==nil &&
             !rail.entry.groups.joined().contains(where:{$0.id==anchor}),"block spans all displays and projects")
    }
    let urgent=sampleRow("next",0)
    deliver([urgent]+rows.filter{$0.id != anchor})
    expect(lab.attention.items.count==1 && lab.flightID != anchor,"later urgent event stays blocked")
    blockNotice?.restore()
    expect(sessions.blocked.isEmpty && sessions.bookmarks==[anchor] && lab.attention.items.count==2 &&
           lab.flightID != anchor && blockNotice==nil,"undo restores current status and mark without replay")
    deliver(rows)
    updateSessions {$0.block(anchor)}
    let settings=SessionSettingsWindow(controller:self)
    let recovery=settings.blocked.menu!
    settings.menuNeedsUpdate(recovery)
    expect(settings.blocked.isEnabled && recovery.items.count==2,"restore menu")
    recovery.performActionForItem(at:1)
    expect(sessions.blocked.isEmpty && lab.archive.items.count==2 && sessions.bookmarks.isEmpty &&
           !settings.blocked.isEnabled,"restore from settings without a mark")
    lab.beginSearch()
    guard let query=deck.search else {expect(false,"search after restore");return}
    query.field.stringValue="next"
    lab.filterRecent()
    expect(deck.items.map(\.id)==[anchor],"active search before block")
    updateSessions {$0.block(anchor)}
    deliver(rows)
    expect(deck.items.isEmpty && deck.search===query && query.term=="next","no blocked hit after refresh")
    updateSessions {$0.unblock(anchor)}
    expect(deck.items.map(\.id)==[anchor] && deck.search===query,"restore in active query")
    lab.endSearch()
    // Retarget in both directions before the previous motion has finished.
    updateSessions {$0.toggleBookmark(anchor)}
    pump(0.13)
    updateSessions {$0.toggleBookmark(anchor)}
    pump(0.05)
    updateSessions {$0.toggleBookmark(anchor)}
    pump(0.55)
    updateSessions {$0.toggleBookmark(rows[0].id)}
    updateSessions {$0.toggleBookmark(anchor)}
    expect(lab.entry.bookmarkMotion==nil && lab.entry.bookmarkPose == .open &&
           lab.marked.current?.id==rows[0].id,"retarget settles, extra marks never restart the split")
    updateSessions {$0.toggleBookmark(rows[0].id)}
    lab.show(nil)
    settings.levels.selectedSegment=0
    settings.levels.sendAction(settings.levels.action,to:settings.levels.target)
    expect(sessions.reminders == .quiet && !lab.entry.beacon.breathing && !lab.entry.beacon.haloVisible,"silent urgent indicator")
    settings.ranges.selectItem(at:0)
    settings.ranges.sendAction(settings.ranges.action,to:settings.ranges.target)
    expect(sessions.recentRange == .hour,"range control")
    deliver([rows[2],rows[4]])
    lab.show(.recent,pin:true)
    expect(deck.items.isEmpty && deck.hitAction(CGPoint(x:229,y:39)) == .search,"search remains reachable")
    click(deck,CGPoint(x:229,y:39))
    click(deck,CGPoint(x:413,y:39))
    expect(deck.search==nil && lab.active == .recent,"close without search results")
    let now=Date()
    let long=AgentSession(provider:.codex,id:"long",client:.cli,title:"测试正文末行",cwd:"",
      turnID:"test",phase:.running,message:String(repeating:"长回复",count:100),read:.unknown,
      started:now.addingTimeInterval(-3600),updated:now).row(now:now)
    deliver([long])
    lab.show(.current,pin:true)
    pump(0.27)
    let card=lab.deck, pose=DeckPose(0,anchor:lab.deck.anchor(at:0))
    var layout=PreviewLayout(long,liveMode:true)
    let before=layout.lastOrigin+layout.lastWidth
    card.track(CGPoint(x:pose.frame.midX,y:pose.frame.midY))
    pump(0.24)
    let after=card.cardControls.place(on:card,row:long,frame:pose.frame,layout:layout)
    layout.lastOrigin+=after
    let reply=RunningReply(long,layout:layout,pose:pose,dark:false)
    expect(after==0 && reply.lines.count==5 && reply.lastWidth>0 &&
           reply.lastOrigin+reply.lastWidth==before && reply.lines[4].hasSuffix("…"),"long reply clears actions")
    func tip(_ x:CGFloat,_ y:CGFloat)->String {
      card.jumpTips.view(card,stringForToolTip:0,point:CGPoint(x:pose.frame.minX+x,y:pose.frame.minY+y),userData:nil)
    }
    expect(tip(34,31).contains("原终端") && tip(51,39)==tip(34,31) && tip(50,22).isEmpty &&
           tip(85,31).isEmpty && tip(175,74).isEmpty && tip(320,152).isEmpty,"jump tooltip only on icon or CLI badge")
    card.track(CGPoint(x:pose.frame.minX+34,y:pose.frame.minY+31))
    pump(0.55)
    var hovered=PreviewLayout(long,liveMode:true)
    hovered.lastOrigin+=card.cardControls.place(on:card,row:long,frame:pose.frame,layout:hovered)
    expect(RunningReply(long,layout:hovered,pose:pose,dark:false)==reply,"icon hover leaves the entire reply unchanged")
    expect(!card.cardControls.tray.isHidden,"tray reveal without moving text")
    let batch=(0..<8).map{sampleRow("scroll-\($0)",4)}
    deliver(batch+[long])
    card.selectGroup(false)
    card.zoneTime=0
    card.update()
    let point=CGPoint(x:195,y:241)
    card.track(point)
    if let front = card.current, let box=card.zones.last(where:{$0.1 == .row(front.id)})?.0 {
      card.track(CGPoint(x:box.midX,y:box.midY))
      pump(0.58)
      let tray = card.cardControls.tray
      let actions = tray.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
      expect(!tray.isHidden && actions.count == 3 && actions.contains { $0.toolTip == "在 Kajo 中标为已读" },
             "explicit read action available on blue cards")
    }
    card.wheel(-Studio.scrollPointsPerCard*2.3,precise:true)
    expect(card.cardControls.tray.isHidden,"scroll dismisses tray")
    let held=card.state.x,focused=card.current?.id
    expect(abs(held-(card.reduced ? 2:2.3))<0.001 && card.settle>0,"precise scroll position")
    if !card.reduced {
      expect(card.under==card.hitAction(point),"stationary pointer follows stack")
      card.tick()
      expect(card.state.x==held,"hold fractional position until snap")
    }
    var incoming=Array(batch.reversed())
    incoming[5].age=12
    deliver(incoming+[long])
    expect(card.current?.id==focused && card.current?.age==12 && abs(card.state.x-held)<0.001,
           "live update preserves fractional position and refreshes visible content")
    card.settle=CACurrentMediaTime()-0.01
    for _ in 0..<18 {card.lastTick=CACurrentMediaTime()-0.06;card.tick()}
    expect(card.state.x==2 && !card.moving && card.clock==nil,"settle snaps and releases display link")
    card.track(nil)
    expect(card.current?.id==focused && card.index==5,"leave restores latest order at the same card")
    card.wheel(-1,precise:false)
    expect(card.state.goal==6,"wheel advances one card")
    card.selectGroup(true)
    expect(card.current?.id==long.id && card.green,"switch to running")
    verifyFolderWindows(lab,deliver:deliver,click:click,check:expect)
    verifyAnswerWindows(lab,deliver:deliver,check:expect)
    verifyReaderWindow(lab,deliver:deliver,check:expect)
    reconcile([])
    print("PASS native search, keyboard, hover actions, bookmark, settings and shared screens=\(NSScreen.screens.count)")
    fflush(stdout);exit(0)
  }
}
