import AppKit

func verifyRunningReply(_ check:(Bool,String)->Void) {
  let now=Date()
  func row(_ message:String, id:String="sample", turn:String="1", question:String?="提问",
           phase:AgentPhase = .running, minutes:Int?=2, progress:AgentProgress?=nil)->Row {
    AgentSession(provider:.codex,id:id,client:.desktop,title:"标题",cwd:"/tmp",turnID:turn,
                 phase:phase,message:message,read:.unread,
                 started:minutes.map{now.addingTimeInterval(-60*Double($0))},updated:now,
                 prompt:question,progress:progress).row(now:now)
  }
  func frame(_ r:Row,_ d:CGFloat=0)->RunningReply {
    RunningReply(r,layout:PreviewLayout(r,liveMode:true),pose:DeckPose(d,anchor:260),dark:false)
  }
  check(row("").stamp(liveMode:true)=="运行中 · 2 分钟" &&
        row("",minutes:nil).stamp(liveMode:true)=="运行中" &&
        row("",minutes:0).stamp(liveMode:true)=="运行中","running footer uses only known durations")
  for message in ["","已开始"] {
    let layout=PreviewLayout(row(message,question:nil,minutes:1500),liveMode:true)
    check(layout.lastWidth+layout.stampWidth+14==PreviewLayout.bodyWidth,
          "text-only footer reserves no spinner width")
  }
  let demo=Row(id:"sim",title:"示例",dir:"",s:5,a:0,wait:0,minutes:2)
  check(PreviewLayout(demo).running && demo.stamp=="运行中 · 2 分钟","simulator and live share the running footer")
  verifyRunningGlow(demo,check)
  check(frame(row("é 完成")).change(from:frame(row("e\u{301}")),at:0) == .append(1),
        "accented prefix length uses the updated string")
  let first=frame(row("检查中🌊"))
  let more=frame(row("检查中🌊，第 2 步\n正在验证"))
  let replaced=frame(row("已找到更新位置。\n正在验证"))
  check(more.canTransition(from:first) && more.change(from:first,at:0) == .append(5) &&
        more.change(from:first,at:1) == .append(0),"only appended text fades in")
  check(replaced.change(from:more,at:0) == .replace && replaced.change(from:more,at:1) == .unchanged,
        "replacement keeps unchanged rows stable")
  check(first.change(from:frame(row("")),at:0) == .replace,"first answer replaces only activity text")
  let thought=frame(row("进度",progress:.reasoningSummary(String(repeating:"分析表格列名",count:30))))
  let tool=frame(row("进度",progress:.activity(.reading)))
  let recent=frame(row("进度",progress:.recentTool(.reading)))
  check(thought.style == .summary && thought.lines.count==2 && thought.lines[0].hasPrefix("思考中 · ") &&
        thought.lines[1].hasSuffix("…") && first.change(from:thought,at:0) == .replace,
        "public summary uses at most two lines before giving way to reply")
  check(tool.lines==["正在读取文件"] && recent.lines==["刚刚 · 读取文件"] && recent.style == .tool,
        "progress distinguishes in-flight and recent calls")
  for phase in [AgentPhase.completed,.approval,.question,.failed,.unknown,.interrupted] {
    check(row("结果",phase:phase,progress:.reasoningSummary("过期")).live?.progress==nil,
          "no progress outside running phase")
  }
  check(!first.canTransition(from:first) && !more.canTransition(from:frame(row("上轮",turn:"0"))) &&
        !more.canTransition(from:frame(row("其他",id:"other"))) &&
        !more.canTransition(from:frame(row("缩放"),1)),"no stale text across sessions, turns or motion")
  let long="一\n二\n"+String(repeating:"正文",count:80)
  check(frame(row(long))==frame(row(long+"新字")) &&
        frame(row("一\n二"),1)==frame(row("一\n三"),1),"invisible tails on static previews stay quiet")
  func followed(_ row:Row)->RunningReply {
    RunningReply(row,layout:PreviewLayout(row,liveMode:true),pose:DeckPose(0,anchor:250),dark:true,follow:true)
  }
  let active=followed(row(long)),appended=followed(row(long+"新字"))
  check(active != appended && active.followsSameTurn(as:appended) && appended.body?.text.hasSuffix("新字")==true &&
        !active.followsSameTurn(as:followed(row(long,turn:"2"))) &&
        !active.followsSameTurn(as:followed(row(long,id:"different"))) &&
        !active.followsSameTurn(as:frame(row(long))),"only the same foreground turn follows text beyond the preview")
  verifyReplyFlow(check)
  verifyReaderModel(check)
}

