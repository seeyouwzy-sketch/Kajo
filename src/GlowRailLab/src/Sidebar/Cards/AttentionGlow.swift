import AppKit

// Both sizes use the same 450 x 171 light field. The clock survives a handoff
// between the miniature, moving cover and interactive glass pane.
final class AttentionGlow {
  static let epoch=CACurrentMediaTime()
  static let period=4.2
  let layer=CALayer()
  private let wash=CAGradientLayer(),core=CAGradientLayer()
  private var profile:Profile?
  private struct Profile:Equatable {
    let priority:FanPriority
    let dark,animated:Bool
  }
  init(){
    layer.anchorPoint = .zero
    layer.bounds=CGRect(origin:.zero,size:FanPose.card)
    for light in [wash,core] {
      light.type = .radial
      light.startPoint=CGPoint(x:0.5,y:0.5)
      light.endPoint=CGPoint(x:1,y:1)
      layer.addSublayer(light)
    }
  }
  func update(_ priority:FanPriority,ink:Ink,motion:Bool){
    let animated=motion && priority != .asynchronous
    let next=Profile(priority:priority,dark:ink.dark,animated:animated)
    guard next != profile else{return}
    profile=next
    for light in [wash,core] {
      let inner=light===core
      let tint=priority.tint(ink)
      light.colors=[tint.cgColor,tint.withAlphaComponent(0).cgColor]
      let base=Self.sample(inner,0.25)
      light.bounds=boxAt(0,0,base.radius.width*2,base.radius.height*2)
      light.position=base.point
      light.opacity=Float(base.alpha)
      light.removeAnimation(forKey:"breath")
      guard animated else{continue}
      let movement=CAKeyframeAnimation(keyPath:"position")
      let stretch=CAKeyframeAnimation(keyPath:"transform")
      let brightness=CAKeyframeAnimation(keyPath:"opacity")
      let samples=(0...48).map{Self.sample(inner,CGFloat($0)/48)}
      movement.values=samples.map{NSValue(point:$0.point)}
      stretch.values=samples.map{NSValue(caTransform3D:CATransform3DMakeScale(
        $0.radius.width/base.radius.width,$0.radius.height/base.radius.height,1))}
      brightness.values=samples.map{NSNumber(value:Double($0.alpha))}
      let group=CAAnimationGroup()
      let frames=[movement,stretch,brightness]
      for a in frames {a.duration=Self.period}
      group.animations=frames
      group.duration=Self.period
      group.repeatCount = .infinity
      group.beginTime=light.convertTime(Self.epoch,from:nil)
      light.add(group,forKey:"breath")
    }
  }
  static func sample(_ inner:Bool,_ phase:CGFloat)->(point:CGPoint,radius:CGSize,alpha:CGFloat){
    let a=phase*2*CGFloat.pi,t=(1-cos(a))/2
    if inner {
      return (CGPoint(x:444-10*t,y:20+14*t+8*sin(a)),CGSize(width:92+26*t,height:86+17*t),0.43+0.41*t)
    }
    return (CGPoint(x:450,y:33-13*t-8*sin(a)),CGSize(width:145+14*t,height:127+14*t),0.29+0.19*t)
  }
}

extension Studio {
  func breathes(_ row:Row)->Bool {
    !reduced && (!lab.isLive || lab.sessions.allowsReminder(for:row))
  }
}

// The glass, light and preview share a rotated mask. Never paint a solid
// backing into the card, and never redraw text for a brightness change.
final class FanGlass:NSView {
  private var panes=[Pane]()
  override var isFlipped:Bool {true}
  override func hitTest(_ point:NSPoint)->NSView? {nil}

  private final class Pane:NSVisualEffectView {
    let clip=CAShapeLayer()
    let glow=AttentionGlow()
    let face=GlassFace()
    override var isFlipped:Bool {true}
    override init(frame:NSRect){
      super.init(frame:frame)
      state = .active
      blendingMode = .behindWindow
      material = .popover
      wantsLayer=true
      layer?.mask=clip
      layer?.addSublayer(glow.layer)
      face.wantsLayer=true
      addSubview(face)
    }
    required init?(coder:NSCoder){fatalError()}

    func render(_ tile:FanTile,studio:Studio,front:CGPath?){
      let p=tile.pose,row=tile.row,ink=studio.ink
      let b=p.bounds.integral
      if frame != b {frame=b}
      face.frame=bounds
      alphaValue=p.alpha
      var transform=p.transform.translatedBy(x:p.rect.minX,y:p.rect.minY)
      transform.tx-=b.minX;transform.ty-=b.minY
      let rect=CGRect(origin:.zero,size:FanPose.card)
      clip.frame=bounds
      var path=KajoCorners.path(rect).cgPath.copy(using:&transform)!
      if let front {
        var local=CGAffineTransform(translationX:-b.minX,y:-b.minY)
        path=path.subtracting(front.copy(using:&local)!)
      }
      clip.path=path
      let priority=FanPriority(row)
      // On the right rail the free ends of the folded cards point left.
      let mirror = !p.left && p.scale < 0.7
      let light=mirror ? transform.translatedBy(x:450,y:0).scaledBy(x:-1,y:1):transform
      glow.layer.setAffineTransform(light)
      glow.update(priority,ink:ink,motion:studio.breathes(row))
      let link=studio.lab.folders.projectForID[row.id].flatMap{studio.lab.folders.labels[$0]}
      let layout=studio.previews.layout(row,liveMode:studio.lab.isLive,folderLink:link,focus:nil)
      face.paint={
        let g=NSGraphicsContext.current!.cgContext
        g.concatenate(transform)
        let rim=KajoCorners.path(rect,inset:0.5/p.scale)
        rim.lineWidth=1/p.scale
        ink.color(0x485270,0xFFFFFF,0.26).setStroke();rim.stroke()
        let alpha:CGFloat=p.depth==0 ? 1:0.27+0.53*clamp((p.scale-0.16)/0.25,0,1)
        paintGroup(alpha){
          layout.drawContent(row,ink:ink,height:171,button:false)
          label(layout.stamp,boxAt(PreviewLayout.right-layout.stampWidth,143,layout.stampWidth,18),
                layout.stampSize,.medium,ink.attentionText(row.s),align:.right,mono:true)
        }
      }
      face.needsDisplay=true
    }
  }
  func show(_ tiles:[FanTile],in studio:Studio,front:CGRect?=nil){
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer{CATransaction.commit()}
    while panes.count>tiles.count {panes.removeLast().removeFromSuperview()}
    let cutout=front.map{KajoCorners.path($0.insetBy(dx:-1,dy:-1)).cgPath}
    for (i,tile) in tiles.enumerated(){
      if i==panes.count {
        let pane=Pane(frame:.zero)
        addSubview(pane)
        panes.append(pane)
      }
      panes[i].render(tile,studio:studio,front:cutout)
    }
  }
}
