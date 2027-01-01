import AppKit

// The icon and badge overlap but their bounding box also contains empty
// corners. Register the two drawn rectangles separately, in view coordinates.
struct CodexJumpIcon: Equatable {
    let id: String
    let nativeID: String
    let client: AgentClient
    let rects: [CGRect]

    init?(_ row: Row, pose: DeckPose, clip: CGRect) {
        guard row.projectAction == nil, let live = row.live, live.provider == .codex else { return nil }
        id = row.id
        nativeID = live.nativeID
        client = live.client
        let s = pose.scale, box = pose.frame
        var marks = [PreviewLayout.agentIcon]
        if live.client == .cli {
            marks.append(PreviewLayout.cliBadge(height: box.height / s).insetBy(dx: -1, dy: -1))
        }
        rects = marks.map {
            CGRect(x: box.minX + $0.minX*s, y: box.minY + $0.minY*s,
                   width: $0.width*s, height: $0.height*s).intersection(clip)
        }.filter { !$0.isEmpty }
        if rects.isEmpty { return nil }
    }

    func contains(_ point: CGPoint) -> Bool { rects.contains { $0.contains(point) } }

    func hint(target: CodexTerminal?, checked: Bool, folder: Bool = false) -> String {
        let action = folder ? "选择「打开会话」" : "点击"
        if client == .desktop { return folder ? "选择「打开会话」，在 Codex 桌面端打开" : "点击卡片，在 Codex 桌面端打开" }
        guard let target else {
            return checked ? "原终端未确认，" + action + "重试" : action + "尝试返回原终端"
        }
        return action + "返回" + (target.host == .terminal ? "" : " ") + target.host.label
    }
}

// AppKit owns the tooltip window. The card keeps its original click handling,
// and neither a lookup nor its result needs to relayout the reply.
final class CodexJumpTips: NSObject, NSViewToolTipOwner {
    private var icons = [CodexJumpIcon]()
    private var tags = [NSView.ToolTipTag]()
    private weak var jump: CodexJump?
    private var hovered: CodexJumpIcon?
    private var request: UUID?
    private var checked = false
    private var target: CodexTerminal?

    func install(_ next: [CodexJumpIcon], in view: NSView, jump: CodexJump? = nil, pointer: CGPoint? = nil) {
        self.jump = jump
        guard icons != next else { return }
        for tag in tags { view.removeToolTip(tag) }
        // The live panel deliberately stays nonactivating during browsing.
        view.window?.allowsToolTipsWhenApplicationIsInactive = !next.isEmpty
        icons = next
        tags = next.flatMap(\.rects).map { view.addToolTip($0, owner: self, userData: nil) }
        track(pointer)
    }

    func track(_ point: CGPoint?) {
        let icon = point.flatMap { p in icons.last { $0.contains(p) } }
        guard icon != hovered else { return }
        request = nil
        hovered = icon
        checked = false
        target = nil
        guard let icon, icon.client == .cli, let jump else { return }
        let token = UUID()
        request = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak jump] in
            guard self?.request == token else { return }
            jump?.preview(icon.nativeID) { [weak self] terminal in
                guard let self, self.request == token else { return }
                self.checked = true
                self.target = terminal
            }
        }
    }

    func destination(for row: Row) -> JumpDestination {
        guard hovered?.id == row.id, let target else { return .original }
        return .terminal(target)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        guard let icon = icons.last(where: { $0.contains(point) }) else { return "" }
        return icon.hint(target: hovered == icon ? target : nil, checked: hovered == icon && checked,
                         folder: view is FolderPage)
    }
}

private final class JumpMenuAction: NSObject {
    let perform: () -> Void
    init(_ perform: @escaping () -> Void) { self.perform = perform }
    @objc func invoke(_ sender: NSMenuItem) {
        DispatchQueue.main.async(execute: perform)
    }
}

extension Lab {
    func showJumpIssue(_ issue: JumpIssue, row: Row, via destination: JumpDestination) {
        guard let detail = row.live, detail.provider == .codex else { NSSound.beep(); return }
        guard active != nil, panel.isVisible else { return }
        let menu = jumpIssueMenu(issue, row: row, via: destination)
        let card = deck.zones.last { $0.1 == .row(row.id) }?.0
        let point = card.map { CGPoint(x: $0.minX + 22, y: $0.midY) } ?? CGPoint(x: 24, y: 100)
        menu.popUp(positioning: nil, at: point, in: deck)
    }

    func jumpIssueMenu(_ issue: JumpIssue, row: Row, via destination: JumpDestination) -> NSMenu {
        let menu = NSMenu()
        let reason = menu.addItem(withTitle: issue.message, action: nil, keyEquivalent: "")
        reason.isEnabled = false
        menu.addItem(.separator())
        func option(_ title: String, _ perform: @escaping () -> Void) {
            let action = JumpMenuAction(perform)
            let item = menu.addItem(withTitle: title, action: #selector(JumpMenuAction.invoke(_:)), keyEquivalent: "")
            item.representedObject = action
            item.target = action
        }
        if issue == .permission {
            option("打开自动化设置…") {
                if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                    NSWorkspace.shared.open(settings)
                }
            }
        }
        if issue == .stale || issue == .invalidID {
            option("刷新会话列表") { [weak self] in self?.monitor?.refresh() }
            return menu
        }
        if let detail = row.live, detail.client == .cli, UUID(uuidString: detail.nativeID) != nil {
            option("重试返回原终端") { [weak self] in self?.openLive(row) }
            if destination != .desktop {
                option("在 Codex 桌面端打开") { [weak self] in self?.openLive(row, via: .desktop) }
            }
            option("复制终端恢复命令") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("codex resume \(detail.nativeID)", forType: .string)
            }
        } else {
            option("重试在 Codex 桌面端打开") { [weak self] in self?.openLive(row) }
        }
        return menu
    }
}