private func verifyReplyFlow(_ check:(Bool,String)->Void) {
  var flow=ReplyFlow(question:true)
  let first="第 1 行\n第 2 行\n第 3 行"
  flow.receive(first,itemID:"a",at:0,animated:false)
  check(flow.lines.count==3 && !flow.advance(at:0),"reopening a card never replays its history")
  flow.receive(first+"\n第 4 行",itemID:"a",at:1,animated:true)
  let sliding=flow.frame(at:1.12)
  check(sliding.writing && sliding.rows.contains{$0.text=="第 2 行" && $0.slot>0 && $0.slot<1} &&
        flow.lines==["第 2 行","第 3 行","第 4 行"],"fourth row rolls into the three-line window")
  check(!flow.advance(at:2) && !flow.frame(at:2).writing,"idle text does not need animation ticks")
  flow.receive("下一条",itemID:"b",at:3,animated:true)
  check(flow.lines==["第 3 行","第 4 行","下一条"],"a separate message starts on the next line")
  let settled=flow.frame(at:4)
  check(settled.rows.map(\.opacity).last==1 && settled.rows.dropLast().allSatisfy{$0.opacity<1},
        "earlier items are visually secondary")
  flow.receive("下一条仍在追加",itemID:"b",at:5,animated:true)
  check(flow.frame(at:5.04).rows.last?.text.hasPrefix("下一条")==true,"suffix reveal keeps the existing prefix")
  flow.receive("替换后的原文",itemID:"b",at:6,animated:true)
  check(flow.lines==["替换后的原文"],"a correction is never appended as another message")
  let long=String(repeating:"连续更新",count:300)
  flow.receive(long,itemID:nil,at:8,animated:false)
  flow.receive(long+"尾部",itemID:nil,at:9,animated:true)
  check(flow.lines.count==3 && flow.lines.last?.hasSuffix("尾部")==true && flow.duration<=0.84,
        "an adapter without item IDs can grow the latest line")
  let family="👩🏽‍💻",word="校对"+family
  flow.receive("校对",itemID:nil,at:10,animated:false)
  flow.receive(word,itemID:nil,at:11,animated:true)
  for t in 0...10 {
    let shown=flow.frame(at:11+Double(t)*0.01).rows.last?.text
    check(shown=="校对" || shown==word,"never split a composed character")
  }
  let burst="一\n二\n三\n四"
  flow.receive("一\n二\n三",itemID:"burst",at:12,animated:false)
  flow.receive(burst,itemID:"burst",at:13,animated:true)
  let before=flow.frame(at:13.05)
  for suffix in ["五","五六","五六七"] {
    flow.receive(burst+suffix,itemID:"burst",at:13.05,animated:true)
  }
  let after=flow.frame(at:13.05)
  check(before.rows.count==after.rows.count &&
        zip(before.rows,after.rows).allSatisfy{$0.text==$1.text && abs($0.slot-$1.slot)<0.001},
        "a burst cannot rewind a partially scrolled line")
  check(flow.advance(at:13.19) && flow.lines.last=="四五六七","latest burst wins without a typing backlog")
  flow.receive(burst+"五六七八",itemID:"burst",at:13.20,animated:false)
  check(!flow.advance(at:13.2) && flow.lines.last=="四五六七八" && !flow.advance(at:20),
        "reduced motion cancels pending work immediately")
  let paragraph="甲\n乙\n丙\n丁\n戊"
  flow.receive(paragraph,itemID:"next",at:21,animated:true)
  check(flow.frame(at:21.32).rows.contains{$0.text=="甲"} && flow.lines==["丙","丁","戊"] &&
        !flow.advance(at:25),"a newly arrived long paragraph scrolls through before settling on the tail")
  flow.receive(String(repeating:"长段落内容仍在更新",count:400)+"已核对",itemID:"bulk",at:26,animated:true)
  check(flow.duration>0 && flow.duration<=3.4 && !flow.advance(at:30) && flow.lines.last?.hasSuffix("已核对")==true,
        "very long messages never build up an unbounded playback")
  var wide=ReplyFlow(question:false)
  wide.receive("一\n二\n三\n四\n五\n六",itemID:nil,at:0,animated:false)
  check(wide.lines==["二","三","四","五","六"] && wide.clip.minY>PreviewLayout.agentIcon.maxY &&
        wide.clip.maxY<=140 && (wide.endPoint?.x ?? .infinity)<PreviewLayout.right,
        "five lines stay clear of header and controls without a question")
  print("PASS foreground reply flow, bounded catch-up, corrections, Unicode, footer and reduced motion")
}

