import AppKit

struct ReaderMotion {
  let start:Double
  let from:CGFloat
  let opening:Bool
  var extent:CGFloat=1
  var duration:Double { (opening ? 0.46:0.225)*sqrt(abs((opening ? extent:0)-from)) }
  func progress(_ now:Double)->CGFloat {
    let t=clamp((now-start)/max(0.001,duration),0,1)
    func ease(_ t:CGFloat)->CGFloat {t*t*(3-2*t)}
    if !opening {return from*pow(1-t,3)}
    let p=t<0.745 ? 1.024*ease(t/0.745):1+0.024*(1-ease((t-0.745)/0.255))
    return from+(extent-from)*p
  }
  static func frame(_ base:CGRect,progress:CGFloat)->CGRect {
    // Use all available space below first. The panel itself never moves and
    // the new hit area always contains the old one, including near the Dock.
    let extra=168*progress
    let rise=max(0,base.maxY+168-488)*progress
    return boxAt(base.minX,base.minY-rise,base.width,base.height+extra)
  }
}

// Both the deck and a project's detail card own one reader. A host never
// changes the session used by click, jump, reply or receipt handling.
protocol CardReaderHost: NSView {
  var readingLab:Lab {get}
  var readingRow:Row? {get}
  var readingSearch:SessionSearch? {get}
  var readingTools:NSView? {get}
  func redrawReader()
  func readerClosed()
}

extension Studio:CardReaderHost {
  var readingLab:Lab {lab}
  var readingRow:Row? {
    guard shown,lab.isLive,!moving,swipeID==nil,startPoint==nil,answerControls.plan==nil else{return nil}
    return current
  }
  var readingSearch:SessionSearch? {search}
  var readingTools:NSView? {cardControls.tray}
  func redrawReader(){update()}
  func readerClosed(){endReading()}
}

// Independent per display. Keep the scroll position and fetched text out of
// the shared monitor and release both when the user leaves this card.
final class CardReader:NSObject {
  typealias Load = (Row,@escaping ()->Bool)->TurnAnswer?
  var load:Load?
  private weak var host:(any CardReaderHost)?
  private var clock:CADisplayLink?
  private var focus:SearchFocus?
  private var pointer:CGPoint?
  private var dwell:DispatchWorkItem?
  private let leave=HoverExit()
  private var requestedID:String?
  private var row:Row?
  private var answer:TurnAnswer?
  private var fetch:BlockOperation?
  private var refresh:DispatchWorkItem?
  private let queue=OperationQueue()
  private(set) var view:ReplyReaderView?
  private(set) var motion:ReaderMotion?
  private(set) var progress:CGFloat=0
  var active:Bool {progress>0 || animating}
  var animating:Bool {motion != nil}
  var frame:CGRect = .zero

