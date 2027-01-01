import AppKit

// Rotate only the gradient stroke. The number stays upright, and an idle rail
// needs neither a redraw timer nor a display link.
final class RunningRim {
  private static let rotationStart=CACurrentMediaTime()
  let layer=CAGradientLayer()
  private let arc=CAShapeLayer()
  init(radius r:CGFloat=RailLayout.radius,lineWidth:CGFloat=2.1){
    let d=r+2
    layer.bounds=CGRect(x:0,y:0,width:2*d,height:2*d)
    layer.startPoint=CGPoint(x:0,y:0.5);layer.endPoint=CGPoint(x:1,y:0.5)
    let path=CGMutablePath()
    path.addArc(center:CGPoint(x:d,y:d),radius:r,startAngle:-0.38 * .pi,endAngle:1.38 * .pi,clockwise:false)
    arc.frame=layer.bounds;arc.path=path;arc.lineWidth=lineWidth;arc.lineCap = .round
    arc.fillColor=nil;arc.strokeColor=NSColor.white.cgColor
    layer.mask=arc
  }
  func update(_ f:RailFrame,ink:Ink,reduced:Bool,scale:CGFloat){
    layer.opacity=Float(f.opacity)
    layer.transform=CATransform3DMakeScale(f.scale,f.scale,1)
    update(at:f.center,unknownOnly:f.unknownOnly,ink:ink,reduced:reduced || f.count==0 || f.opacity==0,scale:scale)
  }
  func update(at center:CGPoint,unknownOnly:Bool,ink:Ink,reduced:Bool,scale:CGFloat){
    let tone=unknownOnly ? ink.muted:ink.color(0x00855C,0x78E6B3)
    let peak=unknownOnly ? ink.muted:ink.color(0x00573E,0xB9FFDA)
    layer.contentsScale=scale;arc.contentsScale=scale
    layer.position=center
    layer.colors=[tone.withAlphaComponent(0.35).cgColor,tone.cgColor,peak.cgColor]
    if reduced || unknownOnly {
      layer.removeAnimation(forKey:"turn")
    }else if layer.animation(forKey:"turn")==nil {
      let turn=CABasicAnimation(keyPath:"transform.rotation.z")
      turn.fromValue=0;turn.toValue=2*CGFloat.pi;turn.duration=5
      // A header revealed later joins the capsule at the same angle.
      turn.beginTime=layer.convertTime(Self.rotationStart,from:nil)
      turn.repeatCount = .infinity
      layer.add(turn,forKey:"turn")
    }
  }
}

extension Studio {
  func spot(_ id:String)->CGPoint {
    if let slot=blueSlot(id) {return CGPoint(x:RailLayout.x,y:rail.blueY(slot))}
    return rail.rim(onLeft:lab.position.left)
  }
  func blueSlot(_ id:String)->Int? {pending.firstIndex{$0.id==id}.map(rail.slot)}

  func prepareRail(_ next:RailLayout,event:Arrival?,transfer:Bool,reset:Bool) {
    let old=rail
    rail=next
    if reset || reduced {settleRail();return}
    if old==next && event==nil {return}
    let kind:RailMotion.Kind
    if transfer,let event,let slot=blueSlot(event.row.id) {kind = .transfer(slot)}
    else if let event,DotGrid.Band(event.row.s) == .running {kind = .gather}
    else if old != next {kind = .reflow}
    else {settleRail();return}
    let change=RailMotion(kind:kind,start:CACurrentMediaTime(),from:railFrame,to:RailFrame(next))
    motion=change
    railFrame=change.frame(at:change.start)
  }
  func settleRail(){motion=nil;railFrame=RailFrame(rail)}
  func stepRail(){
    guard let motion else{return}
    let now=CACurrentMediaTime()
    if reduced || now-motion.start>=motion.duration {settleRail()}
    else {railFrame=motion.frame(at:now)}
  }

  // Reading order may differ from the live rail. Resolve the two adjacent
  // IDs once per frame, even when many indicators share the same slot.
  private func blueWeights()->(Int)->CGFloat {
    guard shown,!green,!pending.isEmpty else{return {_ in 0}}
    let lo=Int(state.x),fraction=state.x-CGFloat(lo)
    func slot(_ index:Int)->Int? {
      guard items.indices.contains(index) else{return nil}
      return reading == nil ? rail.slot(index):blueSlot(items[index].id)
    }
    let left=slot(lo),right=slot(lo+1)
    return {i in (left==i ? 1-fraction:0)+(right==i ? fraction:0)}
  }
  func blueRect(_ i:Int)->CGRect {
    let weights=blueWeights()
    return blueRect(i,weight:weights(i))
  }
  private func blueRect(_ i:Int,weight f:CGFloat)->CGRect {
    let w=19+9*f,h=4.4+1.1*f
    return boxAt(RailLayout.x-w/2,railFrame.ys[i]-h/2,w,h)
  }
  func drawRail(){
    let f=railFrame
    let waiting=lab.entry.waitingForLight?.row.id
    let weights=blueWeights()
    for i in f.ys.indices {
      let weight=weights(i)
      let rect=blueRect(i,weight:weight)
      if lab.edge.barIndex==i {lab.edge.fitBar(rect.size)}
      if pending.count==rail.n && waiting==pending[i].id {continue}
      let c=blue.withAlphaComponent((shown && !green ? 0.55:0.86)+0.14*weight)
      halo(CGPoint(x:rect.midX,y:rect.midY),10+4*weight,blue.withAlphaComponent(0.21+0.36*weight))
      roundBox(rect,c)
      roundBox(boxAt(rect.minX+1,rect.minY+0.7,rect.width-2,1),ink.title.withAlphaComponent(0.47*weight))
    }
    if f.separator>0 {
      paintGroup(f.separator){
        let b=boxAt(12,f.line-0.8,34,1.6)
        halo(CGPoint(x:29,y:f.line),15,ink.blue.withAlphaComponent(0.16))
        NSGradient(colors:[blue.withAlphaComponent(0.45),ink.title,blue.withAlphaComponent(0.45)])!.draw(in:b,angle:0)
      }
    }
    if f.opacity>0 {drawCounter(f)}
    if rail.n==0 && !rail.hasRing && f.opacity==0 {circle(29,rail.top+3,2.5,hair)}
  }
  func drawCounter(_ f:RailFrame){
    let tone=f.unknownOnly ? ink.muted:ink.color(0x00573E,0xB9FFDA)
    let ctx=NSGraphicsContext.current!.cgContext
    ctx.saveGState();defer{ctx.restoreGState()}
    ctx.translateBy(x:f.center.x,y:f.center.y)
    ctx.scaleBy(x:f.scale,y:f.scale)
    ctx.setAlpha(f.opacity)
    halo(.zero,18,tone.withAlphaComponent(0.13+0.24*f.flash))
    if f.flash>0 {
      let r=RailLayout.radius
      halo(CGPoint(x:lab.position.left ? -r:r,y:0),7,tone.withAlphaComponent(0.94*f.flash))
      tone.withAlphaComponent(0.78*f.flash).setStroke()
      let rim=NSBezierPath(ovalIn:boxAt(-r,-r,2*r,2*r))
      rim.lineWidth=2.2;rim.stroke()
    }
    label(f.text,boxAt(-11,-10,22,20),f.count>=100 ? 9:11.5,.semibold,tone,align:.center,mono:true)
  }
}
