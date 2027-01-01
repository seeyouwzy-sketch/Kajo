import AppKit

// Work in points along the inward normal. Both edges share exactly the same
// curve. The 4 pt margin is the entire compression budget, even on a long throw.
struct RailSnap {
  let start:CFTimeInterval
  let restore:Lane?
  let target:CGFloat
  private let side:CGFloat
  private let gap:CGFloat
  private let compression:CGFloat
  private let momentum:CGFloat
  let approach:Double
  let release:Double
  var duration:Double {approach+release}

  init(from x:CGFloat,to target:CGFloat,left:Bool,velocity:CGFloat,
       start:CFTimeInterval,restore:Lane?=nil) {
    self.start=start
    self.restore=restore
    self.target=target
    side=left ? 1:-1
    gap=(x-target)*side
    // A capsule already pressed against the edge only needs to spring back.
    compression=gap<=0 ? -gap:min(RailPosition.sideInset,0.55*sqrt(gap))
    approach=gap<=0 ? 0:min(0.325,0.09+0.0085*sqrt(gap))
    release=0.09+0.018*compression
    // Match the speed of a flick toward the chosen edge without letting it
    // skip the approach or reverse the destination on release.
    momentum=clamp(-side*velocity*approach/max(1,gap+compression),0,1.5)
  }

  func x(at time:CFTimeInterval)->CGFloat {
    let elapsed=max(0,time-start)
    if elapsed>=duration {return target}
    if elapsed<approach {
      let t=elapsed/approach,u=1-t
      // Cubic Hermite interpolation, stopping briefly at maximum compression.
      let progress=t*t*(3-2*t)+momentum*t*u*u
      return target+side*(gap-(gap+compression)*progress)
    }
    // A single small rebound with zero velocity at both ends.
    let t=(elapsed-approach)/release
    return target-side*compression*cos(1.5 * .pi*t)*(1-t*t)
  }

  static func dragX(_ x:CGFloat,in area:CGRect)->CGFloat {
    let left=x+RailPosition.width/2<area.midX
    let side:CGFloat=left ? 1:-1
    let limit=RailPosition.sideInset
    let rest=left ? area.minX+limit:area.maxX-RailPosition.width-limit
    let gap=side*(x-rest)
    // Soften further pushing at the edge. The pointer remains free to pull away.
    if gap<0 {return rest+side*limit*tanh(gap/limit)}
    let proximity=max(0,1-gap/60)
    return x-side*gap*0.72*proximity*proximity
  }
}
