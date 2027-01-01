import Foundation

// Only the visible deck defers reordering. Always use the latest content, drop
// departed sessions and append new ones in their incoming order.
struct DeckReading {
  let rows:[Row]
  let index:Int
  let center:CGFloat?

  init?(previous:[Row],incoming:[Row],focus:String,center:CGFloat?) {
    var fresh=Dictionary(uniqueKeysWithValues:incoming.map{($0.id,$0)})
    guard fresh[focus] != nil else{return nil}
    var ordered=previous.compactMap{fresh.removeValue(forKey:$0.id)}
    guard let index=ordered.firstIndex(where:{$0.id==focus}) else{return nil}
    ordered.append(contentsOf:incoming.filter{fresh[$0.id] != nil})
    self.rows=ordered
    self.index=index
    self.center=center
  }
}

// The window has five fixed slots. Anchor to a session, not a scroll offset.
struct ReadingPosition {
  private let ids:[String]
  private let center:Int
  private let offset:Int
  private let first:Int

  init(_ rows:[Row],first:Int) {
    ids=rows.map(\.id)
    self.first=first
    center=min(rows.count-1,first+2)
    offset=center-first
  }

  func restoredFirst(in rows:[Row])->Int {
    guard !ids.isEmpty,!rows.isEmpty else{return 0}
    if let i=rows.firstIndex(where:{$0.id==ids[center]}) {return i-offset}
    // The old centre disappeared. Prefer its successor for equal distances.
    let available=Dictionary(uniqueKeysWithValues:rows.enumerated().map{($0.element.id,$0.offset)})
    for distance in 1..<ids.count {
      for k in [center+distance,center-distance] where ids.indices.contains(k) {
        if let i=available[ids[k]] {return i-offset}
      }
    }
    return first
  }
}

// Track which pending requests predate folding. A change in elapsed minutes
// or a normal update to a session must never disturb the reader.
struct Fold {
  struct Request:Hashable {
    let id:String
    let status:Int
    let turnID:String?
    let questionID:String?
    init(_ row:Row) {
      id=row.id;status=row.s;turnID=row.live?.turnID;questionID=row.live?.asyncQuestion?.id
    }
  }
  let position:ReadingPosition
  private var known:Set<Request>

  init(_ rows:[Row],first:Int) {
    position=ReadingPosition(rows,first:first)
    known=Set(rows.filter(\.urgent).map(Request.init))
  }

  mutating func newAttention(in rows:[Row])->Int? {
    known.formIntersection(rows.filter(\.urgent).map(Request.init))
    known.formUnion(rows.filter { $0.urgent && $0.suppressArrival == true }.map(Request.init))
    return rows.firstIndex { $0.urgent && !known.contains(Request($0)) }
  }
}
