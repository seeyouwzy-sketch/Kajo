import AppKit
import CoreText

// Synthetic progress and history are deliberately separate from the final result.
private let progress: [String: String] = [
  "修复编辑器保存冲突":"两个窗口同时写入时出现了版本冲突。\n已在本地保留两份副本，原文件没有被覆盖。\n8 项写入测试已通过 6 项，剩下两项涉及断网恢复。\n正在比对重连前后的编辑内容。",
  "恢复上月布局":"已定位 3 个工作区，正在比对显示器尺寸。\n外接屏上的 2 个窗口还需要重新定位。\n已从快照里读出上次使用的窗口大小和排列顺序。\n正在检查窗口是否超出屏幕边缘。",
  "回归测试多端同步":"25 项用例已跑完 18 项，暂未出现丢失。\n正在模拟网络中断，检查重连后的消息顺序。",
  "检查窗口缩放":"已完成 100% 和 125% 两组检查。\n正在验证 150% 缩放时菜单栏的边界。",
  "提炼访谈问题":"从 12 份记录中提取了 34 个问题。\n正在合并重复项，并标注每项的访谈来源。",
  "更新快捷键列表":"已对比两个版本，发现 4 个新键位。\n正在逐个检查它们和系统快捷键是否冲突。",
  "生成封面素材":"正在导出第 3 张深色封面。\n剩余 2 种尺寸，导出后将检查缩略图清晰度。",
  "测试断网重连":"已完成两次网络切换，消息队列保持一致。\n正在检查长时间离线后的恢复行为。",
  "验证首屏加载速度":"已完成 6 次冷启动，当前中位数为 820 毫秒。\n正在对照缓存命中后的加载记录。",
  "对比三版定价方案":"已换算月付和年付成本，正在核对团队席位。\n目前还差 20 人与 50 人两档数据。",
  "排查重复通知":"已同步最近 30 次投递记录。\n正在追查 2 个重复出现的事件编号。",
  "优化音频波形":"已处理前 8 min的波形数据。\n正在检查静音片段的采样边界。"
]
private let previous: [String:(String,String)] = [
  "检查上周迭代记录":("上周合并 12 项改动，2 项延至本周。","窗口恢复和离线同步两项仍需复查。\n切换外接屏后，窗口偶尔停留在旧屏幕的位置。\n断网后连续编辑，重连时可能收到两条相同的消息。\n两项都已附上复现步骤。"),
  "整理交互评审纪要":("评审确认了 3 项交互调整。","待查看和运行中的会话分区展示。\n悬停只预览，右滑待查看卡片才会标记已读。\n收起后保留上次查看的位置。\n下次评审重点检查慢速滚动。"),
  "修复菜单栏定位":("修复了切换显示器后菜单偏移的问题。","内置屏和外接屏分别验证了 3 种分辨率，定位都在可用区域内。"),
  "校对多语言文案":("核对了 86 条文案，修正了 5 处截断。","另外两处短标签已标记，等待确认英文和日文的最终措辞。"),
  "跟进内测反馈":("收到 17 条反馈，整理为 4 组。","集中在通知、字体和快捷键的问题都有复现记录，另有 2 项待补充。"),
  "整理设计规范":("整理了 6 种颜色和 3 级字号。","补充了深浅模式下的玻璃背景示例，以及减少动态效果的处理方式。"),
  "确认导出路径":("导出目录已经校验，写入测试通过。","保留原文件名与日期，遇到重名文件自动追加序号。")
]

