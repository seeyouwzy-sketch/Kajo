import AppKit

private func folderSample(_ id:String,_ path:String,_ state:Int,age:Int=2,agent:Int=0) -> Row {
  var row=Row(id:id,title:"检查播放进度同步 "+id,dir:path,s:state,a:agent,wait:age,minutes:age,age:age,
      live:LiveDetail(provider:.codex,nativeID:id,phase:state==5 ? .running:.completed,
                      client:.desktop,message:"已验证断网恢复，再次连接后从原位置继续播放。",
                      turnID:"t",read:state==4 ? .unread:.read,cwd:path,
                      prompt:"切换设备后能否继续播放？"))
  if let root=ProjectRoot(path,name:(path as NSString).lastPathComponent) {
    row.project=ProjectBinding(path:root.path,name:root.name,agent:row.folderAgent,managers:[],kettuID:nil)
  }
  return row
}

func verifySessionFolders(_ check:(Bool,String)->Void) {
  verifyProjectLinks(check)
  verifyFolderAppearance(check)
  for folder in [false,true] {
    let width:CGFloat=folder ? 206:164
    let y:CGFloat=folder ? 20:19
    for step in 0...100 {
      let shape=SearchShape(CGFloat(step)/100,folder:folder,width:width)
      check(shape.path.contains(CGPoint(x:shape.lens,y:y)),"lens stays inside glass")
      if step==0 {check(!shape.path.contains(CGPoint(x:width+4,y:y)),"separate search button")}
      if step==40 {check(shape.path.contains(CGPoint(x:width+4,y:y)),"glass joins before expansion")}
      if step==100 {
        check(shape.path.contains(CGPoint(x:60,y:y)) != folder,"only project switcher separates")
        check(shape.path.bounds.width==(folder ? 386:399),"search matches field width")
      }
    }
  }
  print("PASS search contour and lens across both transitions")
  let a="/sample/手机/发布/客户端",b="/sample/电脑/发布/客户端"
  let run=folderSample("run",a+"/",5), other=folderSample("other",b,4)
  let rows=[run,other,folderSample("old",a,8,age:4000),folderSample("done",a,4),
            folderSample("ask",a,2),run,folderSample("unknown","",8),
            folderSample("hidden","/sample/.private",8),folderSample("generic","/tmp",5)]
  let folders=SessionFolders(rows)
  let first=ProjectRoot(a,name:"客户端")!,second=ProjectRoot(b,name:"客户端")!
  check(folders.projects==[first,second] && folders.projectForID.count==5,"explicit paths only, duplicate id ignored")
  check(folders.labels[first]=="客户端 · 手机/发布" && folders.labels[second]=="客户端 · 电脑/发布","shortest distinct paths")
  check(folders.sessions(in:first).map(\.id)==["ask","done","run","old"],"all states including old sessions")
  check(folders.sessions(in:second).map(\.id)==["other"],"same name stays separate")
  var sameRoot=folderSample("separate",a,8)
  sameRoot.project=ProjectBinding(path:a,name:"独立项目",agent:"Codex",managers:[],kettuID:nil)
  var fork=folderSample("unassigned-fork",a,8)
  fork.project=nil
  let isolated=SessionFolders([run,sameRoot,fork])
  check(isolated.projects.count==2 && isolated.sessions(in:first).map(\.id)==["run"] &&
        isolated.projectForID["separate"]?.name=="独立项目" && isolated.projectForID[fork.id]==nil &&
        fork.folder.isEmpty && SessionPreferences().recentRows(in:[fork],query:"客户端").isEmpty,
        "different project names at one registered root stay separate, unassigned fork stays ordinary")
  let mock=Row(id:"sample",title:"模拟",dir:"Apps/听潮",s:4,a:0,wait:1)
  check(SessionFolders([mock]).projects.isEmpty && SessionFolders([mock],simulated:true).projects.map(\.path)==["Apps/听潮"],"mock isolation")
  print("PASS folder keys, label collisions, scope and ordering")
}

