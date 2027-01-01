import AppKit

func rgb(_ c:Int,_ alpha:CGFloat=1)->NSColor {
  NSColor(srgbRed:CGFloat((c>>16)&255)/255,green:CGFloat((c>>8)&255)/255,
          blue:CGFloat(c&255)/255,alpha:alpha)
}
struct Ink {
  var dark:Bool
  var clarity=GlassClarity()
  func color(_ light:Int,_ night:Int,_ a:CGFloat=1)->NSColor {rgb(dark ? night:light,a)}
  var title:NSColor {color(0x17263F,0xF6F8FF)}
  var detail:NSColor {color(0x293E59,0xDEE9FC)}
  var muted:NSColor {color(0x546682,0xADBFD9)}
  var controlFill:NSColor {
    let ws=NSWorkspace.shared
    if ws.accessibilityDisplayShouldReduceTransparency || ws.accessibilityDisplayShouldIncreaseContrast {return glassBase}
    return glassBase.withAlphaComponent(clarity.opacity(dark ? 0.58:0.57,minimum:0.41))
  }
  var glassBase:NSColor {color(0xFFFFFF,0x101925)}
  var glassShadow:NSColor {rgb(0x061028)}
  var searchMatch:NSColor {color(0x4A8CDC,0x78B1F6)}
  var project:NSColor {color(0x555555,0xD8D8D8)}
  var projectHover:NSColor {color(0x222222,0xFFFFFF)}
  var blue:NSColor {color(0x285FC5,0x97CEFF)}
  func tone(_ s:Int,folder:Bool=false)->NSColor {
    switch s {
    case 0...2:return color(folder ? 0x955705:0xBC730E,0xFFCA72)
    case 3:return color(folder ? 0xC92D3E:0xD93E4D,0xFF777B)
    case 4:return color(0x146ADC,0x75B5FF)
    case 5,6:return color(folder ? 0x007651:0x00855C,0x65DFAB)
    default:return muted
    }
  }
}
func label(_ string:String,_ frame:CGRect,_ size:CGFloat,_ weight:NSFont.Weight,_ color:NSColor,
           align:NSTextAlignment = .left, mono:Bool=false, measuredHeight:CGFloat?=nil) {
  guard frame.width>0,!string.isEmpty else{return}
  let font=mono ? NSFont.monospacedDigitSystemFont(ofSize:size,weight:weight):NSFont.systemFont(ofSize:size,weight:weight)
  let p=NSMutableParagraphStyle();p.alignment=align;p.lineBreakMode = .byTruncatingTail
  // Tail truncation still honors explicit paragraph breaks. Measure and draw one line.
  let text=NSAttributedString(string:firstDisplayLine(string),attributes:[.font:font,.foregroundColor:color,.paragraphStyle:p])
  let h=measuredHeight ?? ceil(text.size().height)
  text.draw(in:CGRect(x:frame.minX,y:frame.midY-h/2,width:frame.width,height:h+2))
}
func roundBox(_ rect:CGRect,_ c:NSColor) {
  c.setFill();KajoCorners.path(rect).fill()
}
final class GlassHost:NSView {
  override var isFlipped:Bool {true}
}
final class Surface:NSView {
  override var isFlipped:Bool {true}
  var ink=Ink(dark:true)
  private var pieces=[(CGRect,CGFloat)]()
  private var panes=[NSView]()
  private var kind:Lane = .current
  let heading=GlassPool(clipped:false)
  private var count=0
  func refreshHeading(){
    guard kind == .urgent,count>0,!isHidden else{return}
    if heading.superview == nil {addSubview(heading)}
    heading.begin(bounds,ink,false)
    SectionHeader.place(in:heading,lane:.urgent,count:count,ink:ink)
    heading.end()
  }
  func clear(){
    panes.forEach{$0.removeFromSuperview()};panes=[];pieces=[]
    heading.removeFromSuperview();count=0
  }
  func configure(_ lane:Lane,_ n:Int,dark:Bool) {
    ink.dark=dark;kind=lane;count=n
    let num=min(n,5)
    if lane != .urgent || n==0 {heading.removeFromSuperview()}
    if num==0 {
      let rect=bounds.insetBy(dx:22,dy:10)
      pieces=[(rect,KajoCorners.radius(rect))]
    } else if lane == .urgent {
      let rect=AttentionLayout.list(n)
      pieces=[(rect,KajoCorners.radius(rect))]
      refreshHeading()
    } else {
      let start=(5-num)/2
      pieces=(start..<(start+num)).map{ index in
        let rect=Rack.card(index).offsetBy(dx:0,dy:-Rack.shift(n))
        return (rect,KajoCorners.radius(rect,scale:Rack.size[index+1]))
      }
    }
    for v in panes {v.removeFromSuperview()}
    panes=pieces.map{r,corner in
      let glass=sessionGlass(radius:corner);glass.frame=r
      superview?.addSubview(glass,positioned:.below,relativeTo:self)
      return glass
    }
    needsDisplay=true
  }
  override func draw(_ dirtyRect:NSRect) {
    let solid=NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    for (r,corner) in pieces {
      let curve=KajoCorners.path(r,radius:corner,inset:1.4)
      let base=kind == .urgent ? ink.color(0xF2F5F9,0x1D232E):ink.color(0xF6F7F9,0x1E232B)
      let level:CGFloat=solid ? 1:kind == .urgent ? ink.clarity.opacity(0.08):(r.width>435 ? 0.79:0.70)
      NSGradient(starting:base.withAlphaComponent(level),ending:base.withAlphaComponent(solid ? 1:level+0.09))!.draw(in:curve,angle:74)
      if !solid {
        let edge=ink.color(0xFFFFFF,0xEFF5FF,ink.dark ? 0.055:0.21)
        NSGradient(starting:edge,ending:edge.withAlphaComponent(0))!.draw(in:curve,angle:77)
        ink.color(0x456180,0xEFF5FF,ink.dark ? 0.16:0.20).setStroke()
        curve.lineWidth=0.8;curve.stroke()
      }
      if !solid && kind == .urgent {GlassEdge.draw(r,radius:corner,dark:ink.dark,offset:0)}
      if r.width>435 && kind != .urgent && pieces.count>1 {
        NSGraphicsContext.saveGraphicsState()
        curve.addClip()
        let hue=ink.color(0x588AB9,0xBCE1FF,0.08)
        NSGradient(starting:hue,ending:hue.withAlphaComponent(0))!.draw(fromCenter:CGPoint(x:r.minX+68,y:r.minY),radius:1,toCenter:CGPoint(x:r.minX+68,y:r.minY),radius:230,options:[])

        NSGraphicsContext.restoreGraphicsState()
      }
    }
  }
}

