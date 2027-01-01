import AppKit

// Pure fixture data. No application, sockets, home directory or real requests.
func verifyCardAnswers(_ check:(Bool,String)->Void) {
    typealias JSON = [String:Any]
    let thread = UUID().uuidString.lowercased(), turn = UUID().uuidString.lowercased()
    let now=Date(), call="batch/id", title="选择预览？", options=["列表","网格"]
    let fields:JSON=["title":title,"options":options]
    let items:[Any]=[["title":""],fields]
    var parsed=CodexQuestions()
    parsed.add(id:call,items:items,at:now)
    func row(_ item:AsyncQuestion?,_ phase:AgentPhase = .running,_ client:AgentClient = .desktop) -> Row {
        AgentSession(provider:.codex,id:thread,client:client,title:"预览",cwd:"",turnID:turn,phase:phase,
                     message:"",read:.read,started:now,updated:now,asyncQuestion:item).row(now:now)
    }
    guard let q=parsed.pending(at:now),let target=CodexAnswerTarget(row(q)),
          let answer=CodexAnswer(target,.option(1)),let free=CodexAnswer(target,.text("  备注\n\"选项\"  ")) else {
        check(false,"native structured question");return
    }
    check(target.form.index==1 && target.form.options==options && answer.value=="网格" && free.value=="备注\n\"选项\"",
          "retain original index and exact answer")
    check(CodexAnswer(target,.option(-1))==nil && CodexAnswer(target,.option(2))==nil &&
          CodexAnswer(target,.text("\t\n "))==nil && CodexAnswerTarget(row(q,.running,.cli))==nil &&
          CodexAnswerTarget(row(q,.approval))==nil && CodexAnswerTarget(row(nil,.question))==nil,
          "reject stale option, empty input, CLI and blocking requests")
    check(CodexQuestionForm(callID:call,index:0,item:["title":title,"options":["A",3]] as JSON)==nil,
          "unknown option shapes cannot offer an answer")
    let soft=row(q), blocking=row(nil,.approval)
    check(SignalMix([soft]).soft && !SignalMix([soft,blocking]).soft && !SignalMix([]).soft &&
          !SignalMix([soft,row(nil,.failed)]).soft && !SignalMix([row(nil,.question)]).soft,
          "only nonblocking questions use a steady glow")
    let plan=AnswerLayout(target:target,hasPrompt:true,hasProject:false,wait:"刚刚",custom:false,status:nil)
    check(plan.compact && plan.height==171 && plan.other != nil && plan.input==nil &&
          plan.other!.maxX+12<plan.viewport.width-25,"short choices fit the original footer")
    func layout(_ name:String,_ values:[String],_ custom:Bool=false)->AnswerLayout? {
        var batch=CodexQuestions()
        batch.add(id:call,items:[["title":name,"options":values] as JSON],at:now)
        guard let t=CodexAnswerTarget(row(batch.pending(at:now))) else{return nil}
        return AnswerLayout(target:t,hasPrompt:true,hasProject:true,wait:"已等 29 分钟",custom:custom,status:nil)
    }
    let large=String(repeating:"文件版本和更新范围 🗂️ ",count:32)
    for sample in [layout(title,[]),layout(title,options,true),layout(large,options),
                   layout(title,[large,large]),layout(title,Array(repeating:"选择",count:18))] {
        guard let b=sample,let field=b.input else {check(false,"long form must offer text input");return}
        check(!b.compact && b.badge==nil && b.stamp=="可稍后答 · 已等 29 分钟" &&
              field.maxX<320 && field.minY>=b.viewport.maxY && b.height<=AnswerLayout.maxHeight &&
              b.options.allSatisfy{$0.frame.maxY<=b.documentHeight},"expanded form preserves project, stamp and input")
        let clip=boxAt(0,62,472,432)
        for count in 1...8 {
            for i in 0..<count {
                let pose=DeckPose(0,anchor:DeckPose.anchor(at:CGFloat(i),count:count))
                check(clip.contains(b.extending(pose.frame,in:clip)),"expanded card stays inside deck at either end")
            }
        }
    }
    check(layout(large,[large])?.scrolls==true && layout(title,[large])?.options.first?.lines.count ?? 0 > 1,
          "large prompts scroll and long choices wrap")

    var envelope="", writes=0, inspected=[String]()
    var flags=[String](), queued=[JSON](), identity=turn, questionItems=items, allowed=true
    var response=turn, disconnected=false, fresh=true
    func request(_ method:String,_ args:JSON) throws -> JSON {
        inspected.append(method)
        check(args["threadId"] as? String==thread,"all requests bound to one desktop thread")
        switch method {
        case "thread/read":
            check(args["includeTurns"] as? Bool==false,"metadata only")
            return ["thread":["id":thread,"canAcceptDirectInput":allowed,
                              "status":["type":"active","activeFlags":flags] as JSON] as JSON]
        case "thread/items/read":
            check(args["turnId"] as? String==turn && args["itemIds"] as? [String]==[call],"read only displayed question")
            let item:JSON=["id":call,"type":"agentMessage","delivery":"async","questions":questionItems]
            return ["data":[["turnId":identity,"item":item] as JSON]]
        case "thread/queue/list": return ["data":queued]
        case "turn/steer":
            writes+=1
            check(args["expectedTurnId"] as? String==turn &&
                  (args["clientUserMessageId"] as? String).flatMap(UUID.init(uuidString:)) != nil,
                  "bound turn and client message ID")
            envelope=(args["input"] as? [JSON])?.first?["text"] as? String ?? ""
            if disconnected {throw JumpIssue.timeout}
            return ["turnId":response]
        default: check(false,"unexpected RPC");throw JumpIssue.unverified
        }
    }
    func send(_ input:CodexAnswer) -> CodexAnswer.Status {
        input.submit(request:request,current:{fresh})
    }
    check(send(answer) == .submitted && writes==1 &&
          inspected==["thread/read","thread/items/read","thread/queue/list","turn/steer"],
          "one explicit answer steers the active turn once")
    let choice=envelope
    parsed.answer(envelope,at:now)
    check(parsed.pending(at:now)==nil && envelope.contains("网格"),"original answer envelope closes its own question")
    check(send(free) == .submitted && writes==2 && envelope.contains("备注\\n\\\"选项\\\""),"custom answer is JSON escaped")
    flags=["waitingOnApproval"]
    check(send(answer) == .changed,"new blocking request cancels send")
    flags=[];allowed=false
    check(send(answer) == .changed,"inactive input capability blocks send")
    allowed=true;identity="other"
    check(send(answer) == .changed,"fresh question must belong to the same turn")
    identity=turn;questionItems=[items[0],["title":title,"options":options.reversed().map{$0}] as JSON]
    check(send(answer) == .changed,"replacement choices invalidate the previous click")
    questionItems=items;queued=[["input":[["type":"text","text":choice]]]]
    check(send(answer) == .changed,"queued answer prevents double submission")
    queued=[];fresh=false
    check(send(answer) == .changed && writes==2,"new history evidence or account change cancels after preflight")
    fresh=true;response="other"
    check(send(answer) == .uncertain && writes==3,"unmatched acknowledgement not treated as success")
    disconnected=true
    check(send(answer) == .uncertain && writes==4,"loss after write never starts another request")
    let gate=CardAnswers()
    var count=0, finish:((CodexAnswer.Status)->Void)?
    gate.send={ _, done in count+=1;finish=done }
    gate.submit(answer);gate.submit(free)
    check(count==1 && gate.status(for:target) == .sending,"two screens share the in-flight request")
    finish?(.unavailable)
    gate.submit(free)
    finish?(.uncertain)
    gate.submit(answer)
    check(count==2 && gate.status(for:target) == .uncertain,"explicit retry only before transmission")
    var batch=CodexQuestions()
    batch.add(id:call,items:[fields,fields],at:now)
    guard let first=batch.pending(at:now)?.form else {check(false,"missing first question");return}
    batch.submitted(first,at:now)
    check(batch.pending(at:now)?.form==target.form && !batch.isOpen(first,at:now),
          "a confirmed answer advances to the next question before history catches up")
    batch.submitted(target.form,at:now)
    check(batch.pending(at:now)==nil,"only the last acknowledgement clears the reminder")
    print("PASS adaptive answers, question binding, stale input, queue and duplicate guards")
}

