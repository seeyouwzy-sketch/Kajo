import AppKit

// Coordinates are in the flipped entry view. A running group always occupies
// one row, even when only sessions of unknown status remain.
struct RailLayout:Equatable {
  static let radius:CGFloat=12.5
  static let x:CGFloat=29
  let unread,running,unknown:Int
  init(_ unread:Int,_ running:Int,unknown:Int=0) {
    self.unread=unread;self.running=running;self.unknown=unknown
  }
  var n:Int {min(12,unread)}
  var hasRing:Bool {running+unknown>0}
  var mixed:Bool {n>0 && hasRing}
  var top:CGFloat {DotGrid.top+17}
  var span:CGFloat {min(98,CGFloat(max(0,n-1))*11)}
  var line:CGFloat {n==0 ? DotGrid.top:top+span+17}
  var center:CGPoint {CGPoint(x:Self.x,y:line+31)}
  func rim(onLeft:Bool)->CGPoint {CGPoint(x:center.x+(onLeft ? -Self.radius:Self.radius),y:center.y)}
  var height:CGFloat {max(45,line-DotGrid.top+(hasRing ? 62:0))}
  func blueY(_ i:Int)->CGFloat {top+CGFloat(i)*span/CGFloat(max(1,n-1))}
  func slot(_ index:Int)->Int {index*n/max(1,unread)}
}

struct RailFrame {
  var height,line,separator:CGFloat
  var ys:[CGFloat]
  var center:CGPoint
  var count:Int
  var unknownOnly:Bool
  var text:String {unknownOnly ? "?":String(count)}
  var opacity:CGFloat
  var scale:CGFloat=1
  var flash:CGFloat=0
  func releasePoint(onLeft:Bool)->CGPoint {
    CGPoint(x:center.x+(onLeft ? -1:1)*RailLayout.radius*RailMotion.contraction,y:center.y)
  }
  init(_ layout:RailLayout){
    height=layout.height;line=layout.line;separator=layout.mixed ? 1:0
    ys=(0..<layout.n).map(layout.blueY)
    center=layout.center;count=layout.running;opacity=layout.hasRing ? 1:0
    unknownOnly=layout.running==0 && layout.unknown>0
  }
}

private func ease(_ x:CGFloat)->CGFloat {
  let t=min(1,max(0,x))
  return t*t*(3-2*t)
}
private func mix(_ x:CGFloat,_ y:CGFloat,_ t:CGFloat)->CGFloat {x+(y-x)*t}

// The screen overlay takes over at release. The rail only animates the layout.
struct RailMotion {
  enum Kind:Equatable {case gather,transfer(Int),reflow}
  static let release=0.17
  static let contraction:CGFloat=0.88
  static let shift=0.49
  let kind:Kind,start:Double
  let from:RailFrame,to:RailFrame
  var duration:Double {
    switch kind {
    case .gather:return EdgeLight.contact+0.48
    case .transfer:return Self.release+Self.shift
    case .reflow:return 0.36
    }
  }

  func frame(at time:Double)->RailFrame {
    let s=time-start
    if s>=duration {return to}
    var f=to
    let moving:CGFloat
    switch kind {
    case .gather:
      moving=ease(s/0.40)
      let t=s-EdgeLight.contact
      if t<0 {
        f.count=from.count
        f.unknownOnly=from.unknownOnly
        f.opacity=mix(from.opacity,1,ease((t+0.24)/0.24))
      }
      f.flash=ease((t+0.055)/0.075)*(1-ease((t-0.02)/0.40))
      f.scale=1+0.122*ease(t/0.145)-0.14*ease((t-0.145)/0.205)+0.018*ease((t-0.35)/0.13)
    case .transfer:
      let t=s-Self.release
      moving=ease(t/Self.shift)
      f.scale=mix(1,Self.contraction,ease(s/Self.release))+(1.03-Self.contraction)*ease(t/0.19)-0.03*ease((t-0.19)/0.17)
      if t<0 {f.count=from.count;f.unknownOnly=from.unknownOnly}
      if to.opacity==0 {
        f.opacity=from.opacity*(1-ease(t/0.19))
        f.scale *= 1-ease(t/0.22)*0.65
      }
    case .reflow:
      moving=ease(s/duration)
      f.opacity=mix(from.opacity,to.opacity,moving)
      if to.opacity==0 {f.count=from.count;f.unknownOnly=from.unknownOnly}
    }
    f.height=mix(from.height,to.height,moving)
    f.scale += (from.scale-1)*(1-ease(s/0.14))
    f.flash += from.flash*(1-ease(s/0.14))
    f.separator=mix(from.separator,to.separator,moving)
    // When a band disappears, fade it in place instead of crossing the clock.
    f.line=to.separator==0 ? from.line:from.separator==0 ? to.line:mix(from.line,to.line,moving)
    if to.opacity==0 {f.center=from.center}
    else if from.opacity>0 {f.center.y=mix(from.center.y,to.center.y,moving)}
    for i in f.ys.indices {
      var old=i
      if case .transfer(let slot)=kind,to.ys.count>from.ys.count {
        if i==slot {continue}
        if i>slot {old-=1}
      }
      if from.ys.indices.contains(old) {f.ys[i]=mix(from.ys[old],to.ys[i],moving)}
    }
    return f
  }
}
