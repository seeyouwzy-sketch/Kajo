import Foundation

// Only explicit searches create readers. LiveMonitor never owns a
// transcript, and opening a hit always uses the original Row and LiveDetail.
protocol HistoryReading: AgentAdapter {
    func readHistory(_ batch: HistoryBatch) throws
}

struct HistoryHit: Equatable {
    let key: String
    let question: String?
    let reply: String
    let date: Date?
}

struct HistoryText {
    let term: String
    private let plainHan: Bool

    init(_ term: String) {
        self.term = term
        // Basic Han has no case or width folds. Avoid invoking localized
        // collation for every single message in a large Chinese history.
        plainHan = !term.isEmpty && term.unicodeScalars.allSatisfy { (0x4e00...0x9fff).contains($0.value) }
    }

    // Retain a small, detached excerpt, not a Substring backed by the entire answer.
    func excerpt(_ text: String, before: Int = 16) -> String? {
        guard !term.isEmpty, !text.isEmpty else { return nil }
        let range = plainHan ? text.range(of: term, options: .literal) : text.localizedStandardRange(of: term)
        guard let match = range else { return nil }
        let start = text.index(match.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 210, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + String(text[start..<end]) + (end < text.endIndex ? "…" : "")
    }
}

struct HistoryTurn {
    let key: String
    var date: Date?
    var questions = [String]()
    var replies = [String]()

    func match(_ query: HistoryText) -> HistoryHit? {
        var q: String?, a: String?
        for question in questions.reversed() {
            q = query.excerpt(question, before: 6)
            if q != nil { break }
        }
        for reply in replies.reversed() {
            a = query.excerpt(reply)
            if a != nil { break }
        }
        guard q != nil || a != nil else { return nil }
        return HistoryHit(key: key, question: q ?? questions.last.map { String($0.prefix(120)) },
                          reply: a ?? String((replies.last ?? "").prefix(210)), date: date)
    }
}

// A source may know the role of a message without knowing its turn (TRAE).
// Such messages get their own keys. Never pair records by wall-clock proximity.
final class HistoryDocument {
    private var positions = [String: Int]()
    private(set) var turns = [HistoryTurn]()
    private(set) var bytes = 0
    var partial = false
    var fragments = false

    func add(_ key: String, question: String? = nil, reply: String? = nil, at date: Date? = nil) {
        guard !key.isEmpty else { return }
        let q = CardContent.request(question, full: true)
        let a = reply.map(sanitizeVisibleText) ?? ""
        guard !q.isEmpty || !a.isEmpty else { return }
        if positions[key] == nil {
            positions[key] = turns.count
            turns.append(HistoryTurn(key: key, date: date))
            bytes += key.utf8.count + 128
        }
        guard let index = positions[key] else { return }
        if !q.isEmpty, turns[index].questions.last != q {
            turns[index].questions.append(q)
            bytes += q.utf8.count + 32
        }
        if !a.isEmpty, turns[index].replies.last != a {
            turns[index].replies.append(a)
            bytes += a.utf8.count + 32
        }
        if let date, date > (turns[index].date ?? .distantPast) { turns[index].date = date }
    }

    func discardReplies(_ key: String) {
        if let index = positions[key] { turns[index].replies.removeAll() }
    }

    func matches(_ term: String, cancelled: () -> Bool = { false }) -> [HistoryHit] {
        var hits = [HistoryHit]()
        let query = HistoryText(term)
        for turn in turns.reversed() {
            if cancelled() { break }
            if let hit = turn.match(query) { hits.append(hit) }
        }
        return hits
    }
}

struct HistoryBatch {
    let sessions: [String: LiveDetail]
    let cancelled: () -> Bool
    let emit: (String, HistoryDocument) -> Void

    func wants(_ id: String, client: AgentClient? = nil) -> Bool {
        guard let live = sessions[id], !cancelled() else { return false }
        return client == nil || live.client == client
    }
}

struct HistoryResult {
    let hits: [HistoryHit]
    let fragments: Bool
    let partial: Bool
    let groups: Int
}

// One serial worker per open search. Query changes retain only the in-memory
// documents. Results, cancellation and selection are scoped to the current job.
final class HistoryWorker {
    enum Scope { case recent, project }
    private struct Entry {
        let live: LiveDetail
        let document: HistoryDocument
    }
    private var cache = [String: Entry]()
    private var cost = 0
    private let budget = 48 << 20
    private let makeReaders: () -> [HistoryReading]