private func verifyFolderAppearance(_ check:(Bool,String)->Void) {
  for dark in [false,true] {
    let ink=Ink(dark:dark,clarity:GlassClarity(54))
    check(ink.folderSelection.alphaComponent>ink.folderGroup.alphaComponent &&
          ink.folderGroup.alphaComponent>ink.folderHover.alphaComponent,"folder selection remains distinct on hover")
    let colors=dark ? [0xFFCA72,0xFF777B,0x75B5FF,0x65DFAB]:[0x955705,0xC92D3E,0x146ADC,0x007651]
    for (state,index) in [0,0,0,1,2,3,3].enumerated() {
      check(ink.tone(state,folder:true)==rgb(colors[index]),"project status colour \(state)")
    }
  }
  let running=folderSample("active","/sample/App",5,age:3)
  let status=FolderStatus(running,liveMode:true)
  let layout=PreviewLayout(running,liveMode:true,textFooter:status.footer)
  check(status.label=="运行中" && status.detail=="已运行 3 分钟" && status.footer=="运行中 · 3 分钟" &&
        layout.running && layout.lastWidth+layout.stampWidth+14==PreviewLayout.bodyWidth,
        "folder preview keeps its custom text-only running status")
  check(FolderStatus(folderSample("done","/sample/App",4),liveMode:true).label=="待查看" &&
        FolderStatus(folderSample("error","/sample/App",3),liveMode:true).footer=="失败 · 2 分钟前",
        "state labels are separate from time")
  print("PASS folder selection, state colours and isolated card footer")
}

