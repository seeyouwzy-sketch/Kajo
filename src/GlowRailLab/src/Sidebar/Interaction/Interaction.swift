import AppKit
import WebKit

extension Row {
  // Order the entire queue before taking the five miniature covers.
  static func attentionRows(_ rows:[Row])->[Row] {
    rows.filter(\.urgent).sorted { a,b in
      let first=FanPriority(a),second=FanPriority(b)
      if first != second {return first.rawValue<second.rawValue}
      if let lhs=a.live?.asyncQuestion,let rhs=b.live?.asyncQuestion {
        return lhs.askedAt == rhs.askedAt ? a.id<b.id:lhs.askedAt<rhs.askedAt
      }
      if a.wait != b.wait {return a.wait>b.wait}
      if let lhs=a.live?.updated,let rhs=b.live?.updated,lhs != rhs {return lhs<rhs}
      return a.id<b.id
    }
  }
}

// Repeated movement outside must preserve the first exit deadline.
final class HoverExit {
  static let delay:TimeInterval = 0.38
  private var pending:DispatchWorkItem?
  func cancel() { pending?.cancel(); pending=nil }
  func schedule(_ close:@escaping ()->Void) {
    guard pending == nil else{return}
    let work=DispatchWorkItem { [weak self] in
      guard let self else{return}
      self.pending=nil
      close()
    }
    pending=work
    DispatchQueue.main.asyncAfter(deadline:.now()+Self.delay,execute:work)
  }
}

final class OutsideClicks {
  private var local:Any?
  private var global:Any?

  init(_ lab:Lab) {
    local=NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown) { [weak lab] event in
      if let lab,event.window !== lab.panel,event.window !== lab.rail,event.window !== lab.fan?.panel,
         event.window !== lab.quota.detailWindow,event.window?.parent !== lab.panel {
        lab.show(nil)
      }
      return event
    }
    global=NSEvent.addGlobalMonitorForEvents(matching:.leftMouseDown) { [weak lab] _ in
      lab?.show(nil)
    }
  }

  deinit {
    if let local {NSEvent.removeMonitor(local)}
    if let global {NSEvent.removeMonitor(global)}
  }
}

