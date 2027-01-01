import AppKit

// Readings always follow usage rank. Only the compact badge has a cursor.
struct QuotaCarousel {
  private(set) var readings = [QuotaReading]()
  private(set) var order = [QuotaPool]()
  private var index = 0
  private var cycling = false
  var current: QuotaReading? { readings.indices.contains(index) ? readings[index] : nil }

  mutating func update(_ values: [QuotaReading], order: [QuotaPool], advance: Bool = false) {
    let selected = current
    self.order = order
    func rank(_ item: QuotaReading) -> (Int, Int, String) {
      (order.firstIndex(of: item.pool) ?? order.count, item.provider.iconIndex, item.group)
    }
    readings = values.sorted { rank($0) < rank($1) }
    // At startup an early response from a less-used provider is provisional.
    // Once rotating, keep the current pool through late replies and reordering.
    if readings.isEmpty { cycling = false }
    if advance && readings.count > 1 { cycling = true }
    guard cycling, let position = readings.firstIndex(where: {
      $0.provider == selected?.provider && $0.group == selected?.group
    }) else { index = 0; return }
    index = advance ? (position + 1) % readings.count : position
  }
}

struct QuotaLayout {
  static let diameter: CGFloat = 38
  static let header: CGFloat = 44
  static let footer: CGFloat = 10
  static func rowHeight(_ item: QuotaReading) -> CGFloat { 42 + 20 * CGFloat(item.windows.count) }

  let anchor: CGRect
  let target: CGRect
  var detached: Bool { !target.intersects(anchor) }

  // Prefer a scrollable list below the anchor. Only move beside the rail
  // when there's too little room for even two complete readings.
  init(anchor: CGRect, screen: CGRect, contentHeight: CGFloat) {
    self.anchor = anchor
    let area = screen.insetBy(dx: RailPosition.margin, dy: RailPosition.margin)
    let left = anchor.midX < screen.midX
    let desired = min(contentHeight + Self.header + Self.footer, 540, area.height)
    let available = anchor.maxY - area.minY
    let beside = available < min(desired, Self.header + 2*82 + Self.footer)
    let height = beside ? desired : min(desired, available)
    let y = clamp(anchor.maxY - height, area.minY, area.maxY - height)
    let edge = left ? (beside ? anchor.maxX + 6 : anchor.minX) : (beside ? anchor.minX - 6 : anchor.maxX)
    let width = min(350, left ? area.maxX - edge : edge - area.minX)
    target = boxAt(left ? edge : edge - width, y, width, height)
  }

  func frame(at progress: CGFloat) -> CGRect {
    func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
    return boxAt(mix(anchor.minX, target.minX), mix(anchor.minY, target.minY),
                 mix(anchor.width, target.width), mix(anchor.height, target.height))
  }
}

extension QuotaWindow {
  var percent: String {
    if used > 0 && used < 1 { return "<1%" }
    if used > 99 && used < 100 { return ">99%" }
    return "\(Int(used.rounded()))%"
  }
  var resetLabel: String {
    guard let reset else { return "—" }
    return Self.resetFormat.string(from: reset)
  }
  private static let resetFormat: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "MM/dd HH:mm"
    return formatter
  }()
  func tint(_ ink: Ink) -> NSColor {
    used >= 100 ? ink.tone(3) : ink.color(0x2375DD, 0x63B0FF)
  }
}

enum QuotaRing {
  static func draw(_ item: QuotaReading, at center: CGPoint, ink: Ink) {
    let double = item.windows.count > 1
    for (i, window) in item.windows.enumerated() {
      let radius: CGFloat = i == 0 ? 16 : 12
      let track = NSBezierPath(ovalIn: boxAt(center.x-radius, center.y-radius, 2*radius, 2*radius))
      track.lineWidth = double ? 2.6 : 3.2
      ink.title.withAlphaComponent(0.14).setStroke()
      track.stroke()
      guard window.used > 0 else { continue }
      window.tint(ink).setStroke()
      if window.used == 100 { track.stroke(); continue }
      let arc = NSBezierPath()
      arc.lineWidth = track.lineWidth
      arc.lineCapStyle = .round
      arc.appendArc(withCenter: center, radius: radius, startAngle: -90,
                    endAngle: -90 + 3.6 * window.used, clockwise: false)
      arc.stroke()
    }
    let size: CGFloat = double ? 18 : 23
    AgentMark.cardIcon(item.provider.iconIndex, dark: ink.dark).draw(
      in: boxAt(center.x-size/2, center.y-size/2, size, size),
      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }
}