// The preview panel uses fictional tasks. Keep the same summary when revisiting one.
private let intervention:[String:(String,String)] = [
  "确认发布安装包":("等待批准发布","安装包已生成，签名和版本号校验通过。\n这次更新修复了窗口恢复和同步延迟。\n计划先向 10% 的用户开放，观察 24 小时。\n确认后才会开始分批发布。"),
  "允许迁移本地索引":("等待批准迁移","旧索引已备份，迁移期间搜索会暂时不可用。\n原始文件不会改动。"),
  "确认导出本月报告":("等待确认导出范围","汇总表已生成，请确认是否附上逐笔明细。"),
  "授权访问素材目录":("等待文件夹授权","封面预览缺少原始图片，请在来源应用中选择素材目录。"),
  "确认覆盖旧版配置":("等待确认替换","新旧配置有 3 处差异，已保留旧版本的备份。"),
  "允许执行回归测试":("等待批准测试","选中了 24 个用例，预计需要 8 min。"),
  "接手浏览器登录":("需要在浏览器中登录","登录页已打开，验证通过后才能继续同步。"),
  "接管桌面预览":("等待检查预览","请核对窗口大小和位置，确认后再导出。"),
  "继续完成设备验证":("等待设备确认","请在已登录设备上确认本次请求。"),
  "接手导出流程":("需要选择保存位置","文件已经准备好，请在导出窗口选择目录。"),
  "公告发到哪些渠道？":("等待选择发布范围","公告草稿已准备好，可选择站内通知或邮件。"),
  "选择默认主题":("等待确认外观","浅色和深色预览已生成，也可以跟随系统。"),
  "保留哪一版文案？":("等待选定文案","简版突出更新内容，完整版补充了操作步骤。"),
  "需要支持旧版系统吗？":("等待确认兼容范围","最低系统版本会影响打包和测试范围。"),
  "修复同步超时":("同步失败，远端未响应","本地改动已保留，最后一批文件尚未上传。\n连续重试 3 次，均在 30 秒后超时。\n已暂停同步，避免重复写入。\n请检查网络后从断点继续。"),
  "打包签名检查失败":("签名校验未通过","构建已完成，打包时找不到匹配的签名证书。\n安装包尚未发布，请核对签名配置。"),
  "导入订单中断":("导入失败，日期格式不一致","第 83 行的日期无法识别，后续订单尚未写入。\n修正后可以从这一行继续。"),
  "连接测试环境失败":("测试服务连接失败","服务在规定时间内没有响应。\n测试尚未开始，请检查网络和服务状态。")
]

extension Ink {
  func cardGlow(_ state:Int)->NSColor {
    switch state {
    case 0...2:return color(0xFFA800,0xFFCA62)
    case 3:return color(0xFF2346,0xFF6875)
    default:return tone(state)
    }
  }
  func attentionText(_ state:Int)->NSColor {
    state==3 ? color(0x9B1B31,0xFFABB0):color(0x814400,0xFFDB8A)
  }
}
extension AgentActivity {
  var action:String {
    switch self {
    case .processing:return "处理"
    case .reading:return "读取文件"
    case .editing:return "编辑文件"
    case .searching:return "搜索"
    case .command:return "执行命令"
    }
  }
  var label:String { "正在"+action }
}
extension Row {
  private func elapsed(_ minutes:Int)->String {
    if minutes<60 {return "\(minutes) 分钟"}
    if minutes<1440 {return "\(minutes/60) 小时"}
    return "\(minutes/1440) 天"
  }
  var waitLabel:String {
    guard wait>0 else{return "刚刚"}
    return live == nil ? "已等 \(wait) min":"已等 \(elapsed(wait))"
  }
  private var readLabel:String {
    switch live?.read {
    case .read:return "已读"
    case .unread:return "未读"
    default:return "已读状态未知"
    }
  }
  var preview:(String,String) {
    if indexedOnly {return ("",(liveSource ?? agent)+" · 仅有会话索引，暂时无法显示正文。")}
    if let live {
      if live.progress != nil {return ("","")}
      if !liveMessage.isEmpty { return ("",liveMessage) }
      switch live.phase {
      case .failed: return ("","本轮执行失败，原应用未提供可见的错误说明。")
      case .completed: return ("","本轮已结束，尚未收到可显示的回复。")
      case .interrupted: return ("","本轮已中断。")
      case .approval: return ("","需要你在原应用中审批。")
      case .question: return ("","需要你在原应用中回答。")
      default: return ("","暂无可显示的最新消息。")
      }
    }
    let key=title.components(separatedBy:" (")[0]
    if s==8,let record=previous[key] {return record}
    let state=viewedState ?? s
    if (0...3).contains(state),let info=intervention[key] {return info}
    if state==4 {return (sample.1,sample.2)}
    if state==7 {return ("最近状态暂不可用","等待来源更新后再显示进展。")}
    return (sample.0,progress[key] ?? "")
  }
  func preview(liveMode:Bool)->(String,String) {
    if liveMode,live==nil,!indexedOnly {return ("","暂无可显示的最新消息。")}
    return preview
  }
  var stamp:String {
    if let live {
      switch live.read {
      case .read:return "已读"
      case .unread:return "未读"
      case .unknown:return "状态未知"
      }
    }
    switch s {
    case 0...2:return waiting
    case 3:return "\(wait) min 前失败"
    case 4:return since
    case 8:return waiting
    case 7:return "状态未知"
    default:return duration==0 ? "运行中":"运行中 · \(elapsed(duration))"
    }
  }
  func stamp(liveMode:Bool)->String {
    if indexedOnly {return "仅索引 · "+(wait==0 ? "刚刚更新":"\(elapsed(wait))前更新")}
    guard liveMode else{return stamp}
    guard let live else{return "状态未知"}
    switch s {
    case 0...2:
      if live.provider == .codex, live.phase.isWaiting, live.asyncQuestion == nil {
        return "\(status) · \(waitLabel)"
      }
      return waitLabel
    case 3:return "\(elapsed(wait))前失败"
    case 4:return "\(readLabel) · \((age ?? 0)==0 ? "刚刚更新":"\(elapsed(age!))前更新")"
    case 5,6:
      guard let minutes,minutes>0 else{return "运行中"}
      return "运行中 · \(elapsed(minutes))"
    case 7:return "状态未知"
    case 8:
      let label:String
      switch live.phase {
      case .failed:label="失败"
      case .interrupted:label="已中断"
      case .unknown:label="状态未知"
      default:label=readLabel
      }
      return "\(label) · \(wait==0 ? "刚刚更新":"\(elapsed(wait))前更新")"
    default:return live.read == .unknown ? "状态未知":readLabel
    }
  }
}

