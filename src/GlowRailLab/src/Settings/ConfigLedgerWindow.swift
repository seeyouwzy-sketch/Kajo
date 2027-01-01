import AppKit

private final class ConnectionList: NSView {
    override var isFlipped: Bool { true }
}

private final class ConnectionRow: NSView {
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    let note = NSTextField(labelWithString: "")
    let state = NSTextField(labelWithString: "")
    let dot = NSView()
    let more = NSButton()
    let rule = NSBox()
    let link: AgentConnection

    init(_ link: AgentConnection, last: Bool) {
        self.link = link
        super.init(frame: .zero)
        name.stringValue = link.title
        name.font = .systemFont(ofSize: 14, weight: .medium)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.maximumNumberOfLines = 1
        state.font = .systemFont(ofSize: 12, weight: .medium)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        more.isBordered = false
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多操作")
        more.contentTintColor = .secondaryLabelColor
        more.setAccessibilityLabel(link.title + " 的更多操作")
        more.toolTip = "单独接入、回退或查看详情"
        rule.boxType = .separator
        rule.isHidden = last
        if let app = link.app {
            icon.image = NSWorkspace.shared.icon(forFile: app.path)
        } else {
            icon.image = AgentMark.icon(
                link.provider.iconIndex, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        }
        icon.imageScaling = .scaleProportionallyUpOrDown
        for view in [icon, name, note, dot, state, more, rule] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ title: String, _ caption: String, _ color: NSColor) {
        state.stringValue = title
        state.textColor = color
        dot.layer?.backgroundColor = color.cgColor
        note.stringValue = caption
        note.isHidden = caption.isEmpty
        note.toolTip = caption
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        icon.frame = CGRect(x: 14, y: (h - 34) / 2, width: 34, height: 34)
        more.frame = CGRect(x: w - 42, y: (h - 28) / 2, width: 32, height: 28)
        let sw = ceil(state.intrinsicContentSize.width) + 3
        let x = w - 52 - sw
        state.frame = CGRect(x: x, y: (h - 17) / 2, width: sw, height: 17)
        dot.frame = CGRect(x: x - 13, y: (h - 7) / 2, width: 7, height: 7)
        name.frame = CGRect(x: 60, y: note.isHidden ? (h - 19) / 2 : h / 2 + 1, width: max(40, x - 86), height: 19)
        note.frame = CGRect(x: 60, y: h / 2 - 18, width: max(40, x - 86), height: 17)
        rule.frame = CGRect(x: 60, y: 0, width: max(0, w - 74), height: 1)
    }
}

final class ConfigLedgerWindow: NSObject, NSWindowDelegate {
    private let manager: ConfigPatchManager
    private let acp: ACPMenu?
    private let kimiStatus: () -> KimiConnection
    private let onChanged: () -> Void
    private let scan: () -> [AgentConnection]
    private var window: NSWindow?
    private var timer: Timer?
    private var links = [AgentConnection]()
    private var states = [ManagedConfigKind: ManagedConfigStatus]()
    private var errors = [ManagedConfigKind: String]()
    private var working = false
    private let connect = NSButton(title: "一键接入", target: nil, action: nil)
    private let undo = NSButton(title: "全部回退", target: nil, action: nil)
    private let rescan = NSButton(title: "重新检测", target: nil, action: nil)
    private let heading = NSTextField(labelWithString: "Agent 接入")
    private let summary = NSTextField(labelWithString: "")
    private let notice = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let doc = ConnectionList()
    private let stack = NSStackView()
    private let empty = NSTextField(labelWithString: "还没有检测到支持的客户端")
    private let queue = DispatchQueue(label: "Kajo.AgentConnections", qos: .userInitiated)

    init(
        manager: ConfigPatchManager, acp: ACPMenu? = nil, discovery: AgentDiscovery? = nil,
        kimiStatus: @escaping () -> KimiConnection = { KimiConnection() },
        onChanged: @escaping () -> Void
    ) {
        self.manager = manager
        self.acp = acp
        self.kimiStatus = kimiStatus
        self.onChanged = onChanged
        let discovery = discovery ?? AgentDiscovery(home: manager.home)
        scan = { discovery.scan(ledger: manager.loadLedger()) }
        super.init()
    }

