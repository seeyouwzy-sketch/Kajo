import AppKit

extension Lab {
  func openLive(_ row:Row, via destination:JumpDestination = .original) {
    guard isLive, let monitor else { return }
    guard let current=data?.visible.first(where:{$0.id==row.id}), row.matchesJumpTarget(current) else {
      showJumpIssue(.stale, row:row, via:destination)
      return
    }
    if row.projectAction != nil {
      monitor.open(row, via:destination) { [weak self] issue in
        guard issue == nil else {NSSound.beep();return}
        self?.show(nil)
      }
      return
    }
    guard let live=row.live else {return}
    let source=deck, request=UUID()
    if live.provider == .codex {source.pendingCodexJump=request}
    monitor.open(row, via:destination) { [weak self, weak source] issue in
      guard let self else {return}
      if live.provider == .codex {
        // A new click or an explicit close retires feedback for this deck.
        guard let source,source.pendingCodexJump==request else {return}
        source.pendingCodexJump=nil
      }
      if let issue {
        if !issue.silent {self.showJumpIssue(issue, row:row, via:destination)}
        if live.provider == .codex,self.over == nil,!self.pinned {self.hover(nil)}
      } else {
        self.show(nil)
      }
    }
  }
}

extension Row {
  // Launch Services may accept an app/workspace activation without ever
  // selecting the conversation. Keep exact navigation separate from foreground confirmation.
  var opensExactSession: Bool {
    if kettuLink != nil { return true }
    guard let live else { return false }
    if live.provider == .kimi {
      guard live.client == .desktop, let link = KimiAdapter.link(live.nativeID) else { return false }
      return live.targetURL == link.absoluteString
    }
    return live.provider == .codex || live.provider == .workbuddy
  }
  func foregroundMatches(_ bundle: String?) -> Bool {
    guard blue, !opensExactSession, projectAction == nil,
          let live, live.client == .desktop, let bundle else { return false }
    switch live.provider {
    case .trae: return TraeEdition.destination(live)?.bundleID == bundle
    case .antigravity: return bundle == "com.google.antigravity"
    case .grok: return bundle == GrokWindow.bundleID
    case .minimax: return MiniMaxAdapter.acceptsBundleID(bundle)
    case .zcode: return bundle == "dev.zcode.app"
    case .codex, .workbuddy, .kimi: return false
    }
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
  // Each provider has its own scan queue. Only lightweight snapshot merges,
  // Hook updates and local acknowledgements are ordered on delivery.
  private let delivery = DispatchQueue(label:"Kajo.Delivery", qos:.userInitiated)
  private var official = OfficialSessions(history:.live)
  private var supplemental: MultiAgentSnapshot
  private var links = ProjectLinks()
  private var excluded = Set<String>()
  private var darkAppearance = false
  private let projection: LiveProjection
  private let projectIndexes: ProjectIndexes
  private lazy var polling = LivePolling(adapters: adapter.adapters, delivery: delivery, projects: projectIndexes) {
    [weak self] snapshot, projects, hidden in
    guard let self else { return }
    self.supplemental = snapshot
    self.links = projects
    self.excluded = hidden
    self.publish(immediate: nil)
  }
  private let answerQueue = DispatchQueue(label: "Kajo.UserAnswers", qos: .userInitiated)
  private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let status = NSMenuItem()
  var statusTitle: String { status.title }
  private let configMenuItem = NSMenuItem()
  private let configManager = ConfigPatchManager()
  private var configWindow: ConfigLedgerWindow?
  private var kimiStatus = KimiConnection()
  private var timer: Timer?
  private let hooks = CodexHook()
  private var checkedProviders = Set<AgentProvider>()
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
      let pending = self.pendingProviders
      self.pendingProviders.removeAll()
      if !pending.isEmpty { self.poll(only: pending) }
    }
  }

  deinit {providerPipe?.cancel()}
  private var statuses = [ProviderSnapshotStatus]()
  private var unsavedReceipts = false

  func updateStatus() {
    let filtering = !displays.sessions.blocked.isEmpty
    var counts = [AgentProvider:(desktop:Int, cli:Int)]()
    if filtering, let feed = displays.lastFeed {
      for row in feed.visible {
        guard let live = row.live else { continue }
        if live.client == .cli { counts[live.provider, default:(0,0)].cli += 1 }
        else { counts[live.provider, default:(0,0)].desktop += 1 }
      }
    }
    var parts = statuses.compactMap { status -> String? in
      guard filtering else { return status.summary }
      let (desktop, cli) = counts[status.provider] ?? (0,0)
      return ProviderSnapshotStatus(provider: status.provider, count: desktop+cli,
        desktopCount: desktop, cliCount: cli, issue: status.issue).summary
    }
    if unsavedReceipts { parts.insert("已读记录未保存", at: 0) }
    status.title = parts.isEmpty ? "暂无活跃会话" : parts.joined(separator: " · ")
  }

  init(displays: DisplayController, adapters: [AgentAdapter] = AdapterRegistry.makeLiveAdapters(),
       projects: ProjectIndexes = ProjectIndexes(),
       receiptsAt: URL? = DisplayPreferences.file.deletingLastPathComponent().appendingPathComponent("read-receipts.json")) {
    self.displays = displays
    self.adapter = MultiAgentAdapter(adapters: adapters)
    self.projectIndexes = projects
    self.projection = LiveProjection(receiptsAt: receiptsAt)
    supplemental = SessionSamples(providers: adapters.map(\.provider)).snapshot(sampled: [])
    darkAppearance = NSApp?.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
  }

  func start() {
    // Instantiate the poller before any background event can arrive.
    _ = polling
    if let codex = adapter.adapter(for:.codex) as? CodexAdapter {
      displays.answers.send = { [weak self] answer, finish in
        self?.answerQueue.async { [weak self] in
          let result = answer.submit(home:codex.home)
          if result == .submitted {
            self?.polling.updateCodex { $0.submitted(answer.target) }
          }
          DispatchQueue.main.async { [weak self] in
            finish(result)
            self?.refresh()
          }
        }
      }
    }
    let menu = NSMenu()
    item.button?.title = "Kajo"
    status.title = "正在读取本机会话…"
    menu.addItem(status)
    displays.installMenu(in:menu)
    menu.addItem(withTitle:"刷新会话",action:#selector(refresh),keyEquivalent:"r").target = self
    configMenuItem.action = #selector(openConfigLedger)
    configMenuItem.target = self
    updateConfigMenuTitle()
    menu.addItem(configMenuItem)
    acp.install(in:menu)
    menu.addItem(.separator())
    menu.addItem(withTitle:"退出 Kajo",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
    item.menu = menu
    if !CommandLine.arguments.contains("--check-live-ui") {
      providerPipe=ProviderHook.observe(queue:DispatchQueue(label:"Kajo.HookInbox", qos:.userInitiated)) { [weak self] batch in
        guard let self else{return}
        let providers=Set(batch.compactMap(\.provider))
        self.receiveHooks(batch)
        DispatchQueue.main.async { [weak self] in
          self?.acp.notify(providers)
          self?.wake(providers)
        }
      }
    }
    hooks.observe { [weak self] discover in
      guard let self else { return }
      if discover { self.polling.updateCodex { $0.hookRefresh() } }
      self.poll(only: [.codex])
    }
    refresh()
    let interval: TimeInterval = 1
    let poll = Timer(fire: Date(timeIntervalSinceNow: interval), interval: interval, repeats: true) {
      [weak self] _ in
      self?.poll()
    }
    poll.tolerance = 0.1
    // A busy source coalesces its own ticks. Others keep the one-second cadence.
    RunLoop.main.add(poll, forMode: .common)
    timer = poll
  }

  // An independent event may reach the display before any native scan finishes.
  func receiveHooks(_ batch: [HookPulse]) {
    delivery.async { [weak self] in
      guard let self else { return }
      let now = Date()
      self.polling.received(batch, at: now)
      self.official.receive(batch, now: now)
      self.publish(immediate: Set(batch.compactMap(\.provider)))
    }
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

  // Only a successful card action starts this bounded check. A later click
  // cancels the previous check, even for another conversation in the same app.
  private var latestOpen = UUID()
  private func confirmForeground(_ row: Row, request: UUID, at click: DispatchTime, attempts: Int = 30) {
    guard request == latestOpen, row.blue, !row.opensExactSession, row.projectAction == nil,
          row.live?.client == .desktop,
          let current = displays.lastFeed?.visible.first(where: { $0.id == row.id }),
          current.blue, row.matchesJumpTarget(current) else { return }
    let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    if row.foregroundMatches(bundle) {
      delivery.async {
        self.projection.markViewed(row, requestedAt: click)
        self.publish(immediate: [])
      }
    } else if attempts > 0 {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
        self?.confirmForeground(row, request: request, at: click, attempts: attempts - 1)
      }
    }
  }

  func open(_ row: Row, via destination: JumpDestination, completion: @escaping (JumpIssue?) -> Void) {
    let request = UUID()
    latestOpen = request
    let requestedAt = DispatchTime.now()
    let finish: (JumpIssue?) -> Void = { [weak self] issue in
      guard let self else { return }
      self.delivery.async {
        self.projection.recordJump(row, issue:issue, requestedAt:requestedAt)
        if issue == nil { self.publish(immediate:[]) }
      }
      DispatchQueue.main.async {
        if issue == nil {
          self.confirmForeground(row, request: request, at: requestedAt)
          self.refresh()
        }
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

  @objc func refresh() { poll() }

  private func poll(only: Set<AgentProvider>? = nil) {
    let dark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    delivery.async { [weak self] in self?.darkAppearance = dark }
    polling.poll(only: only)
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
        if changed { self.updateStatus() }
        if CommandLine.arguments.contains("--check-live-ui"), immediate == nil {
          // Only this explicit UI check needs all initial observations.
          self.checkedProviders.formUnion(snapshot.sampled ?? [])
          if self.checkedProviders.count == self.adapter.adapters.count {
            self.displays.rails.values.first?.verifyLiveWindows()
          }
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
