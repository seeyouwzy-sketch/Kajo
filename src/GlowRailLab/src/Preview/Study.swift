import AppKit

extension Row {
  var blue:Bool {s==4}
  var duration:Int {minutes ?? wait}
  var since:String {(age ?? 0)==0 ? "刚刚":"\(age!) min 前"}
  var sample:(String,String,String) {
    let key=title.components(separatedBy:" (")[0]
    return samples[key] ?? ("正在核对输出","已完成检查，结果可供查看。","完整记录已整理。")
  }
}
// Read-only examples keyed to the simulator's task names, never real agent output.
private let samples:[String:(String,String,String)]=[
 "整理本周发布清单":("正在汇总提交","列出 8 项改动，仍有 2 项待确认。","更新说明、下载链接和版本号已核对。\n灰度范围和回滚时间还没定。\n上次发布先向 10% 的用户开放，观察了 24 小时。\n这次沿用了同一份回滚清单。"),
 "检查回滚脚本":("正在复查依赖","发现 1 处路径缺失，已补上校验。","模拟回滚通过，缺少目录时会提前退出。\n错误日志会记录缺失的路径。\n已验证正常回滚、空目录和权限不足三种情况。\n三个场景均未覆盖原始文件。"),
 "核对预算差异":("正在合并明细","差额来自 2 笔重复支出，已标出。","去重后总额与上月报表一致。\n原始表格已保留，差异单独列在末页。\n两笔记录都来自重复导入的交通费发票。\n已附发票编号，方便复核。"),
 "生成调研摘要":("正在归纳访谈","整理出 3 个共性问题，附原始引文。","最常见的是入口难找，另外两项涉及字号和通知频率。\n在 12 名受访者中，7 人首次使用时没找到入口。\n其中 5 人先去菜单栏查找。\n相关片段已按时间标记。"),
 "验证首屏加载速度":("正在采集冷启动数据","首屏加载时间缩短了 180 毫秒。","缓存命中时的改善最明显，首次加载仍有波动。"),
 "对比三版定价方案":("正在计算年付成本","年付方案的差异集中在团队席位。","对比表已按人数拆分，并标注盈亏平衡点。"),
 "排查重复通知":("正在比对投递记录","定位到重试时的重复投递。","同一事件现在只会发送一次，断线重连用例已通过。"),
 "优化音频波形":("正在重采样波形","缩放时的波形闪烁已消除。","长音频和静音区段已分别验证。"),
 "修复编辑器保存冲突":("正在复现并发写入","冲突时保留本地副本，避免覆盖。","模拟多窗口写入通过，失败时可以从临时副本恢复内容。"),
 "恢复上月布局":("正在核对窗口位置","工作区和三个窗口已复原。","离线显示器上的窗口已移回主屏。"),
 "回归测试多端同步":("正在跑断线恢复用例","24 项通过，1 项需要复查。","弱网下偶尔出现延迟，已附运行日志。"),
 "检查窗口缩放":("正在切换显示比例","三种缩放比例均通过。","窗口跨屏时也能保留位置。"),
 "提炼访谈问题":("正在合并重复问题","保留了 6 个开放式问题。","已按使用频率和首次体验分成两组。"),
 "更新快捷键列表":("正在检查键位冲突","新增 4 个快捷键，无冲突。","已同步更新帮助菜单的说明。"),
 "生成封面素材":("正在导出深浅两版","深浅两版素材已导出。","每份均含标准和高分辨率版本。"),
 "测试断网重连":("正在模拟网络切换","重连后会话位置保持不变。","连续断网三次均未丢失本地内容。")
]


enum Action:Equatable {case row(String),folder(String,ProjectRoot),group(Bool),resolve(String),first,collapse,search,closeSearch,fanStep(Int)}
enum Axis {case x,y}

