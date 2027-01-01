import AppKit

// This command runs only when explicitly requested. Like --check-live it
// prints aggregate counts and timings, never snippets, queries, IDs or paths.
func checkLiveHistory() {
    let now = Date()
    let feed = MultiAgentAdapter(adapters: AdapterRegistry.makeLiveAdapters()).snapshotDetailed(now: now)
    let rows = feed.sessions.map { $0.row(now: now) }.filter { $0.s == 8 }
    let worker = HistoryWorker()
    for (pass, term) in ["的", "会话", "代码", "四张图"].enumerated() {
        let started = Date()
        var all = [String: HistoryResult]()
        var first: Int?
        var done = false
        worker.search(rows: rows, term: term, cancelled: { false }) { delta, finished in
            if first == nil, delta.values.contains(where: { !$0.hits.isEmpty }) {
                first = Int(-started.timeIntervalSinceNow * 1000)
            }
            done = finished
            all.merge(delta) { _, new in new }
        }
        let elapsed = Int(-started.timeIntervalSinceNow * 1000)
        let visible = Set(SessionPreferences().recentRows(in: rows, query: term).map(\.id))
        let hits = all.filter { !$0.value.hits.isEmpty }
        guard done, all.count == rows.count, all.values.allSatisfy({ result in
            Set(result.hits.map(\.key)).count == result.hits.count && result.hits.allSatisfy {
                $0.reply.localizedStandardContains(term) || $0.question?.localizedStandardContains(term) == true
            }
        }) else { print("FAIL history match or grouping"); exit(3) }
        if pass == 0 {
            for provider in AgentProvider.allCases {
                let documents = rows.filter { $0.live?.provider == provider }.compactMap { all[$0.id] }
                print("provider=\(provider.rawValue) scope=\(documents.count) withText=\(documents.filter{$0.groups>0}.count) multiple=\(documents.filter{$0.groups>1}.count) fragments=\(documents.filter{$0.fragments}.count) partial=\(documents.filter{$0.partial}.count)")
            }
        }
        print("PASS history pass=\(pass) results=\(hits.count) beyondSnapshot=\(Set(hits.keys).subtracting(visible).count) multiple=\(hits.values.filter{$0.hits.count>1}.count) firstMs=\(first ?? -1) totalMs=\(elapsed)")
    }
}

final class FixtureHistory: HistoryReading {
    let provider = AgentProvider.codex
    var requests = 0
    var failNext = false
    func snapshot() throws -> [AgentSession] { [] }
    func readHistory(_ batch: HistoryBatch) throws {
        requests += 1
        for id in batch.sessions.keys {
            let doc = HistoryDocument()
            if failNext {
                doc.partial = true
                failNext = false
            } else if id == "older" {
                doc.add("one", question: "请把四张图按时间顺序排好。",
                        reply: "已按拍摄时间排列。", at: Date(timeIntervalSince1970: 1797680410))
                doc.add("two", question: "比较一下最初的构图。",
                        reply: String(repeating: "前面的文字。", count: 850) + "四张图都看清楚了。第一张用来展示整体布局，另外三张展示细节。四张图的色调一致。",
                        at: Date(timeIntervalSince1970: 1798026010))
                doc.add("two", reply: "补充说明：右上角的图片更清晰。")
                doc.add("last", question: "换个话题", reply: "今天讨论检索。")
            }
            batch.emit(id, doc)
        }
    }
}

