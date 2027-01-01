import AppKit

private func smooth(_ v:CGFloat)->CGFloat {
  let t=clamp(v,0,1)
  return t*t*(3-2*t)
}
struct DeckPose {
  // The smallest stationary covers sit one slot above or two below focus.
  static let smallestRestingHeight=min(DeckPose(-1,anchor:0).frame.height,
                                       DeckPose(2,anchor:0).frame.height)
  var frame:CGRect
  let scale:CGFloat,alpha:CGFloat
  init(fan:FanPose){
    frame=fan.bounds
    scale=fan.scale
    alpha=fan.alpha
  }
  init(_ d:CGFloat,anchor:CGFloat,shift:CGFloat=0,hide:CGFloat=0,onLeft:Bool=false,clearTray:Bool=false){
    // Mirror the path toward the capsule but keep the content upright.
    let u=max(0,-d),v=max(0,d)
    let exit=smooth((u-0.7)/1.16)
    let f=min(1,abs(d)),shrink=f*f*(2-f)
    let z=1-0.119*shrink-0.107*max(0,v-1)-0.12*min(1,u)-0.30*exit
    // The card's trailing edge stays inside the panel throughout a push.
    let distance=clamp(shift/410,0,0.63)
    let dismiss=distance+(1-distance)*smooth(hide)
    let contraction=max(smooth((u-0.91)/0.99),dismiss)
    let s=max(0.055,z*(1-0.94*contraction))
    let w=450*s,h=(119+52*(1-smooth(abs(d))))*s
    // Leave the same corner free before and after the tray appears. When
    // docked on the right, the previous card would otherwise sit under it.
    let drift:CGFloat=clearTray && !onLeft ? -26:24
    let origin=238+min(1,u)*drift+34*exit
    let cx=min(466-w/2,origin+(460-origin)*contraction)
    let rise=min(u,1)*124+max(0,u-1)*46
    let fall=min(v,1)*131+min(max(v-1,0),1)*91+max(v-2,0)*63
    let y=anchor+fall-rise-hide*20
    frame=boxAt((onLeft ? Rack.width-cx:cx)-w/2,y-h/2,w,h)
    scale=s
    alpha=(1-smooth((contraction-0.55)/0.42))*(1-smooth((y-413)/30))
  }
  static func anchor(at pos:CGFloat,count n:Int,reading:DeckReading?=nil,headroom:CGFloat=0,solo:CGFloat=280)->CGFloat {
    func restingY(_ x:CGFloat)->CGFloat {
      if n==1 {return solo}
      let edge=smooth(x),tail=smooth(x-CGFloat(n-2))
      return 174+88*edge+36*tail+(n==2 ? 21:headroom)*(1-edge)
    }
    let y=restingY(pos)
    // Only compensate for a changed resting height. Fade the correction out
    // over one card so normal scrolling keeps its original curve.
    guard let reading,let center=reading.center else{return y}
    let focus=CGFloat(reading.index)
    return y+(center-restingY(focus))*(1-smooth(abs(pos-focus)))
  }
}
extension Studio {
  // Keep a fixed gap below the full-width blue band. Hovering never moves the stack.
  private var headroom:CGFloat {lab.isLive && grouped && green && !pending.isEmpty ? 18:0}
  func anchor(at pos:CGFloat)->CGFloat {
    let solo:CGFloat=lab.isLive && green && current?.live?.phase == .running ? 234:280
    return DeckPose.anchor(at:pos,count:items.count,reading:reading,headroom:headroom,solo:solo)
  }
  private struct Card {
    let row:Row,pose:DeckPose,active:Bool,opacity:CGFloat,button:Bool
    let layout:PreviewLayout
    let answer:AnswerLayout?
  }

  private func prepareCard(_ row:Row,_ pose:DeckPose,active:Bool,opacity:CGFloat,answer:AnswerLayout?=nil)->Card {
    let b=pose.frame,s=pose.scale
    let button = !lab.isLive && lane == .urgent && (under == .row(row.id) || under == .resolve(row.id))
      && !moving && swipeID==nil && (startPoint==nil || pressed == .resolve(row.id))
    let project=lab.folders.projectForID[row.id]
    let link=button ? nil:project.flatMap{lab.folders.labels[$0]}
    let layout=previews.layout(row,liveMode:lab.isLive,folderLink:link,focus:search?.focus(row))
    if pose.alpha>0.52 && s>0.4 {
      zones.append((b,.row(row.id)))
      if let project,let rect=layout.folderRect {
        zones.append((boxAt(b.minX+rect.minX*s,b.minY+rect.minY*s,rect.width*s,rect.height*s),.folder(row.id,project)))
      }
      if button {
        let rect=PreviewLayout.resolve
        zones.append((boxAt(b.minX+rect.minX*s,b.minY+rect.minY*s,rect.width*s,rect.height*s),.resolve(row.id)))
      }
    }
    return Card(row:row,pose:pose,active:active,opacity:opacity,button:button,layout:layout,answer:answer)
  }

