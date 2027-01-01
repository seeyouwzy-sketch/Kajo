import AppKit
import SQLite3

func verifyReaderModel(_ check:(Bool,String)->Void) {
  let opening=ReaderMotion(start:0,from:0,opening:true)
  let reverse=ReaderMotion(start:0,from:opening.progress(0.19),opening:false)
  check(reverse.progress(0)==opening.progress(0.19) && reverse.progress(1)==0,"continuous reader reversal")
  for count in [1,2,8] {
    for i in 0..<count {
      let origin=DeckPose(0,anchor:DeckPose.anchor(at:CGFloat(i),count:count,headroom:18)).frame
      for j in 0...60 {
        let frame=ReaderMotion.frame(origin,progress:opening.progress(Double(j)/120))
        check(frame.contains(origin) && frame.minY>=100 && frame.maxY<=492.1 &&
              frame.width==origin.width,"reader retains hover area and clears section labels")
      }
    }
  }
  let host=CALayer(),cursor=ReplyCaret()
  cursor.place(in:host,at:CGPoint(x:80,y:75),dark:false,animated:true)
  let blink=cursor.layer.animation(forKey:"blink") as? CABasicAnimation
  check(blink?.duration==0.48 && blink?.autoreverses==true && ((blink?.toValue as? NSNumber)?.doubleValue ?? 0)>0 &&
        cursor.layer.bounds.height>cursor.layer.bounds.width*4,"persistent fast caret")
  cursor.place(in:host,at:CGPoint(x:90,y:75),dark:true,animated:false)
  check(cursor.layer.animationKeys()?.isEmpty != false && cursor.layer.position.x==90,"static reduced-motion caret")
  cursor.remove()
  check(cursor.layer.superlayer==nil,"caret removed on finish")
  let prior=TurnAnswer([.init(id:"a",text:"保留长文本"),.init(id:"b",text:"修订旧版本")],partial:false)
  let before=TurnAnswer([.init(id:"a",text:"保留"),.init(id:"b",text:"修订旧版本")],partial:true)
  let after=TurnAnswer([.init(id:"a",text:"保留"),.init(id:"b",text:"修订"),.init(id:"c",text:"新增")],partial:true)
  check(prior.updating(after,previous:before).text=="保留长文本\n\n修订\n\n新增","stream revision and backfilled prefix")

  let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer {try? FileManager.default.removeItem(at:dir)}
  do {
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    let id=UUID().uuidString,now=Int(Date().timeIntervalSince1970)
    let long=String(repeating:"本轮文字",count:1200)+"末尾"
    func database(_ name:String,_ sql:String) throws {
      var db:OpaquePointer?
      defer{sqlite3_close(db)}
      guard sqlite3_open(dir.appendingPathComponent(name).path,&db)==SQLITE_OK,
            sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else{throw SourceIssue.incompatible}
    }
    try database("state_5.sqlite","""
      CREATE TABLE threads(id,source,originator,rollout_path,updated_at,title,name,cwd,archived,thread_source);
      INSERT INTO threads VALUES ('\(id)','vscode','codex-tui','sessions/test.jsonl',\(now),'title','title','/test',0,'user');
      """)
    let messages=(0..<40).map{ i in
      "INSERT INTO thread_items VALUES ('\(id)','active','agentMessage','{\"id\":\"m\(i)\",\"text\":\"\(i==39 ? long:String(i))\"}',\(i+2),\(now*1000));"
    }.joined()
    try database("thread_history_1.sqlite","""
      CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,status,started_at,completed_at);
      CREATE TABLE thread_items(thread_id,turn_id,item_type,item_json,rollout_ordinal,created_at_ms);
      INSERT INTO thread_turns VALUES ('\(id)','old',0,'completed',10,20),('\(id)','active',1,'inProgress',\(now),NULL);
      INSERT INTO thread_items VALUES ('\(id)','old','agentMessage','{"text":"old"}',0,10),
        ('\(id)','active','agentMessage','{"text":"hidden","phase":"analysis"}',1,10),
        ('\(id)','active','commandExecution','{"text":"tool"}',42,10),
        ('\(id)','active','agentMessage','{"delivery":"async","questions":[{}],"text":"question"}',43,10);
      \(messages)
      """)
    guard let history=try CodexHistory(home:dir),let latest=try history.latest(id) else {
      check(false,"reader fixture");return
    }
    let row=AgentSession(provider:.codex,id:id,client:.cli,title:"example",cwd:"",turnID:"active",
      phase:.running,message:latest.message,read:.unknown,started:nil,updated:Date(),messageID:"m39").row(now:Date())
    let full=TurnAnswer.codex(row,live:row.live!,turn:"active",home:dir,cancelled:{false})
    check(latest.message.count==4000 && latest.replies.messages.count==32 &&
          full?.parts.count==40 && full?.parts.last?.text==long && full?.parts.first?.text=="0",
          "read one full public turn beyond 32 items and 4000 characters")
    let cancelled=try history.publicReplies(id,turnID:"active",cancelled:{true})
    let again=try history.latest(id)
    check(cancelled.isEmpty && again?.message==latest.message,"cancelled reader does not widen polling")
    let log=dir.appendingPathComponent("fixture.jsonl")
    var lines=[#"{"type":"event_msg","payload":{"type":"task_started","turn_id":"active"}}"#]
    for i in 0..<40 {
      let text=i==39 ? long:"item \(i)"
      lines.append(#"{"type":"response_item","payload":{"type":"message","role":"assistant","id":"m\#(i)","phase":"commentary","content":[{"type":"output_text","text":"\#(text)"}]}}"#)
    }
    try (lines.joined(separator:"\n")+"\n").write(to:log,atomically:true,encoding:.utf8)
    let compact=CodexRollout().read(log),expanded=CodexRollout(expandedTurn:"active").read(log)
    check(compact.message.count==4000 && compact.replies.messages.count==32 &&
          expanded.message==long && expanded.replies.messages.count==40,"one-turn log fallback keeps the live reader bounded")
    // A finished turn in the rollout can remain newer than the last
    // paginated turn for longer than a minute. Test both cold and warm reads.
    try database("thread_history_1.sqlite","""
      UPDATE thread_turns SET status='completed',completed_at=\(now-600) WHERE turn_id='active';
      """)
    try database("state_5.sqlite","UPDATE threads SET updated_at=\(now-180)")
    let logs=dir.appendingPathComponent("sessions")
    try FileManager.default.createDirectory(at:logs,withIntermediateDirectories:true)
    let event=logs.appendingPathComponent("test.jsonl")
    let fixture=[
      #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"fresh","started_at":\#(now-210)}}"#,
      #"{"type":"event_msg","payload":{"type":"item_completed","turn_id":"fresh","item":{"type":"UserMessage","content":[{"type":"text","text":"ok"}]}}}"#,
      #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"fresh","completed_at":\#(now-180),"last_agent_message":"\#(long)"}}"#
    ]
    try (fixture.joined(separator:"\n")+"\n").write(to:event,atomically:true,encoding:.utf8)
    let adapter=CodexAdapter(home:dir)
    for _ in 0..<2 {
      guard let current=try adapter.snapshot().first?.row(now:Date()),let detail=current.live else{
        check(false,"missing stale-page fixture");return
      }
      let text=TurnAnswer.codex(current,live:detail,turn:"fresh",home:dir,cancelled:{false})
      check(detail.turnID=="fresh" && detail.prompt=="ok" && current.liveMessage.count==4000 &&
            text?.text==long && text?.parts.count==1,"newer completed rollout survives stale page and expands")
    }
  } catch {check(false,"reader fixture failed")}
  print("PASS reader geometry, cursor, turn isolation and full-length public messages")
}

func verifyReaderWindow(_ lab:Lab,deliver:([Row])->Void,check:(Bool,String)->Void) {
  guard lab.monitor==nil else{check(false,"reader fixture must stay offline");return}
  let now=Date(),deck=lab.studio
  let long=(1...35).map{"第 \($0) 段，核对滚动位置和消息末尾的光标。"}.joined(separator:"\n")
  func row(_ id:String,_ text:String,phase:AgentPhase = .running,turn:String="one")->Row {
    AgentSession(provider:.codex,id:id,client:.desktop,title:"展开阅读",cwd:"",turnID:turn,
      phase:phase,message:text,read:.unread,started:now.addingTimeInterval(-900),updated:now,
      prompt:"检查回复展开后能不能滚动。",messageID:"reply").row(now:now)
  }
  func pump(_ t:TimeInterval){RunLoop.current.run(until:Date().addingTimeInterval(t))}
  lab.show(nil)
  let one=row("run",long),done=row("done","结果",phase:.completed)
  deliver([one,done])
  lab.show(.current,pin:true)
  deck.selectGroup(true)
  pump(0.36)
  let compact=deck.reader.frame
  let center=CGPoint(x:compact.midX,y:compact.midY)
  deck.wheel(-41,precise:true);deck.dragSwipe(one.id,78)
  check(!deck.moving && deck.swipeID==nil && deck.state.x==0,"single running card ignores empty gestures")
  deck.track(center);pump(0.56)
  let tray=deck.cardControls.tray
  check(!tray.isHidden && !deck.reader.active,"actions precede reading")
  deck.track(CGPoint(x:tray.frame.midX,y:tray.frame.midY));pump(0.4)
  check(!deck.reader.active,"toolbar cancels dwell")
  deck.track(center);pump(1.48)
  guard let reader=deck.reader.view else{check(false,"hover opens reading");return}
  check(deck.reader.progress==1 && deck.reader.frame.contains(compact) && reader.limit>400 &&
        reader.following && abs(reader.limit-reader.offset)<1 && reader.text==long &&
        !lab.panel.isKeyWindow,"expanded full text, nonactivating follow")
  deck.wheel(170,precise:true)
  let held=reader.offset
  check(!reader.following && !reader.latest.isHidden && held>0,"scroll within answer")
  let returnPoint=reader.convert(CGPoint(x:reader.latest.frame.midX,y:reader.latest.frame.midY),to:deck.superview)
  check(deck.hitTest(returnPoint)===reader.latest,"return control cannot open the session")
  let appended=row("run",long+"\n追加的公开文字。")
  deliver([row("other","另一条"),appended,done])
  check(deck.current?.id==one.id && deck.reader.view===reader && reader.offset==held &&
        reader.latest.title=="有新内容" && reader.text.hasSuffix("公开文字。"),"hold text across arrival and reordered cards")
  deck.wheel(9999,precise:true)
  check(reader.offset==0 && deck.index==0 && !deck.moving,"reader edge does not page")
  reader.latest.performClick(nil)
  check(reader.following && reader.latest.isHidden && abs(reader.offset-reader.limit)<1,"return to new end")
  let next=appended.liveMessage+"后续内容与光标同步。"
  deliver([row("other","另一条"),row("run",next),done])
  pump(0.51)
  check(reader.text==next && reader.following && abs(reader.offset-reader.limit)<1,"append follows the visible tail")
  if !deck.reduced {
    deck.track(nil);pump(0.16)
    deck.track(center);pump(0.55)
    check(deck.reader.progress==1 && deck.reader.view===reader,"re-enter while closing")
  }
  deck.track(nil);pump(0.42)
  check(!deck.reader.active && deck.clock==nil && deck.current?.id==one.id,"leave collapses without changing reading target")
  deck.aim(0,immediate:true)
  deck.wheel(8,precise:true)
  check(!deck.moving,"no bounce at first row")
  deck.wheel(-Studio.scrollPointsPerCard,precise:true);pump(0.28)
  check(deck.index==1,"multi-card gesture still pages")
  deck.wheel(-8,precise:true)
  check(!deck.moving,"no bounce at last row")
  deck.track(CGPoint(x:deck.reader.frame.midX,y:deck.reader.frame.midY));pump(1.00)
  check(deck.reader.active,"second card expands")
  deliver([row("run","完成",phase:.completed),done])
  check(!deck.reader.active && deck.pending.contains{$0.id==one.id} && !deck.green,"completion exits reading and enters unread")
  // The source can append beyond the live prefix without changing a single
  // byte of the snapshot. Only the expanded reader should fetch the rest.
  let prefix=String(repeating:"检查",count:2000)
  final class Fixture {
    var loads=0
    func read(_ item:Row,_ cancelled:()->Bool)->TurnAnswer? {
      loads+=1
      let suffix=loads==1 ? "开头":"开头和新结尾"
      return TurnAnswer([.init(id:"reply",text:item.liveMessage+suffix)],partial:false)
    }
  }
  let fixture=Fixture()
  deck.reader.load={fixture.read($0,$1)}
  defer {deck.reader.load=nil}
  deliver([row("wide",prefix)])
  deck.selectGroup(true);pump(0.4)
  deck.track(CGPoint(x:deck.reader.frame.midX,y:deck.reader.frame.midY))
  pump(1.47)
  guard let loaded=deck.reader.view else{check(false,"backfill opened");return}
  check(loaded.text==prefix+"开头" && loaded.following,"async scoped backfill")
  deck.wheel(85,precise:true)
  let anchor=loaded.offset
  pump(1.36)
  check(loaded.text==prefix+"开头和新结尾" && loaded.offset==anchor && loaded.latest.title=="有新内容",
        "beyond-prefix refresh keeps the reader anchored")
  deliver([row("wide","新轮次",turn:"two")])
  check(!deck.reader.active && deck.reader.view==nil,"turn change releases old text")
  deck.reader.load=nil
  deck.track(center);pump(1.0)
  check(!deck.reader.active && deck.reader.frame.height==171,"short reply does not grow empty glass")
  deck.track(nil)
  lab.show(nil)
  print("PASS native reader hover, tray, wheel, live anchor, collapse and completion")
  verifyStaticReaders(lab,deliver:deliver,check:check)
}

private func verifyStaticReaders(_ lab:Lab,deliver:([Row])->Void,check:(Bool,String)->Void) {
  let now=Date()
  let long=(1...32).map{"回答中的第 \($0) 段。长回复需要可以上下滚动。"}.joined(separator:"\n")
  func card(_ name:String,_ phase:AgentPhase,_ read:ReadState)->Row {
    var row=AgentSession(provider:.codex,id:name,client:.desktop,title:"核对卡片",cwd:"",turnID:"turn",
      phase:phase,message:long,read:read,started:now,updated:now,prompt:"ok").row(now:now)
    row.project=ProjectBinding(path:"/sample/Reader",name:"Reader",agent:"Codex",managers:[],kettuID:nil)
    return row
  }
  let pending=card("finished",.completed,.unread),recent=card("older",.completed,.read)
  let failed=card("failure",.failed,.unread)
  let rows=[pending,recent,failed]
  func pump(_ t:TimeInterval) {RunLoop.current.run(until:Date().addingTimeInterval(t))}
  func hover(_ deck:Studio) {
    let box=deck.reader.frame
    deck.track(CGPoint(x:box.midX,y:box.midY))
    pump(1.5)
  }
  deliver(rows)
  lab.displays?.updateSessions{$0.toggleBookmark(recent.preferenceID)}
  for lane in [Lane.current,.recent,.marked,.urgent] {
    lab.show(lane,pin:true)
    let deck=lab.deck
    deck.zoneTime=0;deck.update()
    guard let row=deck.current else{check(false,"missing static card");return}
    let initial=deck.reader.frame
    hover(deck)
    guard let view=deck.reader.view else{check(false,"static hover \(lane)");return}
    check(deck.reader.active && view.text==long && view.latest.isHidden && abs(view.offset)<0.6 &&
          deck.reader.frame.contains(initial) && !lab.panel.isKeyWindow,"static reader starts at top \(lane)")
    deck.wheel(-110,precise:true)
    let held=view.offset
    deliver(rows)
    check(held>0 && abs(view.offset-held)<0.6 && deck.current==row && lab.studio.pending.contains(pending),
          "reading and refresh preserve receipt and offset \(lane)")
    deck.track(nil);pump(0.42)
    check(!deck.reader.active && deck.reader.view==nil,"static reader collapses \(lane)")
  }
  lab.displays?.updateSessions{$0.toggleBookmark(recent.preferenceID)}
  lab.show(.recent,pin:true)
  let deck=lab.archive
  lab.beginSearch()
  guard let search=deck.search else{check(false,"missing reader search");return}
  let fixture=FixtureHistory()
  search.worker=HistoryWorker(makeReaders:{[fixture]})
  search.field.stringValue="四张图"
  lab.filterRecent();pump(0.45)
  hover(deck)
  guard let hit=deck.reader.view else{check(false,"missing historical reader");return}
  check(hit.text.hasPrefix("前面的文字") && hit.text.contains("补充说明") && !hit.text.contains("回答中的第") &&
        hit.offset>0 && !deck.cardControls.counter.isHidden && fixture.requests==1,
        "expanded historical match uses the selected cached turn and preserves navigation")
  search.step(recent.id,by:1)
  check(deck.reader.view==nil && search.focus(recent)?.hit?.key=="one","paging drops old text")
  deck.track(nil)
  lab.endSearch()
  guard let project=recent.project?.root else{check(false,"missing fixture project");return}
  lab.openFolder(project)
  guard let page=lab.folderPage,
        let button=page.scroll.documentView?.subviews.compactMap({$0 as? FolderButton}).first else{
    check(false,"missing project reader target");return
  }
  button.performClick(nil)
  let box=page.reader.frame
  page.onMove?(CGPoint(x:box.midX,y:box.midY))
  pump(1.52)
  check(page.reader.active && page.reader.view?.text==long && page.reader.frame.maxY<=488,
        "project detail expands without leaving its panel")
  page.onMove?(nil);pump(0.42)
  check(page.reader.view==nil,"project reader dismisses")
  lab.show(nil)
  print("PASS completed, recent, marked, failed, historical and project readers")
}
