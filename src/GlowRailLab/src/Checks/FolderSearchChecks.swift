import AppKit

private final class ProjectHistoryFixture: HistoryReading {
  let provider: AgentProvider
  private let lock = NSLock()
  private var requested = Set<String>()
  var inspected: Set<String> { lock.withLock { requested } }
  init(_ provider: AgentProvider) { self.provider = provider }
  func snapshot() throws -> [AgentSession] { [] }
  func readHistory(_ batch: HistoryBatch) throws {
    lock.withLock { requested.formUnion(batch.sessions.keys) }
    for id in batch.sessions.keys {
      let doc=HistoryDocument()
      doc.add("first", question:"比较两版的播放记录", reply:"已经检查了播放记录")
      if id == "busy" || id == "outside" || provider == .antigravity {
        doc.add("old",question:"回看潮汐变化",reply:"第一次试验")
        doc.add("new",question:"第二次试验",reply:"已验证潮汐表")
      }
      if id == "stale" {doc.partial=true}
      batch.emit(id,doc)
    }
  }
}

// Native controls, local editor events and fake histories only. The same folder
// name deliberately occurs under two roots with the same keyword in both.
func verifyFolderSearch(_ lab: Lab, deliver: ([Row])->Void,
                        press: (FolderPage, CGPoint)->Void, check: (Bool,String)->Void) {
  let path="/demo/手机/播放器", other="/demo/桌面/播放器"
  let task=CollaborationTask(manager:.kettu,id:"task",title:"协作检查")!
  func row(_ id:String,_ title:String,_ s:Int,_ provider:AgentProvider = .codex,
           root:String = path,role:String?=nil,message:String="测试最近回复") -> Row {
    let phase:AgentPhase = s==5 ? .running:s==0 ? .approval:.completed
    let detail=LiveDetail(provider:provider,nativeID:id,phase:phase,client:.desktop,
      message:message,turnID:"t",read:s==4 ? .unread:.read,cwd:root,
      prompt:"如何恢复播放进度？",progress:s==5 ? .activity(.reading):nil)
    var result=Row(id:provider.rawValue+"/"+id,title:title,dir:root,s:s,a:provider.iconIndex,wait:80,
                   age:1800,live:detail)
    if let role {
      result.project=ProjectBinding(path:root,name:"播放器",agent:provider.rawValue,managers:[.kettu],
        kettuID:nil,tasks:[TaskParticipation(task:task,role:role,order:0,executions:2)])
    } else {
      result.project=ProjectBinding(path:root,name:"播放器",agent:provider.rawValue,managers:[],kettuID:nil)
    }
    return result
  }
  let busy=row("busy","检查同步",5,role:"独立验收")
  let otherAgent=row("agent","预览布局",8,.antigravity)
  let outside=row("outside","潮汐图表",8,root:other)
  var fork=row("fork","潮汐图表的独立分支",8)
  fork.project=nil
  var adjacent=row("adjacent","潮汐图表的其他项目",8)
  adjacent.project=ProjectBinding(path:path,name:"另一项目",agent:"Codex",managers:[],kettuID:nil)
  let rows=[busy,row("approval","确认导出",0),row("unread","未读结果",4),otherAgent,outside,fork,adjacent] +
    (0..<8).map{row("recent\($0)","整理播放清单 \($0)",8)}
  func pump(_ t:TimeInterval=0.04){RunLoop.current.run(until:Date().addingTimeInterval(t))}
  func wait(_ query:SessionSearch) {
    let end=Date().addingTimeInterval(3)
    while query.loading && Date()<end {pump(0.02)}
    check(!query.loading,"scoped history finishes")
  }
  deliver(rows)
  lab.show(.current,pin:true)
  lab.openFolder(ProjectRoot(path,name:"播放器")!)
  guard let page=lab.folderPage else {check(false,"folder search setup");return}
  func toggle() {
    let box=page.searchButton.frame
    check(!page.searchButton.isHidden && box.maxX<413,"project search fits before close")
    press(page,CGPoint(x:box.midX,y:box.midY))
  }
  func select(_ name:String?) {page.filters.select?(name)}
  let codex=ProjectHistoryFixture(.codex), agy=ProjectHistoryFixture(.antigravity)
  let unread=lab.entry.grid.unread
  select("Codex")
  page.scroll.contentView.scroll(to:CGPoint(x:0,y:154))
  let oldY=page.scroll.contentView.bounds.minY
  toggle()
  pump()
  guard let search=page.search,let editor=search.field.currentEditor() as? NSTextView else {
    check(false,"project field accepts keyboard input");return
  }
  search.worker=HistoryWorker(makeReaders:{[codex,agy]})
  check(oldY>0 && lab.panel.isKeyWindow && page.rows.count==11 && page.selectedAgent=="Codex","empty query respects agent")
  let palette=lab.entry.ink
  check(search.field.textColor==palette.title && editor.insertionPointColor==palette.title &&
        editor.selectedTextAttributes[.backgroundColor] as? NSColor == palette.folderSelection,
        "project search uses deck text, cursor and selection")
  func type(_ term:String) {
    editor.selectAll(nil)
    editor.insertText(term,replacementRange:NSRange(location:NSNotFound,length:0))
  }
  type("确认导出")
  check(page.rows.map(\.s)==[0],"approval snapshot is searchable")
  type("未读结果")
  check(page.rows.map(\.s)==[4],"unread snapshot is searchable")
  type("独立验收")
  check(page.rows.map(\.id)==[busy.id],"task role match")
  type("协作检查")
  check(page.rows.map(\.id)==[busy.id],"task title match")
  type("播放进度")
  check(page.rows.count==11,"latest prompt in project across statuses")
  type("整理播放清单")
  check(page.rows.count==8,"older than recent cutoff, same folder only")
  type("潮汐")
  check(page.rows.isEmpty && !page.filters.isHidden && search.loading,"pending search keeps all agent tabs")
  wait(search)
  let expected=Set(["busy","approval","unread"]+(0..<8).map{"recent\($0)"})
  check(codex.inspected==expected && agy.inspected.isEmpty && page.rows==[busy],"history reader only receives selected project and agent")
  check(search.focus(busy)?.count==2 && search.focus(busy)?.hit?.key=="new","newest historical hit on a running card")
  press(page,CGPoint(x:125,y:178))
  check(page.previewID==busy.id,"open matching grouped row")
  guard let next=page.subviews.compactMap({$0 as? NSButton}).first(where:{$0.toolTip=="下一轮匹配" && !$0.isHidden})
    else {check(false,"preview has turn navigation");return}
  next.performClick(nil)
  deliver(rows)
  check(search.focus(busy)?.hit?.key=="old" && page.previewID==busy.id && page.rows.first?.live==busy.live,
        "turn survives refresh without changing native target")
  let updated=row("busy","检查同步",5,role:"独立验收",message:"正在处理新进展")
  deliver([updated]+rows.dropFirst())
  check(search.loading && page.previewID==busy.id && search.focus(updated)?.hit?.key=="old",
        "a progress update keeps the selected history excerpt visible")
  deliver(rows)
  wait(search)
  check(page.previewID==busy.id && search.focus(busy)?.hit?.key=="old","latest snapshot retains turn")
  press(page,CGPoint(x:65,y:130))
  select(nil)
  wait(search)
  check(page.rows==[busy,otherAgent] && agy.inspected==["agent"] &&
        codex.inspected.isDisjoint(with:["outside","fork","adjacent"]),
        "history excludes a homonym, an unassigned fork and a second project at the same root")
  type("无匹配词语")
  wait(search)
  check(page.rows.isEmpty && !page.filters.isHidden && page.search === search,"no results remains interactive")
  let indexed=Row(id:"index",title:"演示索引",dir:path,s:8,a:-1,wait:80,
                  project:ProjectBinding(path:path,name:"播放器",agent:"Pi",managers:[.orca],kettuID:nil))
  deliver(rows+[indexed,row("stale","旧记录",8)])
  wait(search)
  check(!search.loading && page.rows.isEmpty && search.field.toolTip == nil,
        "unavailable auxiliary history is silent and leaves the search interactive")
  select("Pi")
  type("演示索引")
  check(page.rows==[indexed] && !search.loading && search.field.toolTip == nil,
        "index-only projects match by name without requesting history")
  deliver(rows)
  check(page.selectedAgent==nil && page.rows.isEmpty,"departed index entry cannot remain as a stale hit")
  select("Codex")
  type("潮汐")
  wait(search)
  check(lab.entry.grid.unread==unread && page.rows==[busy],"search keeps global counts")
  var detached=busy
  detached.project=nil
  deliver([detached]+rows.dropFirst())
  wait(search)
  check(page.rows.isEmpty && lab.folders.projectForID[busy.id]==nil,
        "removing the binding invalidates the scoped hit even if the working directory did not change")
  deliver(rows)
  wait(search)
  check(page.rows==[busy],"explicit reattachment restores the scoped match")
  editor.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
  check(page.search==nil && !lab.panel.isKeyWindow && page.selectedAgent=="Codex" && page.rows.count==11,
        "Escape restores filtered project and releases keyboard")
  page.scroll.contentView.scroll(to:CGPoint(x:0,y:oldY))
  toggle()
  guard let second=page.search else {check(false,"restart project search");return}
  second.field.stringValue="独立验收"
  second.onChange?(true)
  toggle()
  check(page.scroll.contentView.bounds.minY==oldY && page.search==nil && !lab.panel.isKeyWindow,
        "inner close restores original scroll position")
  toggle()
  page.search?.worker=HistoryWorker(makeReaders:{[codex]})
  page.search?.field.stringValue="潮汐"
  page.search?.onChange?(true)
  let menu=page.menuForFolders()
  if let index=menu.items.firstIndex(where:{($0.representedObject as? ProjectRoot)?.path == other}) {menu.performActionForItem(at:index)}
  pump(0.25)
  check(page.project.path==other && page.search==nil && page.rows==[outside] && !lab.panel.isKeyWindow,
        "changing folders cancels pending query and clears scope")
  lab.closeFolder()
  lab.show(.recent,pin:true)
  lab.beginSearch()
  lab.archive.search?.field.stringValue="整理播放清单"
  lab.filterRecent()
  let recentEditor=lab.archive.search?.field.currentEditor() as? NSTextView
  let previousSelection=recentEditor?.selectedTextAttributes[.backgroundColor] as? NSColor
  let previousCaret=recentEditor?.insertionPointColor
  lab.openFolder(ProjectRoot(path,name:"播放器")!)
  if let nested=lab.folderPage {
    let box=nested.searchButton.frame
    press(nested,CGPoint(x:box.midX,y:box.midY))
    nested.search?.field.stringValue="确认导出"
    nested.search?.onChange?(true)
    check(nested.rows.map(\.s)==[0],"independent nested query")
    press(nested,CGPoint(x:433,y:38))
  }
  check(lab.folderPage==nil && lab.archive.search?.field.stringValue=="整理播放清单" &&
        lab.archive.items.count==8 && lab.panel.isKeyWindow,"outer close restores recent search")
  let restored=lab.archive.search?.field.currentEditor() as? NSTextView
  check(restored != nil && restored?.insertionPointColor==previousCaret &&
        restored?.selectedTextAttributes[.backgroundColor] as? NSColor == previousSelection,
        "closing project search restores the shared editor colours")
  lab.endSearch()
  print("PASS project search scopes, history, states, groups, arrows, nested search, cancel and restoration")
}
