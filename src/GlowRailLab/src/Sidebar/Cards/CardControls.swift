import AppKit

// Only the front card owns controls. The native buttons take precedence over
// the card's open gesture, even when the pointer arrives via a trackpad scroll.
private final class CardButton: NSButton {
  var session: String?
  private var trackingID: String?
  var onClick: ((String) -> Void)?

  init() {
    super.init(frame: .zero)
    isHidden = true
    isBordered = false
    title = ""
    imagePosition = .imageOnly
    imageScaling = .scaleProportionallyDown
    target = self
    action = #selector(invoke)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    trackingID = session
    defer { trackingID = nil }
    super.mouseDown(with: event)
  }
  @objc private func invoke() {
    guard !isHiddenOrHasHiddenAncestor, let session, trackingID == nil || trackingID == session else { return }
    onClick?(session)
  }
  func show(_ id: String, frame box: CGRect, symbol: String, label: String, tint: NSColor, size: CGFloat = 12) {
    session = id
    let resized=frame.height != box.height
    frame = box
    if toolTip != label || resized {
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
      setAccessibilityLabel(label)
      toolTip = label
    }
    contentTintColor = tint
    isHidden = false
  }
}

// A tap between the arrows must not fall through and open the session.
private final class MatchCounter: NSTextField {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {}
}

final class MatchPager {
  private let previous = CardButton()
  private let next = CardButton()
  let counter: NSTextField = MatchCounter(labelWithString: "")
  func hide() {
    previous.isHidden = true
    next.isHidden = true
    counter.isHidden = true
  }

  func place(on host: NSView, ink: Ink, id: String, focus: SearchFocus?, x: CGFloat, y: CGFloat,
             step: @escaping (String, Int) -> Void) -> CGFloat {
    guard let focus, focus.count > 1 else { hide(); return 0 }
    if counter.superview == nil {
      host.addSubview(previous)
      host.addSubview(next)
      host.addSubview(counter)
      counter.alignment = .center
      counter.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
      previous.onClick = { step($0, -1) }
      next.onClick = { step($0, 1) }
    }
    let unit = focus.fragments ? "条" : "轮"
    let width = focus.counterWidth
    previous.show(id, frame: boxAt(x,y-12,24,24), symbol:"chevron.left",
                  label:"上一" + unit + "匹配", tint:ink.muted)
    counter.stringValue = focus.counter
    counter.toolTip = "第 \(focus.index+1) \(unit)匹配，共 \(focus.count) \(unit)"
    counter.setAccessibilityLabel(counter.toolTip)
    counter.textColor = ink.detail
    counter.frame = boxAt(x+24, y-8, width, 16)
    counter.isHidden = false
    next.show(id, frame: boxAt(x+24+width,y-12,24,24), symbol:"chevron.right",
              label:"下一" + unit + "匹配", tint:ink.muted)
    return width + 56
  }
}

// The transparent space between the glass and the card belongs to the tray.
// Crossing it must neither open the card behind it nor lose the hover.
private final class ActionTray: NSView {
  let bookmark = CardButton()
  let block = CardButton()
  private(set) var viewed: CardButton?
  private let glass = GlassPool(clipped:false)
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func hitTest(_ point:NSPoint) -> NSView? {
    guard let hit=super.hitTest(point) else {return nil}
    return hit is NSButton ? hit:self
  }
  init() {
    super.init(frame:.zero)
    wantsLayer=true
    isHidden=true
    addSubview(glass)
    addSubview(bookmark)
    addSubview(block)
  }
  required init?(coder:NSCoder) {fatalError()}

