import AppKit
import CoreText

// Window over the last few lines of public text. No new text is inferred.
struct ReplyFlow {
  struct Row:Equatable {
    let text:String
    let slot:CGFloat
    var opacity:CGFloat=1
    var edge:CGFloat=1
  }
  struct Frame {
    let rows:[Row]
    let writing:Bool
  }
  let capacity:Int
  private let font=NSFont.systemFont(ofSize:PreviewLayout.bodySize)
  // Five compact rows without a prompt keep the footer free even on hover.
  var center:CGFloat {capacity==3 ? 87:54.5}
  var pitch:CGFloat {capacity==3 ? 21:19}
  var clip:CGRect {boxAt(PreviewLayout.left,center-pitch/2,PreviewLayout.bodyWidth,CGFloat(capacity)*pitch)}
  private var current=""
  private var item:String?
  private var context=[String]()
  private var itemRows=0,previousOlderCount=0
  private let olderOpacity:CGFloat=0.76
  private(set) var lines=[String]()
  private(set) var duration:Double=0
  private(set) var start:Double=0
  private var previous=[String]()
  private var incoming=[String]()
  private var departing=0
  private var prefix=[Int]()
  private var merge=false
  private var lengths=[Double]()
  private var pending:[(text:String,id:String?)]=[]
  private var cursor:ReplyStream.Message?
  private var catchUpUntil:Double=0
  init(question:Bool){capacity=question ? 3:5}

  private func wrap(_ value:String)->[String] {
    let raw=value as NSString
    let type=CTTypesetterCreateWithAttributedString(NSAttributedString(string:value,attributes:[.font:font]))
    var result=[String]()
    var offset=0
    while offset<raw.length {
      let n=CTTypesetterSuggestLineBreak(type,offset,clip.width-12)
      guard n>0 else{break}
      let line=raw.substring(with:NSRange(location:offset,length:n)).trimmingCharacters(in:.whitespacesAndNewlines)
      if !line.isEmpty {result.append(line)}
      offset+=n
    }
    return result
  }

  // Each view acknowledges its own position. Coalesce revisions of one item,
  // but never let a second message overwrite an earlier, queued message.
  mutating func receive(_ stream:ReplyStream,at now:Double,animated:Bool) {
    guard let last=stream.messages.last else{return}
    guard animated,cursor != nil || current.isEmpty,
          let additions=stream.updates(after:cursor) else {
      self=ReplyFlow(question:capacity==3)
      for message in stream.messages.suffix(capacity) {
        display(message.text,itemID:message.id,at:now,animated:false)
      }
      cursor=last
      return
    }
    guard !additions.isEmpty else{return}
    cursor=last
    for message in additions {
      if pending.last?.id==message.id {pending.removeLast()}
      pending.append((message.text,message.id))
    }
    if pending.count>ReplyStream.limit {
      receive(stream,at:now,animated:false)
      return
    }
    if pending.count>1 {catchUpUntil=now+1}
    if now<start+duration {
      accelerate(at:now)
    } else {
      _=advance(at:now)
    }
  }

  // Snapshot-only adapters still coalesce to their most recent value.
  mutating func receive(_ value:String,itemID:String?,at now:Double,animated:Bool) {
    if cursor != nil {self=ReplyFlow(question:capacity==3)}
    if animated,duration>0,now<start+duration {
      pending.removeAll()
      if value==current && itemID==item {return}
      pending.append((value,itemID))
      accelerate(at:now)
      return
    }
    pending.removeAll()
    display(value,itemID:itemID,at:now,animated:animated)
  }

  private mutating func accelerate(at now:Double) {
    guard start+duration-now>0.12 else{return}
    let progress=clamp((now-start)/duration,0,1)
    duration=0.12/(1-progress)
    start=now-duration*progress
  }

  private mutating func display(_ value:String,itemID:String?,at now:Double,animated:Bool) {
    if !animated {duration=0}
    let separate=item != nil && itemID != nil && itemID != item
    guard value != current || separate else {item=itemID;return}
    let growing = !separate && value.hasPrefix(current)
    if separate {context=Array(lines.suffix(capacity-1))}
    else if !growing {context=[]}
    let fresh=wrap(value)
    let addedRows=growing ? max(0,fresh.count-itemRows):fresh.count
    let incremental=growing && !current.isEmpty && addedRows<=1
    let all=context+fresh
    let target=Array(all.suffix(capacity))
    let olderCount=max(0,lines.count-itemRows)
    current=value
    item=itemID
    itemRows=fresh.count
    guard lines != target || max(0,target.count-itemRows) != olderCount else{return}
    previous=lines
    previousOlderCount=olderCount
    lines=target
    start=now;duration=0
    guard animated,!target.isEmpty else{return}
    // At most two screens of newly received text pass through the viewport.
    // Opening a card jumps directly to the settled tail above.
    let extra=growing || separate ? min(addedRows,capacity):0
    incoming=Array(all.suffix(capacity+extra))

    // Align the suffix that remains visible when a new line pushes the top out.
    var shared=0
    if growing || separate {
      for n in stride(from:min(previous.count,incoming.count),through:1,by:-1) {
        let tail=previous.suffix(n)
        // A word may move to the next line as it grows. The wrap can then
        // shorten the last shared line even though the source only appended.
        let before=tail.last!,after=incoming[n-1]
        if incoming.prefix(n-1).elementsEqual(tail.dropLast()),
           after.hasPrefix(before) || (growing && before.hasPrefix(after)) {
          shared=n;break
        }
      }
    }
    merge=previous.isEmpty || ((growing || separate) && (shared>0 || incoming.count>=capacity))
    departing=merge ? previous.count-shared:0
    prefix=incoming.indices.map{ i in i<shared ? min(incoming[i].count,previous[departing+i].count):0 }
    var time:Double=merge ? 0:0.09
    lengths=[]
    for i in incoming.indices {
      let added=incoming[i].count-prefix[i]
      let shift=merge && departing+i>=capacity
      let seconds=added>0 ? max(shift ? 0.25:0.065,Double(added)*0.038+(shift ? 0.09:0)):0
      time+=seconds
      lengths.append(time)
    }
    // Normal appends settle within the polling interval. Give a whole
    // message more reading time unless a newer snapshot arrives.
    let limit=incremental ? 0.84:clamp(Double(incoming.count-shared)*0.72,1.65,3.4)
    duration=min(time,limit)
  }

