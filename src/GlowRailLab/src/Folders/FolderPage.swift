import AppKit

extension Ink {
  private var contrast:NSColor {dark ? .white:.black}
  var folderSelection:NSColor {contrast.withAlphaComponent(dark ? 0.20:0.116)}
  var folderGroup:NSColor {contrast.withAlphaComponent(dark ? 0.09:0.059)}
  var folderHover:NSColor {contrast.withAlphaComponent(dark ? 0.065:0.045)}
  var folderDivider:NSColor {contrast.withAlphaComponent(dark ? 0.14:0.125)}
}

// Use the same status words in the list and the detail. Only the words carry
// state colour. Dates, durations and hit counts are secondary information.
struct FolderStatus {
  let label:String
  let detail:String
  let footer:String

  init(_ row:Row,liveMode:Bool,focus:SearchFocus?=nil) {
    let stamp=row.stamp(liveMode:liveMode)
    let current=focus?.stamp(stamp) ?? stamp
    let parts=current.components(separatedBy:" · ")
    switch row.s {
    case 4:label="待查看"
    case 5,6:label="运行中"
    case 8:label="最近"
    default:label=row.status
    }
    let last=parts.last ?? ""
    let time=row.s==3 && last.hasSuffix("前失败") ? String(last.dropLast(2)):last
    // Keep the full read receipt or interruption reason in a recent preview.
    let hasTime=time != label && !time.isEmpty
    footer=row.s==8 ? current:hasTime ? label+" · "+time:label
    if !hasTime {detail=""}
    else if (5...6).contains(row.s),focus?.hit==nil {detail="已运行 "+time}
    else {detail=time}
  }
}

extension Lab {
  // Preserve the live deck underneath the page, including its lane, selection,
  // pin and any current text query. The rail continues to use the global feed.
  func openFolder(_ project:ProjectRoot) {
    guard testing,folderPage==nil,folders.rows[project] != nil else{return}
    hoverWork?.cancel();over=nil
    deck.stop()
    let page=FolderPage(lab:self,project:project)
    (panel as? SessionPanel)?.editingSearch=false
    if archive.search != nil {panel.makeFirstResponder(nil)}
    if panel.isKeyWindow {panel.resignKey()}
    folderPage=page
    deck.isHidden=true
    host.addSubview(page)
    page.refresh()
  }

  func closeFolder(returning:Bool=true) {
    guard let page=folderPage else{return}
    page.reader.reset()
    page.endSearch(restore:false)
    page.jumpTips.install([],in:page)
    page.removeFromSuperview()
    folderPage=nil
    deck.isHidden=false
    if let search=archive.search {
      (panel as? SessionPanel)?.editingSearch=true
      if returning && page.wasEditing {
        panel.makeKey()
        panel.makeFirstResponder(search.field)
      }
    }
    guard returning else{return}
    if (active == .urgent && entry.groups[0].isEmpty) || (active == .marked && !entry.hasBookmarks) {
      show(.current,pin:pinned)
    } else {
      sync()
    }
  }
}

final class FolderButton:NSButton {
  var paint:((FolderButton)->Void)?
  var invoke:(()->Void)?
  override var isFlipped:Bool {true}
  override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
  init(_ label:String) {
    super.init(frame:.zero)
    isBordered=false
    title=""
    setAccessibilityLabel(label)
    target=self;action=#selector(activate)
  }
  required init?(coder:NSCoder) {fatalError()}
  override func draw(_ dirtyRect:NSRect){paint?(self)}
  @objc private func activate(){invoke?()}
}

private final class FolderHeading:NSView {
  var paint:(()->Void)?
  override var isFlipped:Bool {true}
  override func draw(_ dirtyRect:NSRect){paint?()}
}

