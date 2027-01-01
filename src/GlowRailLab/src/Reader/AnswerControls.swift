import AppKit

// Answer controls live above the focused glass pane. The title, project
// link and unoccupied body keep the normal card hit targets.
private final class AnswerButton: NSButton {
    var paint: ((AnswerButton) -> Void)?
    var invoke: (() -> Void)?
    var wheel: ((NSEvent) -> Void)?
    private var tracking: NSTrackingArea?
    private(set) var hot = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    init(_ label:String) {
        super.init(frame:.zero)
        title=""
        isBordered=false
        setButtonType(.momentaryChange)
        setAccessibilityLabel(label)
        target=self
        action = #selector(performAnswer)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area=NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self)
        addTrackingArea(area)
        tracking=area
    }
    override func mouseEntered(with event:NSEvent) { hot=true;needsDisplay=true }
    override func mouseExited(with event:NSEvent) { hot=false;needsDisplay=true }
    override func mouseDown(with event:NSEvent) {
        guard event.clickCount == 1 else { return }
        super.mouseDown(with:event)
    }
    override func scrollWheel(with event:NSEvent) { wheel?(event) }
    @objc private func performAnswer() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, isEnabled else { return }
        invoke?()
    }
    override func draw(_ dirtyRect:NSRect) { paint?(self) }
}

private final class AnswerField: NSTextField {
    var focus: (() -> Void)?
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) {
        guard isEnabled else { return }
        focus?()
        super.mouseDown(with:event)
    }
}

private final class AnswerDocument: NSView {
    override var isFlipped: Bool { true }
    var lines = [String]()
    var ink = Ink(dark:true)
    override func draw(_ dirtyRect:NSRect) {
        for (i,line) in lines.enumerated() {
            let y = 10 + 21*CGFloat(i)
            if y > dirtyRect.maxY + 12 { break }
            if y >= dirtyRect.minY - 12 {
                textAt(line,2,y,PreviewLayout.bodyWidth,i==0 ? 14:13.5,
                       i==0 ? ink.title:ink.detail,i==0 ? .medium:.regular)
            }
        }
    }
}

final class AnswerControls: NSView, NSTextFieldDelegate {
    private struct Configuration: Equatable {
        let target: CodexAnswerTarget
        let prompt, linked, custom, dark: Bool
        let wait: String
        let status: CodexAnswer.Status?
    }
    private var configuration: Configuration?
    private weak var deck: Studio?
    private let scroll = NSScrollView()
    private let document = AnswerDocument()
    private let field = AnswerField()
    private let send = AnswerButton("发送回答")
    private var choices = [AnswerButton]()
    private var custom = false
    private(set) var editing = false
    private(set) var plan: AnswerLayout?
    private var ink: Ink { document.ink }
    override var isFlipped: Bool { true }

    init() {
        super.init(frame:.zero)
        isHidden=true
        scroll.borderType = .noBorder
        scroll.drawsBackground=false
        scroll.autohidesScrollers=true
        scroll.scrollerStyle = .overlay
        scroll.documentView=document
        addSubview(scroll)
        field.isBordered=false
        field.drawsBackground=false
        field.usesSingleLineMode=true
        field.focusRingType = .none
        field.font = .systemFont(ofSize:13)
        field.setAccessibilityLabel("输入其他回答")
        field.delegate=self
        field.focus={ [weak self] in self?.focusInput() }
        addSubview(field)
        send.invoke={ [weak self] in self?.sendText() }
        send.paint={ [weak self] b in
            guard let self else{return}
            let color=b.isEnabled ? self.ink.attentionText(2):self.ink.muted
            circle(b.bounds.midX,b.bounds.midY,11.5,color.withAlphaComponent(b.isEnabled ? (b.isHighlighted ? 0.52:0.94):0.2))
            Mark.draw("arrow.up",at:CGPoint(x:b.bounds.midX,y:b.bounds.midY),size:12,
                      tone:b.isEnabled ? self.ink.glassBase:self.ink.detail)
        }
        addSubview(send)
    }
    required init?(coder:NSCoder) { fatalError() }

    func layout(for deck:Studio) -> AnswerLayout? {
        guard deck.shown, deck.lab.isLive, deck.lane == .urgent || deck.lane == .marked,
              !deck.moving, deck.state.x == CGFloat(deck.index), deck.swipeID == nil, deck.lab.folderPage == nil,
              let row=deck.current, let target=CodexAnswerTarget(row),
              let answers=deck.lab.displays?.answers, answers.send != nil else {
            reset()
            return nil
        }
        if target != plan?.target { reset() }
        let config=Configuration(target:target,prompt:row.live?.prompt != nil,
            linked:deck.lab.folders.projectForID[row.id] != nil || !row.folder.isEmpty,
            custom:custom,dark:deck.ink.dark,wait:row.waitLabel,status:answers.status(for:target))
        // Pointer tracking can compose this deck many times per second.
        // Keep the text layout and any active input method intact.
        if config == configuration,let plan { return plan }
        configuration=config
        return AnswerLayout(target:target,hasPrompt:config.prompt,hasProject:config.linked,
                            wait:config.wait,custom:custom,status:config.status)
    }

