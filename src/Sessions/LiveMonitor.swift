import AppKit

extension Row {
  // Launch Services may accept an app/workspace activation without ever
  // selecting the conversation. Only a session-scoped route earns a receipt.
  var opensExactSession: Bool {
    if kettuLink != nil { return true }
    guard let live else { return false }
    if live.provider == .kimi {
      guard live.client == .desktop, let link = KimiAdapter.link(live.nativeID) else { return false }
      return live.targetURL == link.absoluteString
    }
    return live.provider == .codex || live.provider == .workbuddy
  }
  var canMarkViewed: Bool {
    guard let live else {return false}
    return !live.phase.isActive && (blue || s == 3 || live.read == .unread)
  }
  func matchesJumpTarget(_ current: Row) -> Bool {
    guard id == current.id, projectAction == current.projectAction,
          projectAction == nil || project == current.project else { return false }
    guard let live, let other = current.live else { return live == nil && current.live == nil }
    guard live.client == other.client, live.turnID == other.turnID else { return false }
    if live.phase.isActive || other.phase.isActive { return live.phase.isActive && other.phase.isActive }
    return live.replyStamp.covers(other.replyStamp)
  }
}

func codexLink(_ id:String)->URL? {
  guard UUID(uuidString:id) != nil else{return nil}
  return URL(string:"codex://threads/\(id)")
}

func codexHandler(_ url:URL)->URL? {
  NSWorkspace.shared.urlsForApplications(toOpen:url).first { Bundle(url:$0)?.bundleIdentifier=="com.openai.codex" }
}

final class LiveMonitor: NSObject {
  private unowned let displays: DisplayController
  private let adapter: MultiAgentAdapter
  // Source scans own their adapters on queue. The delivery queue owns the
  // in-memory event feed, last immutable supplement and local receipts.
  private let delivery = DispatchQueue(label:"Kajo.Delivery", qos:.userInitiated)
  private var official = OfficialSessions(history:.live)
  private var supplemental: MultiAgentSnapshot
  private var links = ProjectLinks()
  private var excluded = Set<String>()
  private var darkAppearance = false
  private let projection = LiveProjection(receiptsAt: ConfigPatchManager.defaultSupportRoot()
    .appendingPathComponent("read-receipts.json"))
  private let queue = DispatchQueue(label: "Kajo.LiveMonitor", qos: .utility)
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let status = NSMenuItem()
  private let configMenuItem = NSMenuItem()
  private let configManager = ConfigPatchManager()
  private var configWindow: ConfigLedgerWindow?
  private var kimiStatus = KimiConnection()
  private var timer: Timer?
  private let hooks = CodexHook()
  private var polling = false
  private var scopedPoll = false
  private var requestedRefresh = false
  private var providerPipe: DispatchSourceRead?
  private lazy var acp=ACPMenu { [weak self] provider,index in
    guard let self else{return}
    self.delivery.async {
      self.official.updateIndex(provider,index)
      self.publish(immediate:[provider])
    }
    self.wake([provider])
  }
  private var pendingProviders=Set<AgentProvider>()
  private var scheduledHook=false

  private func wake(_ providers:Set<AgentProvider>) {
    pendingProviders.formUnion(providers)
    guard !scheduledHook else {return}
    scheduledHook=true
    DispatchQueue.main.asyncAfter(deadline:.now()+0.12) { [weak self] in
      guard let self else{return}
      self.scheduledHook=false
      if !self.polling && !self.pendingProviders.isEmpty {self.poll(only:self.pendingProviders)}
    }
  }

  deinit {providerPipe?.cancel()}
  private let projectIndexes = ProjectIndexes()
  private var statuses = [ProviderSnapshotStatus]()
  private var unsavedReceipts = false

  func updateStatus() {
    var parts = statuses.compactMap { $0.summary }
    if let warning = SQLitePolicy.warning { parts.insert(warning,at:0) }
    if unsavedReceipts { parts.insert("已读记录未保存", at: 0) }
    status.title = parts.isEmpty ? "暂无活跃会话" : parts.joined(separator: " · ")
  }

  init(displays: DisplayController, adapters: [AgentAdapter] = AdapterRegistry.makeLiveAdapters()) {
    self.displays = displays
    self.adapter = MultiAgentAdapter(adapters: adapters)
    supplemental = MultiAgentSnapshot(sessions:[],statuses:adapters.map {
      ProviderSnapshotStatus(provider:$0.provider,count:0,desktopCount:0,cliCount:0,issue:nil)
    })
    darkAppearance = NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
  }