    // Called on the search's serial queue. Only the chosen turn is handed
    // to the hover reader; search results themselves still store excerpts.
    func answer(for row:Row,key:String) -> TurnAnswer? {
        if let entry=cache[row.id], entry.live==row.live {
            return TurnAnswer.fromHistory(entry.document,key:key)
        }
        guard let detail=row.live, let doc=HookHistory.live.document(detail) else {return nil}
        return TurnAnswer.fromHistory(doc,key:key)
    }

    init(makeReaders: @escaping () -> [HistoryReading] = {
        AdapterRegistry.makeLiveAdapters().compactMap { $0 as? HistoryReading }
    }) {
        self.makeReaders = makeReaders
    }

    func search(rows: [Row], term: String, scope: Scope = .recent, cancelled: @escaping () -> Bool,
                receive: @escaping ([String: HistoryResult], Bool) -> Void) {
        // Project callers have already restricted the input by directory and Agent.
        let eligible = rows.filter { (scope == .project || $0.s == 8) && $0.live != nil }
        let current = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0.live!) })
        cache = cache.filter { current[$0.key] == $0.value.live }
        cost = cache.values.reduce(0) { $0 + $1.document.bytes }
        var changes = [String: HistoryResult]()
        var lastFlush = ProcessInfo.processInfo.systemUptime
        func publish(_ id: String, _ doc: HistoryDocument) {
            guard !cancelled() else { return }
            let hits = doc.matches(term, cancelled: cancelled)
            changes[id] = HistoryResult(hits: hits, fragments: doc.fragments, partial: doc.partial || doc.turns.isEmpty,
                                        groups: doc.turns.count)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastFlush >= 0.050 {
                receive(changes, false)
                lastFlush = now
                changes.removeAll(keepingCapacity: true)
            }
        }
        var missing = [AgentProvider: [Row]]()
        for row in eligible {
            if cancelled() { return }
            if let entry = cache[row.id] { publish(row.id, entry.document) }
            else if let live = row.live { missing[live.provider, default: []].append(row) }
        }
        if missing.isEmpty {
            if !cancelled() { receive(changes, true) }
            return
        }
        let readers = Dictionary(uniqueKeysWithValues: makeReaders().map { ($0.provider, $0) })
        // Start with the source that has the most recently updated session.
        let providers = missing.keys.sorted { (missing[$0]?.first?.wait ?? 0) < (missing[$1]?.first?.wait ?? 0) }
        for provider in providers {
            guard !cancelled() else { return }
            guard let requested = missing[provider] else { continue }
            let sessions = Dictionary(uniqueKeysWithValues: requested.compactMap { $0.live.map { ($0.nativeID, $0) } })
            let ids = Dictionary(uniqueKeysWithValues: requested.map { ($0.live!.nativeID, $0.id) })
            var pending = Set(ids.keys)
            let batch = HistoryBatch(sessions: sessions, cancelled: cancelled) { [self] native, doc in
                guard !cancelled(), let live = sessions[native], let id = ids[native],
                      pending.remove(native) != nil else { return }
                if doc.turns.isEmpty, let events = HookHistory.live.document(live) {
                    publish(id, events)
                    return
                }
                // An explicitly completed empty history is cacheable. A failed
                // or incomplete read stays eligible for the next search.
                if !doc.partial, cost + doc.bytes <= budget {
                    cache[id] = Entry(live: live, document: doc)
                    cost += doc.bytes
                }
                publish(id, doc)
            }
            if let codex = readers[provider] as? CodexAdapter {
                codex.projectManagers = Dictionary(uniqueKeysWithValues: requested.compactMap { row in
                    guard let live = row.live, let project = row.project, !project.managers.isEmpty else { return nil }
                    return (live.nativeID.lowercased(), Set(project.managers.map { $0.rawValue.lowercased() }))
                })
            }
            do { try readers[provider]?.readHistory(batch) }
            catch { /* Preserve successful sessions and mark the unread remainder below. */ }
            if cancelled() { return }
            for native in pending {
                guard let id = ids[native] else { continue }
                if let detail = sessions[native], let events = HookHistory.live.document(detail) {
                    publish(id, events)
                } else {
                    changes[id] = HistoryResult(hits: [], fragments: false, partial: true, groups: 0)
                }
            }
        }
        if !cancelled() { receive(changes, true) }
    }
}
