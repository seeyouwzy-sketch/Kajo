import AppKit

// Local coordinates. The initial two caps touch, share a waist, then
// either flatten into a single bar or pinch off at the folder switcher.
struct SearchShape {
  let path:NSBezierPath
  let lens,old,new:CGFloat
  init(_ t:CGFloat,folder:Bool,width:CGFloat) {
    func ease(_ a:CGFloat,_ b:CGFloat)->CGFloat {
      let x=clamp((t-a)/(b-a),0,1)
      return x*x*(3-2*x)
    }
    let r:CGFloat=folder ? 20:19
    let gap0:CGFloat=folder ? 9:10
    let start=width+gap0+2*r
    let target:CGFloat=folder ? 386:399
    let right=start+(target-start)*ease(0.09,0.88)+3*sin(.pi*ease(0.75,1))
    let gap=gap0*(1-ease(0,0.14))+(folder ? 8*ease(0.79,1):0)
    let join=ease(0.14,0.39)*(folder ? 1-ease(0.41,0.79):1)
    let center=width+gap0/2
    let mid=min(right-2*r-gap/2,center+(60-center)*(folder ? ease(0.11,0.71):0))
    let x=start-r+((folder ? 84:22)-(start-r))*ease(0.135,0.745)
    lens=folder ? max(x,mid+gap/2+r):min(x,right-r)
    old=1-ease(0,0.25)
    new=ease(0.68,0.93)
    let p=NSBezierPath()
    path=p
    if gap>0 {
      p.append(KajoCorners.path(boxAt(0,0,mid-gap/2,2*r)))
      p.append(KajoCorners.path(boxAt(mid+gap/2,0,right-mid-gap/2,2*r)))
      return
    }
    if join>=1 {p.append(KajoCorners.path(boxAt(0,0,right,2*r)));return}
    let waist=r*sin(join * .pi/2),span=r*cos(join * .pi/2)
    let soft=min(0.18,waist/r)
    p.move(to:CGPoint(x:r,y:0))
    for sign:CGFloat in [1,-1] {
      for j in -24...24 {
        let v=CGFloat(j)/24,z=v*abs(v)
        let u=(hypot(z,soft)-soft)/(hypot(1,soft)-soft)
        let h=sqrt(waist*waist+span*span*u*(2-u))
        p.line(to:CGPoint(x:mid+sign*z*span,y:r-sign*h))
      }
      let cap=CGPoint(x:sign>0 ? right-r:r,y:r)
      p.appendArc(withCenter:cap,radius:r,startAngle:sign>0 ? -90:90,endAngle:sign>0 ? 90:270)
    }
    p.close()
  }
}

final class SearchMorph:NSView {
  override var isFlipped:Bool {true}
  override func hitTest(_ point:NSPoint)->NSView? {nil}
  private let material=sessionGlass(radius:0)
  private let mask=CAShapeLayer()
  private var timer:Timer?
  private var opening=false
  private var phase:CGFloat=0
  private var start=0.0
  private var width:CGFloat=164
  private var folder=false
  private var ink=Ink(dark:false)
  private var title="",count="",result=""
  private var panes=[NSView]()
  private weak var field:NSTextField?
  private weak var editor:NSText?
  private let face=SearchFace()
  private final class SearchFace:NSView {
    override var isFlipped:Bool {true}
    override func draw(_ dirtyRect:NSRect){(superview as? SearchMorph)?.paint()}
  }
  override init(frame:NSRect){
    super.init(frame:frame)
    wantsLayer=true
    material.wantsLayer=true
    addSubview(material);addSubview(face)
    layer?.mask=mask
  }
  required init?(coder:NSCoder){fatalError()}
  deinit {timer?.invalidate()}
  func sync(in host:NSView,panes:[NSView],field:NSTextField?,ink:Ink,
            title:String,count:String,result:String,folderWidth:CGFloat?) {
    let next=field != nil
    if next != opening {
      opening=next
      start=CACurrentMediaTime()-(opening ? phase*0.46:(1-phase)*0.22)
      if timer==nil {
        let clock=Timer(timeInterval:1.0/120,repeats:true){[weak self] _ in self?.tick()}
        timer=clock
        RunLoop.main.add(clock,forMode:.common)
      }
    }
    guard timer != nil else{return}
    self.panes=panes
    self.field=field
    self.ink=ink;self.title=title;self.count=count;self.result=result
    folder=folderWidth != nil
    width=folderWidth ?? SectionHeader.frame.width
    if superview==nil {
      frame=folder ? boxAt(19,18,390,40):boxAt(36,20,403,38)
      material.frame=bounds;face.frame=bounds
      mask.frame=bounds
      host.addSubview(self)
    }
    tick()
  }
  private func tick(){
    let elapsed=CACurrentMediaTime()-start
    let ws=NSWorkspace.shared
    phase=clamp(opening ? elapsed/0.46:1-elapsed/0.22,0,1)
    if ws.accessibilityDisplayShouldReduceMotion || isHiddenOrHasHiddenAncestor || window==nil {
      phase=opening ? 1:0
    }
    let done=phase==(opening ? 1:0)
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer {CATransaction.commit()}
    for pane in panes {pane.alphaValue=done ? 1:(pane is NSButton ? 0.02:0)}
    if let current=field?.currentEditor(),current !== editor {
      editor?.alphaValue=1;editor=current
    }
    let pose=SearchShape(phase,folder:folder,width:width)
    field?.alphaValue=done ? 1:max(0.02,pose.new)
    editor?.alphaValue=done || field==nil ? 1:pose.new
    if done {
      timer?.invalidate();timer=nil;editor=nil
      superview?.needsDisplay=true
      panes.removeAll()
      removeFromSuperview()
      return
    }
    mask.path=pose.path.cgPath
    face.needsDisplay=true
  }
  private func paint(){
    let pose=SearchShape(phase,folder:folder,width:width)
    let r=bounds.midY
    ink.controlFill.setFill();bounds.fill()
    NSColor.white.withAlphaComponent(ink.dark ? 0.22:0.55).setStroke()
    pose.path.lineWidth=2;pose.path.stroke()
    paintGroup(pose.old){
      if !folder {Mark.draw("clock.arrow.circlepath",at:CGPoint(x:24,y:r),size:17,tone:ink.detail)}
      let cw=folder ? ceil((count as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:13,weight:.medium)]).width)+2:36
      textAt(title,folder ? 39:42,r,folder ? width-82-cw:77,folder ? 15:14.5,folder ? ink.project:ink.title,.semibold)
      textAt(count,width-cw-(folder ? 32:18),r,cw,folder ? 13:15,ink.detail,folder ? .medium:.semibold,.right)
    }
    if folder {
      Mark.project(at:CGPoint(x:22,y:r),size:17,tone:ink.project)
      let f=clamp((phase-0.19)/0.54,0,1)
      Mark.draw("chevron.down",at:CGPoint(x:width-17+(56-width)*f*f*(3-2*f),y:r),size:11,tone:ink.project)
    }
    Mark.draw("magnifyingglass",at:CGPoint(x:pose.lens,y:r),size:folder ? 16:17,tone:ink.detail)
    paintGroup(pose.new){
      textAt(result,folder ? 292:308,r,folder ? 56:44,folder ? 12:13,ink.detail,.medium,.right)
      Mark.draw("xmark.circle.fill",at:CGPoint(x:folder ? 366:377,y:r),size:17,tone:ink.muted)
    }
  }
}