  func place(on deck:Studio,id:String,card:CGRect) {
    let ink=deck.ink
    let marked=deck.lab.sessions.bookmarks.contains(deck.current?.preferenceID ?? id)
    // The first card can sit just below a full-width search or group header.
    let top:CGFloat = deck.search != nil ? 58:deck.grouped && deck.green && !deck.pending.isEmpty ? 64:0
    let room=card.minY-top
    let gap=clamp(floor((room-32)/2),3,6)
    let height=min(32,floor(room-2*gap))
    let readAction = deck.current?.canMarkViewed == true
    if readAction, viewed == nil {
      let button = CardButton()
      button.onClick = { [weak deck] key in
        guard let deck, deck.shown, !deck.moving, let row=deck.current, row.id == key, row.canMarkViewed else {return}
        deck.lab.monitor?.markViewed(row)
      }
      viewed=button
      addSubview(button)
    } else if !readAction {
      viewed?.removeFromSuperview()
      viewed=nil
    }
    let width:CGFloat = readAction ? 108 : 72
    let box=boxAt(card.maxX-width-4,card.minY-gap-height,width,height)
    frame=boxAt(box.minX,box.minY,width,height+gap)
    let face=boxAt(0,0,width,height)
    glass.begin(face.insetBy(dx:-10,dy:-10),ink,false)
    glass.place(face) {
      for edge in stride(from:CGFloat(36),to:width,by:36) {
        roundBox(boxAt(edge-0.5,height*0.28,1,height*0.44),ink.detail.withAlphaComponent(0.23))
      }
    }
    glass.end()
    let size:CGFloat=height<25 ? 12:14
    viewed?.show(id,frame:boxAt(0,0,36,height),symbol:"checkmark.circle",
                 label:"在 Kajo 中标为已读",tint:ink.blue,size:size)
    bookmark.show(id,frame:boxAt(width-72,0,36,height),symbol:marked ? "bookmark.fill":"bookmark",
                  label:marked ? "取消标记":"标记",tint:marked ? ink.blue:ink.title,size:size)
    block.show(id,frame:boxAt(width-36,0,36,height),symbol:"eye.slash",
               label:"屏蔽此会话",tint:ink.title,size:size)
    guard isHidden else {return}
    deck.window?.allowsToolTipsWhenApplicationIsInactive=true
    isHidden=false
    if !deck.reduced {
      let fade=CABasicAnimation(keyPath:"opacity")
      fade.fromValue=0;fade.toValue=1;fade.duration=0.13
      layer?.add(fade,forKey:"reveal")
    }
  }
}

final class CardControls {
  private let actions=ActionTray()
  private let pager=MatchPager()
  var counter:NSTextField {pager.counter}
  var tray:NSView {actions}
  private var target:String?
  private var frame=CGRect.zero
  private var reveal:DispatchWorkItem?
  private var hide:DispatchWorkItem?

  func contains(_ p:CGPoint) -> Bool { !actions.isHidden && actions.frame.contains(p) }

  func hideActions() {
    reveal?.cancel();reveal=nil
    hide?.cancel();hide=nil
    guard !actions.isHidden else {return}
    actions.isHidden=true
    actions.layer?.removeAnimation(forKey:"reveal")
  }

  func reset() {
    hideActions()
    target=nil
    pager.hide()
  }

  // Only a pointer event starts this timer. Polls, swipes and a stationary
  // cursor over a scrolling list cannot reveal actions for a different row.
  func track(_ p:CGPoint?, in deck:Studio) {
    guard let p,let id=target,deck.shown,!deck.moving,deck.swipeID==nil,deck.startPoint==nil,
          deck.current?.id==id else {hideActions();return}
    if contains(p) || frame.contains(p) {
      hide?.cancel();hide=nil
      guard actions.isHidden,reveal==nil else {return}
      let work=DispatchWorkItem { [weak self,weak deck] in
        guard let self,let deck else {return}
        self.reveal=nil
        guard self.target==id,deck.shown,deck.current?.id==id,!deck.moving,deck.swipeID==nil,
              deck.startPoint==nil,let p=deck.pointer,self.frame.contains(p) else{return}
        self.actions.place(on:deck,id:id,card:self.frame)
      }
      reveal=work
      DispatchQueue.main.asyncAfter(deadline:.now()+0.48,execute:work)
    } else {
      reveal?.cancel();reveal=nil
      guard !actions.isHidden,hide==nil else{return}
      let work=DispatchWorkItem { [weak self] in self?.hideActions() }
      hide=work
      DispatchQueue.main.asyncAfter(deadline:.now()+0.13,execute:work)
    }
  }

  func place(on deck:Studio,row:Row,frame box:CGRect,layout:PreviewLayout) -> CGFloat {
    if actions.superview == nil {
      deck.addSubview(actions)
      actions.bookmark.onClick={ [weak deck] id in
        guard let deck,deck.shown,let row=deck.current,row.id==id,!deck.moving else{return}
        deck.lab.displays?.updateSessions {$0.toggleBookmark(row.preferenceID)}
      }
      actions.block.onClick={ [weak deck] id in
        guard let deck,deck.shown,deck.current?.id==id,!deck.moving else{return}
        deck.lab.displays?.block(id,from:deck.lab)
      }
    }
    if target != row.id {hideActions();target=row.id}
    frame=box
    if !actions.isHidden {actions.place(on:deck,id:row.id,card:box)}
    return pager.place(on:deck,ink:deck.ink,id:row.id,focus:layout.focus,
                       x:box.minX+PreviewLayout.left-5,y:box.maxY-19) {
      [weak deck] id,delta in deck?.search?.step(id,by:delta)
    }
  }
}