  private func placeCard(_ card:Card) {
    let row=card.row,pose=card.pose,active=card.active,button=card.button
    let b=pose.frame,s=pose.scale
    let visible=card.opacity*smooth((s-0.25)/0.20)
    let foreground=active && !moving && swipeID==nil && s>0.999
    var layout=card.layout
    if let project=lab.folders.projectForID[row.id] {layout.folderHot = under == .folder(row.id,project)}
    let hot=layout.folderHot || under == .row(row.id) || under == .resolve(row.id)
    if lab.isLive && foreground {
      layout.lastOrigin += cardControls.place(on:self,row:row,frame:b,layout:layout)
      if card.answer==nil {reader.place(row,box:b,layout:layout,ink:ink)}
      else {reader.reset()}
    }
    let answer=card.answer
    if let answer {answerControls.place(answer,in:self,frame:b)}
    let reply=layout.running ? RunningReply(row,layout:layout,pose:pose,dark:ink.dark,
                                          follow:foreground && !isRecent):nil
    let pulse=foreground && !usesFan && !reduced && row.live?.phase.isWaiting==true &&
      row.live?.asyncQuestion==nil && lab.sessions.allowsReminder(for:row)
    let stretch:CGFloat=foreground && reader.animating && !reduced ? 2.6*sin(.pi*reader.progress):0
    let expanded=foreground && reader.active
    stack.place(b.insetBy(dx:-stretch,dy:0),tone:isRecent || usesFan ? nil:ink.cardGlow(row.s),active:active || hot,scale:s,opacity:visible,
                attention:usesFan ? FanPriority(row):nil,breathing:usesFan && breathes(row),
                reply:reply,reading:expanded,animateReply:!moving && !reduced,
                amber:pulse ? lab.entry.beacon.amberDuration:nil){[weak self, layout] in
      self?.drawPreview(row,pose,layout:layout,button:button,answer:answer,reading:expanded)
    }
  }
  private func bandFrame(_ g:Bool)->CGRect {
    let active=g==green
    var cy:CGFloat=g ? 521:SectionHeader.frame.midY
    if lab.isLive && green && items.count==1 && current?.live?.phase == .running {
      let box=ReaderMotion.frame(DeckPose(0,anchor:anchor(at:0)).frame,progress:reader.progress)
      cy=g ? min(521,box.maxY+38):max(cy,box.minY-72)
    }
    let h:CGFloat=active ? SectionHeader.frame.height:50
    return boxAt(active ? SectionHeader.frame.minX:48,cy-h/2,active ? 145:380,h)
  }
  private func band(_ g:Bool){
    let count=g ? running.count:pending.count
    guard count>0 else{return}
    let active=g==green
    let c=g ? ink.color(0x00573E,0x8EF3C6):ink.color(0x0D479F,0xACD8FF)
    let b=bandFrame(g),cy=b.midY,x=b.minX,w=b.width
    let ink=self.ink,hasUnknown=running.contains{$0.s==7}
    if g {
      if runningIcon.layer.superlayer == nil {
        runningIcon.layer.zPosition=1
        bands.layer?.addSublayer(runningIcon.layer)
      }
      runningIcon.update(at:CGPoint(x:x+24,y:cy),unknownOnly:running.allSatisfy{$0.s==7},
                         ink:ink,reduced:reduced,scale:window?.backingScaleFactor ?? 2)
    }
    bands.place(b,tone:c,active:under == .group(g)){
      if !g {
        for i in -1...1 {
          roundBox(boxAt(x+16,cy+CGFloat(i)*4.8-1.5,15,3),c.withAlphaComponent(0.8-CGFloat(i)*0.17))
        }
      }
      let label=g ? (hasUnknown ? "后台会话":"运行中"):"待查看"
      textAt(label,x+42,cy,74,14.5,ink.title,.semibold)
      textAt("\(count)",x+w-(active ? 54:88),cy,active ? 36:38,15,c,.semibold,.right)
      if !active {
        Mark.draw(g ? "chevron.up":"chevron.down",at:CGPoint(x:b.maxX-25,y:cy),size:12,tone:ink.detail)
      }
    }
  }
  func composeDeck(followPointer:Bool=false){
    CATransaction.begin();CATransaction.setDisableActions(true)
    stack.begin(boxAt(0,62,472,432),ink,isRecent)
    bands.begin(bounds,ink,isRecent)
    var icons=[CodexJumpIcon]()
    defer {
      if usesFan {
        if fanGlass.superview==nil {addSubview(fanGlass,positioned:.below,relativeTo:stack)}
        fanGlass.frame=bounds
        let front=zones.first{if case .row=$0.1 {return true};return false}?.0
        fanGlass.show(wings,in:self,front:front)
      }
      stack.end();bands.end();CATransaction.commit()
      if lab.isLive {jumpTips.install(icons,in:self,jump:lab.monitor?.codexJump,pointer:pointer)}
    }
    zones.removeAll(keepingCapacity:true)
    if usesFan {wings.removeAll(keepingCapacity:true)}
    let answer=answerControls.layout(for:self)
    if answer != nil {reader.reset()} else {reader.validate(current)}
    if lab.isLive {
      if moving || swipeID != nil || items.isEmpty {cardControls.reset()}
      if isRecent {recentHeader()}
    }
    if grouped && running.isEmpty {runningIcon.layer.removeFromSuperlayer()}
    guard !items.isEmpty else {
      if lab.isLive && isRecent, let search, !search.term.isEmpty {
        empty(search.loading ? "正在搜索历史消息…" : "未找到匹配的最近会话")
      } else { empty(lab.isLive && isRecent ? "暂无最近会话" : lane.empty) }
      return
    }
    if usesFan {
      composeFan(answer:answer,icons:&icons)
      return
    }
    var cards=[Card]()
    let focus=state.x
    let blend=smooth(zoneBlend)
    let anchor=anchor(at:focus)+(green ? 9:-9)*(1-blend)
    let group=Array(max(0,index-2)...min(items.count-1,index+3))
    cards.reserveCapacity(group.count)
    let ordered=group.sorted{a,b in
      if items[a].id==swipeID {return false}
      if items[b].id==swipeID {return true}
      return abs(CGFloat(a)-focus)>abs(CGFloat(b)-focus)
    }
    let exit=swipeID.map{waiting.contains($0)} == true ? 1:exitProgress
    let leaving=exit>0 ? items.firstIndex{$0.id==swipeID}:nil
    // A side swipe in a read-only group advances the stack. The previous
    // cover returns to the back as the foreground one exits toward the rail.
    let browse=browseOnly && leaving != nil
    let nextIndex=leaving.map{($0+1)%items.count} ?? index
    if browse,let k=leaving,exit>0.54 {
      let pose=DeckPose(CGFloat(k-nextIndex),anchor:self.anchor(at:CGFloat(nextIndex)),onLeft:lab.position.left,clearTray:lab.isLive)
      cards.append(prepareCard(items[k],pose,active:false,opacity:pose.alpha*smooth((exit-0.54)/0.46)))
    }
    for i in ordered {
      let r=items[i],swiping=swipeID==r.id
      let hide=swiping ? exit:0
      let shift=swiping ? swipe:0
      var d=CGFloat(i)-focus
      var center=anchor
      if let k=leaving,i != k,items.count>1 {
        // While dismissing, close just this slot. Keep all other rows in their original order.
        let target=browse ? nextIndex:min(index,items.count-2)
        let next=CGFloat((!browse && i>k ? i-1:i)-target)
        d+=(next-d)*smooth(exit)
        let end=DeckPose.anchor(at:CGFloat(target),count:browse ? items.count:items.count-1,headroom:headroom)
        center+=(end-center)*smooth(exit)
      }
      var pose=DeckPose(d,anchor:center,shift:shift,hide:hide,onLeft:lab.position.left,clearTray:lab.isLive)
      let form = i==index ? answer:nil
      if let form {pose.frame=form.extending(pose.frame,in:stack.frame)}
      let front=reader.active && i==index
      if front {pose.frame=ReaderMotion.frame(pose.frame,progress:reader.progress)}
      guard pose.alpha>0.005,pose.frame.minY<494,pose.frame.maxX>0 else{continue}
      let opacity=pose.alpha*(0.36+blend*0.64)*(front ? 1:1-smooth(reader.progress*2.4))
      guard opacity>0.001 else{continue}
      cards.append(prepareCard(r,pose,active:abs(d)<0.51,opacity:opacity,answer:form))
      if lab.isLive,!moving,swipeID==nil,pose.alpha>0.52,pose.scale>0.4,
         let icon=CodexJumpIcon(r,pose:pose,clip:stack.frame) {icons.append(icon)}
    }
    if grouped {
      if !(green ? pending:running).isEmpty {zones.append((bandFrame(!green),.group(!green)))}
    } else if !(lab.isLive && isRecent) {
      let accent=lane == .urgent ? ink.attentionText(items[0].s):nil
      SectionHeader.place(in:bands,lane:lane,count:items.count,ink:ink,accent:accent)
      if lane == .urgent {
        let f=SectionHeader.frame
        zones.append((f,.first))
        zones.append((boxAt(SectionHeader.countStart,f.minY,50,f.height),.collapse))
      }
    }
    // Resolve overlapping hit zones front-to-back before assigning panes.
    // A stationary pointer can change rows without a second composition.
    if followPointer,lab.isLive,startPoint==nil,let pointer,
       let action=hitAction(pointer),under != action {
      switch action {
      case .row,.folder:
        under=action
        hoverDelay?.cancel()
        jumpTips.track(pointer)
      default:break
      }
    }
    for card in cards {placeCard(card)}
    if grouped {band(false);band(true)}
  }
  func fanTiles()->[FanTile] {
    let n=items.count
    guard n>0 else{return []}
    let left=lab.position.left,origin=FanPlacement.origin(left:left)
    // Only the five neighbours can intersect the viewport, even in a long queue.
    let ids=n<=5 ? Array(0..<n):(-2...2).map { (index+$0+n)%n }
    var result=[FanTile]()
    for i in ids {
      let d=FanPose.slot(i,around:state.x,count:n)
      var pose=FanPose.spread(d,count:n,origin:origin,left:left)
      if swipeID==items[i].id {
        let f=clamp(swipe/410+exitProgress,0,1)
        pose.scale*=1-0.84*f
        pose.alpha*=1-f
      }
      if pose.alpha>0.001 {result.append(FanTile(row:items[i],pose:pose))}
    }
    return result.sorted{$0.pose.depth>$1.pose.depth}
  }