// Break the text once in local coordinates. Only the final line shares
// space with the timestamp, regardless of how far the card is zoomed.
struct PreviewLayout {
  static let left:CGFloat=22,bodyWidth:CGFloat=406
  static let right=left+bodyWidth
  static let resolve=CGRect(x:right-85,y:17,width:85,height:28)
  static let agentIcon=CGRect(x:left,y:19,width:24,height:24)
  static func cliBadge(height:CGFloat)->CGRect {
    boxAt(32,32+2*clamp((height-119)/52,0,1),20,12)
  }
  static let bodySize:CGFloat=13.5
  static let titleX:CGFloat=58,projectIcon:CGFloat=19,questionX:CGFloat=44
  let projectWidth:CGFloat
  let visibleProject:String
  let projectTextWidth:CGFloat
  let folderLink:String?
  var folderHot=false
  var folderRect:CGRect? {
    guard folderLink != nil,projectWidth>0 else{return nil}
    return boxAt(projectX-8,16,projectWidth+14,30)
  }
  var projectX:CGFloat {Self.right-projectWidth}
  var titleWidth:CGFloat {projectX-Self.titleX-(projectWidth>0 ? 20:0)}
  private(set) var visibleTitle=""
  var questionWidth:CGFloat {
    if focus != nil {return Self.left+Self.bodyWidth-Self.questionX}
    return min(Self.left+Self.bodyWidth*0.6,Self.titleX+titleWidth)-Self.questionX
  }
  let question:String?
  private(set) var questionText:String?
  private var promptLine:PreviewLabel?
  private var tailLine:PreviewLabel?
  let focus:SearchFocus?
  let stamp:String
  let progress:AgentProgress?
  var activity:AgentActivity? {progress?.activity}
  let running:Bool
  let stampWidth:CGFloat
  let stampSize:CGFloat
  let lines:[String]
  private(set) var lineMatches = [[NSRange]]()
  var lastOrigin:CGFloat=Self.left
  var lastWidth:CGFloat {Self.right-lastOrigin-stampWidth-14}
  // Search owns its existing excerpt and pager. Followed replies have their
  // own scrolling viewport. Static replies can use the free left footer.
  private let footerLine:Int
  init(_ row:Row,liveMode:Bool=false,folderLink:String?=nil,focus:SearchFocus?=nil,textFooter:String?=nil){
    self.focus=focus
    self.folderLink=folderLink?.isEmpty == false ? folderLink:nil
    let projectFont=NSFont.systemFont(ofSize:12,weight:.medium)
    let projectName=firstDisplayLine(self.folderLink ?? row.folder)
    func measure(_ text:String)->CGFloat {
      ceil((text as NSString).size(withAttributes:[.font:projectFont]).width)
    }
    let measured=measure(projectName)
    projectWidth=projectName.isEmpty ? 0:min(130,Self.projectIcon+measured+2)
    // Keep the hit area stable. Align the icon and underline to the text
    // that actually fits, including the ellipsis or a late search match.
    let available=max(0,projectWidth-Self.projectIcon)
    if measured>available {
      visibleProject=SearchInk.fit(projectName,term:focus?.term ?? "",width:available,font:projectFont).text
      projectTextWidth=min(available,measure(visibleProject))
    } else {
      visibleProject=projectName
      projectTextWidth=measured
    }
    if let hit=focus?.hit {question=hit.reply.isEmpty && hit.question != nil ? "我的提问" : hit.question}
    else {question=liveMode ? row.live?.prompt:nil}
    progress=liveMode ? row.live?.progress:nil
    running=liveMode ? row.live?.phase == .running : (5...6).contains(row.s)
    footerLine=question == nil ? 4:3
    let fullLines=question != nil && (focus != nil || running) ? 2:footerLine
    stampSize=running ? 12:11.4
    let stampFont=NSFont.monospacedDigitSystemFont(ofSize:stampSize,weight:.medium)
    let currentStamp=row.stamp(liveMode:liveMode)
    stamp=textFooter ?? focus?.stamp(currentStamp) ?? currentStamp
    stampWidth=ceil((stamp as NSString).size(withAttributes:[.font:stampFont]).width)+3
    var info=row.preview(liveMode:liveMode)
    if let focus {info.1=focus.body(info.1.isEmpty ? row.liveMessage:info.1)}
    let body=info.1 as NSString
    var result=liveMode ? [String]():[info.0]
    if body.length>0 {
      let font=NSFont.systemFont(ofSize:Self.bodySize)
      let typesetter=CTTypesetterCreateWithAttributedString(NSAttributedString(string:info.1,attributes:[.font:font]))
      let lead=liveMode ? CTTypesetterCreateWithAttributedString(NSAttributedString(
        string:info.1,attributes:[.font:NSFont.systemFont(ofSize:14,weight:.medium)])):typesetter
      let matches=focus.map {SearchInk.ranges(info.1,term:$0.term)} ?? []
      var start=0
      while start<body.length && result.count<fullLines {
        var n=CTTypesetterSuggestLineBreak(result.isEmpty ? lead:typesetter,start,Self.bodyWidth-1)
        if let hit=matches.first(where:{$0.location>start && $0.location<start+n && NSMaxRange($0)>start+n}) {
          n=hit.location-start
        }
        guard n>0 else{break}
        let span=NSRange(location:start,length:n)
        let line=body.substring(with:span).trimmingCharacters(in:.whitespacesAndNewlines)
        if !line.isEmpty {
          if focus != nil {
            let visible=body.range(of:line,options:.literal,range:span)
            lineMatches.append(SearchInk.clipped(matches,to:visible))
          }
          result.append(line)
        }
        start+=n
      }
      if start<body.length {
        if focus != nil {lineMatches.append(SearchInk.clipped(matches,to:NSRange(location:start,length:body.length-start)))}
        result.append(body.substring(from:start).split(whereSeparator:\.isNewline).joined(separator:" "))
      }
    }
    lines=result
    visibleTitle=SessionTitle.fit(row.title,width:titleWidth,font:.systemFont(ofSize:19,weight:.semibold),term:focus?.term ?? "")
    questionText=displayQuestion()
    if focus==nil {
      promptLine=PreviewLabel(questionText,size:13)
      if !running,lines.count==fullLines+1 {
        tailLine=PreviewLabel(lines.last,size:Self.bodySize)
      }
    }
  }