// All tint stays inside each fixed pane. Leave the reading area neutral.
enum LightWash {
  static func draw(_ s:Int,in rect:CGRect,ink:Ink,fresh:Bool=false) {
    guard s<7 else{return}
    let g=NSGraphicsContext.current!.cgContext
    let hue=ink.tone(s)
    let y=rect.minY+rect.height*CGFloat([0.24,0.50,0.76,0.50,0.27,0.73,0.73][s])
    let intensity:CGFloat=(s==3 || fresh ? 1.2:1)*(ink.dark ? 1:0.88)
    func light(_ width:CGFloat,_ height:CGFloat,_ amount:CGFloat,_ offset:CGFloat=0) {
      g.saveGState()
      g.translateBy(x:rect.maxX-offset,y:y)
      g.scaleBy(x:width,y:height)
      let a=hue.withAlphaComponent(amount*intensity)
      NSGradient(starting:a,ending:a.withAlphaComponent(0))!.draw(fromCenter:.zero,radius:0,toCenter:.zero,radius:1,options:[])
      g.restoreGState()
    }
    light(rect.width*0.64,rect.height*1.6,0.24)
    light(rect.width*0.36,rect.height*0.85,0.26)
    light(28,rect.height*0.56,0.48,1)
    light(6,rect.height*0.39,0.76,2)
  }
}

enum TypeLayer {
  static func make(_ row:Row,ink:Ink)->NSImage {
    let detail=[row.folder,row.waiting].filter{!$0.isEmpty}.joined(separator:"   ·   ")
    let mark=AgentMark.icon(row.a,dark:ink.dark)
    let art=NSImage(size:CGSize(width:386,height:56),flipped:true){ _ in
      let font=NSFont.systemFont(ofSize:20,weight:.semibold)
      let natural=(row.title as NSString).size(withAttributes:[.font:font]).width
      let available:CGFloat=DotGrid.Band(row.s) == nil ? 345:311
      let size=min(20,max(16,20*available/max(1,natural)))
      mark.draw(in:CGRect(x:0,y:17,width:22,height:22),from:.zero,operation:.sourceOver,fraction:0.92,respectFlipped:true,hints:nil)
      SessionTitle.draw(row.title,CGRect(x:36,y:detail.isEmpty ? 13:2,width:available,height:30),size,ink.title)
      label(detail,CGRect(x:36,y:30,width:available,height:22),13.5,.medium,ink.detail)
      return true
    }
    art.cacheMode = .always
    return art
  }
  static func draw(_ art:NSImage,pose:Pose,ink:Ink,phase:CGFloat) {
    let g=NSGraphicsContext.current!.cgContext
    g.saveGState();defer{g.restoreGState()}
    let s=pose.scale
    let center=CGPoint(x:Rack.width/2,y:pose.y)
    // Only the glyphs cast a shadow as they cross transparent gaps.
    if phase>0 {
      let glow=ink.color(0xFFFFFF,0x070D1A,phase*0.98)
      g.setShadow(offset:.zero,blur:3.2,color:glow.cgColor)
    }
    g.interpolationQuality = .high
    art.draw(in:CGRect(x:center.x-192*s,y:pose.y-28*s,width:386*s,height:56*s),from:.zero,operation:.sourceOver,fraction:pose.alpha,respectFlipped:true,hints:nil)
  }
}