final class FolderPage:HoverView,CardReaderHost {
  private unowned let lab:Lab
  lazy var reader=CardReader(self)
  var readingLab:Lab {lab}
  var readingRow:Row? {
    guard lab.isLive,let previewID else{return nil}
    return rows.first{$0.id==previewID}
  }
  var readingSearch:SessionSearch? {search}
  var readingTools:NSView? {nil}
  func redrawReader(){refresh()}
  func readerClosed(){}
  override func scrollWheel(with e:NSEvent) {
    if reader.active,let view=reader.view {
      view.scroll(e.hasPreciseScrollingDeltas ? e.scrollingDeltaY:e.scrollingDeltaY*21)
    } else if previewID==nil {super.scrollWheel(with:e)}
  }
  private(set) var project:ProjectRoot
  private(set) var rows=[Row]()
  private(set) var previewID:String?
  let wasEditing:Bool
  let scroll=NSScrollView()
  private let document=GlassHost()
  private let glass=GlassPool(clipped:false)
  private let picker=FolderButton("切换项目")
  let searchButton=FolderButton("搜索此项目")
  private(set) var search:SessionSearch?
  private var restoreEditor:(()->Void)?
  private let pager=MatchPager()
  private let close=FolderButton("关闭项目，返回原会话")
  private let back=FolderButton("返回项目列表")
  private let open=FolderButton("打开会话")
  let jumpTips=CodexJumpTips()
  private var buttons=[String:FolderButton]()
  let filters=FolderFilters()
  private(set) var selectedAgent:String?
  private var headings=[FolderHeading]()
  private var resetScroll=false
  private struct Position {
    let y:CGFloat
    let id:String?
    let top:CGFloat
  }
  private var beforeSearch:Position?
  private var restorePosition:Position?
  private var rowHeight:CGFloat=73
  private let headingHeight:CGFloat=30
  private var pointer:CGPoint?
  private(set) weak var hoveredButton:NSButton?

  init(lab:Lab,project:ProjectRoot) {
    self.lab=lab;self.project=project
    wasEditing=lab.archive.search != nil && lab.panel.isKeyWindow
    super.init(frame:lab.host.bounds)
    wantsLayer=true
    scroll.drawsBackground=false
    scroll.hasVerticalScroller=true
    scroll.autohidesScrollers=true
    scroll.scrollerStyle = .overlay
    scroll.verticalLineScroll=rowHeight
    scroll.documentView=document
    onMove={ [weak self] point in
      self?.pointer=point
      self?.jumpTips.track(point)
      self?.updateHover()
      self?.reader.track(point)
    }
    scroll.contentView.postsBoundsChangedNotifications=true
    NotificationCenter.default.addObserver(self,selector:#selector(scrollBoundsChanged(_:)),
      name:NSView.boundsDidChangeNotification,object:scroll.contentView)
    for v in [glass,scroll,filters,picker,searchButton,close,back,open] as [NSView] {addSubview(v)}
    filters.hovered={ [weak self] in self?.hoveredButton === $0 }
    filters.select={ [weak self] agent in
      guard let self, self.selectedAgent != agent else{return}
      self.selectedAgent=agent
      self.beforeSearch=nil
      self.resetScroll=true
      self.refresh()
    }
    close.frame=boxAt(413,18,40,40)
    back.frame=boxAt(20,112,114,36)
    open.frame=boxAt(319,387,134,38)
    close.invoke={ [weak lab] in lab?.closeFolder() }
    picker.invoke={ [weak self] in self?.showMenu() }
    searchButton.invoke={ [weak self] in
      guard let self else{return}
      if self.search == nil {self.beginSearch()} else {self.endSearch()}
    }
    back.invoke={ [weak self] in self?.previewID=nil;self?.refresh() }
    open.invoke={ [weak self] in
      guard let self, let row=self.rows.first(where:{$0.id==self.previewID}),
            self.lab.folders.projectForID[row.id]==self.project else{return}
      self.lab.openLive(row)
    }
  }
  required init?(coder:NSCoder){fatalError()}

  // Scrolling moves rows under a stationary pointer without reliably sending
  // an exit to the old row. Hit-test the visible controls as one group.
  @objc private func scrollBoundsChanged(_ note:Notification){updateHover()}
  private func updateHover(){
    let next=pointer.flatMap { hitTest(convert($0,to:superview)) as? FolderButton }
    guard next !== hoveredButton else{return}
    hoveredButton?.needsDisplay=true
    hoveredButton=next
    next?.needsDisplay=true
  }