  private func composeFan(answer:AnswerLayout?,icons:inout [CodexJumpIcon]){
    guard let row=current else{return}
    wings=fanTiles()
    if !moving,swipeID==nil,let front=wings.last,front.pose.depth<0.0001 {
      wings.removeLast()
      var pose=DeckPose(fan:front.pose)
      if let answer {pose.frame=answer.extending(pose.frame,in:stack.frame)}
      if reader.active {pose.frame=ReaderMotion.frame(pose.frame,progress:reader.progress)}
      if reader.active || pose.frame.height>171 {wings.removeAll()}
      let card=prepareCard(row,pose,active:true,opacity:1,answer:answer)
      if let pointer {under=hitAction(pointer)}
      if lab.isLive,let icon=CodexJumpIcon(row,pose:pose,clip:stack.frame){icons.append(icon)}
      placeCard(card)
    }
    let f=SectionHeader.frame
    SectionHeader.place(in:bands,lane:.urgent,count:items.count,ink:ink,accent:ink.attentionText(row.s))
    zones.append((f,.first))
    zones.append((boxAt(SectionHeader.countStart,f.minY,50,f.height),.collapse))
    guard items.count>1 else{return}
    let nav=boxAt(165,503,142,38)
    let title="\(index+1) / \(items.count)",tone=ink.title
    bands.place(nav){
      textAt(title,nav.minX+33,nav.midY,76,13,tone,.medium,.center)
      Mark.draw("chevron.up",at:CGPoint(x:nav.minX+19,y:nav.midY),size:13,tone:tone)
      Mark.draw("chevron.down",at:CGPoint(x:nav.maxX-19,y:nav.midY),size:13,tone:tone)
    }
    zones.append((boxAt(nav.minX,nav.minY,39,nav.height),.fanStep(-1)))
    zones.append((boxAt(nav.maxX-39,nav.minY,39,nav.height),.fanStep(1)))
  }
  override func draw(_ dirtyRect:NSRect){
    if usesFan {return}
    if !grouped && state.limit>0 {
      roundBox(boxAt(203,519,66,3),neutral.withAlphaComponent(0.48))
      roundBox(boxAt(203+52*state.x/state.limit,519,14,3),ink.title)
    }
  }
}