extension Lab {
  func resolveMock(_ row:Row) {
    guard !isLive,row.urgent,active == .urgent else{return}
    web.callAsyncJavaScript("resolveMock(id)",arguments:["id":row.id],in:nil,in:.page,completionHandler:nil)
  }
  func visit(_ row:Row) {
    guard !isLive,active != .recent else{return}
    history.removeAll{$0.id==row.id}
    history.insert(Row(id:row.id,title:row.title,dir:row.dir,s:8,a:row.a,wait:0,minutes:row.minutes,age:row.age,viewedState:row.s),at:0)
    history=Array(history.prefix(50))
    regroup()
    if demo {archive.configure(entry.groups[2],reset:false)}
    else {flows[2].configure(feed(.recent,reset:true))}
    sync()
  }
  func regroup(){
    let a=data.agent ?? 0
    if isLive {
      let hadBookmarks=entry.hasBookmarks
      folders=data.preparedFolders ?? SessionFolders(data.visible)
      let prefs=sessions
      entry.groups=[Row.attentionRows(data.visible),data.visible.filter{!$0.urgent && $0.s != 8},
                    recentRows(prefs),
                    prefs.markedRows(in:data.visible)]
      if hadBookmarks != entry.hasBookmarks {
        entry.updateBookmark(animate:started && !railMoving)
      }
      let notify=entry.groups[0].contains(where:prefs.allowsReminder)
      entry.beacon.strength=notify ? (prefs.reminders == .strong ? 2:1):0
    } else {
      entry.groups=[fan == nil ? data.visible.filter(\.urgent):Row.attentionRows(data.visible),data.visible.filter{!$0.urgent},history.filter{a==0 || $0.a==a-1}]
      folders=SessionFolders(data.visible+entry.groups[2],simulated:true)
    }
    if quota.superview != nil {
      let agents = entry.groups.joined().compactMap { row -> AgentProvider? in
        if isLive { return row.live?.quotaProvider }
        return AgentProvider(rawValue: row.agent)
      }
      quota.observe(Set(agents))
    }
  }
  func feed(_ lane:Lane,reset:Bool=false)->Feed {
    Feed(visible:entry.groups[lane.rawValue],dark:data.dark,closed:active != lane,replace:reset,slow:data.slow)
  }
  func pointerInsideSidebar()->Bool {
    guard !checking else{return false}
    let point=NSEvent.mouseLocation
    if quota.covers(point) {return true}
    if rail.isVisible && entry.covers(entry.convert(rail.convertPoint(fromScreen:point),from:nil)) {return true}
    guard active != nil,panel.isVisible else{return false}
    let p=deck.convert(panel.convertPoint(fromScreen:point),from:nil)
    guard deck.bounds.contains(p) else{return false}
    return deck.stack.covers(p) || deck.bands.covers(p) || deck.cardControls.contains(p) ||
      (deck.usesFan && deck.wings.contains{$0.pose.contains(p)})
  }
  func hover(_ key:Lane?) {
    if archive.search != nil || folderPage != nil || deck.answerControls.editing {return}
    if key != nil {panelExit.cancel()}
    if let key,over==key {return}
    hoverWork?.cancel();over=key
    if let key {
      guard key != active else{return}
      let work=DispatchWorkItem{[weak self] in
        guard let self,self.over==key else{return}
        self.show(key,pin:self.pinned)
      }
      hoverWork=work
      DispatchQueue.main.asyncAfter(deadline:.now()+(key == .urgent ? 0.10:0.16),execute:work)
    } else if !pinned && active != nil {
      if pointerInsideSidebar() {panelExit.cancel();return}
      panelExit.schedule { [weak self] in
        guard let self,!self.pinned,self.over==nil else{return}
        // The pointer leaves the deck to answer the Automation prompt.
        if self.isLive && self.deck.pendingCodexJump != nil {return}
        if self.pointerInsideSidebar() || self.drag != nil || self.snap != nil || self.archive.search != nil || self.folderPage != nil || self.deck.answerControls.editing {return}
        self.show(nil)
      }
    }
  }
  func toggle(_ key:Lane) {show(folderPage==nil && pinned && active==key ? nil:key,pin:true)}
  func show(_ key:Lane?,pin:Bool=false){
    panelExit.cancel()
    hoverWork?.cancel()
    if key == .urgent && entry.groups[0].isEmpty {return}
    if key == .marked && !entry.hasBookmarks {return}
    if folderPage != nil {closeFolder(returning:false)}
    if key != .recent && archive.search != nil {endSearch()}
    pinned=key != nil && pin
    let previous=active
    if previous==key {sync();return}
    let target=key == .urgent && previous==nil ? fan?.targetID:nil
    let fold=previous == .urgent && key==nil && !railMoving && !entry.groups[0].isEmpty
    if fold {fan?.animate(expanding:false)}
    else if key != .urgent {fan?.hide()}
    if testing {deck.stop();deck.removeFromSuperview();entry.follow(nil,nil,0)}
    active=key
    if key == nil {outsideClicks=nil}
    else if !checking && outsideClicks == nil {outsideClicks=OutsideClicks(self)}
    if key == .current && !studio.green {studio.restore(nil)}
    if key == .marked {marked.restore(nil)}
    if let old=previous {
      let v=flows[old.rawValue]
      v.configure(feed(old));v.removeFromSuperview()
    }
    if let key {
      last=key
      if key == .urgent,fan != nil {
        attention.restore(target)
      } else if testing,key == .urgent,let incoming=flow.attention {
        attention.aim(CGFloat(incoming),immediate:true)
      }
      flow.configure(feed(key));if testing {host.addSubview(deck)} else {host.addSubview(flow)}
      layoutPanel()
      sync()
      panel.alphaValue=1
      if key == .urgent,let fan {
        host.layer?.removeAnimation(forKey:"open")
        if previous==nil {fan.animate(expanding:true)}
        panel.orderFrontRegardless()
        if fan.animating {fan.panel.orderFrontRegardless()}
      } else if previous==nil && (!checking || record) && !flow.reduced {
        if position.left || key == .urgent {
          let slide=CABasicAnimation(keyPath:"transform.translation.x")
          slide.fromValue=position.left ? -9:9;slide.toValue=0;slide.duration=0.15
          slide.timingFunction=CAMediaTimingFunction(name:.easeOut)
          host.layer?.add(slide,forKey:"open")
        }
        panel.alphaValue=0;panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup{ctx in ctx.duration=0.13;panel.animator().alphaValue=1}
      } else {panel.orderFrontRegardless()}
    } else {panel.orderOut(nil);sync()}
  }
  func sync(){
    entry.selected=active;entry.pinned=pinned
    entry.hasNew=flows[0].attention != nil;entry.refresh()
    fan?.sync()
    if testing {
      if !isLive {web.evaluateJavaScript("sync(\(active!.rawValue),\(entry.groups.map{$0.count}),\(pinned))")}
      deck.lastIndex = -1;deck.update();return
    }
    if !isLive {web.evaluateJavaScript("sync(\(active?.rawValue ?? -1),\(entry.groups.map{$0.count}),\(pinned));position(\(flow.state.x),\(flow.rows.count),false)")}
  }
  // A poll may reorder history or change another runner's progress while
  // the dot is still leaving the ring. Only the landing geometry and turn
  // matter to a blue flight.
  private func preservesBar(_ rows:[Row])->Bool {
    guard let index=edge.barIndex,let id=flightID,
          let old=data.visible.first(where:{$0.id==id}),
          let target=rows.first(where:{$0.id==id}),target.blue,
          Fold.Request(old)==Fold.Request(target) else{return false}
    let blue=rows.filter(\.blue)
    let hasRing=rows.contains{(5...7).contains($0.s)}
    guard blue.count==studio.rail.unread,hasRing==studio.rail.hasRing,
          let rank=blue.firstIndex(where:{$0.id==id}) else{return false}
    return studio.rail.slot(rank)==index
  }