  // When a short question fits, avoid trailing fragments from the next sentence.
  private func displayQuestion()->String? {
    if focus != nil {return question?.split(whereSeparator:\.isNewline).joined(separator:" ")}
    guard let question,let end=question.firstIndex(where:{$0=="？" || $0=="?"}) else{return question}
    let attributes:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:13)]
    let first=String(question[...end])
    if (question as NSString).size(withAttributes:attributes).width>questionWidth,
       (first as NSString).size(withAttributes:attributes).width<=questionWidth {return first}
    return question
  }

  static func lineY(_ i:Int,height:CGFloat,hasQuestion:Bool)->CGFloat {
    let first:CGFloat=hasQuestion ? 78+10*clamp((height-119)/52,0,1) : 62
    return first+CGFloat(i)*(hasQuestion ? 21:22)
  }
  static func lineOpacity(_ i:Int,y:CGFloat,height:CGFloat,hasQuestion:Bool)->CGFloat {
    let foot=height-19
    let clearance:CGFloat=hasQuestion ? 17:11
    return i==(hasQuestion ? 3:4) ? clamp((foot-142)/10,0,1):clamp((foot-y-clearance)/5,0,1)
  }
  func lineOpacity(_ i:Int,height:CGFloat)->CGFloat {
    let y=Self.lineY(i,height:height,hasQuestion:question != nil)
    return Self.lineOpacity(i,y:y,height:height,hasQuestion:question != nil)
  }
  func drawContent(_ row:Row,ink:Ink,height:CGFloat,button:Bool,answer:AnswerLayout?=nil,reading:Bool=false){
    let expanded=clamp((height-119)/52,0,1)
    let mark=Self.agentIcon
    AgentMark.cardIcon(row.a,dark:ink.dark).draw(in:mark,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    if row.live?.client == .cli {
      let badge=Self.cliBadge(height:height)
      roundBox(badge.insetBy(dx:-1,dy:-1),ink.color(0xFFFFFF,0x151F30))
      roundBox(badge,ink.title)
      textAt("CLI",badge.minX,badge.midY,badge.width,8.2,ink.color(0xFFFFFF,0x17263F),.bold,.center)
    }
    func content(_ text:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ size:CGFloat,
                 _ color:NSColor,_ weight:NSFont.Weight = .regular,_ align:NSTextAlignment = .left,
                 matches:[NSRange]?=nil,matchColor:NSColor?=nil) {
      if let focus {
        let ranges=matches ?? SearchInk.ranges(text,term:focus.term)
        if !ranges.isEmpty {
          SearchInk.draw(text,x:x,y:y,width:width,size:size,ink:ink,color:color,weight:weight,
                         align:align,term:focus.term,matches:ranges,matchColor:matchColor)
          return
        }
      }
      textAt(text,x,y,width,size,color,weight,align)
    }
    let reservation=answer?.badge.map{ceil(($0 as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium)]).width)+30} ?? 0
    let width=button ? Self.resolve.minX-Self.titleX-20:titleWidth-reservation
    let title=button || reservation>0 ? SessionTitle.fit(row.title,width:width,font:.systemFont(ofSize:19,weight:.semibold),term:focus?.term ?? ""):visibleTitle
    content(title,Self.titleX,31,width,19,ink.title,.semibold)
    if button {
      let rect=Self.resolve
      let tone=ink.attentionText(row.s)
      roundBox(rect,tone.withAlphaComponent(0.13))
      textAt("模拟处理",rect.minX,rect.midY,rect.width,12.5,tone,.semibold,.center)
    } else if projectWidth>0 {
      let hot=folderLink != nil && folderHot
      let color=hot ? ink.projectHover:ink.project
      let x=Self.right-projectTextWidth
      let center=CGPoint(x:x-Self.projectIcon+7,y:mark.midY)
      if folderLink != nil {
        Mark.project(at:center,size:14,tone:color,open:hot)
      } else {
        Mark.draw("folder",at:center,size:14,tone:color)
      }
      content(visibleProject,x,center.y,projectTextWidth,12,color,.medium,.right,matchColor:color)
      if hot {roundBox(boxAt(x,center.y+8,projectTextWidth,1),color)}
    }
    if let questionText {
      let y=54+6*expanded
      Mark.draw("message",at:CGPoint(x:Self.left+7.5,y:y),size:15,tone:ink.muted)
      if reading && focus==nil && height>171,let question {
        let available=Self.right-Self.questionX
        let w=questionWidth+(available-questionWidth)*clamp((height-171)/112,0,1)
        textAt(question,Self.questionX,y,w,13,ink.muted)
      } else if let promptLine {promptLine.draw(Self.questionX,y,questionWidth,ink.muted)}
      else {content(questionText,Self.questionX,y,questionWidth,13,ink.muted)}
    }
    // A match in a running session is a static excerpt, not live progress.
    guard !reading,answer==nil,!running || focus != nil else{return}
    for (i,line) in lines.enumerated(){
      let y=Self.lineY(i,height:height,hasQuestion:question != nil)
      let last=i==footerLine
      let alpha=Self.lineOpacity(i,y:y,height:height,hasQuestion:question != nil)
      guard alpha>0 else{continue}
      let color=i==0 ? ink.title:ink.detail
      if i==lines.count-1,let tailLine {
        tailLine.draw(last ? lastOrigin:Self.left,y,last ? lastWidth:Self.bodyWidth,color.withAlphaComponent(alpha))
        continue
      }
      content(line,last ? lastOrigin:Self.left,y,last ? lastWidth:Self.bodyWidth,
             i==0 ? 14:Self.bodySize,color.withAlphaComponent(alpha),i==0 ? .medium:.regular,
             matches:lineMatches.indices.contains(i) ? lineMatches[i]:nil)
    }
  }
}

