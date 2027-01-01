import AppKit
import QuartzCore

// Two soft lights move under the ink. Only transforms and opacity change
// between frames, so a resting deck doesn't need a display link.
final class RunningGlow {
  private static let period:CFTimeInterval=12
  private static let start=CACurrentMediaTime()
  private static let height=DeckPose(0,anchor:0).frame.height
  let layer=CALayer()
  private let wash=CAGradientLayer(),core=CAGradientLayer()
  private var profile:Profile?
  private struct Profile:Equatable {
    let id:String
    let strength:CGFloat
    let dark,reduced:Bool
  }

  init(){
    layer.anchorPoint = .zero
    layer.masksToBounds=true
    layer.maskedCorners=[.layerMaxXMinYCorner,.layerMaxXMaxYCorner]
    for light in [wash,core] {
      light.type = .radial
      light.startPoint=CGPoint(x:0.5,y:0.5)
      light.endPoint=CGPoint(x:1,y:1)
      layer.addSublayer(light)
    }
  }

  func update(_ reply:RunningReply,size:CGSize,radius:CGFloat,reduced:Bool) {
    // The widest wash reaches 128 * 1.135 pt into a 450 pt card. Clip just
    // the trailing third and keep the motion in units of the card's height.
    let zoom=size.height/Self.height
    let width=size.width/3
    layer.position=CGPoint(x:size.width-width,y:0)
    layer.bounds=boxAt(0,0,width/zoom,Self.height)
    layer.setAffineTransform(CGAffineTransform(scaleX:zoom,y:zoom))
    layer.cornerRadius=radius/zoom
    let edge=CGPoint(x:layer.bounds.maxX,y:Self.height*0.48)
    wash.position=edge;core.position=edge
    let diameter=256*reply.scale/zoom
    wash.bounds=boxAt(0,0,diameter,diameter)
    // The reader grows vertically. Keep the horizontal falloff inside
    // the trailing third instead of cutting off a magnified radial light.
    core.bounds=boxAt(0,0,Self.height/max(1,zoom),Self.height)

    let expansion=clamp((reply.height-119)/52,0,1)
    let next=Profile(id:reply.id,strength:0.43+0.57*expansion,dark:reply.dark,reduced:reduced)
    guard profile != next else{return}
    profile=next
    // Reused panes follow their session's clock, including after a scroll.
    let offset=Self.period*Double(UInt(bitPattern:reply.id.hashValue))/Double(UInt.max)
    let start=Self.start-offset
    let tint=rgb(reply.dark ? 0x31E6A2:0x00AE79)
    for light in [wash,core] {
      let inner=light === core
      let alpha:CGFloat=inner ? (reply.dark ? 0.285:0.10):(reply.dark ? 0.165:0.055)
      light.colors=[tint.cgColor,tint.withAlphaComponent(0).cgColor]
      light.opacity=Float(alpha)
      light.removeAnimation(forKey:"wave")
      guard !reduced else{continue}
      let wave=Self.wave(inner:inner,alpha:alpha,strength:next.strength)
      wave.beginTime=light.convertTime(start,from:nil)
      light.add(wave,forKey:"wave")
    }
  }

  private static func wave(inner:Bool,alpha:CGFloat,strength:CGFloat)->CAAnimationGroup {
    let shape=CAKeyframeAnimation(keyPath:"transform")
    let brightness=CAKeyframeAnimation(keyPath:"opacity")
    var transforms=[NSValue](),opacities=[CGFloat]()
    // The core and wash drift in opposite directions. Width and light
    // breathe twice per orbit, slightly out of phase with one another.
    let steps=48
    for i in 0...steps {
      let angle=CGFloat(i % steps)*2*CGFloat.pi/CGFloat(steps)
      let drift=sin(angle+0.48)*strength,sway=cos(angle+0.48)*strength
      let breath=sin(2*angle)*strength,roll=sin(2*angle-1.1)*strength
      let sx=inner ? 1+0.185*breath:1+0.135*roll
      let sy=inner ? 1-0.13*breath+0.07*sway:1-0.10*roll
      var transform=CATransform3DMakeScale(sx,sy,1)
      transform.m41=inner ? -height*0.025*(1+sway):0
      transform.m42=height*(inner ? 0.15:-0.115)*drift
      transforms.append(NSValue(caTransform3D:transform))
      opacities.append(alpha*(1+(inner ? 0.15*roll:0.13*breath)))
    }
    shape.values=transforms;brightness.values=opacities
    shape.duration=period;brightness.duration=period
    let group=CAAnimationGroup()
    group.animations=[shape,brightness]
    group.duration=period;group.repeatCount = .infinity
    return group
  }
}