  init(_ host:any CardReaderHost) {
    self.host=host
    super.init()
    queue.maxConcurrentOperationCount=1
    queue.qualityOfService = .userInitiated
  }
  func cancelDwell() {
    dwell?.cancel();dwell=nil;requestedID=nil
  }
  func reset() {
    cancelDwell()
    leave.cancel()
    fetch?.cancel();fetch=nil
    refresh?.cancel();refresh=nil
    clock?.invalidate();clock=nil
    view?.removeFromSuperview();view=nil;focus=nil
    motion=nil;progress=0;row=nil;answer=nil
  }
  func validate(_ current:Row?) {
    if requestedID != current?.id {cancelDwell()}
    guard let row else{return}
    guard let current,current.id==row.id,current.live?.phase==row.live?.phase,
          current.live?.turnID==row.live?.turnID,current.live?.client==row.live?.client,
          current.live?.turnID != nil || current.live?.started==row.live?.started else {reset();return}
    let selected=host?.readingSearch?.focus(current)
    if focus?.term != selected?.term || focus?.hit?.key != selected?.hit?.key {reset()}
  }
  private func toolsContain(_ p:CGPoint)->Bool {
    guard let tray=host?.readingTools,!tray.isHidden else{return false}
    return tray.frame.contains(p)
  }
  func track(_ p:CGPoint?,canStart:Bool=true) {
    pointer=p
    guard let host,host.window != nil,!host.isHiddenOrHasHiddenAncestor else{reset();return}
    let onTools=p.map(toolsContain) ?? false
    let inside=p.map { KajoCorners.path(frame).contains($0) } ?? false
    if view != nil {
      if inside || onTools {
        leave.cancel()
        if motion?.opening==false {animate(true)}
      } else if motion?.opening != false {
        leave.schedule { [weak self] in self?.animate(false) }
      }
      return
    }
    guard canStart,inside,!onTools,let current=host.readingRow,current.live != nil else{cancelDwell();return}
    let id=current.id
    if requestedID==id {return}
    cancelDwell();requestedID=id
    let work=DispatchWorkItem { [weak self] in
      guard let self,let host=self.host,self.requestedID==id else{return}
      self.cancelDwell()
      guard let p=self.pointer,self.frame.contains(p),!self.toolsContain(p),
            let current=host.readingRow,current.id==id,let live=current.live else{return}
      self.focus=host.readingSearch?.focus(current)
      let body=ReplyReaderView(running:live.phase == .running && self.focus==nil,focus:self.focus)
      body.isHidden=true
      self.view=body
      if let tools=host.readingTools {host.addSubview(body,positioned:.below,relativeTo:tools)}
      else {host.addSubview(body)}
      host.redrawReader()
    }
    dwell=work
    DispatchQueue.main.asyncAfter(deadline:.now()+0.85,execute:work)
  }
  private func animate(_ open:Bool) {
    guard let view else{return}
    if !active && !open {reset();return}
    if !open {view.restoreStart()}
    begin(open,extent:view.extent)
  }
  private func begin(_ open:Bool,extent:CGFloat) {
    guard let host else{return}
    motion=ReaderMotion(start:CACurrentMediaTime(),from:progress,opening:open,extent:extent)
    if clock==nil {
      let link=host.displayLink(target:self,selector:#selector(step))
      clock=link
      link.add(to:.main,forMode:.common)
    }
  }
  @objc private func step() {
    guard let motion,let host,host.window != nil,!host.isHiddenOrHasHiddenAncestor else{reset();return}
    let now=CACurrentMediaTime()
    if host.readingLab.entry.reduced || now-motion.start>=motion.duration {
      self.motion=nil
      clock?.invalidate();clock=nil
      if motion.opening {progress=motion.extent}
      else {reset();host.readerClosed()}
    } else {progress=motion.progress(now)}
    host.redrawReader()
  }

  // A short answer stays in the compact live view. If backfill or a new
  // message adds lines, grow only as far as necessary, up to 11 prompt rows.
  private func fit() {
    guard let view,motion?.opening != false,
          view.extent > (motion?.extent ?? progress)+0.001 else{return}
    begin(true,extent:view.extent)
    view.isHidden=false
  }

  func place(_ current:Row,box:CGRect,layout:PreviewLayout,ink:Ink) {
    if view != nil {validate(current)}
    frame=box
    guard let view,let host else{return}
    view.place(card:box,question:layout.question != nil,ink:ink,reduced:host.readingLab.entry.reduced)
    guard row?.live != current.live || row?.replyStream != current.replyStream else{return}
    let old=row
    row=current
    if let hit=focus?.hit {
      if old==nil {
        view.display(hit.reply.isEmpty ? hit.question ?? "" : hit.reply,partial:true,live:false)
        fit()
        request()
      }
      return
    }
    let cache=TurnAnswer(snapshot:current)
    let changed=old==nil || old?.live?.message != current.live?.message ||
      old?.live?.messageID != current.live?.messageID || old?.replyStream != current.replyStream
    if !cache.parts.isEmpty,changed {
      if let old,let prior=answer {answer=prior.updating(cache,previous:TurnAnswer(snapshot:old))}
      else {answer=cache}
    }
    if let answer,!answer.parts.isEmpty {
      if changed {view.display(answer.text,partial:answer.partial,live:old != nil)}
    } else if layout.running {
      let status=RunningReply(current,layout:layout,pose:DeckPose(0,anchor:0),dark:ink.dark)
      view.display(status.lines.joined(separator:"\n"),partial:false,live:false)
    }
    fit()
    if changed && !current.liveMessage.isEmpty {request()}
  }

  private func request() {
    guard let host,let row,fetch==nil else{return}
    let key=focus?.hit?.key
    let search=host.readingSearch
    let worker=search?.worker
    let real=host.readingLab.monitor != nil
    let read=load ?? TurnAnswer.read
    guard key != nil ? worker != nil || real : (real || load != nil) && row.live?.turnID != nil else{return}
    refresh?.cancel();refresh=nil
    let operation=BlockOperation()
    fetch=operation
    operation.addExecutionBlock { [weak self,weak operation] in
      let cancelled={ [weak operation] in operation?.isCancelled != false }
      let full:TurnAnswer?
      if let key {
        full=worker?.answer(for:row,key:key) ?? (real ? TurnAnswer.historical(row,key:key,cancelled:cancelled):nil)
      } else { full=read(row,cancelled) }
      DispatchQueue.main.async { [weak self,weak operation] in
        guard let self,let operation,!operation.isCancelled,self.fetch===operation else{return}
        self.fetch=nil
        guard let current=self.row,let view=self.view,self.focus?.hit?.key==key else{return}
        if let full,key != nil || (full.matches(current) && full.parts.count >= (current.replyStream?.messages.count ?? 0)) {
          let extending=self.answer?.partial==false
          self.answer=full
          view.display(full.text,partial:full.partial,live:extending)
          self.fit()
          self.host?.redrawReader()
        }
        guard key==nil else{return}
        if row.live?.message != current.live?.message || row.replyStream != current.replyStream {
          self.request()
        } else if current.live?.phase == .running && current.live?.provider == .codex && current.liveMessage.utf16.count>=4000 {
          let work=DispatchWorkItem { [weak self] in self?.request() }
          self.refresh=work
          DispatchQueue.main.asyncAfter(deadline:.now()+1.5,execute:work)
        }
      }
    }
    if let search,key != nil {search.enqueueReader(operation)}
    else {queue.addOperation(operation)}
  }
}
