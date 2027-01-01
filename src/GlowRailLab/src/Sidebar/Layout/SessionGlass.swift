import AppKit

// Work in the final frame. Scaled cards carry their design radius with them;
// small controls stop at a semicircle. Inset strokes share the outer centre.
enum KajoCorners {
  static let maximum:CGFloat = 25

  static func radius(_ rect:CGRect,scale:CGFloat=1)->CGFloat {
    min(maximum*scale,rect.width/2,rect.height/2)
  }

  static func path(_ rect:CGRect,radius outer:CGFloat?=nil,inset:CGFloat=0)->NSBezierPath {
    let r=max(0,(outer ?? radius(rect))-inset)
    return NSBezierPath(roundedRect:rect.insetBy(dx:inset,dy:inset),xRadius:r,yRadius:r)
  }
}

// Keep the native material and the foreground intact. The dial controls
// only the neutral layer, with a floor for compact labels and markers.
struct GlassClarity {
  static let standard:CGFloat=70
  let value:CGFloat
  init(_ value:CGFloat=standard){self.value=clamp(value,0,100)}
  func opacity(_ original:CGFloat,minimum:CGFloat=0)->CGFloat {
    if value<=Self.standard {
      return original+(0.90-original)*(Self.standard-value)/Self.standard
    }
    return original+(minimum-original)*(value-Self.standard)/(100-Self.standard)
  }
}

func sessionGlass(radius: CGFloat) -> NSView {
  if #available(macOS 26.0, *) {
    let pane = NSGlassEffectView()
    pane.style = .regular
    pane.cornerRadius = radius
    return pane
  }
  let pane = NSVisualEffectView()
  pane.state = .active
  pane.blendingMode = .behindWindow
  pane.material = .popover
  pane.wantsLayer = true
  pane.layer?.cornerRadius = radius
  pane.layer?.masksToBounds = true
  return pane
}


// A grazing highlight on the inside edge, in window coordinates. Its
// reflection shifts with the card's vertical travel, never on a timer.
enum GlassEdge {
  static func draw(_ b:CGRect,radius:CGFloat,dark:Bool,offset:CGFloat){
    guard radius>3 else{return}
    let white=NSColor.white
    let t=clamp((offset+b.midY)/560,0,1)
    let shine=CGPoint(x:b.minX+b.width*(0.09+0.38*t),y:b.minY)
    let echo=CGPoint(x:b.maxX-b.width*(0.04+0.15*t),y:b.maxY)
    paintGroup {
      let outer=KajoCorners.path(b,radius:radius)
      outer.addClip()
      let depth=min(14,b.height*0.20)
      let edge=NSGradient(starting:white.withAlphaComponent(dark ? 0.11:0.22),ending:white.withAlphaComponent(0))!
      edge.draw(from:CGPoint(x:0,y:b.minY),to:CGPoint(x:0,y:b.minY+depth),options:[])
      outer.append(KajoCorners.path(b,radius:radius,inset:1.3))
      outer.windingRule = .evenOdd;outer.addClip()
      white.withAlphaComponent(dark ? 0.14:0.31).setFill();b.fill()
      halo(shine,max(44,b.width*0.51),white.withAlphaComponent(0.71))
      halo(echo,max(36,b.width*0.35),white.withAlphaComponent(dark ? 0.48:0.65))
    }
  }
}