// Only invoked by the monitor-free AppKit fixture. Its send callback records
// synthetic clicks in memory and cannot reach a Codex service.
func verifyAnswerWindows(_ lab:Lab, deliver:([Row])->Void, check:(Bool,String)->Void) {
    guard let displays=lab.displays, lab.monitor==nil, displays.answers.send==nil,
          let panel=lab.panel as? SessionPanel else {check(false,"isolated answer fixture");return}
    let thread=UUID().uuidString,turn=UUID().uuidString,now=Date()
    let deck=lab.attention, controls=deck.answerControls
    var sent=[String](),finish:((CodexAnswer.Status)->Void)?
    displays.answers.send={answer,done in sent.append(answer.value);finish=done}
    defer {lab.show(nil);displays.answers.send=nil}
    func row(_ call:String,_ title:String="用哪种预览？",_ phase:AgentPhase = .running)->Row {
        var batch=CodexQuestions()
        batch.add(id:call,items:[["title":title,"options":["列表","网格"]] as [String:Any]],at:now)
        return AgentSession(provider:.codex,id:thread,client:.desktop,title:"预览检查",cwd:"",turnID:turn,
            phase:phase,message:"进展",read:.read,started:now,updated:now,prompt:"显示预览",
            asyncQuestion:batch.pending(at:now)).row(now:now)
    }
    func hit(_ rect:CGRect)->NSView? {
        let point=controls.convert(CGPoint(x:rect.midX,y:rect.midY),to:deck.superview)
        return deck.hitTest(point)
    }
    func button(_ frame:CGRect,_ plan:AnswerLayout)->NSButton? {
        hit(frame.offsetBy(dx:plan.viewport.minX,dy:plan.viewport.minY)) as? NSButton
    }
    let quick=row("a")
    lab.show(nil)
    displays.updateSessions{$0.reminders = .standard}
    deliver([quick])
    lab.show(.urgent,pin:true)
    guard let a=controls.plan,let more=a.other,let other=button(more,a),
          let old=button(a.options[0].frame,a) else {check(false,"compact answer buttons");return}
    check(!panel.canBecomeKey && !lab.entry.beacon.breathing && controls.frame.height==171 &&
          hit(boxAt(55,16,110,26)) === deck,"no focus or pulsing for a nonblocking prompt")
    other.performClick(nil)
    guard let field=controls.subviews.compactMap({$0 as? NSTextField}).first,
          let editor=field.currentEditor() as? NSTextView else {check(false,"answer field editor");return}
    editor.insertText("另一个选择",replacementRange:NSRange(location:0,length:0))
    deliver([quick])
    check(panel.editingAnswer && field.stringValue=="另一个选择" && sent.isEmpty,
          "hover, editing and refresh cannot send or erase an unfinished answer")
    editor.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
    check(!panel.editingAnswer && controls.plan?.compact==true && sent.isEmpty,"escape releases the keyboard")
    let long=row("b",String(repeating:"在多台设备上检查预览和设置。",count:42))
    deliver([long])
    old.performClick(nil)
    check(sent.isEmpty && controls.plan?.scrolls==true && deck.stack.frame.contains(controls.frame),
          "old button cannot answer a replacement, long form remains bounded")
    deliver([row("c")])
    guard let c=controls.plan,let choice=button(c.options[1].frame,c) else {check(false,"second choice");return}
    choice.performClick(nil);choice.performClick(nil)
    check(sent==["网格"] && controls.plan?.status == .sending,"one submission while pending")
    finish?(.submitted)
    check(controls.plan?.badge==nil && controls.plan?.stamp==nil,"acknowledgement hides waiting labels")
    deliver([row("d","确认",.approval)])
    check(controls.isHidden && !lab.entry.beacon.breathing && lab.attention.current?.s==0,"approval has a steady fan and no quick replies")
    deliver([quick])
    check(!lab.entry.beacon.breathing,"switch from approval restores a steady beacon")
    deliver([])
    check(lab.active==nil && controls.isHidden && lab.entry.cap==0 && !panel.editingAnswer,
          "external answer removes controls, light and keyboard")
    print("PASS native question controls, focus, safe replacement, submission and beacon")
}