  func apply(_ feed:Feed,localChange:Bool=false) {
    let moving=railMoving
    let event:Arrival?=localChange || feed.replace || data==nil || moving ? nil:Arrival.changed(from:data.visible,to:feed.visible,preferences:sessions)
    let lostTarget=localChange && flightID != nil && !feed.visible.contains{$0.id==flightID}
    if feed.replace || event != nil || lostTarget ||
       (data?.visible.map(Fold.Request.init) != feed.visible.map(Fold.Request.init)
        && !preservesBar(feed.visible)) {
      cancelFlight()
    }
    // Resolve the source against the last frame before regrouping or resizing.
    var origin:CGPoint?
    var departing:Int?
    if let event,event.row.s==4,!entry.reduced,
       let old=entry.grid.slots[event.row.id],old.band == .running {
      let index=old.index
      departing=index
      let source=entry.custom ? studio.railFrame.releasePoint(onLeft:position.left):entry.marker(.running,index)
      origin=rail.convertPoint(toScreen:entry.convert(source,to:nil))
    }
    // A delayed native unread receipt arrives after the running slot left
    // the grid. Use the still-visible ring, never an invisible source.
    if origin==nil,entry.custom,!entry.reduced,let event,event.row.blue,
       event.row.live?.provider == .workbuddy,studio.railFrame.opacity>0.5,
       let prior=data.visible.first(where:{$0.id==event.row.id}),
       prior.s==8,prior.live?.phase == .completed,prior.live?.turnID==event.row.live?.turnID {
      let source=studio.railFrame.releasePoint(onLeft:position.left)
      origin=rail.convertPoint(toScreen:entry.convert(source,to:nil))
    }
    let previous=entry.grid
    data=feed;regroup()
    if demo {
      attention.configure(entry.groups[0],reset:feed.replace)
      studio.configure(entry.groups[1],reset:feed.replace)
      archive.configure(entry.groups[2],reset:false)
      if isLive {configureBookmarks()}
    }
    if entry.groups[0].isEmpty {
      if over == .urgent {hoverWork?.cancel();over=nil}
      if last == .urgent {last = .current}
      if active == .urgent && folderPage == nil {show(nil)}
    }
    let next=DotGrid(entry.groups[1])
    if entry.custom {
      studio.prepareRail(RailLayout(next.unread,next.running,unknown:next.unknown),
                         event:event,transfer:origin != nil,reset:feed.replace || moving || !started)
    }
    if let departing,!entry.custom,previous.green>next.green {entry.hole=departing}
    entry.setGrid(next)
    let appearance=NSAppearance(named:feed.dark ? .darkAqua:.aqua)
    panel.appearance=appearance;rail.appearance=appearance
    entry.ink.dark=feed.dark
    folderPage?.refresh()
    for v in flows {v.configure(self.feed(v.lane,reset:feed.replace || localChange))}
    layoutPanel();sync()
    if !rail.isVisible {rail.orderFrontRegardless()}
    if let event {launch(event,origin:origin)}
    if checking && !started {started=true;if pairCheck {verifyPair()}else{runChecks()}}
    if !checking && !started {
      started=true
      if !isLive {show(CommandLine.arguments.contains("--preview-attention") && !entry.groups[0].isEmpty ? .urgent:.current,pin:true)}
    }
  }
  private func configureBookmarks() {
    marked.configure(entry.groups[Lane.marked.rawValue],reset:false)
    guard !entry.hasBookmarks else{return}
    if over == .marked {hoverWork?.cancel();over=nil}
    if last == .marked {last = .current}
    if active == .marked && folderPage == nil {show(nil)}
  }
  // A preference change never advances the monitor or replays a previous arrival.
  func preferencesChanged(from old:SessionPreferences) {
    guard isLive,data != nil else{return}
    let hadBookmarks=entry.hasBookmarks
    regroup()
    if old.reminders != sessions.reminders || hadBookmarks != entry.hasBookmarks {
      cancelFlight()
      entry.setGrid(entry.grid)
    }
    if old.bookmarks != sessions.bookmarks {configureBookmarks()}
    if old.recentRange != sessions.recentRange {
      archive.configure(entry.groups[2],reset:false)
    }
    layoutPanel()
    sync()
  }
}