  func menuForFolders() -> NSMenu {
    let menu=NSMenu()
    for key in lab.folders.projects {
      guard let label=lab.folders.labels[key],let count=lab.folders.rows[key]?.count else{continue}
      let item=menu.addItem(withTitle:"\(label)    \(count)",action:#selector(pick(_:)),keyEquivalent:"")
      item.target=self;item.representedObject=key
      item.state=key==project ? .on:.off
      item.toolTip=key.path
    }
    return menu
  }
  private func showMenu(){
    menuForFolders().popUp(positioning:nil,at:CGPoint(x:picker.frame.minX,y:picker.frame.maxY+5),in:self)
  }
  @objc func pick(_ item:NSMenuItem) {
    guard let key=item.representedObject as? ProjectRoot, lab.folders.rows[key] != nil else{return}
    if key != project {endSearch(restore:false);selectedAgent=nil;resetScroll=true}
    project=key;previewID=nil;refresh()
  }

  private func position() -> Position {
    let y=scroll.contentView.bounds.minY
    let anchor=y>0 ? buttons.filter{$0.value.frame.maxY>y}.min{$0.value.frame.minY<$1.value.frame.minY}:nil
    return Position(y:y,id:anchor?.key,top:anchor?.value.frame.minY ?? 0)
  }

  private func beginSearch() {
    guard lab.isLive,search==nil,let panel=lab.panel as? SessionPanel else{return}
    let query=SessionSearch(source:.project,frame:boxAt(116,26,172,24),tipFrame:boxAt(289,26,22,24),
                            worker:lab.monitor == nil ? nil:HistoryWorker())
    query.field.setAccessibilityLabel("搜索当前项目的会话和历史消息")
    query.onChange={ [weak self,weak query] newQuery in
      guard let self,let query,self.search===query else{return}
      if newQuery {
        self.previewID=nil
        if query.term.isEmpty {self.beforeSearch=self.position()}
        if query.field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
          self.restorePosition=self.beforeSearch
          self.beforeSearch=nil
        } else {self.resetScroll=true}
      }
      self.refresh()
    }
    query.onCancel={ [weak self] in self?.endSearch() }
    previewID=nil
    search=query
    addSubview(query.field)
    refresh()
    panel.editingSearch=true
    panel.makeKey()
    panel.makeFirstResponder(query.field)
    styleSearch(query.field,lab.entry.ink)
  }

  // AppKit lends the same field editor to the recent-search panel. Restore
  // its selection and caret before handing keyboard focus back to that panel.
  private func styleSearch(_ field:NSTextField,_ ink:Ink) {
    if field.textColor != ink.title {
      field.textColor=ink.title
      field.placeholderAttributedString=NSAttributedString(string:"搜索 "+(lab.folders.labels[project] ?? "此项目"),
        attributes:[.foregroundColor:ink.muted,.font:NSFont.systemFont(ofSize:15)])
    }
    guard let editor=field.currentEditor() as? NSTextView else{return}
    if restoreEditor==nil {
      let original=editor.selectedTextAttributes,caret=editor.insertionPointColor
      restoreEditor={ [weak editor] in
        editor?.selectedTextAttributes=original
        editor?.insertionPointColor=caret
      }
    }
    editor.insertionPointColor=ink.title
    editor.selectedTextAttributes=[.backgroundColor:ink.folderSelection,.foregroundColor:ink.title]
  }

  fileprivate func endSearch(restore:Bool=true) {
    guard let query=search else{return}
    search=nil
    query.cancel()
    query.field.delegate=nil
    restoreEditor?()
    restoreEditor=nil
    lab.panel.makeFirstResponder(nil)
    query.field.removeFromSuperview()
    if lab.panel.isKeyWindow {lab.panel.resignKey()}
    (lab.panel as? SessionPanel)?.editingSearch=false
    if restore {
      previewID=nil
      restorePosition=beforeSearch
      refresh()
    }
    beforeSearch=nil
  }

