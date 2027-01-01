import AppKit

// The rail is 40 pt wide. Travel includes the final 8 pt gap. The two
// shoulders meet at a single waist until the glass actually separates.
struct BookmarkPose: Equatable {
  static let distance: CGFloat = 48
  let travel: CGFloat
  let waist: CGFloat
  let gap: CGFloat
  let opacity: CGFloat

  static let closed = BookmarkPose(travel:0,waist:20,gap:0,opacity:0)
  static let open = BookmarkPose(travel:distance,waist:0,gap:8,opacity:1)

  func bulb(_ stem:CGRect) -> CGRect {
    boxAt(stem.minX,stem.minY-travel,stem.width,stem.width/2+(travel-gap)/2)
  }
  func body(_ stem:CGRect) -> CGRect {
    guard gap>0 else {return boxAt(stem.minX,stem.minY-travel,stem.width,stem.height+travel)}
    let top=bulb(stem).maxY+gap
    return boxAt(stem.minX,top,stem.width,stem.maxY-top)
  }

  // A single contour for the material mask, foreground tint and rim. The
  // rounded absolute value makes the waist tangent vertical on both sides.
  // As the waist goes to zero the two ends converge to tangent round caps.
  func contour(_ stem:CGRect) -> NSBezierPath {
    let b=body(stem)
    if gap>0 {
      let path=KajoCorners.path(b)
      path.append(KajoCorners.path(bulb(stem)))
      return path
    }
    let r=stem.width/2
    guard travel>0,waist<r else {return KajoCorners.path(b)}
    let upper=b.minY+r,lower=stem.minY+r,mid=(upper+lower)/2
    let path=NSBezierPath()
    path.move(to:CGPoint(x:b.minX,y:upper))
    path.appendArc(withCenter:CGPoint(x:b.midX,y:upper),radius:r,startAngle:180,endAngle:360)
    let softness=min(0.18,waist/r)
    let span=hypot(1,softness)-softness
    func side(_ sign:CGFloat) {
      for j in -23...24 {
        let v=CGFloat(j)/24
        let t=v*abs(v) // More samples near the point of separation.
        let u=(hypot(t,softness)-softness)/span
        let x=sqrt(waist*waist+(r*r-waist*waist)*u*(2-u))
        path.line(to:CGPoint(x:b.midX+sign*x,y:mid+sign*t*travel/2))
      }
    }
    side(1)
    path.line(to:CGPoint(x:b.maxX,y:b.maxY-r))
    path.appendArc(withCenter:CGPoint(x:b.midX,y:b.maxY-r),radius:r,startAngle:0,endAngle:180)
    path.line(to:CGPoint(x:b.minX,y:lower))
    side(-1)
    path.close()
    return path
  }
}

struct BookmarkMotion {
  let start:Double
  let opening:Bool
  private let initial:Double
  // Time samples from the gentler split in the reference. On the return
  // the narrow bridge forms immediately, then the whole capsule contracts.
  private static let samples:[(Double,BookmarkPose)] = [
    (0,.closed),
    (0.020,.init(travel:1,waist:20,gap:0,opacity:0)),
    (0.080,.init(travel:15,waist:20,gap:0,opacity:0)),
    (0.150,.init(travel:32,waist:20,gap:0,opacity:0.04)),
    (0.183,.init(travel:37,waist:18.5,gap:0,opacity:0.22)),
    (0.217,.init(travel:41,waist:16,gap:0,opacity:0.49)),
    (0.267,.init(travel:45,waist:11.5,gap:0,opacity:0.76)),
    (0.300,.init(travel:46.4,waist:7.6,gap:0,opacity:0.88)),
    (0.317,.init(travel:47,waist:4.8,gap:0,opacity:0.94)),
    (0.334,.init(travel:47.5,waist:0,gap:0,opacity:0.97)),
    (0.353,.init(travel:48,waist:0,gap:5.5,opacity:1)),
    (0.395,.init(travel:48,waist:0,gap:9,opacity:1)),
    (0.460,.open)
  ]
  private static let closing:[(Double,Double)] = [
    (0,0.46),(0.009,0.334),(0.017,0.300),(0.033,0.217),(0.05,0.15),
    (0.10,0.10),(0.15,0.062),(0.19,0.033),(0.22,0)
  ]
  init(opening:Bool,at time:Double,continuing prior:Self?=nil) {
    self.opening=opening
    let phase=prior?.phase(at:time) ?? (opening ? 0:0.46)
    initial=phase
    // Reversing mid-flight reuses the current contour, with no reset.
    if opening {start=time-phase}
    else {
      let (a,b)=Self.interval(Self.closing,where:{$0.1<=phase})
      start=time-(a.0+(b.0-a.0)*(a.1-phase)/(a.1-b.1))
    }
  }
  private static func interval<T>(_ keys:[T],where reached:(T)->Bool)->(T,T) {
    let i=keys.indices.dropFirst().first {reached(keys[$0])} ?? keys.count-1
    return (keys[i-1],keys[i])
  }
  func finished(at time:Double)->Bool { time-start >= (opening ? 0.46:0.22) }
  func phase(at time:Double)->Double {
    let t=time-start
    if opening {return clamp(t,initial,0.46)}
    let (a,b)=Self.interval(Self.closing,where:{$0.0>=t})
    return clamp(a.1+(b.1-a.1)*(t-a.0)/(b.0-a.0),0,initial)
  }
  func pose(at time:Double)->BookmarkPose {
    let p=phase(at:time)
    let (a,b)=Self.interval(Self.samples,where:{$0.0>=p})
    let f=(p-a.0)/(b.0-a.0)
    func mix(_ x:CGFloat,_ y:CGFloat)->CGFloat {x+(y-x)*f}
    return BookmarkPose(travel:mix(a.1.travel,b.1.travel),waist:mix(a.1.waist,b.1.waist),
                        gap:mix(a.1.gap,b.1.gap),opacity:mix(a.1.opacity,b.1.opacity))
  }
}