// Runs only in the monitor-free --check-session-ui fixture.
func verifyFolderWindows(_ lab:Lab,deliver:([Row])->Void,click:(NSView,CGPoint)->Void,
                         check:(Bool,String)->Void) {
  let a="/demo/iOS/播放器",b="/demo/安卓/播放器"
  let rows=[folderSample("first",a,4),folderSample("second",b,4),folderSample("third",a,4),
            folderSample("urgent",a,0),folderSample("run",a,5,agent:1),
            folderSample("recent",a,8),folderSample("old",b,8,age:1900)] +
            (0..<6).map{folderSample("item-\($0)",a,8,age:120+$0,agent:4)}
  deliver(rows)
  lab.show(.current,pin:false)
  lab.studio.selectGroup(false)
  lab.studio.aim(0,immediate:true)
  let initial=lab.studio.current?.id
  func enter(_ id:String,_ path:String) {
    // Compare the same resting pose, independently of the 220ms group transition.
    let deck=lab.deck
    deck.zoneTime=0
    deck.update()
    guard let target=lab.folders.projectForID[id],target.path==path else{check(false,"missing binding");return}
    let action=Action.folder(id,target)
    guard let rect=lab.deck.zones.last(where:{$0.1==action})?.0 else{check(false,"missing folder hit target");return}
    let point=CGPoint(x:rect.midX,y:rect.midY)
    check(lab.deck.hitAction(point)==action,"folder wins over opening the card")
    let frame=deck.zones.last(where:{$0.1 == .row(id)})?.0
    let selected=deck.current?.id
    deck.track(point)
    deck.update(followPointer:true)
    check(deck.under==action && deck.current?.id==selected && lab.folderPage==nil,
          "project hover never opens a page or changes selection")
    check(deck.zones.last(where:{$0.1==action})?.0==rect && deck.zones.last(where:{$0.1 == .row(id)})?.0==frame,
          "project hover keeps both the card and its target in place")
    click(lab.deck,point)
    check(lab.folderPage?.project==target && lab.deck.isHidden,"card enters folder")
  }
  func press(_ page:FolderPage,_ point:CGPoint) {
    guard let button=page.hitTest(page.convert(point,to:page.superview)) as? NSButton else{
      check(false,"folder control hit target");return
    }
    button.performClick(nil)
  }
  enter("second",b)
  guard let page=lab.folderPage else{return}
  check(page.rows.count==2,"selected folder count \(page.rows.count)")
  check(!lab.panel.isKeyWindow,"no keyboard capture")
  check(lab.entry.grid.unread==3,"global unread count \(lab.entry.grid.unread)")
  let menu=page.menuForFolders()
  check(menu.items.count==2 && menu.items[1].state == .on,"switcher selection")
  menu.performActionForItem(at:0)
  check(page.project.path==a && page.rows.count==11 && page.rows.first?.urgent==true,"switch to folder across states")
  check(page.scroll.documentView!.frame.height>page.scroll.contentSize.height,"long folder scrolls")
  func move(_ x:CGFloat,_ y:CGFloat) {
    let event=NSEvent.mouseEvent(with:.mouseMoved,location:page.convert(CGPoint(x:x,y:y),to:nil),
      modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:lab.panel.windowNumber,
      context:nil,eventNumber:1,clickCount:0,pressure:0)!
    page.mouseMoved(with:event)
  }
  func overRow(_ index:Int)->Bool {
    guard let button=page.hoveredButton,button.superview === page.scroll.documentView else{return false}
    return button.frame.minY==CGFloat(index)*button.frame.height && !button.visibleRect.isEmpty
  }
  move(120,170)
  check(overRow(1),"hover second row")
  let originalHover=page.hoveredButton
  page.scroll.contentView.scroll(to:CGPoint(x:0,y:115))
  check(overRow(2) && page.hoveredButton !== originalHover,"stationary pointer follows partial scroll")
  let scrolledHover=page.hoveredButton
  for _ in 0..<4 {
    deliver(rows)
    check(page.hoveredButton === scrolledHover,"refresh keeps the same hover target")
  }
  page.scroll.contentView.scroll(to:.zero)
  check(page.hoveredButton === originalHover,"reverse scroll restores hover")
  move(433,38)
  check(page.hoveredButton?.superview === page,"header replaces row hover")
  move(120,66)
  check(page.hoveredButton==nil,"no hover between header and list")
  move(120,170)
  press(page,CGPoint(x:120,y:116))
  check(page.previewID=="urgent" && page.scroll.isHidden,"preview stays in Kajo")
  let previewBox=DeckPose(0,anchor:267).frame
  func jumpTip(_ x:CGFloat,_ y:CGFloat)->String {
    page.jumpTips.view(page,stringForToolTip:0,point:CGPoint(x:previewBox.minX+x,y:previewBox.minY+y),userData:nil)
  }
  check(jumpTip(34,31).contains("打开会话") && jumpTip(50,39).isEmpty && jumpTip(173,82).isEmpty &&
        jumpTip(340,152).isEmpty,"folder preview limits Desktop tooltip to its icon")
  check(page.hoveredButton==nil,"hidden list cannot keep hover")
  press(page,CGPoint(x:65,y:130))
  check(page.previewID==nil && !page.scroll.isHidden,"back to results")
  check(jumpTip(34,31).isEmpty,"closing preview removes the tooltip from the list")
  check(page.hoveredButton === originalHover,"return rechecks stationary pointer")
  page.onMove?(nil)
  check(page.hoveredButton==nil,"leaving the window clears hover")
  page.scroll.contentView.scroll(to:CGPoint(x:0,y:146))
  press(page,CGPoint(x:120,y:116))
  check(page.previewID=="third","preview row at scrolled position")
  deliver([folderSample("incoming",a,0)]+rows)
  check(page.previewID=="third","insertion keeps preview on same session")
  press(page,CGPoint(x:65,y:130))
  check(page.scroll.contentView.bounds.minY==219,"preserve visible row through insertion")
  lab.hover(.recent)
  check(lab.over==nil && lab.active == .current && lab.folderPage===page,"hover cannot replace folder")
  press(page,CGPoint(x:433,y:38))
  check(lab.folderPage==nil && !lab.pinned && lab.studio.current?.id==initial && lab.studio.shown,"close restores original deck")
  lab.studio.selectGroup(true)
  enter("run",a)
  if let running=lab.folderPage {
    press(running,CGPoint(x:120,y:116))
    press(running,CGPoint(x:433,y:38))
  }
  check(lab.folderPage==nil && lab.studio.green && lab.studio.current?.id=="run","close from preview restores running group")
  lab.displays?.updateSessions { $0.toggleBookmark("third") }
  lab.show(.marked,pin:true)
  enter("third",a)
  lab.closeFolder()
  check(lab.marked.shown && lab.marked.current?.id=="third" && lab.pinned,"bookmark restored")
  lab.displays?.updateSessions { $0.toggleBookmark("third") }
  lab.show(.recent,pin:true)
  lab.beginSearch()
  lab.archive.search?.field.stringValue="old"
  lab.filterRecent()
  enter("old",b)
  lab.closeFolder()
  check(lab.archive.search?.field.stringValue=="old" && lab.archive.current?.id=="old" && lab.pinned,"query retained")
  lab.endSearch()
  lab.show(.urgent,pin:true)
  lab.deck.aim(0,immediate:true)
  enter("incoming",a)
  deliver([rows[1]])
  check(lab.folderPage?.rows.isEmpty==true,"folder stays open when last request disappears")
  lab.closeFolder()
  check(lab.active == .current && lab.pinned,"unavailable lane falls back to current")
  let root=ProjectRoot(a,name:"跨 Agent 测试")!
  let nativeID=UUID().uuidString.lowercased()
  let kettu=SessionBinding(manager:.kettu,localID:UUID().uuidString,provider:"codex",nativeID:nativeID,
                           root:root,worktree:"/sample/tree",title:nil,updated:1)!
  let orca=SessionBinding(manager:.orca,localID:UUID().uuidString,provider:"claude",nativeID:nativeID,
                          root:root,title:"同名会话",updated:1)!
  let now=Date()
  let native=AgentSession(provider:.codex,id:nativeID,client:.desktop,title:"同名会话",cwd:"/sample/tree",
                          turnID:"turn",phase:.running,message:"进行中",read:.unknown,started:now,updated:now)
  let joined=ProjectLinks(managed:[kettu,orca]).rows([native],now:now)
  deliver(joined)
  lab.studio.selectGroup(true)
  lab.studio.aim(0,immediate:true)
  enter("Codex/"+nativeID,a)
  if let mixed=lab.folderPage {
    check(mixed.rows.count==2 && mixed.rows.map(\.agent)==["Codex","Claude"],"shared folder, two agents")
    press(mixed,CGPoint(x:120,y:220))
    check(mixed.previewID==orca.key && mixed.rows.last?.projectAction=="打开 Orca","index-only preview")
    deliver(joined)
    check(mixed.previewID==orca.key,"index-only preview survives refresh")
    press(mixed,CGPoint(x:65,y:130))
    press(mixed,CGPoint(x:120,y:152))
    check(mixed.previewID==kettu.key && mixed.rows.first?.projectAction=="打开 KETTU","native Kettu preview")
    lab.closeFolder()
  }
  let example=ProjectRoot("/demo/SessionSidebar",name:"SessionSidebar")!
  let task=CollaborationTask(manager:.kettu,id:"fixture",title:"项目列表交互")!
  func exampleRow(_ provider:AgentProvider,_ title:String,_ phase:AgentPhase,_ minutes:Int,
                  role:String?=nil,step:Int=0,executions:Int=1)->Row {
    let id=UUID().uuidString.lowercased()
    let date=now.addingTimeInterval(-Double(minutes*60))
    let session=AgentSession(provider:provider,id:id,client:.desktop,title:title,cwd:example.path,
      turnID:"sample",phase:phase,message:"预览项目内的会话",read:phase == .completed && minutes==4 ? .unread:.read,
      started:date,updated:date)
    guard var item=SessionBinding(manager:.kettu,localID:UUID().uuidString,provider:provider.rawValue,
      nativeID:id,root:example,title:title,updated:1) else {
        check(false,"known provider must be eligible for binding")
        return session.row(now:now)
    }
    if let role {item.tasks=[TaskParticipation(task:task,role:role,order:step,executions:executions)]}
    return ProjectLinks(managed:[item]).rows([session],now:now)[0]
  }
  let demoRows=[
    exampleRow(.codex,"会话摘要展示",.running,2),
    exampleRow(.antigravity,"检查切换与滚动",.completed,4,role:"独立验收",step:1,executions:3),
    exampleRow(.codex,"修复列表位置",.running,5,role:"问题修复",step:2,executions:3),
    exampleRow(.codex,"项目列表交互",.completed,8),
    exampleRow(.minimax,"产品体验评审",.completed,14),
    exampleRow(.codex,"接入项目筛选",.completed,19,role:"开发实现",step:0)]
  deliver(demoRows)
  lab.openFolder(example)
  guard let project=lab.folderPage else {check(false,"open grouped project");return}
  func selectAgent(_ index:Int) {
    let buttons=project.filters.subviews.compactMap{$0 as? FolderButton}.sorted{$0.frame.minX<$1.frame.minX}
    guard buttons.indices.contains(index) else {check(false,"agent control");return}
    let origin=buttons[index].frame
    press(project,project.convert(CGPoint(x:origin.midX,y:origin.midY),from:project.filters))
  }
  check(project.rows.count==6 && project.rows.compactMap{$0.primaryTask?.role}==["开发实现","独立验收","问题修复"],
        "workflow order, ordinary sessions and deduplication")
  check(project.filters.visibleAgents==["Codex","Antigravity","MiniMax"],"agent filters")
  check(project.scroll.frame.maxY<=project.bounds.maxY,"content fits the project panel")
  lab.displays?.receive(Feed(visible:demoRows,dark:true,closed:true,replace:false,slow:false))
  check(project.rows.count==6 && project.selectedAgent==nil,"appearance change keeps the list")
  lab.panel.displayIfNeeded()
  deliver(demoRows)
  let pendingCount=lab.entry.grid.unread
  selectAgent(1)
  check(project.selectedAgent=="Codex" && project.rows.count==4 && project.rows.allSatisfy{$0.agent=="Codex"},
        "Codex task and ordinary rows")
  selectAgent(2)
  check(project.selectedAgent=="Antigravity" && project.rows.count==1,"agent with only task sessions")
  press(project,CGPoint(x:109,y:180))
  check(project.previewID==demoRows[1].id,"filtered preview")
  deliver(demoRows.reversed())
  check(project.previewID==demoRows[1].id && project.selectedAgent=="Antigravity","keep filter and preview on refresh")
  press(project,CGPoint(x:65,y:130))
  selectAgent(3)
  check(project.selectedAgent=="MiniMax" && project.rows.count==1 && project.rows[0].primaryTask==nil,"ordinary sessions only")
  check(lab.entry.grid.unread==pendingCount,"project filters leave the global feed intact")
  selectAgent(0)
  check(project.selectedAgent==nil && project.rows.count==6,"all agents restores every row")
  let many=AgentProvider.allCases.map{exampleRow($0,"模拟会话",.completed,15)}
  deliver(many)
  check(!project.filters.overflow.isEmpty,"long filter strip has an overflow menu")
  let hidden=project.filters.overflow.first
  if hidden != nil {project.filters.overflowMenu().performActionForItem(at:0)}
  check(project.selectedAgent==hidden && project.rows.count==1 && project.filters.visibleAgents.contains(hidden ?? ""),
        "overflow selection is visible")
  deliver(many.filter{$0.agent != hidden})
  check(project.selectedAgent==nil && project.rows.count==many.count-1,"unavailable agent falls back to all")
  deliver(demoRows+many)
  project.scroll.contentView.scroll(to:CGPoint(x:0,y:235))
  let before=project.scroll.contentView.bounds.minY
  let inserted=exampleRow(.codex,"新步骤",.completed,9,role:"复核",step:3)
  deliver([inserted]+demoRows+many)
  check(project.scroll.contentView.bounds.minY==before+60,"task insertion preserves the visible ordinary row")
  selectAgent(1)
  deliver(demoRows+[folderSample("different",b,4)])
  let menu2=project.menuForFolders()
  if let n=menu2.items.firstIndex(where:{($0.representedObject as? ProjectRoot)?.path == b}) {menu2.performActionForItem(at:n)}
  check(project.project.path==b && project.selectedAgent==nil && project.rows.count==1,"switching projects clears filters")
  lab.closeFolder()
  print("PASS grouped task roles, agent tabs, overflow, scoped counts, preview and scrolling")
  verifyFolderSearch(lab,deliver:deliver,press:press,check:check)
  lab.show(nil)
  print("PASS native folder entry, switching, preview, hover, scrolling, refresh, close and search restore")
}
