import AppKit

let displayCheck=CommandLine.arguments.contains("--check-displays")
let liveMode = !checking && !CommandLine.arguments.contains("--simulate") && !CommandLine.arguments.contains("--preview-attention")

// One source monitor and one menu for the entire application. Only the presentation
// (including the current card, hover timer and animation layers) belongs to a display.
final class DisplayController:NSObject,NSApplicationDelegate {
  private(set) var preferences=DisplayPreferences()
  private(set) var rails=[String:Lab]()
  private(set) var lastFeed:Feed?
  private var sourceFeed:Feed?
  private(set) var quotaUsage = QuotaUsage()
  private(set) var blockNotice:BlockNotice?
  private var monitor:LiveMonitor?
  // One submission gate for the entire app, including mirrored displays.
  lazy var answers:CardAnswers = {
    let state=CardAnswers()
    state.changed = { [weak self] in
      guard let self else{return}
      for lab in self.rails.values where lab.active != nil {lab.deck.update()}
    }
    return state
  }()
  private var simulation:Lab?
  private let displayItem=NSMenuItem()
  private var preferencesURL:URL?
  private var saveFailed=false
  private(set) var sessions=SessionPreferences()
  private let settingsItem=NSMenuItem(title:"设置…",action:#selector(openSettings),keyEquivalent:",")
  private var settingsWindow:SessionSettingsWindow?
  private var sessionsURL:URL? {
    preferencesURL?.deletingLastPathComponent().appendingPathComponent("sessions.json")
  }

  func applicationDidFinishLaunching(_ n:Notification) {
    guard liveMode else {
      let lab=Lab()
      simulation=lab
      if let screen=NSScreen.screens.first {lab.start(on:screen)}
      return
    }
    if CommandLine.arguments.contains("--check-attention-fan") {
      verifyFanWindows()
      return
    }
    if CommandLine.arguments.contains("--check-session-ui") {
      verifySessionWindows()
      return
    }
    if displayCheck {
      verifyDisplayWindows()
      return
    }
    preferencesURL=DisplayPreferences.file
    quotaUsage = QuotaUsage(file: DisplayPreferences.file.deletingLastPathComponent()
      .appendingPathComponent("quota-usage.json"))
    preferences=DisplayPreferences.read(from:DisplayPreferences.file)
    if let sessionsURL {sessions=SessionPreferences.read(from:sessionsURL)}
    monitor=LiveMonitor(displays:self)
    reconcile()
    monitor?.start()
  }

  func applicationWillTerminate(_ notification:Notification) {
    monitor?.flushReceipts()
    quotaUsage.flush()
  }

  func applicationDidChangeScreenParameters(_ n:Notification) {
    if liveMode {
      if monitor != nil {reconcile()}
    } else if let lab=simulation,let screen=NSScreen.screens.first {
      if lab.screen==nil {lab.start(on:screen)}
      else {lab.relocate(to:NSScreen.screens.first{$0.railID==lab.screen.railID} ?? screen)}
    }
  }

  func receive(_ feed:Feed) {
    sourceFeed=feed
    present(feed, reapplying:false)
  }

  func submit(_ answer:CodexAnswer, from deck:Studio) {
    guard liveMode,deck.shown,!deck.moving,deck.swipeID==nil,
          let row=deck.current,CodexAnswerTarget(row)==answer.target,
          let current=lastFeed?.visible.first(where:{$0.id==row.id}),
          CodexAnswerTarget(current)==answer.target else{return}
    answers.submit(answer)
  }

  private func present(_ feed:Feed,reapplying:Bool) {
    let visible=feed.excluding(sessions.blocked,reapplying:reapplying)
    if !reapplying,!sessions.blocked.isEmpty,!visible.replace,let lastFeed,
       visible.dark==lastFeed.dark,visible.visible==lastFeed.visible {return}
    lastFeed=visible
    quotaUsage.observe(visible.visible, now: Date())
    answers.reconcile(visible.visible)
    for lab in rails.values {lab.apply(visible,localChange:reapplying)}
  }

  func reconcile(_ screens:[NSScreen]=NSScreen.screens) {
    let ids=screens.map(\.railID)
    let wanted=preferences.choice.targets(in:ids)
    for key in Array(rails.keys) where !wanted.contains(key) {
      rails.removeValue(forKey:key)?.dismiss()
    }
    for (screen,key) in zip(screens,ids) where wanted.contains(key) {
      let position=preferences.positions[key] ?? RailPosition()
      if let lab=rails[key] {
        lab.position=position
        lab.relocate(to:screen)
      } else {
        let lab=Lab()
        lab.monitor=monitor
        lab.displays=self
        lab.position=position
        rails[key]=lab
        lab.start(on:screen)
        if let feed=lastFeed {lab.apply(feed)}
      }
    }
    updateMenu(screens)
  }

  func select(_ choice:DisplayChoice) {
    guard choice != preferences.choice else{return}
    preferences.choice=choice
    save()
    reconcile()
  }

  func recordDrop(_ lab:Lab,on screen:NSScreen,at position:RailPosition) {
    let id=screen.railID
    preferences.positions[id]=position
    if lab.screen.railID != id && preferences.choice != .all {
      preferences.choice = id==NSScreen.screens.first?.railID ? .primary:.fixed(id)
      // Move the existing windows so a pinned card and its reading position travel too.
      rails.removeValue(forKey:lab.screen.railID)
      rails[id]=lab
    }
    save()
    updateMenu(NSScreen.screens)
  }

  private func save(){
    guard let preferencesURL else{return}
    do {try preferences.save(to:preferencesURL);saveFailed=false}
    catch {saveFailed=true}
  }

  func installMenu(in menu:NSMenu) {
    menu.addItem(displayItem)
    settingsItem.target=self
    menu.addItem(settingsItem)
  }
  @objc private func openSettings() {
    if settingsWindow == nil {settingsWindow=SessionSettingsWindow(controller:self)}
    settingsWindow?.present()
  }
  func updateSessions(_ change:(inout SessionPreferences)->Void) {
    let old=sessions
    change(&sessions)
    guard old != sessions else{return}
    if let sessionsURL {
      do {
        try sessions.save(to:sessionsURL)
        settingsItem.title="设置…"
      } catch {
        settingsItem.title="设置…（本次未保存）"
        NSSound.beep()
      }
    }
    if old.blocked != sessions.blocked {
      if let feed=sourceFeed {present(feed,reapplying:true)}
      monitor?.updateStatus()
      if let notice=blockNotice,!sessions.blocked.contains(notice.id) {clearNotice()}
      settingsWindow?.refreshBlocked()
    } else {
      for lab in rails.values {lab.preferencesChanged(from:old)}
    }
  }

  func block(_ rowID:String,from lab:Lab) {
    guard lab.isLive, lab.deck.shown, lab.deck.current?.id==rowID,
          let row=lab.data?.visible.first(where:{$0.id==rowID}) else{return}
    let id=row.preferenceID
    let rank=sessions.bookmarks.firstIndex(of:id)
    clearNotice()
    updateSessions {$0.block(id)}
    let notice=BlockNotice(id:id)
    blockNotice=notice
    notice.show(beside:lab,undo:{[weak self,weak notice] in
      guard let self,let notice,self.blockNotice===notice else{return}
      self.updateSessions {$0.unblock(id,restoringBookmarkAt:rank)}
    },expired:{[weak self,weak notice] in
      if self?.blockNotice===notice {self?.clearNotice()}
    })
  }

  private func clearNotice() {
    blockNotice?.dismiss()
    blockNotice=nil
  }

  var blockedChoices:[(id:String,label:String)] {
    let blocked=sessions.blocked
    let rows=(sourceFeed?.visible ?? []).filter{blocked.contains($0.preferenceID)}
    var known=Set<String>()
    var choices=rows.map { row in
      known.insert(row.preferenceID)
      return (id:row.preferenceID,label:"\(row.agent) · \(row.title)")
    }
    for id in blocked.subtracting(known).sorted() {
      let source=id.split(separator:"/").first.map(String.init) ?? "会话"
      choices.append((id:id,label:"\(source) · 暂未加载 …\(id.suffix(8))"))
    }
    return choices
  }
  func showChoices(for event:NSEvent,on view:NSView) {
    guard let choices=displayItem.submenu?.copy() as? NSMenu else{return}
    NSMenu.popUpContextMenu(choices,with:event,for:view)
  }
  private func updateMenu(_ screens:[NSScreen]) {
    let submenu=NSMenu()
    let choice=preferences.choice
    let missing:Bool
    if case .fixed(let id)=choice {missing = !screens.contains{$0.railID==id}}
    else {missing=false}
    var title="常驻显示器"
    if missing {title+="（暂用主显示器）"}
    if saveFailed {title+="（本次未保存）"}
    displayItem.title=title
    let duplicates=Dictionary(grouping:screens,by:\.localizedName)
    func name(_ screen:NSScreen)->String {
      let matches=duplicates[screen.localizedName] ?? []
      guard matches.count>1,let i=matches.firstIndex(of:screen) else{return screen.localizedName}
      return "\(screen.localizedName) · \(i+1)"
    }
    func add(_ title:String,_ option:DisplayChoice) {
      let item=submenu.addItem(withTitle:title,action:#selector(pick(_:)),keyEquivalent:"")
      item.target=self
      item.representedObject=option
      item.state=option==choice ? .on:.off
    }
    add("跟随系统主显示器",.primary)
    for (index,screen) in screens.enumerated() {
      let option=DisplayChoice.fixed(screen.railID)
      // If a pinned screen becomes primary it remains pinned until explicitly changed.
      if index != 0 || choice==option {add(name(screen),option)}
    }
    if missing {
      let offline=submenu.addItem(withTitle:"指定显示器已断开，重连后自动返回",action:nil,keyEquivalent:"")
      offline.state = .on
    }
    submenu.addItem(.separator())
    add("所有屏幕同时展示",.all)
    displayItem.submenu=submenu
  }
  @objc private func pick(_ sender:NSMenuItem) {
    if let choice=sender.representedObject as? DisplayChoice {select(choice)}
  }
}