    func place(_ next:AnswerLayout, in deck:Studio, frame rect:CGRect) {
        if superview == nil { deck.addSubview(self) }
        self.deck=deck
        let rebuild=plan?.target != next.target || plan?.compact != next.compact
        plan=next
        isHidden=false
        frame=rect
        document.ink=deck.ink
        document.lines=next.question
        document.needsDisplay=true
        document.setAccessibilityElement(true)
        document.setAccessibilityRole(.group)
        document.setAccessibilityLabel(next.target.form.title)
        scroll.frame=next.viewport
        scroll.hasVerticalScroller=next.scrolls
        document.frame=boxAt(0,0,next.viewport.width,max(next.viewport.height,next.documentHeight))
        if rebuild {
            scroll.contentView.scroll(to:.zero)
            choices.forEach { $0.removeFromSuperview() }
            choices.removeAll()
            for i in next.options.indices {
                let button=makeButton(next.target.form.options[i])
                button.invoke={ [weak self] in self?.submit(.option(i)) }
                button.paint={ [weak self] b in self?.paint(b,at:i) }
            }
            if next.other != nil {
                let button=makeButton("其他回答")
                button.invoke={ [weak self] in self?.enterCustom() }
                button.paint={ [weak self] b in self?.paint(b,at:nil) }
            }
        }
        let enabled=next.status?.locked != true
        if !enabled { finishEditing() }
        for (index,button) in choices.enumerated() {
            button.frame=next.options.indices.contains(index) ? next.options[index].frame : next.other ?? .zero
            button.isEnabled=enabled
            button.needsDisplay=true
        }
        field.isHidden=next.input==nil
        send.isHidden=field.isHidden
        if let box=next.input {
            field.frame=boxAt(box.minX+38,box.midY-10,box.width-77,20)
            field.textColor=ink.title
            field.isEnabled=enabled
            field.placeholderAttributedString=NSAttributedString(string:next.options.isEmpty ? "输入回答…":"输入其他回答…",
                attributes:[.foregroundColor:ink.muted,.font:NSFont.systemFont(ofSize:13)])
            send.frame=boxAt(box.maxX-35,box.minY,35,35)
            updateSend()
        }
        needsDisplay=true
    }

    private func makeButton(_ label:String) -> AnswerButton {
        let b=AnswerButton(label)
        b.wheel={ [weak self] event in self?.deck?.scrollWheel(with:event) }
        choices.append(b)
        document.addSubview(b)
        return b
    }

    func reset() {
        guard plan != nil else{return}
        finishEditing()
        field.stringValue=""
        plan=nil
        configuration=nil
        custom=false
        isHidden=true
        deck=nil
        choices.forEach { $0.removeFromSuperview() }
        choices.removeAll()
        document.lines=[]
        document.setAccessibilityLabel(nil)
    }

