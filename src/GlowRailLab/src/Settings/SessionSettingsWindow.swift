import AppKit

final class SessionSettingsWindow: NSObject, NSMenuDelegate {
  private unowned let controller: DisplayController
  let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 414, height: 324),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
  let levels = NSSegmentedControl(labels: ReminderLevel.allCases.map(\.title),
                                  trackingMode: .selectOne, target: nil, action: nil)
  let ranges = NSPopUpButton(frame: .zero, pullsDown: false)
  let blocked = NSPopUpButton(frame: .zero, pullsDown: true)
  private let blockedLabel = NSTextField(labelWithString:"已屏蔽会话")
  private let detail = NSTextField(wrappingLabelWithString: "")

  init(controller: DisplayController) {
    self.controller = controller
    super.init()
    window.title = "Kajo 设置"
    window.isReleasedWhenClosed = false
    window.center()
    let title = NSTextField(labelWithString: "提醒强度")
    let recent = NSTextField(labelWithString: "最近会话显示范围")
    let note = NSTextField(wrappingLabelWithString: "按最近更新时间显示。搜索和已标记不受时间限制。")
    let done = NSButton(title: "完成", target: window, action: #selector(NSWindow.performClose(_:)))
    done.keyEquivalent = "\r"
    for label in [title, recent] { label.font = .systemFont(ofSize: 13, weight: .semibold) }
    for label in [detail, note] {
      label.font = .systemFont(ofSize: 12)
      label.textColor = .secondaryLabelColor
    }
    levels.segmentDistribution = .fillEqually
    levels.target = self
    levels.action = #selector(changeLevel)
    levels.setAccessibilityLabel(title.stringValue)
    ranges.addItems(withTitles: RecentRange.allCases.map(\.title))
    ranges.target = self
    ranges.action = #selector(changeRange)
    ranges.setAccessibilityLabel(recent.stringValue)
    let line = NSBox()
    line.boxType = .separator
    func place(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
      v.frame = NSRect(x: x, y: y, width: w, height: h)
      window.contentView?.addSubview(v)
    }
    blockedLabel.font=recent.font
    blocked.addItem(withTitle:"解除屏蔽…")
    blocked.menu?.delegate=self
    blocked.setAccessibilityLabel("选择会话以解除屏蔽")
    place(title, 24, 283, 366, 19)
    place(levels, 21, 244, 372, 30)
    place(detail, 24, 202, 366, 33)
    place(line, 24, 195, 366, 1)
    place(recent, 24, 155, 218, 20)
    place(ranges, 265, 151, 128, 26)
    place(note, 24, 109, 366, 32)
    place(blockedLabel, 24, 73, 218, 20)
    place(blocked, 265, 69, 128, 26)
    place(done, 309, 14, 87, 32)
    reload()
  }
  func present() {
    reload()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  private func reload() {
    let prefs = controller.sessions
    levels.selectedSegment = ReminderLevel.allCases.firstIndex(of: prefs.reminders)!
    ranges.selectItem(at: RecentRange.allCases.firstIndex(of: prefs.recentRange)!)
    detail.stringValue = prefs.reminders.explanation
    refreshBlocked()
  }
  func refreshBlocked() {
    let count=controller.sessions.blocked.count
    blockedLabel.stringValue="已屏蔽会话（\(count)）"
    blocked.isEnabled=count>0
  }
  func menuNeedsUpdate(_ menu:NSMenu) {
    guard menu === blocked.menu else{return}
    while menu.items.count>1 {menu.removeItem(at:1)}
    for choice in controller.blockedChoices {
      let item=menu.addItem(withTitle:String(choice.label.prefix(48)),action:#selector(unblock(_:)),keyEquivalent:"")
      item.target=self
      item.representedObject=choice.id
      item.toolTip=choice.label
    }
  }
  @objc private func unblock(_ sender:NSMenuItem) {
    guard let id=sender.representedObject as? String else{return}
    controller.updateSessions {$0.unblock(id)}
    refreshBlocked()
  }
  @objc private func changeLevel() {
    guard ReminderLevel.allCases.indices.contains(levels.selectedSegment) else { return }
    controller.updateSessions { $0.reminders = ReminderLevel.allCases[levels.selectedSegment] }
    reload()
  }
  @objc private func changeRange() {
    guard RecentRange.allCases.indices.contains(ranges.indexOfSelectedItem) else { return }
    controller.updateSessions { $0.recentRange = RecentRange.allCases[ranges.indexOfSelectedItem] }
  }
}
