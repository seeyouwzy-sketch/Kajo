import AppKit
import QuartzCore

// Clockwise highlights, no view redraw or timer while the display is idle.
final class Runner {
  let root=CALayer()
  private let tiles=(0..<9).map{_ in CALayer()}
  private var key=""
  init() {
    for tile in tiles {root.addSublayer(tile)}
  }
  func place(_ p:CGPoint,ink:Ink,compact:Bool,reduce:Bool,scale:CGFloat) {
    root.position=CGPoint(x:(p.x*scale).rounded()/scale,y:(p.y*scale).rounded()/scale)
    let next="\(ink.dark)-\(compact)-\(reduce)-\(scale)"
    guard next != key else{return}
    key=next
    let step:CGFloat=compact ? 2.25:3.1
    let side:CGFloat=compact ? 1.75:2.35
    let hue=ink.color(0x008150,0x4CF2A2)
    let peak=hue.blended(withFraction:ink.dark ? 0.72:0.12,of:.white) ?? hue
    let order=[0,1,2,5,8,7,6,3,4]
    root.bounds=CGRect(x:0,y:0,width:10,height:10)
    for (i,k) in order.enumerated(){
      let cell=tiles[k]
      let x=5+CGFloat(k%3-1)*step, y=5+CGFloat(k/3-1)*step
      cell.frame=CGRect(x:x-side/2,y:y-side/2,width:side,height:side)
      cell.contentsScale=scale
      cell.cornerRadius=side*0.28
      cell.backgroundColor=hue.cgColor
      cell.removeAllAnimations()
      cell.opacity=i==8 ? 0.52:0.94
      guard i<8 && !reduce else{continue}
      let floor:CGFloat=compact ? 0.46:0.32
      let a=CAKeyframeAnimation(keyPath:"backgroundColor")
      a.keyTimes=[0,0.12,0.36,0.72,0.88,1]
      a.values=[peak.cgColor,hue.cgColor,hue.withAlphaComponent(0.72).cgColor,hue.withAlphaComponent(floor).cgColor,hue.withAlphaComponent(floor).cgColor,peak.cgColor]
      a.duration=compact ? 1.9:1.48
      a.repeatCount = .infinity
      a.beginTime=1+Double(i)*a.duration/8
      cell.add(a,forKey:"chase")
    }
  }
}
