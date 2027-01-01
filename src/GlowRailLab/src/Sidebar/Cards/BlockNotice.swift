import AppKit

// The last card can close its own deck. Keep undo reachable independently
// of the deck for five seconds, on the display where the action was taken.
final class BlockNotice: NSObject {
  private final class UndoButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
  private let glass=GlassPool(clipped:false)
  private let text=NSTextField(labelWithString:"已屏蔽此会话")
  private let button=UndoButton()
  let id: String
  private let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:184,height:40),
                              styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
  private var undo: (() -> Void)?
  private var timeout: DispatchWorkItem?

  init(id:String) {
    self.id=id
    super.init()
    panel.isOpaque=false
    panel.backgroundColor = .clear
    panel.hidesOnDeactivate=false
    panel.isFloatingPanel=true
    panel.hasShadow=true
    panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
    let host=panel.contentView!
    glass.frame=host.bounds
    host.addSubview(glass)
    text.frame=boxAt(18,11,98,18)
    text.font = .systemFont(ofSize:13,weight:.medium)
    host.addSubview(text)
    button.target=self;button.action=#selector(restore)
    button.frame=boxAt(119,4,52,32)
    button.isBordered=false
    button.font = .systemFont(ofSize:13,weight:.semibold)
    button.setAccessibilityLabel("撤销屏蔽")
    host.addSubview(button)
  }

  func show(beside lab:Lab,undo:@escaping ()->Void,expired:@escaping ()->Void) {
    self.undo=undo
    let bounds=lab.screen.visibleFrame,deck=lab.panel.frame
    let x=clamp(deck.midX-panel.frame.width/2,bounds.minX+8,bounds.maxX-panel.frame.width-8)
    let below=deck.minY-panel.frame.height-4
    let above=deck.maxY+4
    let y=below<bounds.minY+10 && above+panel.frame.height<=bounds.maxY-10
      ? above:max(bounds.minY+10,below)
    panel.setFrameOrigin(NSPoint(x:x.rounded(),y:y.rounded()))
    panel.level=NSWindow.Level(rawValue:lab.panel.level.rawValue+1)
    panel.appearance=lab.panel.appearance
    let ink=lab.entry.ink
    glass.begin(panel.contentView!.bounds,ink,false)
    glass.place(glass.bounds){}
    glass.end()
    text.textColor=ink.title
    button.attributedTitle=NSAttributedString(string:"撤销",attributes:[
      .foregroundColor:ink.blue,.font:NSFont.systemFont(ofSize:13,weight:.semibold)])
    panel.orderFrontRegardless()
    let work=DispatchWorkItem(block:expired)
    timeout=work
    DispatchQueue.main.asyncAfter(deadline:.now()+5,execute:work)
  }

  @objc func restore() { undo?() }
  func dismiss() {
    timeout?.cancel()
    undo=nil
    panel.orderOut(nil)
  }
}
