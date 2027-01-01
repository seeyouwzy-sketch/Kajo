import AppKit

enum SectionHeader {
  static let frame=CGRect(x:36,y:20,width:164,height:38)
  static let countStart=frame.maxX-50
  static func place(in pool:GlassPool,lane:Lane,count:Int,ink:Ink,accent:NSColor?=nil,title:String?=nil) {
    let box=frame
    let tone=accent ?? ink.detail
    let symbol=lane == .urgent ? "bell.badge":lane == .marked ? "bookmark.fill":"clock.arrow.circlepath"
    pool.place(box,tone:accent){
      Mark.draw(symbol,at:CGPoint(x:box.minX+24,y:box.midY),size:17,tone:tone)
      textAt(title ?? lane.name,box.minX+42,box.midY,77,14.5,ink.title,.semibold)
      textAt(String(count),box.maxX-54,box.midY,36,15,tone,.semibold,.right)
    }
  }
}

// Layout, input, tooltips and the screen anchor all use the same row origin.
enum AttentionLayout {
  static let listTop=SectionHeader.frame.maxY+20
  static let rowsTop=listTop+10
  static let stride:CGFloat=67
  static let firstCenter=rowsTop+stride/2
  static func viewport(_ count:Int)->CGRect {
    CGRect(x:28,y:rowsTop,width:Rack.width-56,height:CGFloat(min(5,count))*stride)
  }
  static func list(_ count:Int)->CGRect {
    CGRect(x:22,y:listTop,width:Rack.width-44,height:viewport(count).height+20)
  }
  static func row(_ i:Int,offset:CGFloat=0)->CGRect {
    CGRect(x:25,y:rowsTop+(CGFloat(i)-offset)*stride,width:Rack.width-50,height:stride)
  }
}
