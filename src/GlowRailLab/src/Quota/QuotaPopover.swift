import AppKit

private final class QuotaRows: NSView {
  override var isFlipped: Bool { true }
  var readings = [QuotaReading]()
  var ink = Ink(dark: true)
  var movingRing = false
  var firstCenter: CGPoint {
    CGPoint(x: 36, y: readings.first.map { QuotaLayout.rowHeight($0)/2 } ?? 0)
  }

  override func draw(_ dirtyRect: NSRect) {
    var y: CGFloat = 0
    for (i, item) in readings.enumerated() {
      let height = QuotaLayout.rowHeight(item)
      defer { y += height }
      guard dirtyRect.intersects(boxAt(0, y, bounds.width, height)) else { continue }
      ink.detail.withAlphaComponent(0.15).setFill()
      boxAt(18, y, bounds.width-36, 0.5).fill()
      if i > 0 || !movingRing {
        QuotaRing.draw(item, at: CGPoint(x: firstCenter.x, y: y + height/2), ink: ink)
      }
      let x: CGFloat = 66
      textAt(item.title, x, y+19, bounds.width-x-18, 14, ink.title, .semibold)
      for (j, window) in item.windows.enumerated() {
        let cy = y + 41 + CGFloat(j)*20
        textAt(window.label, x, cy, 54, 12, ink.detail, .medium)
        let w = max(0, bounds.width-286)
        if w > 0 {
          roundBox(boxAt(x+54, cy-2, w, 4), ink.title.withAlphaComponent(0.12))
          if window.used > 0 {
            roundBox(boxAt(x+54, cy-2, max(4, w*window.used/100), 4), window.tint(ink))
          }
        }
        label(window.percent, boxAt(bounds.width-160, cy-10, 46, 20), 12.5, .semibold,
              window.used >= 100 ? ink.tone(3) : ink.title, align: .right, mono: true)
        label(window.resetLabel, boxAt(bounds.width-110, cy-10, 92, 20), 12, .regular,
              ink.detail, align: .right, mono: true)
      }
    }
  }
}

// Keep the columns in their final layout throughout the transition.
// The leading ring travels from the badge into the first row.
final class QuotaPopover {
  let panel = FloatingPanel(.zero)
  let host = HoverView(frame: .zero)
  private let surface = GlassHost(frame: .zero)
  private let glass = sessionGlass(radius: KajoCorners.maximum)
  private let face = GlassFace(frame: .zero)
  private let content = GlassHost(frame: .zero)
  private let heading = GlassFace(frame: .zero)
  private let scroll = NSScrollView()
  private let rows = QuotaRows(frame: .zero)
  private let ring = GlassFace(frame: .zero)
  private var layout: QuotaLayout?
  private var progress: CGFloat = 0
  var detached: Bool { layout?.detached == true }

  init() {
    panel.contentView = host
    panel.hasShadow = false
    surface.wantsLayer = true
    surface.layer?.masksToBounds = true
    host.addSubview(surface)
    surface.addSubview(glass)
    surface.addSubview(face)
    surface.addSubview(content)
    content.addSubview(heading)
    content.addSubview(scroll)
    surface.addSubview(ring)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.autohidesScrollers = true
    scroll.documentView = rows
    face.paint = { [weak self] in self?.paintGlass() }
    heading.paint = { [weak self] in self?.paintHeading() }
  }

  func contains(_ point: CGPoint) -> Bool {
    guard let layout else { return false }
    return NSBezierPath(ovalIn: layout.anchor).contains(point) || KajoCorners.path(layout.frame(at: progress)).contains(point)
  }

  func configure(_ items: [QuotaReading], ink: Ink, anchor: CGRect, screen: CGRect, rail: NSWindow) {
    panel.level = NSWindow.Level(rawValue: rail.level.rawValue+1)
    panel.appearance = rail.appearance
    let height = items.reduce(CGFloat.zero) { $0 + QuotaLayout.rowHeight($1) }
    let next = QuotaLayout(anchor: anchor, screen: screen, contentHeight: height)
    let size = next.target.size
    if layout?.target.size != size || items != rows.readings || rows.ink.dark != ink.dark {
      rows.readings = items
      rows.ink = ink
      heading.frame = boxAt(0, 0, size.width, QuotaLayout.header)
      heading.needsDisplay = true
      scroll.frame = boxAt(0, QuotaLayout.header, size.width, size.height-QuotaLayout.header-QuotaLayout.footer)
      rows.frame = boxAt(0, 0, size.width, height)
      rows.needsDisplay = true
    }
    layout = next
  }

  func render(_ amount: CGFloat, drawRing: @escaping (CGPoint) -> Void) {
    guard let layout else { return }
    progress = amount
    let moving = amount < 1
    let area = moving ? layout.target.union(layout.anchor) : layout.target
    let box = layout.frame(at: amount)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if panel.frame != area { panel.setFrame(area, display: false) }
    surface.frame = boxAt(box.minX-area.minX, area.maxY-box.maxY, box.width, box.height)
    surface.layer?.cornerRadius = KajoCorners.radius(box)
    glass.frame = surface.bounds
    face.frame = surface.bounds
    face.needsDisplay = true
    let size = layout.target.size
    let scale = max(0.01, amount)
    let reveal = clamp((amount-0.44)/0.56, 0, 1)
    content.frame = boxAt((1-scale)*32, (box.height-size.height*scale)/2, size.width*scale, size.height*scale)
    content.bounds = CGRect(origin: .zero, size: size)
    content.alphaValue = reveal
    content.isHidden = reveal == 0
    if rows.movingRing != moving {
      rows.movingRing = moving
      rows.needsDisplay = true
    }
    ring.isHidden = !moving
    if moving {
      let radius = layout.anchor.width/2
      let target = rows.firstCenter
      let center = CGPoint(x: radius + (target.x-radius)*amount,
                           y: radius + (QuotaLayout.header+target.y-radius)*amount)
      ring.frame = surface.bounds
      ring.paint = { drawRing(center) }
      ring.alphaValue = 1 - reveal * clamp(self.scroll.contentView.bounds.minY/36, 0, 1)
      ring.needsDisplay = true
    } else { ring.paint = nil }
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  private func paintGlass() {
    let b = face.bounds, ink = rows.ink
    let radius = KajoCorners.radius(b)
    let opacity = ink.controlFill.alphaComponent
    ink.glassBase.withAlphaComponent(opacity + (1-opacity)*(1-progress)).setFill()
    b.fill()
    if opacity < 1 {
      paintGroup(progress) { GlassEdge.draw(b, radius: radius, dark: ink.dark, offset: 0) }
    }
  }

  private func paintHeading() {
    let width = heading.bounds.width, ink = rows.ink
    textAt("用量明细", 20, 23, 112, 16, ink.title, .semibold)
    textAt("已用", width-160, 23, 46, 12, ink.detail, .medium, .right)
    let credits = rows.readings.contains { $0.windows.contains { $0.period == "积分" } }
    textAt(credits ? "重置 / 到期" : "重置时间", width-110, 23, 92, 12, ink.detail, .medium, .right)
  }

  func hide() {
    panel.orderOut(nil)
    ring.paint = nil
    host.onMove = nil
  }
}