func verifyHistorySearch(_ check: (Bool, String) -> Void) {
    let doc = HistoryDocument()
    let long = String(repeating: "前言", count: 4097)
    doc.add("a", question: "# AGENTS.md instructions for private", reply: "<think>private</think>可见")
    doc.add("b", question: long + "四张图", reply: "四张图，还是四张图。")
    doc.add("b", reply: "已完成。")
    doc.add("c", question: "新问题", reply: long + "四张图")
    let hits = doc.matches("四张图")
    check(hits.map(\.key) == ["c", "b"] && hits.last?.question?.contains("四张图") == true &&
          hits.first?.reply.contains("四张图") == true && hits.first!.reply.count < 80, "long text, one result per turn")
    check(doc.matches("private").isEmpty && doc.matches("图").count == 2 && doc.matches("张图").count == 2,
          "hidden wrappers and one/two character search")
    check(doc.matches("图", cancelled: { true }).isEmpty, "cancel during search")
    let text = "🧑🏼‍💻，四张图和四张图"
    let ranges = SearchInk.ranges(text, term: "四张图")
    check(ranges.count == 2 && ranges.allSatisfy { (text as NSString).substring(with: $0) == "四张图" },
          "UTF16 underline positions and repeated words")
    check(SearchInk.ranges("café Café", term: "CAFE").count == 2, "diacritic and case folding")
    for width: CGFloat in [110, 210, 380] {
        let snippet = SearchInk.fit(long + "四张图文件", term: "四张图", width: width, font: .systemFont(ofSize: 15))
        let offsets = SearchInk.clipped(SearchInk.ranges(long + "四张图文件", term: "四张图"),
                                       to: snippet.source, inset: snippet.inset)
        check(offsets.count == 1 && (snippet.text as NSString).substring(with: offsets[0]) == "四张图",
              "late title hit in view")
    }
    let reader = FixtureHistory()
    let worker = HistoryWorker(makeReaders: { [reader] })
    let now = Date()
    func fixture(_ id: String, _ date: Date, _ phase: AgentPhase) -> Row {
        AgentSession(provider: .codex, id: id, client: .desktop, title: "当前标题", cwd: "", turnID: "last",
                     phase: phase, message: "最新内容", read: .read, started: nil, updated: date).row(now: now)
    }
    let rows = [fixture("older", now.addingTimeInterval(-90000), .completed), fixture("busy", now, .running)]
    var result = [String: HistoryResult]()
    func run(_ input: [Row], _ term: String) {
        result.removeAll()
        worker.search(rows: input, term: term, cancelled: { false }) { delta, _ in result.merge(delta) { _, new in new } }
    }
    let phrase = String(repeating: "跨行测试", count: 10)
    let focus = SearchFocus(term: phrase, hit: HistoryHit(key: "x", question: nil,
        reply: "开头" + phrase + "尾部", date: nil), index: 0, count: 1, fragments: false)
    let layout = PreviewLayout(rows[0], liveMode: true, focus: focus)
    let spans = layout.lineMatches.flatMap { $0 }
    check(spans.count > 1 && spans.reduce(0) { $0 + $1.length } == phrase.utf16.count &&
          layout.stamp == "已读", "multi-line phrase and unknown match date")
    let orphan = SearchFocus(term: "四张图", hit: HistoryHit(key: "prompts", question: "合并这四张图",
        reply: "", date: nil), index: 0, count: 2, fragments: true)
    let prompt = PreviewLayout(rows[0], liveMode: true, focus: orphan)
    check(prompt.lines.first == "合并这四张图" && orphan.counter == "1 / 2 条" &&
          prompt.lineMatches.first?.first?.length == 3, "prompt-only fragments without unrelated reply")
    run(rows, "四张图")
    check(result.count == 1 && result[rows[0].id]?.hits.count == 2, "past range, excluded active, no latest keyword required")
    run(rows, "检索")
    check(result[rows[0].id]?.hits.count == 1 && reader.requests == 1, "reused documents")
    run([fixture("older", now, .completed)], "四张图")
    check(reader.requests == 2, "updated source invalidation")
    run([], "四张图")
    check(result.isEmpty, "removed session drops hits")
    reader.failNext = true
    run(rows, "四张图")
    check(result[rows[0].id]?.partial == true, "report unavailable history")
    run(rows, "四张图")
    check(result[rows[0].id]?.hits.count == 2 && reader.requests == 4, "retry after empty read failure")
    print("PASS history search, grouping, truncation, cancellation, cached rereads and UTF-16 hit ranges")
}

func historyFixture(_ adapter: HistoryReading, _ session: AgentSession?) throws -> HistoryDocument {
    guard let session, let detail = session.row(now: Date()).live else { throw SourceIssue.unavailable }
    var result: HistoryDocument?
    let batch = HistoryBatch(sessions: [session.id: detail], cancelled: { false }) { id, doc in
        if id == session.id { result = doc }
    }
    try adapter.readHistory(batch)
    guard let result else { throw SourceIssue.unavailable }
    return result
}
