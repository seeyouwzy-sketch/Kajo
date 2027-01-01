import AppKit

// Local coordinates are flipped, with the short edge nearest the rail as the pivot.
// Mirroring changes the path, never the text.
struct FanPose {
  static let card=CGSize(width:450,height:171)
  static let limit=5
  var pivot:CGPoint
  var angle:CGFloat
  var scale:CGFloat
  var alpha:CGFloat=1
  var depth:CGFloat=0
  var left:Bool
  var rect:CGRect {
    boxAt(left ? 0:-Self.card.width,-Self.card.height/2,Self.card.width,Self.card.height)
  }
  var transform:CGAffineTransform {
    CGAffineTransform(translationX:pivot.x,y:pivot.y).rotated(by:angle).scaledBy(x:scale,y:scale)
  }
  var bounds:CGRect {rect.applying(transform)}
  func contains(_ point:CGPoint)->Bool {
    guard alpha>0.45,scale>0 else{return false}
    return KajoCorners.path(rect).contains(point.applying(transform.inverted()))
  }
  static func folded(_ i:Int,count:Int,origin:CGPoint,left:Bool)->Self {
    let n=min(limit,count),k=CGFloat(i),side:CGFloat=left ? 1:-1
    let x:CGFloat=i==0 ? 26:n==2 ? 27:26-0.46*k
    let y:CGFloat=n==2 ? -11*k:-1.5*k
    let pitch:CGFloat=n<=2 ? 0:n==3 ? 7:n==4 ? 6:5
    return Self(pivot:CGPoint(x:origin.x+side*x,y:origin.y+y),angle:-side*k*pitch * .pi/180,
                scale:0.16*(1-0.008*k),depth:k,left:left)
  }
  static func slot(_ index:Int,around position:CGFloat,count:Int)->CGFloat {
    let d=CGFloat(index)-position
    guard count>2 else{return d}
    let cut:CGFloat=count<=4 ? 1.5:2.5
    return d-floor((d+cut)/CGFloat(count))*CGFloat(count)
  }
  static func spread(_ d:CGFloat,count:Int,origin:CGPoint,left:Bool)->Self {
    func ease(_ a:CGFloat)->CGFloat {let v=clamp(a,0,1);return v*v*(3-2*v)}
    func mix(_ a:CGFloat,_ b:CGFloat,_ t:CGFloat)->CGFloat {a+(b-a)*t}
    let a=abs(d),t=min(1,a),u=clamp(a-1,0,1)
    let tail:CGFloat=count==3 || (count==4 && d<0) ? 1:2
    let exit=ease((a-tail)*2)
    let side:CGFloat=left ? 1:-1,sign:CGFloat=d<0 ? 1:-1
    // The tuned offsets are relative to the original 99 / 56 point rail anchors.
    let near:CGFloat=(count>=5 || (count==4 && d>0) ? 99:56)-15
    let x=mix(mix(36,near,t)+19*sin(t * .pi),53,u)
    let y=mix(71*t,68,u)
    let angle=mix(14*t,34,u)
    let size=mix(mix(1,0.475,ease(t)),0.388,u)
    let radians=(angle+exit*14) * .pi/180
    let z=size*(1-0.86*exit)
    let extent=z*(card.width*cos(radians)+card.height*0.5*sin(radians))
    let distance=min(mix(x,23,exit),Rack.width+FanPlacement.inset-4-extent)
    return Self(pivot:CGPoint(x:origin.x+side*distance,y:origin.y+sign*mix(y,42,exit)),
                angle:side*sign*radians,scale:z,
                alpha:1-exit,depth:a,left:left)
  }
  func between(_ end:Self,_ t:CGFloat)->Self {
    func mix(_ a:CGFloat,_ b:CGFloat)->CGFloat {a+(b-a)*t}
    let arc=sin(.pi*t)*min(1,abs(end.pivot.y-pivot.y)/82)
    let x=mix(pivot.x,end.pivot.x)+(left ? 1:-1)*18*arc
    return Self(pivot:CGPoint(x:x,y:mix(pivot.y,end.pivot.y)-6*arc),
                angle:mix(angle,end.angle),scale:mix(scale,end.scale),alpha:mix(alpha,end.alpha),
                depth:mix(depth,end.depth),left:left)
  }
}

// Keep the native 472 x 560 coordinate space used by the editor, reader and tray.
struct FanPlacement {
  static let inset:CGFloat=19
  static let center:CGFloat=280
  static func origin(left:Bool)->CGPoint {
    CGPoint(x:left ? -inset:Rack.width+inset,y:center)
  }
  static func panel(_ size:CGSize,head:CGPoint,left:Bool,in area:CGRect,center:CGFloat)->CGRect {
    let start=head.x+(left ? inset:-inset)
    let available=left ? area.maxX-start:start-area.minX
    let z=max(0,min(1,(available-4)/size.width,(area.height-8)/size.height))
    let w=floor(size.width*z),h=floor(size.height*z)
    let y=clamp(head.y+(center-size.height)*z,area.minY+4,area.maxY-h-4)
    return boxAt(left ? start:start-w,y.rounded(),w,h)
  }
}

enum FanPriority:Int {
  case failure, blocking, asynchronous

  init(_ row:Row){
    self=row.s==3 ? .failure:row.live?.asyncQuestion == nil ? .blocking:.asynchronous
  }
  func tint(_ ink:Ink)->NSColor {
    switch self {
    case .failure:return ink.color(0xff2034,0xff2034)
    case .blocking:return ink.color(0xffa000,0xffae04)
    case .asynchronous:return ink.color(0xffee89,0xfff2a0)
    }
  }
}

struct FanTile {
  let row:Row
  var pose:FanPose
}