  private func control(_ button:FolderButton,_ ink:Ink,
                       _ draw:@escaping (CGFloat)->Void) {
    let box=button.frame
    glass.place(box) {}
    button.paint={ [weak self] button in
      if self?.hoveredButton === button {roundBox(button.bounds,ink.folderHover)}
      draw(box.width)
    }
    button.needsDisplay=true
  }

  private func header(_ listing:FolderListing,total:Int,ink:Ink){
    let label=lab.folders.labels[project] ?? "项目已不可用"
    let scope=selectedAgent.flatMap{listing.counts[$0]} ?? total
    let width=ceil((label as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:15,weight:.semibold)]).width)
    let count=selectedAgent == nil ? "\(total) 个会话":"\(scope) / \(total) 个会话"
    let countWidth=ceil((count as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:13,weight:.medium)]).width)+2
    let compact=search != nil
    picker.frame=boxAt(19,18,compact ? 56:min(336,88+width+countWidth),40)
    picker.toolTip=project.path
    picker.setAccessibilityLabel("切换项目，当前为"+label+"，"+count)
    control(picker,ink){w in
      Mark.project(at:CGPoint(x:22,y:20),size:17,tone:ink.project)
      if !compact {
        textAt(label,39,20,w-82-countWidth,15,ink.project,.semibold)
        textAt(count,w-32-countWidth,20,countWidth,13,ink.detail,.medium,.right)
      }
      Mark.draw("chevron.down",at:CGPoint(x:w-17,y:20),size:11,tone:ink.project)
    }
    searchButton.isHidden = !lab.isLive
    if let search {
      styleSearch(search.field,ink)
      let result="\(rows.count) / \(scope)"
      let status=search.loading ? "ellipsis" : nil
      glass.place(boxAt(83,18,322,40),active:true) {
        Mark.draw("magnifyingglass",at:CGPoint(x:103,y:38),size:16,tone:ink.detail)
        if let status {Mark.draw(status,at:CGPoint(x:300,y:38),size:12,tone:ink.muted)}
        textAt(result,311,38,56,12,ink.detail,.medium,.right)
      }
      searchButton.frame=boxAt(368,19,36,38)
      searchButton.setAccessibilityLabel("退出项目搜索")
      searchButton.paint={ [weak self] button in
        Mark.draw("xmark.circle.fill",at:CGPoint(x:17,y:19),size:17,
                  tone:self?.hoveredButton===button ? ink.title:ink.muted)
      }
      searchButton.needsDisplay=true
    } else if !searchButton.isHidden {
      searchButton.frame=boxAt(picker.frame.maxX+9,18,40,40)
      searchButton.setAccessibilityLabel("搜索此项目")
      control(searchButton,ink){_ in
        Mark.draw("magnifyingglass",at:CGPoint(x:20,y:20),size:17,tone:ink.title)
      }
    }
    glass.searchHeader(field:search?.field,title:label,count:count,result:"\(rows.count) / \(scope)",
                       folderWidth:min(336,88+width+countWidth),buttons:[picker,searchButton])
    control(close,ink){_ in Mark.draw("xmark",at:CGPoint(x:20,y:20),size:14,tone:ink.title)}
  }

  func refresh(){
    let ink=lab.entry.ink
    let all=lab.folders.sessions(in:project)
    let listing=FolderListing(all,selecting:selectedAgent,matching:search?.matching)
    if selectedAgent != listing.selected {resetScroll=true;beforeSearch=nil}
    selectedAgent=listing.selected
    rows=listing.rows
    let preview=rows.first{$0.id==previewID}
    previewID=preview?.id
    reader.validate(preview)
    glass.begin(bounds,ink,true)
    defer {glass.end();updateHover()}
    header(listing,total:all.count,ink:ink)
    scroll.isHidden=preview != nil || rows.isEmpty
    filters.isHidden=preview != nil || listing.agents.count<2
    back.isHidden=preview==nil
    open.isHidden = !lab.isLive || (preview?.live == nil && preview?.projectAction == nil)
    if let preview {
      drawPreview(preview,ink)
      return
    }
    jumpTips.install([],in:self)
    pager.hide()
    // Anchor by ID and actual pixel position. Section headers have their own height.
    let anchor=resetScroll ? Position(y:0,id:nil,top:0):(restorePosition ?? position())
    resetScroll=false
    restorePosition=nil
    rowHeight=listing.hasTasks ? 60:filters.isHidden ? 73:67
    scroll.verticalLineScroll=rowHeight
    let tabs:CGFloat=filters.isHidden ? 0:40
    let headingCount=listing.hasTasks ? listing.sections.count:0
    let height=CGFloat(rows.count)*rowHeight+CGFloat(headingCount)*headingHeight
    let visible=rows.isEmpty ? 86:min(height,460-tabs,6*rowHeight+CGFloat(min(2,headingCount))*headingHeight)
    let box=boxAt(11,76,450,visible+tabs+12)
    let empty:String?
    if !rows.isEmpty {empty=nil}
    else if all.isEmpty {empty="此项目暂无可用会话"}
    else if search?.loading==true {empty="正在搜索历史消息…"}
    else {empty="没有匹配的会话"}
    glass.place(box,asCard:true){
      if tabs>0 { roundBox(boxAt(28,box.minY+tabs+4,416,0.8),ink.folderDivider) }
      if let empty {textAt(empty,30,box.midY+tabs/2,412,15,ink.detail,.medium,.center)}
    }
    if !filters.isHidden {
      filters.frame=boxAt(22,box.minY+7,428,30)
      filters.update(listing,ink:ink)
    }
    scroll.frame=boxAt(15,box.minY+6+tabs,442,visible)
    updateList(listing,ink:ink,height:height,headingCount:headingCount)
    let delta=anchor.id.flatMap{buttons[$0]?.frame.minY}.map{$0-anchor.top} ?? 0
    scroll.contentView.scroll(to:CGPoint(x:0,y:clamp(anchor.y+delta,0,max(0,height-scroll.contentSize.height))))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  private func updateList(_ listing:FolderListing,ink:Ink,height:CGFloat,headingCount:Int) {
    let width=scroll.contentSize.width
    document.frame=boxAt(0,0,width,height)
    while headings.count>headingCount {headings.removeLast().removeFromSuperview()}
    while headings.count<headingCount {
      let heading=FolderHeading(frame:.zero)
      document.addSubview(heading)
      headings.append(heading)
    }
    var next=[String:FolderButton]()
    var y:CGFloat=0
    for (index,section) in listing.sections.enumerated() {
      if listing.hasTasks {
        let heading=headings[index]
        heading.frame=boxAt(0,y,width,headingHeight)
        let title=section.task == nil ? "其他会话":"协作任务"
        let name=section.task?.title
        let label=[title,name].compactMap{$0}.joined(separator:" · ")
        let info=[section.task?.key.manager.rawValue,"\(section.rows.count) 个会话"].compactMap{$0}.joined(separator:" · ")
        heading.setAccessibilityElement(true)
        heading.setAccessibilityRole(.staticText)
        heading.setAccessibilityLabel(label+"，"+info)
        heading.toolTip=label
        heading.paint={
          let w=ceil((info as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11.5,weight:.medium)]).width)+2
          roundBox(boxAt(9,2,width-18,26),ink.folderGroup)
          textAt(label,18,15,width-w-48,12.5,ink.detail,.semibold)
          textAt(info,width-18-w,15,w,11.5,ink.detail,.medium,.right)
        }
        heading.needsDisplay=true
        y+=headingHeight
      }
      for (i,row) in section.rows.enumerated() {
        let id=row.id
        let button=buttons.removeValue(forKey:id) ?? FolderButton(row.title)
        if button.superview == nil {document.addSubview(button)}
        let frame=boxAt(0,y,width,rowHeight)
        y+=rowHeight
        button.frame=frame
        button.setAccessibilityLabel(row.folderHelp+" · "+row.status)
        button.toolTip=row.project?.source == nil ? nil:row.folderHelp
        button.invoke={ [weak self] in
          guard let self,self.lab.folders.projectForID[id]==self.project else{return}
          self.previewID=id;self.refresh()
        }
        let focus=search?.focus(row)
        button.paint={ [weak self] button in
          Self.drawRow(row,ink:ink,size:frame.size,hot:self?.hoveredButton === button,divider:i>0,focus:focus)
        }
        button.needsDisplay=true
        next[id]=button
      }
    }
    for orphan in buttons.values {orphan.removeFromSuperview()}
    buttons=next
  }

  static func rowText(_ row:Row,titleWidth:CGFloat,detailWidth:CGFloat,focus:SearchFocus?)->(String,String) {
    let subtitle:String
    switch row.live?.progress {
    case .activity(let a):subtitle=a.label
    case .recentTool(let a):subtitle="刚刚 · "+a.action
    case .reasoningSummary(let text):subtitle=text
    case nil:subtitle=row.indexedOnly ? "仅项目索引":row.preview.1
    }
    let task=row.primaryTask
    let term=focus?.term ?? ""
    let title=task?.role ?? SessionTitle.fit(row.title,width:titleWidth,font:.systemFont(ofSize:15,weight:.semibold),term:term)
    let line:String
    if let task {
      let rounds=task.executions.map{"\($0) 次执行"}
      let more=(row.project?.tasks.count ?? 0)>1 ? "另有 \((row.project?.tasks.count ?? 1)-1) 项任务":nil
      line=[row.folderAgent,rounds,more,task.role == nil ? subtitle:row.title].compactMap{$0}.joined(separator:" · ")
    } else {
      let source=row.project?.source ?? row.liveSource ?? row.agent
      line=[source,row.relationshipLabel,subtitle].compactMap{$0}.joined(separator:" · ")
    }
    // A task's role moves the real session name to the second line.
    // A history hit or an ordinary reply must keep normal text formatting.
    if let focus {
      let query=HistoryText(term)
      // When both the title and the current message match, retain the
      // branch identifier. A selected history result still takes priority.
      let matchesTitle=task?.role != nil && row.title.localizedStandardContains(term)
      let preferTitle=focus.hit == nil && matchesTitle && CardContent.branchSuffix(row.title) != nil
      let fields=[focus.hit?.reply,focus.hit?.question,row.live?.message,row.live?.prompt]
      if !preferTitle,let text=fields.lazy.compactMap({$0}).compactMap({query.excerpt($0,before:8)}).first {
        return (title,text.split(whereSeparator:\.isNewline).joined(separator:" "))
      }
      if matchesTitle {
        return (title,SessionTitle.fit(row.title,width:detailWidth,font:.systemFont(ofSize:12.5),term:term))
      }
      if let text=row.searchLabels.lazy.filter({$0 != row.title && $0 != task?.role})
        .compactMap({query.excerpt($0,before:8)}).first {return (title,text)}
    }
    if task?.role != nil {
      return (title,SessionTitle.fit(line,width:detailWidth,font:.systemFont(ofSize:12.5),term:term))
    }
    return (title,focus == nil ? line:line.split(whereSeparator:\.isNewline).joined(separator:" "))
  }

  private static func drawRow(_ row:Row,ink:Ink,size:CGSize,hot:Bool,divider:Bool,focus:SearchFocus?){
    if hot {roundBox(CGRect(origin:.zero,size:size).insetBy(dx:3,dy:1),ink.folderHover)}
    if divider {roundBox(boxAt(50,0,size.width-70,0.75),ink.folderDivider)}
    let upper=size.height/2-11.5, lower=size.height/2+11.5
    icon(row.a,27,size.height/2,23,ink)
    let right=size.width-18
    let state=FolderStatus(row,liveMode:row.live != nil)
    let stamp:String
    if let focus,focus.count>0 {
      stamp="\(focus.count) "+(focus.fragments ? "条":"轮")+"匹配"
    } else {
      stamp=state.detail
    }
    let (title,detail)=rowText(row,titleWidth:right-146,detailWidth:right-160,focus:focus)
    if let focus {
      let term=focus.term
      SearchInk.draw(title,x:51,y:upper,width:right-146,size:15,ink:ink,color:ink.title,weight:.semibold,
                     align:.left,term:term,matches:SearchInk.ranges(title,term:term))
      SearchInk.draw(detail,x:51,y:lower,width:right-160,size:12.5,ink:ink,color:ink.detail,weight:.regular,
                     align:.left,term:term,matches:SearchInk.ranges(detail,term:term))
    } else {
      textAt(title,51,upper,right-146,15,ink.title,.semibold)
      textAt(detail,51,lower,right-160,12.5,ink.detail)
    }
    textAt(state.label,right-72,upper,72,12,ink.tone(row.s,folder:true),.medium,.right)
    textAt(stamp,right-105,lower,105,11.5,ink.muted,.regular,.right)
  }

  private func drawPreview(_ row:Row,_ ink:Ink) {
    var pose=DeckPose(0,anchor:267)
    pose.frame=ReaderMotion.frame(pose.frame,progress:reader.progress)
    back.frame.origin.y=min(112,pose.frame.minY-48)
    open.frame.origin.y=min(501,pose.frame.maxY+34.5)
    control(back,ink){_ in
      Mark.draw("chevron.left",at:CGPoint(x:18,y:18),size:12,tone:ink.title)
      textAt("返回列表",34,18,75,14,ink.title,.medium)
    }
    if !open.isHidden {
      let label=row.projectAction ?? "打开会话"
      open.setAccessibilityLabel(label)
      control(open,ink){_ in
        textAt(label,17,19,78,14,ink.title,.semibold)
        Mark.draw("arrow.up.right",at:CGPoint(x:109,y:19),size:14,tone:ink.title)
      }
    }
    let icon=lab.isLive ? CodexJumpIcon(row,pose:pose,clip:bounds):nil
    jumpTips.install(icon.map{[$0]} ?? [],in:self,jump:lab.monitor?.codexJump,pointer:pointer)
    let focus=search?.focus(row)
    let status=FolderStatus(row,liveMode:lab.isLive,focus:focus)
    var layout=PreviewLayout(row,liveMode:lab.isLive,focus:focus,textFooter:status.footer)
    layout.lastOrigin += pager.place(on:self,ink:ink,id:row.id,focus:focus,
      x:pose.frame.minX+PreviewLayout.left-5,y:pose.frame.maxY-19) { [weak self] id,delta in
      guard let self,self.previewID==id,let row=self.rows.first(where:{$0.id==id}),
            self.search?.advance(row,by:delta)==true else{return}
      self.refresh()
    }
    reader.place(row,box:pose.frame,layout:layout,ink:ink)
    let expanded=reader.active
    let reply=layout.running && focus==nil && !expanded ? RunningReply(row,layout:layout,pose:pose,dark:ink.dark):nil
    // Share text layout with the deck without inheriting its lane, glow or ring.
    glass.place(pose.frame,scale:pose.scale,asCard:true){ [layout,pose] in
      let context=NSGraphicsContext.current!.cgContext
      context.translateBy(x:pose.frame.minX,y:pose.frame.minY)
      context.scaleBy(x:pose.scale,y:pose.scale)
      let height=pose.frame.height/pose.scale
      layout.drawContent(row,ink:ink,height:height,button:false,reading:expanded)
      reply?.draw(from:nil,progress:1,ink:ink)
      let footer=NSMutableAttributedString(string:layout.stamp,attributes:[
        .font:NSFont.monospacedDigitSystemFont(ofSize:layout.stampSize,weight:.medium),.foregroundColor:ink.muted])
      if layout.stamp.hasPrefix(status.label) {
        footer.addAttribute(.foregroundColor,value:ink.tone(row.s,folder:true),range:NSRange(location:0,length:status.label.utf16.count))
      }
      let size=footer.size()
      footer.draw(at:CGPoint(x:PreviewLayout.right-size.width,y:height-19-ceil(size.height)/2))
    }
  }
}
