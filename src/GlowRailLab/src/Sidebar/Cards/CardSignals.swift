import AppKit
import QuartzCore

enum AgentMark {
  static let names=AgentProvider.allCases.map { $0 == .kimi ? "kimi" : $0.rawValue.lowercased() }
  private static var cache=[String:NSImage]()
  private static func fallbackGlyph(_ name:String,dark:Bool)->NSImage? {
    let spec:(symbol:String,tint:NSColor)?
    switch name {
    case "manager": spec=("terminal",dark ? rgb(0xDEE9FC):rgb(0x293E59))
    case "grok": spec=("sparkles",dark ? rgb(0xF5F8FE):rgb(0x162339))
    case "zcode": spec=("chevron.left.forwardslash.chevron.right",dark ? rgb(0x7CC4FF):rgb(0x1F6FEB))
    default: spec=nil
    }
    guard let spec,
          let base=NSImage(systemSymbolName:spec.symbol,accessibilityDescription:name)?
            .withSymbolConfiguration(.init(pointSize:38,weight:.semibold)) else { return nil }
    return NSImage(size:CGSize(width:76,height:76),flipped:false){ rect in
      let inset=rect.insetBy(dx:13,dy:13)
      let scale=min(inset.width/max(1,base.size.width),inset.height/max(1,base.size.height))
      let w=base.size.width*scale,h=base.size.height*scale
      let dst=CGRect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h)
      let tinted=NSImage(size:base.size,flipped:false){ r in
        base.draw(in:r)
        spec.tint.setFill();r.fill(using:.sourceIn)
        return true
      }
      tinted.draw(in:dst,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
      return true
    }
  }
  // The transparent masks include optical padding for the 24 pt card slot.
  static func cardIcon(_ index:Int,dark:Bool)->NSImage {
    guard names.indices.contains(index) else {return icon(index,dark:dark)}
    let name="card-"+names[index]
    let key=name+(dark ? "-dark":"-light")
    if let cached=cache[key] {return cached}
    guard let mask=NSImage(contentsOf:resources.appendingPathComponent("marks/\(name).png")) else {
      return icon(index,dark:dark)
    }
    let image=NSImage(size:mask.size,flipped:false){ rect in
      mask.draw(in:rect)
      (dark ? NSColor.white:NSColor.black).setFill()
      rect.fill(using:.sourceIn)
      return true
    }
    image.accessibilityDescription=Row.agentNames[index]
    cache[key]=image
    return image
  }

  static func icon(_ index:Int,dark:Bool)->NSImage {
    if index == -1 {
      let key=dark ? "manager-dark":"manager-light"
      if let mark=cache[key] {return mark}
      if let mark=fallbackGlyph("manager",dark:dark) {cache[key]=mark;return mark}
    }
    let safeIndex=(0..<names.count).contains(index) ? index:0
    let name=names[safeIndex]
    let key=name+(dark ? "-dark":"-light")
    if let value=cache[key] {return value}
    let file = name=="kimi" && dark ? "kimi-dark":name
    let url=resources.appendingPathComponent("marks/\(file).png")
    if let icon=NSImage(contentsOf:url),icon.isValid {
      icon.accessibilityDescription=Row.agentNames[safeIndex]
      cache[key]=icon
      return icon
    }
    if let fallback=fallbackGlyph(name,dark:dark) {
      fallback.accessibilityDescription=Row.agentNames[safeIndex]
      cache[key]=fallback
      return fallback
    }
    if checking {fatalError("Missing agent mark: "+name)}
    return NSImage(systemSymbolName:"app.dashed",accessibilityDescription:name)!
  }
}

// The fixed glass stays neutral. Only the visible sessions own status layers.
final class CardSignals {
  private var marks=[String:CALayer]()
  private var runners=[String:Runner]()
  private var container=CALayer()
  var ids:Set<String> {Set(marks.keys)}
  func isRunning(_ id:String)->Bool {runners[id] != nil}
  func sync(parent:CALayer?,rows:[Row],first:CGFloat,closed:Bool,ink:Ink,reduce:Bool,scale:CGFloat) {
    CATransaction.begin();CATransaction.setDisableActions(true)
    defer{CATransaction.commit()}
    guard let parent,!closed,!rows.isEmpty else {
      container.removeFromSuperlayer()
      container.sublayers=nil;marks.removeAll();runners.removeAll()
      return
    }
    if container.superlayer !== parent {parent.addSublayer(container)}
    container.frame=Rack.viewport.offsetBy(dx:0,dy:-Rack.shift(rows.count))
    container.masksToBounds=true
    var visible=Set<String>()
    for i in Rack.range(first,rows.count) {
      let row=rows[i]
      guard let band=DotGrid.Band(row.s) else{continue}
      let pose=Rack.pose(Rack.slot(i,first:first,count:rows.count),reduce:reduce)
      if pose.alpha<0.001 {continue}
      let id=row.id
      visible.insert(id)
      let isRunner=band == .running
      if (runners[id] != nil) != isRunner {
        marks.removeValue(forKey:id)?.removeFromSuperlayer()
        runners[id]=nil
      }
      if marks[id]==nil {
        let node:CALayer
        if isRunner {
          let runner=Runner();runners[id]=runner;node=runner.root
        } else {
          node=CALayer();node.bounds=CGRect(x:0,y:0,width:11,height:11)
          node.cornerRadius=5.5
        }
        container.addSublayer(node);marks[id]=node
      }
      guard let node=marks[id] else{continue}
      let s=pose.scale
      let point=CGPoint(x:Rack.width/2+181*s,y:pose.y-Rack.viewport.minY)
      if let runner=runners[id] {
        runner.place(point,ink:ink,compact:false,reduce:reduce,scale:scale)
      } else {
        node.position=point
        node.backgroundColor=ink.tone(4).cgColor
      }
      node.shadowColor=ink.tone(band.state).cgColor
      node.shadowOffset = .zero;node.shadowRadius=isRunner ? 3:6
      node.shadowOpacity=ink.dark ? 0.68:0.25
      let zoom=s*(isRunner ? 1.88:1)
      node.transform=CATransform3DMakeScale(zoom,zoom,1)
      node.opacity=Float(pose.alpha)
    }
    for id in marks.keys where !visible.contains(id) {
      marks.removeValue(forKey:id)?.removeFromSuperlayer()
      runners[id]=nil
    }
  }
}