    override func hitTest(_ point:NSPoint) -> NSView? {
        guard let hit=super.hitTest(point),let plan else{return nil}
        if hit is NSButton || hit is NSScroller || hit === field || hit is NSTextView {return hit}
        if plan.input?.contains(convert(point,from:superview)) == true {return self}
        return nil
    }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) { focusInput() }

    func scrollBody(_ event:NSEvent) -> Bool {
        guard let plan, plan.scrolls, event.window===window,
              plan.viewport.contains(convert(event.locationInWindow,from:nil)),
              abs(event.scrollingDeltaY)>abs(event.scrollingDeltaX) else{return false}
        let clip=scroll.contentView
        let delta=event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? 1:24)
        let y=clamp(clip.bounds.minY-delta,0,plan.documentHeight-plan.viewport.height)
        guard abs(y-clip.bounds.minY)>0.01 else{return false}
        clip.scroll(to:CGPoint(x:0,y:y))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    private func enterCustom() {
        guard let deck, deck.shown, plan?.compact == true else{return}
        custom=true
        deck.update()
        focusInput()
    }

    private func focusInput() {
        guard let deck, deck.shown, let panel=window as? SessionPanel,
              !field.isHidden,field.isEnabled,plan?.status?.locked != true else{return}
        deck.lab.hoverWork?.cancel()
        editing=true
        panel.editingAnswer=true
        panel.makeKey()
        if field.currentEditor()==nil { panel.makeFirstResponder(field) }
        needsDisplay=true
    }

    func finishEditing() {
        guard editing else{return}
        editing=false
        if let panel=window as? SessionPanel, panel.editingAnswer {
            panel.makeFirstResponder(nil)
            if panel.isKeyWindow {panel.resignKey()}
            panel.editingAnswer=false
        }
        needsDisplay=true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if editing {finishEditing()}
    }

    private func updateSend() {
        send.isEnabled=field.isEnabled && !field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        send.needsDisplay=true
    }
    func controlTextDidChange(_ obj: Notification) { updateSend() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy cmd: Selector) -> Bool {
        guard !textView.hasMarkedText() else{return false}
        if cmd == #selector(NSResponder.cancelOperation(_:)) {
            finishEditing()
            custom=false
            field.stringValue=""
            deck?.update()
            return true
        }
        if cmd == #selector(NSResponder.insertNewline(_:)) {
            if let event=NSApp.currentEvent,event.type == .keyDown,event.isARepeat { return true }
            sendText()
            return true
        }
        return false
    }

    private func sendText() {
        guard !field.isHidden,field.isEnabled,(field.currentEditor() as? NSTextView)?.hasMarkedText() != true else{return}
        submit(.text(field.stringValue))
    }

    private func submit(_ input:CodexAnswer.Input) {
        guard let deck,let plan,plan.status?.locked != true,
              let answer=CodexAnswer(plan.target,input) else{return}
        deck.lab.displays?.submit(answer,from:deck)
    }

    private func paint(_ button:AnswerButton,at index:Int?) {
        guard let plan else{return}
        let rect=button.bounds
        let selected=button.isHighlighted || button.hot
        let fill=ink.color(0x304765,0xFFFFFF,button.isHighlighted ? 0.24 : selected ? 0.17 : ink.dark ? 0.10:0.075)
        let edge=ink.color(0x294269,0xFFFFFF,selected ? 0.35:0.17)
        let radius:CGFloat=plan.compact ? 16:12
        paintGroup(button.isEnabled ? 1:0.55) {
            fill.setFill();KajoCorners.path(rect,radius:radius).fill()
            let p=KajoCorners.path(rect,radius:radius,inset:0.4)
            p.lineWidth=0.8;edge.setStroke();p.stroke()
            if let i=index, plan.options.indices.contains(i) {
                let lines=plan.options[i].lines
                if plan.compact {
                    textAt(lines[0],0,rect.midY,rect.width,12.6,ink.title,.medium,.center)
                } else {
                    let marker=boxAt(12,rect.midY-10,20,20)
                    ink.color(0xFFFFFF,0x121829,0.27).setFill()
                    KajoCorners.path(marker,radius:6).fill()
                    textAt(String(i+1),marker.minX,rect.midY,20,11.7,ink.detail,.medium,.center)
                    for (n,line) in lines.enumerated() {
                        textAt(line,44,rect.midY+19*(CGFloat(n)-CGFloat(lines.count-1)/2),314,13.5,ink.title,.medium)
                    }
                    Mark.draw("arrow.right",at:CGPoint(x:rect.maxX-23,y:rect.midY),size:13,tone:ink.detail)
                }
            } else {
                Mark.draw("pencil",at:CGPoint(x:19,y:rect.midY),size:13,tone:ink.title)
                textAt("其他",23,rect.midY,43,12.6,ink.title,.medium,.center)
            }
        }
    }

    override func draw(_ dirtyRect:NSRect) {
        guard let plan else{return}
        if let box=plan.input {
            roundBox(box,ink.color(0xFFFFFF,0x101623,ink.dark ? 0.32:0.54))
            let stroke=KajoCorners.path(box,inset:0.6)
            stroke.lineWidth=editing ? 1.2:0.8
            (editing ? ink.attentionText(2):ink.detail.withAlphaComponent(0.22)).setStroke()
            stroke.stroke()
            Mark.draw("pencil",at:CGPoint(x:box.minX+21,y:box.midY),size:14,tone:ink.muted)
        }
        func badge(_ text:String,y:CGFloat,point:Bool) {
            let width=ceil((text as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium)]).width)+2
            let x=PreviewLayout.right-width
            let tint=ink.attentionText(2)
            if point {circle(x-9,y,2.65,tint)}
            textAt(text,x,y,width,12,tint,.medium,.right)
        }
        if let text=plan.badge {badge(text,y:31,point:true)}
        if let text=plan.stamp {badge(text,y:plan.footerY,point:plan.badge==nil)}
        if let status=plan.status {
            textAt(status.message,22,bounds.height-18,406,12,
                   status == .submitted || status == .sending ? ink.detail:ink.attentionText(2),.medium)
        }
    }
}
