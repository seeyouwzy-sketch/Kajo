import AppKit

final class QuotaBadge: HoverView {
  weak var owner: Lab?
  var extraHeight: CGFloat { isHidden ? 0 : QuotaLayout.diameter }
  private var carousel = QuotaCarousel()
  private var timer: Timer?
  private var sources = Set<AgentProvider>()
  private var running = Set<AgentProvider>()
  private var refreshAt = Date.distantPast
  private let registry: QuotaRegistry

  private var outgoing: QuotaReading?
  private var fadeStart: CFTimeInterval = 0
  private var fade: CGFloat = 1
  private var clock: CADisplayLink?
  private var popover: QuotaPopover?
  private let popupExit = HoverExit()
  private var expanding = false
  private var phase: CGFloat = 0
  private var lastFrame: CFTimeInterval = 0
  private var ink: Ink { owner?.entry.ink ?? Ink(dark: true) }
  private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  private var anchor: CGRect { window?.convertToScreen(convert(bounds, to: nil)) ?? .zero }
  var detailWindow: NSWindow? { popover?.panel }
  // Pin the order while reading. Quota values and reset times remain live.
  private var usageOrder: [QuotaPool] {
    if popover != nil { return carousel.order }
    return owner?.displays?.quotaUsage.ranked(at: Date()) ?? []
  }

  init(registry: QuotaRegistry) {
    self.registry = registry
    let d = QuotaLayout.diameter
    super.init(frame: boxAt(0, 0, d, d))
    isHidden = true
    onMove = { [weak self] point in
      guard let self else { return }
      self.hover(point.map { NSBezierPath(ovalIn: self.bounds).contains($0) } ?? false)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
  }
  required init?(coder: NSCoder) { fatalError() }
  deinit { timer?.invalidate() }

  func observe(_ agents: Set<AgentProvider>) {
    let next = agents.intersection(registry.adapters.map(\.provider))
    guard next != sources else {
      if !next.isEmpty, usageOrder != carousel.order { display(carousel.readings) }
      return
    }
    sources = next
    timer?.invalidate()
    timer = nil
    display(carousel.readings.filter { next.contains($0.provider) })
    guard !next.isEmpty else { return }
    refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      self?.tick()
    }
  }

  private func tick() {
    let now = Date()
    let valid = carousel.readings.compactMap { QuotaReading($0.provider, $0.windows, now: now) }
    display(valid, advance: popover == nil)
    if now >= refreshAt { refresh() }
  }