final class Studio:HoverView {
  unowned var lab:Lab!
  var lane:Lane = .current
  var isRecent:Bool {lane == .recent}
  var grouped:Bool {lane == .current}
  var usesFan:Bool {lane == .urgent && lab?.fan != nil}
  var wings=[FanTile]()
  lazy var fanGlass=FanGlass(frame:.zero)
  var browseOnly:Bool {!grouped || green}
  var source=[Row](),pending=[Row](),running=[Row]()
  var green=false
  private var orderedItems:[Row] {!grouped ? source:green ? running:pending}
  var reading:DeckReading?
  var pointer:CGPoint?
  var items:[Row] {reading?.rows ?? orderedItems}
  var runningAnchor:String?
  var state=ScrollState()
  var ink:Ink {lab.entry.ink}
  var reduced:Bool {lab.entry.reduced}
  var shown:Bool {lab.active == lane && superview != nil && !isHidden}
  var index:Int {
    let value=state.x.rounded()
    return max(0,min(items.count-1,Int(state.cyclic ? state.canonical(value):value)))
  }
  var current:Row? {items.indices.contains(index) ? items[index]:nil}
  var zones=[(CGRect,Action)](),under:Action?
  var axis:Axis?,startPoint:CGPoint?,startX:CGFloat=0,pressed:Action?
  var swipe:CGFloat=0,swipeID:String?,returning=false
  var outgoing:(id:String,start:Double,read:Bool)?
  var lastTick=0.0,settle=0.0,nextAuto=0.0,playing=false,slow=false
  var clock:CADisplayLink?
  var lastIndex = -1
  var hoverDelay:DispatchWorkItem?
  var search:RecentSearch?
  var previews=PreviewCache()
  let cardControls=CardControls()
  let answerControls=AnswerControls()
  lazy var reader=CardReader(self)
  var readerGesture=false
  let jumpTips=CodexJumpTips()
  var pendingCodexJump:UUID?
  let stack=GlassPool(clipped:true)
  let bands=GlassPool(clipped:false)
  lazy var runningIcon=RunningRim(radius:8,lineWidth:1.8)
  override func hitTest(_ point:NSPoint)->NSView? {
    guard let target=super.hitTest(point) else{return nil}
    if target === answerControls || target.isDescendant(of:answerControls) {return target}
    if target is NSButton || target === cardControls.tray || target === search?.field || target is NSTextView {return target}
    let count=cardControls.counter
    if !count.isHidden, count.frame.contains(convert(point,from:superview)) {return count}
    return self
  }
  var waiting=Set<String>()
  var rail=RailLayout(0,0)
  var railFrame=RailFrame(RailLayout(0,0))
  var motion:RailMotion?
  var zoneTime=0.0
  private var zoneDuration:Double {slow ? 0.46:0.22}
  var zoneBlend:CGFloat {reduced ? 1:clamp((CACurrentMediaTime()-zoneTime)/zoneDuration,0,1)}
  var moving:Bool {playing || state.active || settle>0 || outgoing != nil || returning || zoneBlend<1}
  var exitProgress:CGFloat {
    guard let flight=outgoing else{return 0}
    return reduced ? 1:clamp((CACurrentMediaTime()-flight.start)/(slow ? 0.56:0.245),0,1)
  }
  // Change selection and ordering first. The caller presents the entire feed once.
  func configure(_ rows:[Row],reset:Bool) {
    let oldID=current?.id,oldIndex=index,wasGreen=green
    let hold = !reset && shown && lab.isLive && (overCard || reader.active || answerControls.editing)
    let previous=items
    let center=hold && !state.active && state.x==CGFloat(oldIndex) ? anchor(at:state.x):nil
    reading=nil
    if reset {stop();runningAnchor=nil;waiting=[];green=false}
    if grouped && wasGreen && !reset {runningAnchor=oldID}
    source=rows
    if grouped {
      pending=rows.filter(\.blue)
      running=rows.filter{!$0.blue}
      waiting.formIntersection(Set(rows.map(\.id)))
      if pending.isEmpty {green=true}
      if running.isEmpty {green=false}
    }
    let same = !reset && wasGreen==green
    if hold,same,let oldID {
      reading=DeckReading(previous:previous,incoming:orderedItems,focus:oldID,center:center)
    }
    if let oldID,!items.contains(where:{$0.id==oldID}) {under=nil;pressed=nil}
    if case .row(let id)=pressed, let before=previous.first(where:{$0.id==id}),
       !items.contains(where:{$0.id==id && before.matchesJumpTarget($0)}) {pressed=nil}
    // A status refresh must not cancel the rotation under the pointer.
    if !usesFan || !same || !previous.elementsEqual(items,by:{$0.id==$1.id}) {
      if let reading {rebase(from:oldIndex,to:reading.index)}
      else {restore(same ? oldID:(green ? runningAnchor:nil),fallback:same ? oldIndex:0)}
    }
    if let id=swipeID,!items.contains(where:{$0.id==id}) {clearSwipe()}
    reader.validate(current)
    if !reset && wasGreen != green {zoneTime=CACurrentMediaTime()}
  }
  func endReading(){
    guard reading != nil else{return}
    let id=current?.id,oldIndex=index
    reading=nil
    if let restored=items.firstIndex(where:{$0.id==id}) {rebase(from:oldIndex,to:restored)}
  }
  // Move the scroll origin with the card, keeping fractional scroll and drag progress.
  private func rebase(from previous:Int,to next:Int){
    let delta=CGFloat(next-previous)
    state.limit=CGFloat(items.count-1)
    state.cyclic=usesFan && items.count>2
    state.x=state.bounded(state.x+delta)
    state.goal=state.bounded(state.goal+delta)
    if startPoint != nil {startX+=delta}
    lastIndex = -1
  }
  func restore(_ id:String?,fallback:Int=0){
    state.limit=CGFloat(max(0,items.count-1))
    state.cyclic=usesFan && items.count>2
    state.jump(CGFloat(items.firstIndex{$0.id==id} ?? min(fallback,Int(state.limit))))
    lastIndex = -1
  }
  func selectGroup(_ g:Bool){
    guard grouped,g != green,!(g ? running:pending).isEmpty,outgoing==nil else{return}
    if green {runningAnchor=current?.id}
    stop()
    green=g;restore(g ? runningAnchor:nil)
    zoneTime=CACurrentMediaTime();update()
  }
  func stop(){
    if usesFan {fanGlass.show([],in:self)}
    wings.removeAll()
    reader.reset()
    readerGesture=false
    previews=PreviewCache()
    cardControls.reset()
    answerControls.reset()
    jumpTips.install([],in:self);pendingCodexJump=nil
    pointer=nil;endReading()
    clock?.invalidate();clock=nil;playing=false;under=nil;hoverDelay?.cancel()
    settle=0;startPoint=nil;pressed=nil;axis=nil;state.jump(state.x.rounded())
    clearSwipe()
  }
  func clearSwipe(){swipe=0;swipeID=nil;outgoing=nil;returning=false}
  func update(followPointer:Bool=false){
    if state.cyclic && !state.active && settle==0 && startPoint==nil {
      state.jump(state.canonical(state.x))
    }
    needsDisplay=true;lab.entry.needsDisplay=true
    guard shown else{return}
    composeDeck(followPointer:followPointer || !moving)
    let i=Int(state.x),j=i+1
    if grouped {lab.entry.follow(items.indices.contains(i) ? items[i].id:nil,items.indices.contains(j) ? items[j].id:nil,state.x-CGFloat(i))}
    if index != lastIndex {
      lastIndex=index
      let controls = !grouped ? "":"deck(\(green),\(pending.count),\(running.count));"
      if !lab.isLive {lab.web.evaluateJavaScript(controls+"position(\(index),\(items.count),\(playing))")}
      if let r=current {
        setAccessibilityLabel(r.title+" · "+r.detail)
        setAccessibilityHelp(r.projectAction ?? (r.live?.provider == .codex ? (r.live?.client == .cli ? "返回原终端":"在 Codex 桌面端打开"):nil))
      }
    }
    if clock==nil && moving {
      lastTick=CACurrentMediaTime()
      let link=displayLink(target:self,selector:#selector(tick))
      link.add(to:.main,forMode:.common);clock=link
    }
  }
  @objc func tick(){
    let now=CACurrentMediaTime()
    let wasMoving=moving
    // Precise scrolling already placed the cards at the input position.
    // Keep time for the snap without repainting the same pose every tick.
    if shown,settle>now,!state.active,!playing,outgoing==nil,!returning,
       lastTick>=zoneTime+zoneDuration {
      lastTick=now
      return
    }
    if let flight=outgoing,exitProgress>=1 {
      outgoing=nil;swipe=0
      if browseOnly {advancePast(flight.id)}
      else {commit(flight.id,signOnly:flight.read)}
    }
    if returning {
      swipe*=exp(-28*(now-lastTick))
      if swipe<0.4 {clearSwipe()}
    }
    if playing && now>=nextAuto {
      if state.goal>=state.limit {playing=false;lastIndex = -1}
      else {state.aim(state.goal+1,reduce:reduced);nextAuto=now+(slow ? 1.38:0.72)}
    }
    if settle>0 && now>=settle {settle=0;state.aim(state.goal.rounded(),reduce:reduced)}
    state.tick(now-lastTick,omega:slow ? 7:21);lastTick=now
    update()
    if !shown || !moving {
      clock?.invalidate();clock=nil
      if wasMoving && shown && lab.isLive {reader.track(pointer)}
    }
  }
  func aim(_ value:CGFloat,immediate:Bool=false,precise:Bool=false){
    guard outgoing==nil else{return}
    reader.reset()
    if playing {lastIndex = -1}
    playing=false
    settle=precise ? CACurrentMediaTime()+0.12:0
    let reduce=reduced
    if reduce && precise {
      // Keep the unrounded goal so small wheel deltas still accumulate.
      state.goal=value;state.x=value.rounded()
    } else if reduce {state.jump(value.rounded())}
    else if immediate {state.jump(value)}
    else {state.aim(value,reduce:false)}
    update(followPointer:precise && immediate && !reduce && zoneBlend==1 && !returning)
  }
  func command(_ op:String,_ x:CGFloat=0){
    switch op {
    case "speed":slow=x>0
    case "next":aim(state.goal.rounded()>=state.limit ? 0:state.goal.rounded()+1)
    case "first":aim(0)
    case "back":aim(state.goal.rounded()-1)
    case "forward":aim(state.goal.rounded()+1)
    case "end":aim(state.limit)
    case "scrub":aim(x,immediate:true)
    case "park":aim(x.rounded())
    case "cancel":lab.show(nil)
    case "play":
      if !playing && state.goal>=state.limit {state.jump(0)}
      playing.toggle();nextAuto=CACurrentMediaTime()+0.2;lastIndex = -1;update()
    case "open":if let r=current {open(r.id)}
    case "read":if let r=current {push(r.id)}
    default:break
    }
  }
  func open(_ id:String){
    guard let row=items.first(where:{$0.id==id}) else{return}
    if lab.isLive {
      lab.openLive(row,via:jumpTips.destination(for:row))
      return
    }
    if row.blue {push(id,signOnly:false)}
    else {commit(id,signOnly:false)}
  }
  func advancePast(_ id:String){
    clearSwipe()
    if let n=items.firstIndex(where:{$0.id==id}) {state.jump(CGFloat((n+1)%items.count))}
    update()
  }
  func push(_ id:String,signOnly:Bool=true){
    guard !lab.isLive else{return}
    guard outgoing==nil,!waiting.contains(id),items.contains(where:{$0.id==id}) else{return}
    if reduced && browseOnly {advancePast(id);return}
    if reduced {clearSwipe();commit(id,signOnly:signOnly);return}
    playing=false;settle=0;state.jump(state.x)
    swipeID=id;returning=false
    outgoing=(id,CACurrentMediaTime(),signOnly)
    update()
  }
  func commit(_ id:String,signOnly:Bool){
    guard !lab.isLive else{return}
    guard let r=source.first(where:{$0.id==id}),!waiting.contains(id) else{return}
    lab.visit(r)
    if r.blue {
      waiting.insert(id)
      lab.web.callAsyncJavaScript("readMock(id)",arguments:["id":id],in:nil,in:.page,completionHandler:nil)
    }
    let msg=(signOnly ? "已签收 · ":"已模拟查看 · ")+r.title
    lab.web.callAsyncJavaScript("$('tip').textContent=msg",arguments:["msg":msg],in:nil,in:.page,completionHandler:nil)
  }
}