// Inspect the animations actually handed to Core Animation without opening a window.
private func verifyRunningGlow(_ row:Row,_ check:(Bool,String)->Void) {
  let glow=RunningGlow(),layout=PreviewLayout(row)
  var start:CFTimeInterval?
  func motion(_ slot:CGFloat,dark:Bool=true,reduced:Bool=false)->CGFloat {
    let pose=DeckPose(slot,anchor:0),size=pose.frame.size
    let reply=RunningReply(row,layout:layout,pose:pose,dark:dark)
    glow.update(reply,size:size,radius:KajoCorners.radius(pose.frame,scale:pose.scale),reduced:reduced)
    let rect=glow.layer.frame,lights=glow.layer.sublayers ?? []
    check(glow.layer.masksToBounds && rect.minX>=size.width*0.65 &&
          abs(rect.maxX-size.width)<0.001 && abs(rect.height-size.height)<0.001,
          "running light stays within the trailing edge at every scale")
    check(lights.count==2,"exactly two running lights after reuse")
    var travel:CGFloat=0
    for light in lights {
      if reduced {
        check(light.animationKeys()?.isEmpty != false && light.opacity>0,"reduce motion leaves a steady glow")
        continue
      }
      guard let wave=light.animation(forKey:"wave") as? CAAnimationGroup,
            let frames=wave.animations as? [CAKeyframeAnimation],
            let shape=frames.first(where:{$0.keyPath=="transform"})?.values as? [NSValue],
            let alpha=frames.first(where:{$0.keyPath=="opacity"})?.values as? [NSNumber],
            let first=shape.first?.caTransform3DValue,let last=shape.last?.caTransform3DValue
      else {check(false,"running light needs both movement and breathing");return 0}
      if start==nil {start=wave.beginTime}
      check(wave.beginTime==start && wave.repeatCount.isInfinite,"same session keeps its phase across refreshes")
      check(abs(first.m42-last.m42)<0.001 && abs(first.m11-last.m11)<0.001 && alpha.first==alpha.last,
            "running light loops without a jump")
      check(shape.contains{abs($0.caTransform3DValue.m11-$0.caTransform3DValue.m22)>0.05} &&
            Set(alpha).count>2 && alpha.allSatisfy{$0.doubleValue>0 && $0.doubleValue<0.35},
            "shape and brightness change without a flash")
      travel=max(travel,shape.map{abs($0.caTransform3DValue.m42)}.max() ?? 0)
    }
    return travel
  }
  let front=motion(0),middle=motion(0.5),back=motion(-1)
  check(front>middle && middle>back && back>0,"light settles gradually as the card recedes")
  _=motion(1,dark:false)
  _=motion(0,reduced:true)
  _=motion(0)
}
