import AppKit

// Kept outside the scrolling document so a long task never hides the filter.
final class FolderFilters: NSView {
    override var isFlipped: Bool { true }
    private var buttons = [FolderButton]()
    private(set) var visibleAgents = [String]()
    private(set) var overflow = [String]()
    var select: ((String?) -> Void)?
    var hovered: ((NSButton) -> Bool)?

    func update(_ listing: FolderListing, ink: Ink) {
        let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        func measure(_ string: String) -> CGFloat {
            ceil((string as NSString).size(withAttributes: [.font:font]).width) + 21
        }
        let total = listing.counts.values.reduce(0,+)
        let all = "全部 \(total)"
        let maxTab: CGFloat = 144
        let names = listing.agents
        func text(_ agent: String) -> String { "\(agent) \(listing.counts[agent] ?? 0)" }
        func width(_ agent: String) -> CGFloat { min(maxTab, measure(text(agent))) }
        var room = bounds.width - measure(all)
        let crowded = names.map(width).reduce(0,+) > room
        if crowded { room -= 64 }
        var shown = [String]()
        for name in names {
            guard width(name) <= room else { break }
            shown.append(name)
            room -= width(name)
        }
        if let selected = listing.selected, !shown.contains(selected) {
            while let last = shown.last, room < width(selected) {
                room += width(last)
                shown.removeLast()
            }
            shown.append(selected)
        }
        visibleAgents = shown
        overflow = names.filter { !shown.contains($0) }
        let count = 1 + shown.count + (overflow.isEmpty ? 0 : 1)
        while buttons.count > count { buttons.removeLast().removeFromSuperview() }
        while buttons.count < count {
            let button = FolderButton("")
            buttons.append(button)
            addSubview(button)
        }
        let used = measure(all) + shown.map(width).reduce(0,+) + (overflow.isEmpty ? 0 : 64)
        let extra = min(24, floor((bounds.width - used) / CGFloat(count)))
        var x: CGFloat = 0
        for (index, button) in buttons.enumerated() {
            let more = index > shown.count
            let agent = index == 0 || more ? nil : shown[index-1]
            let label = more ? "更多" : agent.map(text) ?? all
            let size = (more ? 64 : min(maxTab, measure(label))) + extra
            let chosen = !more && agent == listing.selected
            button.frame = boxAt(x,0,size,bounds.height)
            x += size
            button.setAccessibilityLabel(label + (chosen ? "，已选中" : ""))
            button.setAccessibilityValue(chosen)
            button.toolTip = more ? "筛选其他 Agent" : label
            button.invoke = { [weak self, weak button] in
                guard let self, let button else { return }
                if more { self.showMore(button) } else { self.select?(agent) }
            }
            button.paint = { [weak self] button in
                let rect = button.bounds.insetBy(dx: 1, dy: 0)
                if chosen || self?.hovered?(button) == true {
                    roundBox(rect, chosen ? ink.folderSelection : ink.folderHover)
                }
                let tone = chosen ? ink.title : ink.detail
                textAt(label, 6, rect.midY, size - (more ? 24 : 12), 12.5, tone,
                       chosen ? .semibold : .medium, .center)
                if more { Mark.draw("chevron.down", at: CGPoint(x:size-13,y:rect.midY), size:10, tone:tone) }
            }
            button.needsDisplay = true
        }
    }

    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        for name in overflow {
            let item = menu.addItem(withTitle: name, action: #selector(selectMore(_:)), keyEquivalent: "")
            item.representedObject = name
            item.target = self
        }
        return menu
    }

    private func showMore(_ button: NSButton) {
        overflowMenu().popUp(positioning: nil, at: CGPoint(x: button.frame.minX, y: bounds.maxY + 3), in: self)
    }
    @objc private func selectMore(_ item: NSMenuItem) {
        if let name = item.representedObject as? String { select?(name) }
    }
}
