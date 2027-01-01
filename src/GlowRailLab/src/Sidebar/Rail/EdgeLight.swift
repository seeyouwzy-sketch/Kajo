import AppKit
import QuartzCore
final class FloatingPanel: NSPanel {
  init(_ size: NSSize) {
    super.init(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    isFloatingPanel = true
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    acceptsMouseMovedEvents = true
    animationBehavior = .none
    isMovableByWindowBackground = false
  }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
final class EdgeLight {
  static let transfer:CFTimeInterval = 0.48
  private let outgoing=CALayer()
  private(set) var departure:CGPoint?
  static let open: CFTimeInterval = 0.27
  static let gather: CFTimeInterval = 0.42
  static let contact: CFTimeInterval = 1.24
  static let meet = 1.085
  static let barSlide = meet + 0.14
  static let barContact = barSlide + 0.40
  static let finish: CFTimeInterval = 1.55
  // The narrowest trail is 2.6 pt. Keep its outer edge on the first pixel.
  static let seamInset:CGFloat=1.25
  static let startingScale:CGFloat=0.12
  static func barCenter(edge:CGFloat,side:CGFloat,width:CGFloat,scale:CGFloat)->CGFloat {
    // Let the panel clip one point of antialiased round cap at the screen edge.
    edge+side*(width*scale/2-1)
  }

  let panel = FloatingPanel(.init(width: 110, height: 360))
  private let body = CAGradientLayer()
  private let feather = CAGradientLayer()
  private(set) var barIndex:Int?
  private(set) var barLayer:CALayer?
  // The screen overlay is unflipped, but its point sizes match the rail.
  func fitBar(_ size:CGSize) {
    guard let bar=barLayer,bar.bounds.size != size else{return}
    CATransaction.begin();CATransaction.setDisableActions(true)
    bar.bounds=CGRect(origin:.zero,size:size)
    bar.cornerRadius=size.height/2
    CATransaction.commit()
  }
  private let tips = [CALayer(), CALayer()]
  private var expiry: DispatchWorkItem?
  private(set) var destination: CGPoint?
  private var epoch: CFTimeInterval = 0

  init() {
    panel.ignoresMouseEvents = true
    panel.hasShadow = false
    panel.acceptsMouseMovedEvents = false
    // Intentionally unflipped: this view shares the screen's bottom-left origin.
    let view = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
    view.wantsLayer = true
    panel.contentView = view
    view.layer?.addSublayer(body)
    view.layer?.addSublayer(outgoing)
    body.mask = feather
    body.locations = [0, 0.016, 0.04, 0.115, 0.26, 0.48, 0.74, 1]
    feather.startPoint = CGPoint(x: 0.5, y: 0)
    feather.endPoint = CGPoint(x: 0.5, y: 1)
    feather.locations = [0, 0.08, 0.24, 0.76, 0.92, 1]
    feather.colors = [0, 0.60, 1.0, 1.0, 0.60, 0].map {
      NSColor.white.withAlphaComponent($0).cgColor
    }
    for tip in tips {
      tip.bounds = CGRect(x: 0, y: 0, width: 3.5, height: 10)
      tip.cornerRadius = 1.75
      tip.backgroundColor = NSColor.white.cgColor
      tip.shadowOpacity = 1
      tip.shadowRadius = 4
      tip.shadowOffset = .zero
      let trail = CAGradientLayer()
      trail.startPoint = CGPoint(x: 0.5, y: 0)
      trail.endPoint = CGPoint(x: 0.5, y: 1)
      trail.locations = [0, 0.55, 1]
      tip.addSublayer(trail)
      view.layer?.addSublayer(tip)
    }
  }
  func stop() {
    expiry?.cancel()
    expiry = nil
    barLayer?.removeFromSuperlayer();barLayer=nil;barIndex=nil
    destination = nil
    departure=nil;outgoing.sublayers=nil
    body.removeAllAnimations()
    for tip in tips { tip.removeAllAnimations() }
    if panel.isVisible { panel.orderOut(nil) }
  }
  // The same dot leaves the contracted rim and stretches into the first
  // vertical stroke of the blue wave. All positions are overlay-local.
  static func splitDot(from origin:CGPoint,to edge:CGPoint,mint:NSColor,blue:NSColor,release:Double)->CALayer {
    let dot=CALayer()
    let d=transfer
    dot.bounds=CGRect(x:0,y:0,width:5.6,height:5.6)
    dot.cornerRadius=2.8;dot.position=edge;dot.opacity=0
    dot.shadowOpacity=1;dot.shadowOffset = .zero;dot.shadowRadius=5
    dot.backgroundColor=blue.cgColor;dot.shadowColor=blue.cgColor
    func track(_ key:String,_ times:[Double],_ values:[Any]) {
      let a=CAKeyframeAnimation(keyPath:key)
      let first=times[0]
      a.duration=times.last!-first
      a.beginTime=release+first
      a.keyTimes=times.map{NSNumber(value:($0-first)/a.duration)}
      a.values=values
      a.timingFunctions=times.dropFirst().map{_ in CAMediaTimingFunction(name:.easeInEaseOut)}
      a.fillMode = .both;a.isRemovedOnCompletion=false
      dot.add(a,forKey:key)
    }
    track("opacity",[-0.085,0,d,d+0.13],[0,1,1,0])
    track("position.x",[0,d],[origin.x,edge.x])
    track("position.y",[0.06,d],[origin.y,edge.y])
    track("transform.scale.x",[-0.085,0,d-0.12,d],[0.25,1,1,0.67])
    track("transform.scale.y",[-0.085,0,d-0.10,d,d+0.13],[0.25,1,1,4,24])
    for key in ["backgroundColor","shadowColor"] {
      track(key,[d-0.22,d-0.025],[mint.cgColor,blue.cgColor])
    }
    return dot
  }
  // The overlay shares screen coordinates with both the leaving cell and incoming wave.
  private func emit(from origin:CGPoint,to edge:CGPoint,mint:NSColor,blue:NSColor,start:Double) {
    let bright=mint.blended(withFraction:0.75,of:.white) ?? mint
    func track(_ layer:CALayer,_ key:String,_ values:[Any],_ times:[Double]) {
      let a=CAKeyframeAnimation(keyPath:key)
      a.values=values;a.duration=times.last!
      a.keyTimes=times.map{NSNumber(value:$0/a.duration)}
      a.beginTime=layer.convertTime(start,from:nil)
      a.fillMode = .both;a.isRemovedOnCompletion=false
      layer.add(a,forKey:key)
    }
    let burst=CALayer()
    burst.bounds=CGRect(x:0,y:0,width:9,height:9);burst.cornerRadius=4.5
    burst.position=origin;burst.backgroundColor=bright.cgColor
    burst.shadowColor=mint.cgColor;burst.shadowRadius=6;burst.shadowOpacity=1;burst.shadowOffset = .zero
    outgoing.addSublayer(burst)
    track(burst,"opacity",[0,1,0.9,0],[0,0.055,0.11,0.27])
    track(burst,"transform.scale",[0.48,1.25,0.35],[0,0.095,0.27])
    for j in -2...2 {
      let v=CGFloat(j),core=j==0
      let ray=CAShapeLayer(),path=CGMutablePath()
      path.move(to:origin)
      let direction:CGFloat=edge.x<origin.x ? -1:1
      path.addCurve(to:CGPoint(x:edge.x,y:edge.y+v*7.0),
                    control1:CGPoint(x:origin.x+direction*7,y:origin.y+v*2),
                    control2:CGPoint(x:edge.x-direction*9,y:edge.y+v*4.5))
      ray.path=path;ray.frame=outgoing.bounds;ray.fillColor=nil
      ray.strokeColor=core ? bright.cgColor:mint.cgColor
      ray.lineWidth=core ? 2.5:1.15;ray.lineCap = .round
      ray.shadowColor=mint.cgColor;ray.shadowRadius=core ? 4:2.2
      ray.shadowOpacity=1;ray.shadowOffset = .zero
      outgoing.addSublayer(ray)
      track(ray,"strokeEnd",[0,0,0.28,1],[0,0.08,0.22,0.445])
      track(ray,"strokeStart",[0,0,0.25,1],[0,0.21,0.36,0.55])
      track(ray,"opacity",[0,core ? 1:0.56,core ? 1:0.6,0],[0,0.16,0.41,0.56])
    }
    let join=CALayer()
    join.bounds=CGRect(x:0,y:0,width:4,height:32);join.cornerRadius=2
    join.position=edge;join.backgroundColor=mint.cgColor;join.shadowColor=mint.cgColor
    join.shadowRadius=7;join.shadowOffset = .zero;join.shadowOpacity=1
    outgoing.addSublayer(join)
    track(join,"opacity",[0,0,1,1,0],[0,0.36,0.43,0.52,0.65])
    track(join,"transform.scale.y",[0.03,0.03,1,4],[0,0.36,0.48,0.65])
    for key in ["backgroundColor","shadowColor"] {
      track(join,key,[mint.cgColor,mint.cgColor,blue.cgColor],[0,0.43,0.53])
    }
  }
  func converge(
    in area: NSRect, onLeft left: Bool, along rail: NSWindow,
    to target: CGPoint, radius: CGFloat, color: NSColor,
    important: Bool, boost:Int=0, since start: CFTimeInterval,from source:CGPoint?,mint:NSColor,
    bar:(index:Int,size:CGSize)?=nil
  ) {
    let remaining = (bar == nil ? Self.contact + 0.14:2.26) - (CACurrentMediaTime() - start)
    guard remaining > 0 else { return }
    let w = min(area.width, important ? 152.0+CGFloat(boost)*24 : 132.0)
    // On tall displays a docked capsule can sit outside the central 95% strip.
    let inset=floor(area.height*0.025)
    let low=max(area.minY,min(area.minY+inset,min(target.y,source?.y ?? target.y)-22))
    let high=min(area.maxY,max(area.maxY-inset,max(target.y,source?.y ?? target.y)+36))
    let h=ceil(high)-floor(low)
    let frame = CGRect(
      x: left ? area.minX : area.maxX - w, y: floor(low), width: w, height: h)
    if destination == target && panel.frame == frame && epoch == start { return }
    departure=source
    destination = target
    epoch = start
    panel.setFrame(frame, display: false)
    let mid = h / 2
    let y = target.y - frame.minY
    let x = left ? 0.0 : w
    let side: CGFloat = left ? 1 : -1
    let isDot = radius == 0
    let shine = color.blended(withFraction: 0.72, of: .white) ?? color
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body.bounds = CGRect(origin: .zero, size: frame.size)
    body.anchorPoint = CGPoint(x: left ? 0 : 1, y: 0.5)
    body.position = CGPoint(x: x, y: y)
    body.startPoint = CGPoint(x: left ? 0 : 1, y: 0.5)
    body.endPoint = CGPoint(x: left ? 1 : 0, y: 0.5)
    body.colors =
      [shine.cgColor, color.cgColor]
      + [0.96, 0.73, 0.39, 0.16, 0.045, 0].map {
        color.withAlphaComponent($0).cgColor
      }
    feather.frame = body.bounds
    body.locations=boost>0 ? [0,0.025,0.08,0.19,0.36,0.58,0.78,1] : [0,0.016,0.04,0.115,0.26,0.48,0.74,1]
    body.opacity = 0
    func animate(
      _ layer: CALayer, _ key: String, _ times: [Double], _ values: [Any],
      _ curves: [CAMediaTimingFunctionName] = []
    ) {
      let a = CAKeyframeAnimation(keyPath: key)
      a.duration = times.last!
      a.keyTimes = times.map { NSNumber(value: $0 / a.duration) }
      a.values = values
      a.timingFunctions = curves.map { CAMediaTimingFunction(name: $0) }
      a.beginTime = layer.convertTime(start, from: nil)
      a.fillMode = .both
      a.isRemovedOnCompletion = false
      layer.add(a, forKey: key)
    }
    outgoing.frame=CGRect(origin:.zero,size:frame.size)
    if let source {
      let p=CGPoint(x:source.x-frame.minX,y:source.y-frame.minY)
      let edge=CGPoint(x:x+side*Self.seamInset,y:p.y+16)
      if bar != nil {
        let release=outgoing.convertTime(start-Self.transfer,from:nil)
        outgoing.addSublayer(Self.splitDot(from:p,to:edge,mint:mint,blue:color,release:release))
      } else {
        emit(from:p,to:edge,mint:mint,blue:color,start:start-Self.transfer)
      }
    }
    let a = Self.open
    let b = Self.gather
    let c = bar == nil ? Self.contact : Self.barContact
    let meet = Self.meet
    let collapse = bar == nil ? c : meet
    let times: [Double] = [0, a, b, collapse]
    let ease: [CAMediaTimingFunctionName] = [.easeOut, .linear, .easeInEaseOut]
    animate(body, "transform.scale.y", times, [source==nil ? 0.08:0.022, 1, 1, 0.012], ease)
    animate(body, "transform.scale.x", times, [0.8, 1, 1, 0.38], ease)
    animate(body, "position.y", times, [source.map{$0.y-frame.minY+16} ?? mid, mid, mid, y], ease)
    animate(body, "opacity", [0, source==nil ? 0.18:0.065, b, 1.03, collapse + 0.04], [0, 1, 1, 0.94, 0])
    // Keep both tips on the edge until they merge. The bar grows inward
    // from that seam before its center travels to the marker.
    let startX = x + side * Self.seamInset
    let endX = target.x - frame.minX - side * radius
    let inward:[Double] = [0, isDot ? 0.96:0.92, c]
    if let bar {
      let stroke=CALayer()
      barLayer=stroke;barIndex=bar.index
      fitBar(bar.size)
      stroke.position=CGPoint(x:endX,y:y)
      stroke.opacity=0;stroke.backgroundColor=color.cgColor
      stroke.shadowColor=color.cgColor;stroke.shadowOffset = .zero
      stroke.shadowOpacity=1;stroke.shadowRadius=5
      panel.contentView!.layer!.addSublayer(stroke)
      let slide=Self.barSlide
      // Match the center to half the instantaneous width, with identical easing.
      let initialX=Self.barCenter(edge:x,side:side,width:bar.size.width,scale:Self.startingScale)
      let formedX=Self.barCenter(edge:x,side:side,width:bar.size.width,scale:1)
      animate(stroke,"position.x",[0,meet,slide,c],[initialX,initialX,formedX,endX],[.linear,.easeInEaseOut,.easeInEaseOut])
      animate(stroke,"transform.scale.x",[0,meet,slide],[Self.startingScale,Self.startingScale,1],[.linear,.easeInEaseOut])
      animate(stroke,"transform.scale.y",[0,meet,slide],[0.65,0.65,1],[.linear,.easeOut])
      animate(stroke,"opacity",[0,meet-0.035,meet,c,c+0.16,1.92,2.22],[0,0,1,1,1,0.82,0])
      animate(stroke,"backgroundColor",[0,c-0.045,c+0.01,c+0.09,c+0.375],
              [color.cgColor,color.cgColor,NSColor.white.cgColor,shine.cgColor,color.cgColor])
    }
    for (i, tip) in tips.enumerated() {
      let top = i == 1
      let origin = top ? h - 2 : 2
      tip.position = CGPoint(x: endX, y: y)
      tip.opacity = 0
      tip.shadowRadius=boost>0 ? 8:4
      tip.shadowColor = color.cgColor
      if let trail = tip.sublayers?.first as? CAGradientLayer {
        let length = min(112, h * 0.11)
        trail.frame = CGRect(x: 0.45, y: top ? 5 : 5 - length, width: 2.6+CGFloat(boost), height: length)
        let colors = [
          NSColor.white.cgColor, shine.withAlphaComponent(0.52).cgColor,
          color.withAlphaComponent(0).cgColor,
        ]
        trail.colors = top ? colors : Array(colors.reversed())
      }
      animate(tip, "position.x", inward, [startX, startX, bar == nil ? endX : startX], [.linear, .easeInEaseOut])
      animate(tip, "position.y", [0, b, isDot ? meet:c], [origin, origin, y], [.linear, .easeInEaseOut])
      animate(tip, "transform.scale.y", [0, b, 0.68, 0.94, meet, c], [0.01, 0.01, 1, 0.72, isDot ? 0.08:0.36, isDot ? 0.06:0.09])
      animate(tip, "opacity", [0, b, 0.56, bar == nil ? 1.20:meet, bar == nil ? c + 0.035:meet+0.03], [0, 0, 1, 1, 0])
    }
    CATransaction.commit()
    if !panel.isVisible { panel.order(.above, relativeTo: rail.windowNumber) }
    expiry?.cancel()
    let end = DispatchWorkItem { [weak self] in self?.stop() }
    expiry = end
    DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: end)
  }
}
final class LandingRing {
  let root = CALayer()
  private let halves = [CAShapeLayer(), CAShapeLayer()]
  private var radius: CGFloat = 0

