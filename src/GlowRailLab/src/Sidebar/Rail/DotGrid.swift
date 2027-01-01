import AppKit

// Preserve collection order inside each color, even if statuses are interleaved.
struct DotGrid {
  enum Band:CaseIterable {
    case unread, running
    init?(_ state:Int) {
      switch state {
      case 4:self = .unread
      case 5,6:self = .running
      default:return nil
      }
    }
    var state:Int {self == .unread ? 4:6}
    var radius:CGFloat {self == .unread ? 3.75:4.75}
  }
  struct Slot:Equatable {
    let band:Band
    let index:Int
    init(_ band:Band,_ index:Int){self.band=band;self.index=index}
  }
  private(set) var slots=[String:Slot]()
  static let capacity=30
  // Center distance between the two facing rows. The dot and spinner
  // consume about 8 pt together, leaving 15 pt of clear glass.
  static let bandSpacing:CGFloat=23
  static let maxHeight:CGFloat=130
  static let top:CGFloat=62
  static let firstRowY:CGFloat=top+16
  let unread,running,unknown:Int
  let blue,green:Int
  let fieldHeight:CGFloat
  var divider:CGFloat {Self.top+fieldHeight}
  var windowHeight:CGFloat {divider+50}
  var compact:Bool {pitch<11 && blue+green>6}
  private let pitch:CGFloat
  var blueRadius:CGFloat {compact ? 3.35:3.75}
  var compressed:Bool {unread+running>Self.capacity}

  init(_ rows:[Row]=[]) {
    self.init(unread:rows.filter{$0.s==4}.count,
              running:rows.filter{Band($0.s) == .running}.count,
              unknown:rows.filter{$0.s==7}.count)
    var ranks=[Band:Int]()
    for row in rows {
      guard let band=Band(row.s) else{continue}
      let total=band == .unread ? unread:running
      // Overflow uses the same proportional buckets for focus and light arrivals.
      let rank=ranks[band,default:0]
      slots[row.id]=Slot(band,rank*count(band)/total)
      ranks[band]=rank+1
    }
  }
  init(unread:Int,running:Int,unknown:Int=0) {
    self.unread=unread;self.running=running;self.unknown=unknown
    let total=unread+running
    if total>Self.capacity {
      // Keep a minority visible even when rounding would erase it.
      let roundBlue=(unread*Self.capacity+total/2)/total
      blue=max(unread>0 ? 1:0,min(Self.capacity-(running>0 ? 1:0),roundBlue))
      green=Self.capacity-blue
    } else {blue=unread;green=running}
    let occupiedRows=(blue+2)/3+(green+2)/3
    // Reserve the gap before fitting rows. Single-color layouts need no gutter.
    let mixed=blue>0 && green>0
    let limit:CGFloat=mixed ? Self.maxHeight:120
    let preferred=55+CGFloat(occupiedRows-2)*13
    fieldHeight = occupiedRows==0 ? 32:occupiedRows==1 ? 40:min(limit,preferred)
    let innerSpan=fieldHeight-32-(mixed ? Self.bandSpacing:0)
    let intervals=max(1,occupiedRows-(mixed ? 2:1))
    pitch=min(12.5,innerSpan/CGFloat(intervals))
  }
  func count(_ band:Band)->Int {band == .unread ? blue:green}
  func point(_ band:Band,_ index:Int)->CGPoint {
    let step=CGFloat(index/3)*pitch
    return CGPoint(x:18+CGFloat(index%3)*11,y:band == .unread ? Self.firstRowY+step:divider-16-step)
  }
  func end(_ band:Band)->CGPoint? {
    let n=count(band)
    return n>0 ? point(band,n-1):nil
  }
  var counts:String {
    var text="完成未读 \(unread) 条，执行中 \(running) 条"
    if unknown>0 {text+="，状态未知 \(unknown) 条"}
    return text
  }
  var summary:String {counts+(compressed ? "。点阵按比例显示":"")}
}