  private func refresh() {
    refreshAt = Date().addingTimeInterval(60)
    // A slow CLI should never hold back a local database or socket result.
    for adapter in registry.adapters where sources.contains(adapter.provider) {
      let agent = adapter.provider
      guard running.insert(agent).inserted else { continue }
      DispatchQueue.global(qos:.utility).async { [weak self] in
        let result = QuotaRegistry(adapters:[adapter]).readings(for:[agent], now:Date())
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          self.running.remove(agent)
          guard self.sources.contains(agent) else { return }
          var next = self.carousel.readings.filter { $0.provider != agent }
          next.append(contentsOf:result)
          self.display(next)
        }
      }
    }
  }

  private func display(_ values: [QuotaReading], advance: Bool = false) {
    let old = carousel.current
    carousel.update(values, order: usageOrder, advance: advance)
    if isHidden != values.isEmpty {
      isHidden = values.isEmpty
      owner?.placeRail()
    }
    guard let item = carousel.current else {
      dismiss()
      setAccessibilityLabel(nil)
      return
    }
    if let old, old != item, !reduced, window?.isVisible == true, popover == nil {
      outgoing = old
      fadeStart = CACurrentMediaTime()
      fade = 0
      animate()
    }
    let labels = carousel.readings.map { reading in
      let windows = reading.windows.map { window in
        let suffix = window.period == "积分" ? "到期" : "重置"
        let reset = window.reset == nil ? "" : "，\(window.resetLabel)\(suffix)"
        return "\(window.label) 已用 \(window.percent)"+reset
      }
      return ([reading.title]+windows).joined(separator: "，")
    }
    setAccessibilityLabel(labels.joined(separator: "\n"))
    sync()
    needsDisplay = true
  }

  func covers(_ point: CGPoint) -> Bool {
    !isHidden && (NSBezierPath(ovalIn: anchor).contains(point) || popover?.contains(point) == true)
  }

  private func hover(_ inside: Bool) {
    owner?.hover(nil)
    if inside {
      popupExit.cancel()
      guard !expanding, !isHidden, window?.isVisible == true, let owner, owner.drag == nil,
            !owner.railMoving, carousel.current != nil else { return }
      if popover == nil {
        if usageOrder != carousel.order { display(carousel.readings) }
        let popup = QuotaPopover()
        popup.host.onMove = { [weak self, weak popup] point in
          guard let popup else { return }
          let inside = point.map { popup.contains(popup.panel.convertPoint(toScreen: popup.host.convert($0, to: nil))) }
          self?.hover(inside == true)
        }
        popover = popup
      }
      expanding = true
      sync()
      animate()
    } else if expanding {
      // Moving between the two tracking areas can deliver exit before enter.
      popupExit.schedule { [weak self] in
        guard let self, let popover = self.popover else { return }
        let point = NSEvent.mouseLocation
        guard !popover.contains(point) else { return }
        self.expanding = false
        self.animate()
      }
    }
  }

  func sync() {
    guard let popover, let window, let screen = window.screen, !isHidden else { return }
    if owner?.railMoving == true { dismiss(); return }
    popover.configure(carousel.readings, ink: ink, anchor: anchor, screen: screen.visibleFrame, rail: window)
    render()
  }

  func dismiss() {
    popupExit.cancel()
    clock?.invalidate()
    clock = nil
    outgoing = nil
    fade = 1
    phase = 0
    expanding = false
    popover?.hide()
    popover = nil
    needsDisplay = true
  }

  private func animate() {
    if reduced { step(); return }
    guard clock == nil else { return }
    lastFrame = CACurrentMediaTime()
    let link = displayLink(target: self, selector: #selector(step))
    clock = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func step() {
    let now = CACurrentMediaTime()
    let dt = now-lastFrame
    lastFrame = now
    if outgoing != nil {
      fade = reduced ? 1 : clamp((now-fadeStart)/0.36, 0, 1)
      if fade >= 1 { outgoing = nil }
    }
    let end: CGFloat = expanding ? 1 : 0
    phase = reduced ? end : clamp(phase + dt*(expanding ? 1/0.34 : -1/0.24), 0, 1)
    if !expanding && phase == 0 && popover != nil { dismiss(); return }
    render()
    if phase == end && outgoing == nil {
      clock?.invalidate()
      clock = nil
    }
  }

  private func render() {
    let progress = phase*phase*(3-2*phase)
    popover?.render(progress) { [weak self] center in
      guard let self, let first = self.carousel.readings.first else { return }
      // The ring morphs into the leading row even when another pool was rotating.
      let blend = first == self.carousel.current ? 0 : progress
      paintGroup(1-blend) { self.drawRing(at: center) }
      if blend > 0 { paintGroup(blend) { QuotaRing.draw(first, at: center, ink: self.ink) } }
    }
    needsDisplay = true
  }

  private func drawRing(at center: CGPoint) {
    guard let item = carousel.current else { return }
    let alpha = fade*fade*(3-2*fade)
    if let outgoing {
      paintGroup(1-alpha) { QuotaRing.draw(outgoing, at: center, ink: ink) }
    }
    paintGroup(alpha) { QuotaRing.draw(item, at: center, ink: ink) }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard popover == nil || popover?.detached == true else { return }
    let center = CGPoint(x: bounds.midX, y: bounds.midY)
    circle(center.x, center.y, bounds.width/2, ink.glassBase.withAlphaComponent(0.94))
    drawRing(at: center)
  }
}