    func present() {
        if window == nil {
            let size = NSSize(width: 556, height: min(670, 197 + max(3, scan().count) * 51))
            let win = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win.title = "Kajo · Agent 接入"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 480, height: 420)
            win.delegate = self
            win.contentView = build(size)
            win.center()
            window = win
        }
        if !working { reload() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshStatus() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    func makeLayoutRootForCheck(size: NSSize = .init(width: 556, height: 650)) -> (root: NSView, stack: NSStackView) {
        let root = build(size)
        reload()
        root.layoutSubtreeIfNeeded()
        return (root, stack)
    }

    private func build(_ size: NSSize) -> NSView {
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        heading.font = .systemFont(ofSize: 23, weight: .semibold)
        summary.font = .systemFont(ofSize: 13)
        summary.textColor = .secondaryLabelColor
        notice.font = .systemFont(ofSize: 12)
        notice.lineBreakMode = .byTruncatingTail
        notice.maximumNumberOfLines = 1
        connect.target = self
        connect.action = #selector(applyAll)
        connect.controlSize = .large
        connect.bezelStyle = .rounded
        connect.bezelColor = .controlAccentColor
        connect.contentTintColor = .white
        connect.wantsLayer = true
        connect.isBordered = false
        connect.layer?.cornerRadius = 17
        connect.layer?.backgroundColor = NSColor.systemBlue.cgColor
        connect.setAccessibilityLabel("一键接入全部已检测到的客户端")
        connect.font = .systemFont(ofSize: 14, weight: .semibold)
        undo.target = self
        undo.action = #selector(revertAll)
        rescan.target = self
        rescan.action = #selector(refresh)
        rescan.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        rescan.imagePosition = .imageLeading
        for b in [undo, rescan] {
            b.bezelStyle = .rounded
            b.controlSize = .regular
        }
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 14
        scroll.layer?.masksToBounds = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        scroll.documentView = doc
        doc.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        empty.textColor = .secondaryLabelColor
        for view in [heading, summary, connect, scroll, empty, notice, undo, rescan] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 37),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            summary.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 4),
            summary.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            summary.trailingAnchor.constraint(lessThanOrEqualTo: connect.leadingAnchor, constant: -8),
            connect.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -21),
            connect.centerYAnchor.constraint(equalTo: heading.bottomAnchor, constant: -2),
            connect.widthAnchor.constraint(greaterThanOrEqualToConstant: 113),
            connect.heightAnchor.constraint(equalToConstant: 34),
            scroll.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 18),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: doc.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            notice.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            notice.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            notice.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -24),
            rescan.topAnchor.constraint(equalTo: notice.bottomAnchor, constant: 11),
            rescan.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            rescan.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -17),
            undo.centerYAnchor.constraint(equalTo: rescan.centerYAnchor),
            undo.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
        ])
        return root
    }

    @objc private func refresh() {
        guard !working else { return }
        errors.removeAll()
        reload()
    }

    private func reload(_ message: String? = nil) {
        let position = scroll.contentView.bounds.origin
        links = scan()
        states.removeAll()
        for row in stack.arrangedSubviews {
            stack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let corrupt = manager.isLedgerCorrupted
        for (i, link) in links.enumerated() {
            for kind in link.kinds { states[kind] = manager.status(for: kind) }
            let view = ConnectionRow(link, last: i == links.count - 1)
            view.more.target = self
            view.more.action = #selector(actions(_:))
            view.more.tag = i
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            view.heightAnchor.constraint(equalToConstant: 51).isActive = true
        }
        empty.isHidden = !links.isEmpty
        connect.isEnabled = !corrupt && links.contains { !$0.detected.isEmpty }
        undo.isEnabled = !corrupt && states.values.contains { $0.isActive }
        connect.alphaValue = connect.isEnabled ? 1 : 0.45
        connect.title = "一键接入"
        rescan.isEnabled = true
        notice.textColor = corrupt || !errors.isEmpty ? .systemOrange : .secondaryLabelColor
        notice.stringValue = corrupt ? "接入记录损坏，已暂停修改。" : (message ?? "自动配置已检测到的客户端和插件，原设置可恢复。")
        notice.toolTip = notice.stringValue
        refreshStatus()
        scroll.superview?.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: position)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func refreshStatus() {
        guard !working else { return }
        var configured = 0
        var found = 0
        for case let view as ConnectionRow in stack.arrangedSubviews {
            let link = view.link
            let active = link.kinds.compactMap { states[$0]?.entry }
            let update = link.detected.contains(.miniMaxDesktop) &&
                states[.miniMaxDesktop]?.entry?.pluginFiles?["hooks/register.tsx"].map { $0 != KajoPluginExport.desktopModuleHash } == true
            let ready = link.detected.allSatisfy {
                if case .applied? = states[$0] { return true }
                return false
            }
            if !link.detected.isEmpty {
                found += 1
                if ready { configured += 1 }
            }
            if link.kinds.contains(where: { errors[$0] != nil }) {
                view.show("需处理", "打开右侧菜单查看原因或重试", .systemOrange)
            } else if link.detected.isEmpty {
                view.show("已保留", "未检测到客户端，可单独回退", .secondaryLabelColor)
            } else if !ready {
                let changed = link.detected.contains { states[$0]?.isActive == true }
                view.show(changed ? "待检查" : "待接入", changed ? "重新接入将保留其他修改" : "", .secondaryLabelColor)
            } else if update {
                view.show("可更新", "点一键接入，启用桌面提问同步", .systemBlue)
            } else {
                let seen = link.detected.compactMap { kind -> Date? in
                    guard let since = states[kind]?.entry?.appliedAt, let date = ProviderHook.lastSeen(kind.hookName),
                        date >= since
                    else { return nil }
                    return date
                }.max()
                var line = link.detected.contains(.miniMaxDesktop) ? "已安装本地插件" : ""
                if let seen {
                    line =
                        "最近活动 "
                        + DateFormatter.localizedString(
                            from: seen, dateStyle: Calendar.current.isDateInToday(seen) ? .none : .short,
                            timeStyle: .medium)
                }
                if let extra = acp?.results[link.provider] { line = line.isEmpty ? extra : line + " · " + extra }
                var connected = seen != nil
                if link.provider == .kimi {
                    let status = kimiStatus()
                    if status.connected { connected = true }
                    line = [status.caption, line].filter { !$0.isEmpty }.joined(separator: " · ")
                }
                view.show(connected ? "已连接" : "已配置", line, connected ? .systemGreen : .systemBlue)
            }
            view.more.isEnabled = !active.isEmpty || !link.detected.isEmpty
        }
        summary.stringValue = "检测到 \(found) 个客户端，\(configured) 个已配置"
    }

    @objc private func applyAll() {
        guard !working else { return }
        let latest = scan()
        execute(latest, remove: false)
    }

    @objc private func revertAll() {
        guard !working else { return }
        let alert = NSAlert()
        alert.messageText = "回退全部接入？"
        alert.informativeText = "将移除 Kajo 添加的规则和插件，保留其他设置。"
        alert.addButton(withTitle: "全部回退")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { execute(scan(), remove: true) }
    }

    private func execute(_ selected: [AgentConnection], remove: Bool) {
        guard !working else { return }
        let kinds = selected.flatMap { row in row.kinds.filter { remove || row.detected.contains($0) } }
        guard !kinds.isEmpty else {
            reload()
            return
        }
        working = true
        for button in [connect, undo, rescan] { button.isEnabled = false }
        for case let view as ConnectionRow in stack.arrangedSubviews { view.more.isEnabled = false }
        connect.alphaValue = 0.5
        notice.stringValue = remove ? "正在恢复设置…" : "正在接入…"
        queue.async { [self] in
            let result = manager.connect(kinds, remove: remove)
            DispatchQueue.main.async { [self] in
                for kind in kinds { errors[kind] = result.issues[kind] }
                for row in selected where row.usesACP || remove {
                    guard !row.detected.isEmpty || remove else { continue }
                    if !remove || !row.kinds.contains(where: { result.issues[$0] != nil }) {
                        acp?.set(row.provider, active: !remove)
                    }
                }
                working = false
                let failures = result.issues.count
                let status = remove ? "已回退" : "已配置"
                let text =
                    failures > 0
                    ? "\(status) \(result.finished.count) 项，\(failures) 项需要处理。"
                    : remove ? "已回退所选接入。" : "配置完成。部分客户端会在新会话中加载，或提示你确认。"
                reload(text)
                onChanged()
            }
        }
    }

    @objc private func actions(_ button: NSButton) {
        guard !working, links.indices.contains(button.tag) else { return }
        let row = links[button.tag]
        let menu = NSMenu()
        func action(_ label: String, _ selector: Selector) {
            let item = menu.addItem(withTitle: label, action: selector, keyEquivalent: "")
            item.target = self
            item.tag = button.tag
        }
        if !row.detected.isEmpty { action("单独接入", #selector(applyItem(_:))) }
        if row.kinds.contains(where: { states[$0]?.isActive == true }) { action("回退此项", #selector(revertItem(_:))) }
        action("查看详情", #selector(details(_:)))
        if [.minimax, .kimi, .workbuddy].contains(row.provider) { action("手动导出插件…", #selector(exportPlugin)) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }
    @objc private func applyItem(_ item: NSMenuItem) { execute([links[item.tag]], remove: false) }
    @objc private func revertItem(_ item: NSMenuItem) { execute([links[item.tag]], remove: true) }
    @objc private func exportPlugin() { if let window { KajoPluginExport.present(from: window) } }
    @objc private func details(_ item: NSMenuItem) {
        let row = links[item.tag]
        let alert = NSAlert()
        alert.messageText = row.title
        alert.informativeText = row.kinds.map { kind in
            [errors[kind] ?? states[kind]?.badge ?? "", kind.summary, kind.targetURL(home: manager.home).path].joined(
                separator: "\n")
        }.joined(separator: "\n\n")
        if let window { alert.beginSheetModal(for: window) }
    }
}