  init(
    on parent: CALayer, color: NSColor, time: CFTimeInterval, duration: Double,
    moving: Bool, reduced: Bool, primary: Bool
  ) {
    root.zPosition = 2
    root.backgroundColor = color.withAlphaComponent(primary ? 0.12 : 0.06).cgColor
    root.opacity = primary ? 1 : 0.55
    for arc in halves {
      arc.fillColor = nil
      arc.strokeColor = color.cgColor
      arc.lineWidth = primary ? 1.65 : 1
      arc.lineCap = .round
      arc.shadowRadius = primary ? 2.8 : 0
      arc.shadowColor = color.cgColor
      arc.shadowOffset = .zero
      arc.shadowOpacity = primary ? 0.86 : 0
      root.addSublayer(arc)
    }
    parent.addSublayer(root)
    guard !reduced else { return }
    let start = moving ? EdgeLight.contact - 0.045 : 0.0
    let end = moving ? EdgeLight.finish : 0.22
    let fade = CAKeyframeAnimation(keyPath: "opacity")
    fade.values = [0, 1, 1, primary ? 0.82 : 0.48, 0]
    fade.keyTimes = [0.0, 0.09, end - start, duration - start - 0.40, duration - start].map {
      NSNumber(value: $0 / (duration - start))
    }
    fade.duration = duration - start
    fade.beginTime = root.convertTime(time + start, from: nil)
    fade.fillMode = .both
    fade.isRemovedOnCompletion = false
    root.add(fade, forKey: "hold")
    for arc in halves {
      let draw = CABasicAnimation(keyPath: "strokeEnd")
      draw.fromValue = 0
      draw.toValue = 1
      draw.beginTime = arc.convertTime(time + start, from: nil)
      draw.duration = end - start
      draw.fillMode = .backwards
      draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
      arc.add(draw, forKey: "trace")
    }
  }
  func place(at point: CGPoint, radius r: CGFloat, onLeft: Bool, scale: CGFloat) {
    root.position = point
    guard radius != r else { return }
    radius = r
    root.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
    root.cornerRadius = r
    let start: CGFloat = onLeft ? .pi : 0
    for (index, arc) in halves.enumerated() {
      arc.frame = root.bounds
      arc.contentsScale = scale
      let p = CGMutablePath()
      p.addArc(
        center: CGPoint(x: r, y: r), radius: r, startAngle: start,
        endAngle: start + (index == 0 ? .pi : -.pi), clockwise: index == 1)
      arc.path = p
    }
  }
}