extension Studio {
  private func drawStatusGlow(_ r:Row,height:CGFloat) {
    guard !isRecent,!NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
          !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else{return}
    let edge=CGPoint(x:450,y:min(height,171)*0.48)
    switch r.s {
    case 0...3:
      let glow=ink.cardGlow(r.s)
      if let live=r.live, live.phase.isWaiting {
        let soft=live.asyncQuestion != nil
        halo(edge,145,glow.withAlphaComponent(soft ? 0.14:0.22))
        halo(edge,96,glow.withAlphaComponent(soft ? 0.26:0.40))
        return
      }
      let steps:CGFloat=r.s==3 ? 2:1
      halo(edge,130+steps*6,glow.withAlphaComponent((ink.dark ? 0.27:0.32) + steps*0.065))
      halo(edge,height*(0.51+steps*0.04),glow.withAlphaComponent((ink.dark ? 0.43:0.56) + steps*0.12))
    case 4:
      let glow=ink.color(0x2988FF,0x4DA4FF)
      halo(edge,128,glow.withAlphaComponent(ink.dark ? 0.165:0.055))
      halo(edge,height*0.50,glow.withAlphaComponent(ink.dark ? 0.285:0.10))
    default:break
    }
  }

  func drawPreview(_ r:Row,_ pose:DeckPose,layout:PreviewLayout,button:Bool=false,answer:AnswerLayout?=nil,reading:Bool=false){
    let s=pose.scale
    let g=NSGraphicsContext.current!.cgContext
    g.saveGState();defer{g.restoreGState()}
    g.translateBy(x:pose.frame.minX,y:pose.frame.minY)
    g.scaleBy(x:s,y:s)
    let height=pose.frame.height/s
    let foot=height-19
    if !usesFan {drawStatusGlow(r,height:height)}
    let edge=PreviewLayout.right
    layout.drawContent(r,ink:ink,height:height,button:button,answer:answer,reading:reading)
    guard answer==nil else{return}
    label(layout.stamp,boxAt(edge-layout.stampWidth,foot-9,layout.stampWidth,18),
          layout.stampSize,.medium,(isRecent || r.s==7 || r.s==8) ? faint:r.urgent ? ink.attentionText(r.s):ink.color(r.blue ? 0x073E8A:0x004D39,r.blue ? 0xAEDAFF:0x93FFD4),align:.right,mono:true)
  }
}
