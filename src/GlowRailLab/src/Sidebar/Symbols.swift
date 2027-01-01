import AppKit

enum Mark {
  // The tab stays put while the front flap opens. Both states occupy the
  // same 18 × 16 drawing box and use the caller's foreground colour.
  private static let projectTab:CGPath = {
    let p=CGMutablePath()
    p.move(to:CGPoint(x:1,y:5.3))
    p.addLine(to:CGPoint(x:1,y:3.6))
    p.addQuadCurve(to:CGPoint(x:3,y:1.6),control:CGPoint(x:1,y:1.6))
    p.addLine(to:CGPoint(x:6.3,y:1.6))
    p.addCurve(to:CGPoint(x:9.3,y:3),control1:CGPoint(x:7.6,y:1.6),control2:CGPoint(x:8,y:3))
    p.addLine(to:CGPoint(x:14.4,y:3))
    p.addQuadCurve(to:CGPoint(x:16.5,y:5.3),control:CGPoint(x:16.5,y:3))
    p.closeSubpath()
    return p
  }()

  private static func flap(open:Bool)->CGPath {
    let p=CGMutablePath()
    if open {
      p.move(to:CGPoint(x:1.3,y:13.8))
      p.addLine(to:CGPoint(x:3.8,y:7.7))
      p.addQuadCurve(to:CGPoint(x:5.6,y:6.3),control:CGPoint(x:4.2,y:6.3))
      p.addLine(to:CGPoint(x:16.2,y:6.3))
      p.addQuadCurve(to:CGPoint(x:17.4,y:8),control:CGPoint(x:18,y:6.3))
      p.addLine(to:CGPoint(x:15.5,y:12.9))
      p.addQuadCurve(to:CGPoint(x:13.3,y:14.3),control:CGPoint(x:15,y:14.3))
      p.addLine(to:CGPoint(x:2.8,y:14.3))
    } else {
      p.move(to:CGPoint(x:1,y:6.3))
      p.addLine(to:CGPoint(x:16.5,y:6.3))
      p.addLine(to:CGPoint(x:16.5,y:12.2))
      p.addQuadCurve(to:CGPoint(x:14.4,y:14.3),control:CGPoint(x:16.5,y:14.3))
      p.addLine(to:CGPoint(x:3.1,y:14.3))
      p.addQuadCurve(to:CGPoint(x:1,y:12.2),control:CGPoint(x:1,y:14.3))
    }
    p.closeSubpath()
    return p
  }
  private static let closedFlap=flap(open:false),openFlap=flap(open:true)

  static func project(at center:CGPoint,size:CGFloat,tone:NSColor,open:Bool=false) {
    guard let g=NSGraphicsContext.current?.cgContext else{return}
    g.saveGState();defer{g.restoreGState()}
    g.translateBy(x:center.x-size/2,y:center.y-size*8/18)
    g.scaleBy(x:size/18,y:size/18)
    tone.withAlphaComponent(0.69).setFill()
    g.addPath(projectTab)
    if open {
      g.move(to:CGPoint(x:1,y:5))
      g.addLine(to:CGPoint(x:1,y:12.1))
      g.addLine(to:CGPoint(x:3.8,y:5))
      g.closePath()
    }
    g.fillPath()
    tone.setFill()
    g.addPath(open ? openFlap:closedFlap)
    g.fillPath()
  }

  private static var cache=[String:NSImage]()
  static func draw(_ name:String,at center:CGPoint,size:CGFloat,tone:NSColor) {
    let key=name+":"+tone.description
    if cache[key]==nil {
      let symbol=NSImage(systemSymbolName:name,accessibilityDescription:nil)
        ?? NSImage(systemSymbolName:"questionmark.circle",accessibilityDescription:nil)
      guard let glyph=symbol?.withSymbolConfiguration(.init(pointSize:28,weight:.medium)) else{return}
      cache[key]=NSImage(size:glyph.size,flipped:false){r in
        glyph.draw(in:r)
        tone.setFill();r.fill(using:.sourceIn)
        return true
      }
    }
    guard let icon=cache[key] else{return}
    let f=size/max(1,max(icon.size.width,icon.size.height))
    let w=icon.size.width*f,h=icon.size.height*f
    let frame=CGRect(x:center.x-w/2,y:center.y-h/2,width:w,height:h)
    icon.draw(in:frame,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
  }
}
