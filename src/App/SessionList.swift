import SwiftUI

final class DisplayController: NSObject, ObservableObject, NSApplicationDelegate {
    @Published private(set) var lastFeed: Feed?
    lazy var monitor = LiveMonitor(displays: self)
    private var window: NSWindow?

    func receive(_ feed: Feed) { lastFeed = feed }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SessionList(model: self)))
        window.title = "Kajo"
        window.setContentSize(NSSize(width: 540, height: 660))
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window
        monitor.start()
        showSessions()
    }

    func applicationWillTerminate(_ notification: Notification) { monitor.flushReceipts() }

    func installMenu(in menu: NSMenu) {
        menu.addItem(withTitle: "显示会话", action: #selector(showSessions), keyEquivalent: "0").target = self
    }

    @objc private func showSessions() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func open(_ row: Row) {
        guard let current = lastFeed?.visible.first(where: { $0.id == row.id }),
              row.matchesJumpTarget(current) else { return }
        monitor.open(current, via: .original) { issue in
            guard let issue, issue != .superseded else { return }
            let alert = NSAlert()
            alert.messageText = issue.message
            alert.runModal()
        }
    }
}

struct SessionList: View {
    @ObservedObject var model: DisplayController
    @State private var query = ""

    var body: some View {
        VStack {
            TextField("搜索会话", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal)
            if let feed = model.lastFeed {
                let rows = query.isEmpty ? feed.visible : feed.visible.filter { $0.matchesSnapshot(query) }
                List(rows, id: \.id) { row in
                    SessionItem(model: model, row: row)
                }
                .overlay { if rows.isEmpty { Text("暂无匹配的会话").foregroundStyle(.secondary) } }
            } else {
                Text("正在读取本机会话…").frame(maxHeight: .infinity)
            }
        }
        .padding(.top)
        .frame(minWidth: 360, minHeight: 300)
    }
}

struct SessionItem: View {
    let model: DisplayController
    let row: Row
    @State private var expanded = false
    @State private var answer: TurnAnswer?

    private var color: Color {
        switch row.s {
        case 0...2: return .yellow
        case 3: return .red
        case 4: return .blue
        case 5, 6: return .green
        default: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.origin).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(row.status).foregroundStyle(color)
            }.font(.caption)
            Text(row.title).font(.headline)
            if let prompt = CardContent.question(row.live?.prompt, title: row.title, message: row.liveMessage) {
                Text(prompt).foregroundStyle(.secondary).lineLimit(2)
            }
            let snapshot = TurnAnswer(snapshot: row).text
            let text = expanded && answer?.matches(row) == true ? answer?.text ?? snapshot : snapshot
            Text(text.isEmpty ? row.status : text).lineLimit(expanded ? nil : 3).textSelection(.enabled)
            HStack {
                if !snapshot.isEmpty {
                    Button(expanded ? "收起" : "展开正文") { expanded.toggle() }
                }
                Spacer()
                if row.canMarkViewed {
                    Button("标为已读") { model.monitor.markViewed(row) }
                }
                Button("打开") { model.open(row) }
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 8)
        .task(id: expanded ? row.live : nil) {
            answer = nil
            guard expanded else { return }
            let input = row
            let reader = Task.detached(priority: .userInitiated) {
                TurnAnswer.read(input, cancelled: { Task.isCancelled })
            }
            let result = await withTaskCancellationHandler(operation: { await reader.value },
                                                           onCancel: { reader.cancel() })
            if !Task.isCancelled { answer = result }
        }
    }
}
