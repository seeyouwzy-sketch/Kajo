import AppKit

enum DisplayChoice: Codable, Equatable {
  case primary
  case fixed(String)
  case all

  // NSScreen.screens is ordered with the system primary first, independently of keyboard focus.
  func targets(in ids:[String])->[String] {
    switch self {
    case .all: return ids
    case .fixed(let id) where ids.contains(id): return [id]
    default: return Array(ids.prefix(1))
    }
  }
}

struct DisplayPreferences: Codable, Equatable {
  var choice:DisplayChoice = .primary
  var positions:[String:RailPosition] = [:]

  static var file:URL {
    FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
      .appendingPathComponent("Kajo",isDirectory:true).appendingPathComponent("displays.json")
  }
  static func read(from url:URL)->Self {
    guard let data=try? Data(contentsOf:url),let value=try? JSONDecoder().decode(Self.self,from:data) else{return Self()}
    return value
  }
  func save(to url:URL) throws {
    try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
    try JSONEncoder().encode(self).write(to:url,options:.atomic)
  }
}

// Distances are in AppKit points. Remember the requested center, not its temporary
// clamped position when an alert, the Dock or a larger group takes up more space.
struct RailPosition: Codable, Equatable {
  var left=false
  var fraction:CGFloat=0.5
  static let margin:CGFloat=8
  static let sideInset:CGFloat=4
  static let width:CGFloat=58

  init() {}
  init(dropping center:CGPoint,in area:CGRect) {
    left=center.x<area.midX
    fraction=clamp((center.y-area.minY)/max(1,area.height),0,1)
  }

  func center(in area:CGRect)->CGPoint {
    let inset=Self.sideInset+Self.width/2
    return CGPoint(x:left ? area.minX+inset:area.maxX-inset,
                   y:area.minY+area.height*clamp(fraction,0,1))
  }
  func rail(in area:CGRect,height:CGFloat,dragging point:CGPoint?=nil)->CGRect {
    let c=point ?? center(in:area)
    let x=clamp((c.x-Self.width/2).rounded(),area.minX+Self.sideInset,area.maxX-Self.width-Self.sideInset)
    let y=clamp((c.y-height/2).rounded(),area.minY+Self.margin,area.maxY-height-Self.margin)
    return CGRect(x:x,y:y,width:Self.width,height:height)
  }
  func panel(in area:CGRect,beside rail:CGRect,size:CGSize)->CGRect {
    let inset=Self.margin
    let seam=left ? rail.maxX-5:rail.minX+5
    let available=left ? area.maxX-seam:seam-area.minX
    let scale=max(0,min(1,(available-inset)/size.width,(area.height-2*inset)/size.height))
    let w=floor(size.width*scale),h=floor(size.height*scale)
    let y=clamp((center(in:area).y-h/2).rounded(),area.minY+inset,area.maxY-h-inset)
    return CGRect(x:left ? seam:seam-w,y:y,width:w,height:h)
  }
}

extension NSScreen {
  var railID:String {
    let number=(deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value
    if let number,let uuid=CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() {
      return CFUUIDCreateString(nil,uuid) as String
    }
    return number.map{"display-\($0)"} ?? localizedName
  }
}