  mutating func advance(at now:Double)->Bool {
    if now<start+duration {return true}
    while !pending.isEmpty {
      let message=pending.removeFirst()
      display(message.text,itemID:message.id,at:now,animated:true)
      if !pending.isEmpty {
        // Spend at most one polling interval catching up with earlier items.
        duration=min(duration,max(0.05,(catchUpUntil-now)/Double(pending.count+1)))
      }
      if now<start+duration {return true}
    }
    return false
  }

  var endPoint:CGPoint? {
    guard let last=lines.last else{return nil}
    let w=(last as NSString).size(withAttributes:[.font:font]).width
    return CGPoint(x:min(clip.maxX-5,clip.minX+w+5),y:center+pitch*CGFloat(lines.count-1))
  }

  func frame(at now:Double)->Frame {
    guard duration>0,now-start<duration,let total=lengths.last else {
      return Frame(rows:lines.enumerated().map{
        Row(text:$1,slot:CGFloat($0),opacity:$0<lines.count-itemRows ? olderOpacity:1)
      },writing:false)
    }
    let t=max(0,now-start)*total/duration
    func ease(_ x:Double)->CGFloat {
      let a=max(0,min(1,x));return a*a*(3-2*a)
    }
    var move:CGFloat=0
    var shown=[Row]()
    if !merge && t<0.15 {
      let out=ease(t/0.15)
      for (i,line) in previous.enumerated(){
        shown.append(Row(text:line,slot:CGFloat(i)-0.25*out,opacity:(1-out)*(i<previousOlderCount ? olderOpacity:1)))
      }
    }
    if merge {
      for i in 0..<departing {
        shown.append(Row(text:previous[i],slot:CGFloat(i),opacity:i<previousOlderCount ? olderOpacity:1))
      }
    }
    for i in incoming.indices {
      let begin=i==0 ? (merge ? 0:0.09):lengths[i-1]
      let span=lengths[i]-begin
      let slot=departing+i
      let scroll=merge && slot>=capacity
      if t<begin {break}
      let glide=min(0.26*total/duration,max(span,0.001))
      if scroll {move+=ease((t-begin)/glide)}
      let line=incoming[i]
      let added=line.count-prefix[i]
      let delay=scroll ? 0.34*glide:0
      let portion=span==0 ? 1:min(1,max(0,(t-begin-delay)/max(0.001,span-delay)))
      let count=Double(added)*portion
      let n=Int(ceil(count))
      let text=String(line.prefix(prefix[i]+n))
      if !text.isEmpty {
        let edge=n>0 ? ease(min(1,(count-Double(n-1))*1.4)):1
        let old=slot<previousOlderCount ? olderOpacity:1
        let new=i<incoming.count-itemRows ? olderOpacity:1
        let alpha=prefix[i]==0 ? new:old+(new-old)*ease(t/min(0.26,total))
        shown.append(Row(text:text,slot:CGFloat(slot),opacity:alpha,edge:edge))
      }
    }
    let placed=shown.compactMap { row -> Row? in
      let slot=row.slot-move
      guard slot > -1,slot<CGFloat(capacity) else{return nil}
      // Fade both edges so the first few pixels of a glyph don't flash
      // immediately above the card's buttons as the next line enters.
      let overhang=max(0,-slot,slot-CGFloat(capacity-1))
      let fade=ease(1-overhang/0.72)
      return Row(text:row.text,slot:slot,opacity:row.opacity*fade,edge:row.edge)
    }
    return Frame(rows:placed,writing:true)
  }

  @discardableResult func draw(_ frame:Frame,tone:NSColor)->CGPoint? {
    let g=NSGraphicsContext.current!.cgContext
    g.saveGState();g.clip(to:clip)
    defer{g.restoreGState()}
    var cursor:CGPoint?
    for row in frame.rows {
      let y=center+pitch*row.slot
      let color=tone.withAlphaComponent(row.opacity)
      let text=NSMutableAttributedString(string:row.text,attributes:[.font:font,.foregroundColor:color])
      if row.edge<1,let last=row.text.last {
        let n=String(last).utf16.count
        text.addAttribute(.foregroundColor,value:color.withAlphaComponent(row.opacity*row.edge),range:NSRange(location:text.length-n,length:n))
      }
      let size=text.size(),h=ceil(size.height)
      text.draw(in:CGRect(x:clip.minX,y:y-h/2,width:clip.width,height:h+1))
      let x=min(clip.maxX-5,clip.minX+size.width+5)
      if y-7>=clip.minY && y+7<=clip.maxY && row.opacity>0.15 {cursor=CGPoint(x:x,y:y)}
    }
    return cursor ?? CGPoint(x:clip.minX+1.5,y:center)
  }
}