  func start() {
    let menu = NSMenu()
    item.button?.title = "Kajo"
    status.title = "正在读取本机会话…"
    menu.addItem(status)
    displays.installMenu(in:menu)
    menu.addItem(withTitle:"重新校验并刷新",action:#selector(retrySources),keyEquivalent:"r").target = self
    configMenuItem.action = #selector(openConfigLedger)
    configMenuItem.target = self
    updateConfigMenuTitle()
    menu.addItem(configMenuItem)
    acp.install(in:menu)
    menu.addItem(.separator())
    menu.addItem(withTitle:"退出 Kajo",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    item.menu = menu
    providerPipe=ProviderHook.observe(queue:DispatchQueue(label:"Kajo.HookInbox", qos:.userInitiated)) { [weak self] batch in
      guard let self else{return}
      let providers=Set(batch.compactMap(\.provider))
      self.delivery.async {
        self.official.receive(batch)
        self.publish(immediate:providers)
      }
      if providers.contains(.grok) {
        self.queue.async { (self.adapter.adapter(for:.grok) as? GrokAdapter)?.receive(batch, now:Date()) }
      }
      DispatchQueue.main.async { [weak self] in
        self?.acp.notify(providers)
        self?.wake(providers)
      }
    }
    // Observe Codex refreshes independently of the shared provider inbox.
    hooks.observe { [weak self] discover in
      guard let self else { return }
      if discover { self.queue.async { (self.adapter.adapter(for:.codex) as? CodexAdapter)?.hookRefresh() } }
      if self.polling {self.wake([.codex])} else {self.poll(only:[.codex])}
    }
    refresh()
    let interval: TimeInterval = 1
    let poll = Timer(fire: Date(timeIntervalSinceNow: interval), interval: interval, repeats: true) {
      [weak self] _ in
      guard let self else{return}
      if self.scopedPoll {self.requestedRefresh=true} else {self.poll()}
    }
    poll.tolerance = 0.1
    // Regular ticks skip overlapping scans, including during menu tracking.
    RunLoop.main.add(poll, forMode: .common)
    timer = poll
  }

  private func updateConfigMenuTitle() {
    configMenuItem.title = "Agent 接入…"
  }

  @objc private func openConfigLedger() {
    if configWindow == nil {
      configWindow = ConfigLedgerWindow(manager: configManager, acp:acp,
        kimiStatus: { [weak self] in self?.kimiStatus ?? KimiConnection() }) { [weak self] in
        self?.updateConfigMenuTitle()
        self?.refresh()
      }
    }
    configWindow?.present()
  }

  var codexJump: CodexJump? { adapter.codexJump }

  func open(_ row: Row, via destination: JumpDestination, completion: @escaping (JumpIssue?) -> Void) {
    let requestedAt = DispatchTime.now()
    let finish: (JumpIssue?) -> Void = { [weak self] issue in
      guard let self else { return }
      self.delivery.async {
        self.projection.recordJump(row, issue:issue, requestedAt:requestedAt)
        if issue == nil { self.publish(immediate:[]) }
      }
      DispatchQueue.main.async {
        if issue == nil { self.refresh() }
        completion(issue)
      }
    }
    if row.projectAction != nil {
      row.openProjectSource { finish($0 ? nil : .unavailable) }
    } else if let detail = row.live {
      adapter.open(detail, via: destination, completion: finish)
    } else {
      finish(.unavailable)
    }
  }

  func markViewed(_ row: Row) {
    guard row.canMarkViewed, let visible = displays.lastFeed?.visible.first(where:{$0.id == row.id}),
          row.matchesJumpTarget(visible) else { return }
    let at = DispatchTime.now()
    delivery.async {
      self.projection.markViewed(row, requestedAt: at)
      self.publish(immediate:[])
    }
  }

  func flushReceipts() {
    delivery.sync { projection.receipts.flush() }
  }

  @objc private func retrySources() {
    queue.async { [weak self] in
      SQLitePolicy.recheck()
      DispatchQueue.main.async { [weak self] in self?.updateStatus(); self?.refresh() }
    }
  }

  @objc func refresh() {
    // A click can finish while a scan is projecting. Honour one explicit
    // refresh after the queued receipt, even if the timer is still busy.
    if polling { requestedRefresh = true; return }
    poll()
  }

  private func poll(only requested:Set<AgentProvider>? = nil) {
    guard !polling else { return }
    let only=requested.map{$0.union(pendingProviders)}
    pendingProviders.removeAll()
    scopedPoll=only != nil
    polling = true
    let dark = NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
    queue.async { [weak self] in
      guard let self else { return }
      let (snapshot, projects) = self.adapter.snapshotWithProjects(self.projectIndexes.managers(),only:only) { self.projectIndexes.legacyProjects() }
      if let codex = self.adapter.adapter(for:.codex) as? CodexAdapter {
        codex.watchAnswers(in:snapshot,on:self.queue) { [weak self] in
          DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
      }
      let hidden = (self.adapter.adapter(for:.codex) as? CodexAdapter)?.excludedIDs ?? []
      self.delivery.async {
        self.supplemental = snapshot
        self.links = projects
        self.excluded = hidden
        self.darkAppearance = dark
        self.publish(immediate:nil)
      }
    }
  }

  private func publish(immediate:Set<AgentProvider>?) {
      let now = Date()
      let snapshot = official.merge(supplemental,now:now,excluded:excluded,immediate:immediate)
      let feed = projection.feed(snapshot, projects:links, dark:darkAppearance, now:now)
      self.projection.receipts.flush()
      let statuses = snapshot.statuses, unsaved = self.projection.receipts.unsaved
      let kimi = KimiConnection(snapshot)
      DispatchQueue.main.async {
        self.kimiStatus = kimi
        let changed = feed != nil || self.statuses != statuses || self.unsavedReceipts != unsaved
        self.statuses = statuses
        self.unsavedReceipts = unsaved
        if let feed { self.displays.receive(feed) }
        if changed || !SQLitePolicy.allowed { self.updateStatus() }
        guard immediate == nil else {return}
        self.polling = false
        self.scopedPoll = false
        if self.requestedRefresh {
          self.requestedRefresh = false
          self.poll()
        } else if !self.pendingProviders.isEmpty && !self.scheduledHook {
          self.poll(only:self.pendingProviders)
        }
      }
  }
}

// All calls, including a successful open, are ordered on LiveMonitor.delivery.
// Build immutable rows and the shared folder index once for all displays.
final class LiveProjection {
  private let completionTracker: LocalCompletionTracker
  var receipts: LocalReadReceipts { completionTracker.receipts }
  private var previousLinks = ProjectLinks()
  private var previous: [AgentSession]?
  private var previousDark: Bool?
  private var nextAgeRefresh = Date.distantPast

  init(receiptsAt file: URL? = nil) {
    completionTracker = LocalCompletionTracker(receiptsAt: file)
  }

  func recordJump(_ row: Row, issue: JumpIssue?, requestedAt: DispatchTime = .now()) {
    guard issue == nil, row.opensExactSession else { return }
    markViewed(row, requestedAt: requestedAt)
  }

  func markViewed(_ row: Row, requestedAt: DispatchTime = .now()) {
    guard let detail = row.live, !detail.phase.isActive else {return}
    completionTracker.acknowledge(detail, requestedAt: requestedAt)
  }

  func feed(_ snapshot: MultiAgentSnapshot, projects: ProjectLinks, dark: Bool, now: Date) -> Feed? {
    let sessions = completionTracker.reconcile(snapshot, now: now)
    guard previous != sessions || previousLinks != projects || now >= nextAgeRefresh || previousDark != dark
    else { return nil }
    let reset = previous == nil
    previous = sessions
    previousLinks = projects
    previousDark = dark
    nextAgeRefresh = now.addingTimeInterval(60)
    // An unrelated refresh must not postpone a question's next whole minute.
    for session in sessions where session.phase.isWaiting {
      let since = session.waitingSince ?? session.updated
      let minute = floor(max(0, now.timeIntervalSince(since)) / 60)
      nextAgeRefresh = min(nextAgeRefresh, since.addingTimeInterval((minute + 1) * 60))
    }
    let rows = projects.rows(sessions, now: now)
    return Feed(visible:rows, dark:dark, closed:true, replace:reset, slow:false,
                preparedFolders:SessionFolders(rows))
  }
}
