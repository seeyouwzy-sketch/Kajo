import AppKit

// Blend only at real marker positions. Never draw a selection between the bands.
struct DotFocus:Equatable {
  private let from:DotGrid.Slot?,to:DotGrid.Slot?
  private let blend:CGFloat
  init(_ a:DotGrid.Slot?=nil,_ b:DotGrid.Slot?=nil,_ t:CGFloat=0) {
    if t<=0 || a==b {from=a;to=nil;blend=0}
    else if t>=1 {from=b;to=nil;blend=0}
    else {from=a;to=b;blend=t}
  }
  func weight(_ band:DotGrid.Band,_ i:Int)->CGFloat {
    let slot=DotGrid.Slot(band,i)
    return from==slot ? 1-blend:to==slot ? blend:0
  }
  func opacity(_ weight:CGFloat)->CGFloat {
    let strength=(from==nil ? 0:1-blend)+(to==nil ? 0:blend)
    return 1-(strength-weight)*0.46
  }
  func outline(_ p:CGPoint,band:DotGrid.Band,weight:CGFloat,compact:Bool,ink:Ink){
    let blue=band == .unread
    let d:CGFloat=compact ? 8.3:blue ? 10.2:10.8
    let r:CGFloat=blue ? d/2:compact ? 1.9:2.6
    let box=CGRect(x:p.x-d/2,y:p.y-d/2,width:d,height:d)
    let path=NSBezierPath(roundedRect:box,xRadius:r,yRadius:r)
    NSGraphicsContext.saveGraphicsState()
    defer{NSGraphicsContext.restoreGraphicsState()}
    NSGraphicsContext.current?.cgContext.setAlpha(weight)
    let shadow=NSShadow()
    shadow.shadowBlurRadius=compact ? 2.5:4.5
    shadow.shadowColor=ink.tone(band.state)
    shadow.shadowOffset = .zero;shadow.set()
    path.lineWidth=compact ? 1.1:1.35
    ink.color(0x102444,0xFFFFFF).setStroke()
    path.stroke()
  }
}
