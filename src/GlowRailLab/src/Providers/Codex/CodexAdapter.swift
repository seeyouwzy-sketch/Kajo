import AppKit
import Foundation

func codexHome() -> URL {
    if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], path.hasPrefix("/") {
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory:true)
}

extension CodexRecord {
    // A receipt for the previous turn cannot mark a new result as read.
    func receipt(for turn: String?) -> ReadState {
        if let apiRead, apiRead != .unknown {return apiRead}
        guard let turn, !turn.isEmpty else { return .unknown }
        if firstUnread == "" { return lastPublished == nil || lastPublished == turn ? .unread : .unknown }
        if firstUnread == turn { return .unread }
        guard lastPublished == turn else { return .unknown }
        return firstUnread == nil ? .read : .unread
    }
}

private extension CodexTurn {
    // A missing item page changes neither the turn identity nor the phase
    // proven by its header. Fill visible fields only, never an actionable
    // question. Keep the reply text, ID and stream from one observation.
    func fillingDisplay(from other: CodexTurn, fullServerPage: Bool = false) -> CodexTurn {
        guard let id, id == other.id else { return self }
        // The summary may repeat the opening prompt and an older reply.
        // A complete page in this poll includes subsequent user messages.
        let useOtherBody: Bool
        if fullServerPage {
            let newerPreview = (updated ?? .distantPast) > (other.updated ?? .distantPast)
            useOtherBody = phase == other.phase && (message.isEmpty || (!other.message.isEmpty && !newerPreview))
        } else {
            // Do not label locally cached work in progress as a finished answer.
            useOtherBody = message.isEmpty && (phase == other.phase || other.isFinal)
        }
        let body = useOtherBody ? other : self
        let last = fullServerPage ? [updated, other.updated].compactMap { $0 }.max() : updated ?? other.updated
        return CodexTurn(id: id, phase: phase, message: body.message,
            started: started ?? other.started, updated: last,
            prompt: fullServerPage ? other.prompt ?? prompt : prompt ?? other.prompt,
            summary: fullServerPage ? body.summary : summary, isFinal: body.isFinal,
            messageID: body.messageID, replies: body.replies)
    }

    /// The history page is authoritative for terminal states. A newer event
    /// can replace its progress, but question/reply evidence from either side
    /// belongs to the whole turn, independent of which message is newest.
    func merging(_ event: CodexTurn, now: Date) -> CodexTurn {
        guard id == event.id else {
            return event.id != nil && (event.started ?? .distantPast) > (updated ?? .distantPast) ? event : self
        }
        var page = self
        page.prompt = prompt ?? event.prompt
        guard phase.isActive else { return page }
        page.asyncQuestions.merge(event.asyncQuestions)
        guard event.phase != .unknown else { return page }
        if event.phase == phase, phase.isWaiting, let at = event.requestedAt {
            page.requestedAt = at
            page.requestID = event.requestID
        }

        let pending = page.asyncQuestions.pending(at:now) != nil
        // A more precise start time cannot resolve a blocking request.
        // While a question is open, ordinary work must not hide an approval.
        if phase.isWaiting && event.phase == .running && (event.updated == event.started || pending) {
            return page
        }
        let blocking = phase == .running && event.phase.isWaiting && (pending || event.updated == updated)
        // Both stores can commit several messages in the same millisecond.
        // An aligned item ID proves which side has progressed further. Never
        // concatenate two independent copies of the same assistant output.
        let compare = phase == .running && event.phase == .running && !pending
        let ahead = compare && event.updated == updated && event.replies.extends(replies)
        let behind = compare && replies.extends(event.replies)
        guard event.phase.isTerminal || blocking || ahead ||
              (event.updated ?? .distantPast) > (updated ?? .distantPast)
        else { return page }

        let keepFinal = isFinal && !event.isFinal
        let keepText = keepFinal || event.message.isEmpty || behind
        return CodexTurn(id:id,phase:event.phase,
            message:keepText ? message : event.message,
            started:started ?? event.started,updated:event.updated ?? updated,
            prompt:event.prompt ?? prompt,requestedAt:event.requestedAt,requestID:event.requestID,
            summary:keepFinal ? nil:event.summary,isFinal:keepFinal || event.isFinal,
            asyncQuestions:event.phase.isTerminal ? CodexQuestions() : page.asyncQuestions,
            messageID:keepText ? messageID : event.messageID ?? (event.message == message ? messageID : nil),
            replies:keepText ? replies : event.replies.includingPrefix(from: replies))
    }
}

private extension ReplyStream {
    func extends(_ other: Self) -> Bool {
        guard let anchor = other.messages.last else { return false }
        return messages.dropLast().contains { $0.id == anchor.id }
    }

    // A bounded rollout read can start inside a longer SQLite page.
    func includingPrefix(from page: Self) -> Self {
        guard let first = messages.first, messages.count < Self.limit,
              let start = page.messages.firstIndex(where: { $0.id == first.id }), start > 0 else { return self }
        var combined = Self()
        for item in page.messages[..<start] + messages[...] {
            combined.put(id: item.id, text: item.text)
        }
        return combined
    }
}

final class CodexAdapter: AgentStream {
    let provider: AgentProvider = .codex
    let home: URL
    private let catalog: CodexCatalog
    private let server: CodexAppServer?
    // Local to this reader, used by the opt-in source comparison. Never
    // change another adapter's ability to query SQLite to simulate an outage.
    private let serverOnly: Bool
    private var unownedImports=[CodexRecord]()
    private var nextImportCheck=Date.distantPast
    private var serverIDs = Set<String>()
    private var usingServer=false
    private var hiddenManaged = Set<String>()
    private(set) var serverTurns = 0
    private(set) var fallbackTurns = 0
    func hookRefresh() { server?.invalidate(); nextImportCheck = .distantPast }
    var projectManagers = [String:Set<String>]()
    var excludedIDs: Set<String> { usingServer ? hiddenManaged : catalog.excludedIDs }
    private(set) var visibleIDs = Set<String>()
    private(set) var snapshotIssue: SourceIssue?
    private var hadHistory = false
    private var readers = [URL: CodexRollout]()
    private var quotaHistory = [String: (turn: String, starts: [QuotaTurn])]()
    private struct IndexedTurn {
        let path: URL
        let updated: Date
        var turn: CodexTurn
        let revision: String?
        let confirmedByServer: Bool
    }
    private var indexed = [String: IndexedTurn]()
    private(set) var liveStatus: CodexLiveStatus
    let jump: CodexJump

    static func live(home: URL = codexHome(), serverOnly: Bool = false) -> CodexAdapter {
        CodexAdapter(home: home, status: CodexLiveStatus.desktop(home: home),
                     server: CodexAppServer(home: home), serverOnly: serverOnly)
    }

    init(home: URL, jump: CodexJump? = nil, status: CodexLiveStatus.Query? = nil,
         server: CodexAppServer? = nil, serverOnly: Bool = false) {
        self.serverOnly = serverOnly
        self.server = server
        self.home = home
        liveStatus = CodexLiveStatus(query:status)
        catalog = CodexCatalog(home:home)
        self.jump = jump ?? CodexJump(home: home)
    }

    func open(_ detail: LiveDetail, completion: @escaping (Bool) -> Void) {
        jump.open(detail, via: .original) { completion($0 == nil) }
    }

    // Ordered with pollStream on the monitor queue. Preserve the question's
    // sibling items and do not carry the acknowledgement to a new turn.
    func submitted(_ target: CodexAnswerTarget) {
        guard indexed[target.key.thread]?.turn.id == target.key.turn else { return }
        indexed[target.key.thread]?.turn.asyncQuestions.submitted(target.form,at:Date())
    }

    func watchAnswers(in snapshot: MultiAgentSnapshot, on queue: DispatchQueue, refresh: @escaping () -> Void) {
        var watching = Set<URL>()
        if snapshot.statuses.contains(where: { $0.provider == .codex && !$0.failed }) {
            for item in snapshot.sessions where item.provider == .codex && item.client == .desktop && item.phase == .question {
                guard let question = item.asyncQuestion, let key = item.turnID,
                      let page = indexed[item.id], page.turn.id == key, let reader = readers[page.path] else { continue }
                reader.watchAnswer(in:page.path,turn:key,question:question,on:queue,refresh:refresh)
                watching.insert(page.path)
            }
        }
        for (path,reader) in readers where !watching.contains(path) { reader.stopWatching() }
    }

    private func records() throws -> [CodexRecord] {
        serverIDs.removeAll()
        usingServer=false
        guard let server else {
            if serverOnly { return [] }
            return try catalog.load(managers:projectManagers)
        }
        var rows:[CodexRecord]
        do { rows=try server.list(managers:projectManagers) }
        catch {
            guard !serverOnly else { throw error }
            snapshotIssue = .partial
            return try catalog.load(managers:projectManagers)
        }
        usingServer=true
        serverIDs=server.visible
        hiddenManaged=Set(projectManagers.keys).subtracting(serverIDs)
        if serverOnly { return rows }
        if Date() >= nextImportCheck {
            do {
                unownedImports = try catalog.load(managers: projectManagers, legacyOnly: true, excluding: server.listed)
                nextImportCheck = Date().addingTimeInterval(15)
            } catch {
                unownedImports.removeAll()
                snapshotIssue = .partial
            }
        }
        for legacy in unownedImports where !server.listed.contains(legacy.id) {
            rows.append(legacy)
            hiddenManaged.remove(legacy.id.lowercased())
        }
        if server.partial || rows.contains(where:{$0.apiRead == .unknown}) {
            // Keep API results usable if a secondary store is missing or blocked.
            if let extra=try? catalog.load(managers:projectManagers) {
                let supplemental=Dictionary(extra.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
                for index in rows.indices where rows[index].apiRead == .unknown {
                    if let prior=supplemental[rows[index].id] {
                        rows[index].firstUnread=prior.firstUnread
                        rows[index].lastPublished=prior.lastPublished
                    }
                }
                if server.partial {
                    let known=server.listed.union(rows.map(\.id))
                    rows += extra.filter{!known.contains($0.id)}
                    hiddenManaged=catalog.excludedIDs.subtracting(serverIDs)
                }
            } else {snapshotIssue = .partial}
        }
        return rows
    }

    func pollStream() throws -> [StreamedSession] {
        snapshotIssue = nil
        defer { server?.finish() }
        serverTurns=0
        fallbackTurns=0
        let records = try records()
        visibleIDs = Set(records.map(\.id))
        quotaHistory = quotaHistory.filter { visibleIDs.contains($0.key) }
        guard !records.isEmpty else {
            readers.removeAll()
            indexed.removeAll()
            _ = liveStatus.poll([:])
            return []
        }
        var history: CodexHistory?
        do {
            if !usingServer {
                history = try CodexHistory(home:home)
                if history != nil { hadHistory = true }
                else if hadHistory { throw SourceIssue.unavailable }
            }
        } catch SourceIssue.partial {
            // A writer exiting mid-scan may leave a WAL without SHM. Keep
            // the last verified turn as the anchor, never open a new thread
            // or resurrect an account from a stale log during this gap.
            indexed = indexed.filter { visibleIDs.contains($0.key) }
            guard !indexed.isEmpty else { throw SourceIssue.unavailable }
            snapshotIssue = .partial
        }
        let recovering = !usingServer && history == nil && snapshotIssue == .partial && hadHistory
        var triedHistory = !usingServer
        var keep = [URL: CodexRollout]()
        var seen = Set<String>()
        let now = Date()
        // Keep provenance attached to the selected value. A second read in
        // the same poll can be less complete than the first one.
        enum TurnOrigin { case server, serverHeader, local }
        typealias TurnRead = (turn: CodexTurn, origin: TurnOrigin)
        func localPage(_ id: String) throws -> CodexTurn? {
            if !triedHistory {
                triedHistory = true
                history = try? CodexHistory(home: home)
            }
            return try history?.latest(id)
        }
        func latest(_ record: CodexRecord, rechecking: TurnRead? = nil) -> TurnRead? {
            if let server,serverIDs.contains(record.id) {
                if let prior = indexed[record.id], prior.confirmedByServer,
                   prior.path == record.rollout, prior.updated == record.updated, prior.turn.phase.isTerminal,
                   !server.active.contains(record.id), prior.revision == record.revision,
                   now.timeIntervalSince(record.updated) > 2 {
                    serverTurns += 1
                    return (prior.turn, .server)
                }
                if let result = try? server.latestPage(record.id) {
                    serverTurns += 1
                    if result.complete { return (result.turn, .server) }
                    snapshotIssue = .partial
                    var header = result.turn
                    // During the same scan preserve a complete first read
                    // before considering SQLite. Never promote running text
                    // to the final answer on a transition to a terminal phase.
                    if let first = rechecking, first.origin == .server {
                        header = header.fillingDisplay(from: first.turn, fullServerPage: true)
                    }
                    if !serverOnly, header.message.isEmpty || header.prompt == nil {
                        fallbackTurns += 1
                        if let local = try? localPage(record.id) {
                            header = header.fillingDisplay(from: local)
                        }
                    }
                    return (header, .serverHeader)
                }
                // Once the first read has identified this turn, a failed
                // recheck cannot replace it with an older local turn or
                // establish that a newly observed wait still belongs to it.
                if let rechecking, rechecking.origin != .local {
                    snapshotIssue = .partial
                    return nil
                }
            }
            guard !serverOnly else { return nil }
            return localTurn(record).map { ($0, .local) }
        }
        func localTurn(_ record: CodexRecord) -> CodexTurn? {
            if recovering {
                guard let prior = indexed[record.id], prior.path == record.rollout else { return nil }
                guard let reader = readers[record.rollout] else { return nil }
                let event = reader.read(record.rollout)
                guard let id = prior.turn.id, event.id == id, event.phase != .unknown else { return nil }
                return event
            }
            fallbackTurns += 1
            var turn: CodexTurn?
            do { turn = try localPage(record.id) }
            catch {
                // A damaged turn must not discard the valid turns already read.
                snapshotIssue = .partial
                return nil
            }
            if usingServer, history == nil { snapshotIssue = .partial }
            if turn?.phase == .unknown { snapshotIssue = .partial }
            // Active turns can have pending requests or a newly started turn not yet flushed into the history index.
            // A completed turn can remain ahead of the paginated store well
            // past the first minute, including across a Kajo restart.
            let delta = record.updated.timeIntervalSince(turn?.updated ?? .distantPast)
            let recent = now.timeIntervalSince(record.updated) < 60
            // Catalog timestamps can have millisecond precision while the
            // completed turn is stored in seconds. Don't reread those logs
            // on cold start unless a receipt points at a different turn.
            let newReceipt = [record.lastPublished, record.firstUnread].contains {
                guard let key = $0, !key.isEmpty else { return false }
                return key != turn?.id
            }
            let ahead = delta > 0 && (recent || delta >= 1 || newReceipt)
            if !recent, let page = turn, page.phase.isTerminal,
               let prior = indexed[record.id], prior.path == record.rollout,
               prior.updated == record.updated, prior.turn.phase.isTerminal {
                if page.id == prior.turn.id || ahead {
                    return page.merging(prior.turn, now: now)
                }
            }
            if turn == nil || turn?.phase.isActive == true || ahead {
                if usingServer {
                    let base=home.appendingPathComponent("sessions").resolvingSymlinksInPath()
                    guard base.path.hasPrefix(home.resolvingSymlinksInPath().path+"/"),
                          record.rollout.resolvingSymlinksInPath().path.hasPrefix(base.path+"/") else {return turn}
                }
                let reader = keep[record.rollout] ?? readers[record.rollout] ?? CodexRollout()
                keep[record.rollout] = reader
                let event = reader.read(record.rollout)
                turn = turn?.merging(event, now:now) ?? event
            }
            return turn
        }
        var items = [(CodexRecord,TurnRead)]()
        var targets = CodexLiveStatus.Targets()
        for record in records where seen.insert(record.id).inserted {
            guard let sample = latest(record) else {
                // A read failure on one thread must not hide the remaining API
                // results or turn an old wait into a completed task.
                if serverIDs.contains(record.id) {
                    snapshotIssue = .partial
                    let missing = CodexTurn(id:nil,phase:.unknown,message:"",started:nil,updated:record.updated)
                    items.append((record,(missing, .local)))
                }
                continue
            }
            items.append((record,sample))
            let turn = sample.turn
            if record.nativeDesktop, UUID(uuidString:record.id) != nil, turn.phase.isActive,
               let id = turn.id, !id.isEmpty { targets[record.id] = id }
        }
        if recovering && items.isEmpty {
            throw SourceIssue.unavailable
        }
        var states = liveStatus.poll(targets)
        let recheck = Set(items.compactMap { record, sample -> String? in
            // Async questions have no blocking flag. A desktop reply can land
            // during thread/list even when both observations say "running".
            guard let phase = states[record.id], phase.isWaiting || sample.turn.phase.isWaiting ||
                    sample.turn.asyncQuestions.pending(at:now) != nil else { return nil }
            return record.id
        })
        if !recheck.subtracting(serverIDs).isEmpty && history != nil {
            // Without a WAL we deliberately open SQLite in immutable mode.
            // A second SELECT on that same handle can still see the old turn.
            if let fresh = try? CodexHistory(home:home) { history = fresh }
            else if history != nil { states=states.filter{serverIDs.contains($0.key)} }
        }
        var sessions = [StreamedSession]()
        var nextIndex = [String: IndexedTurn]()
        let cutoff = now.addingTimeInterval(-QuotaUsage.interval)
        lazy var usageIndex = history ?? (try? CodexHistory(home: home))
        lazy var inputQueue = ReadOnlySQLiteConnection(url:catalog.inputQueueURL ?? home.appendingPathComponent("queue_1.sqlite"),busyTimeoutMs:15)
        for (record, sample) in items {
            let initial = sample.turn
            var observation = states[record.id]
            // Some thread/list versions have no turn ID. Do not attach a wait
            // to a new turn or a completion that arrived during this query.
            var selected = sample
            if observation != nil && recheck.contains(record.id) {
                if let fresh = latest(record, rechecking: sample) { selected = fresh }
                else { observation = nil }
            }
            var turn = selected.turn
            let live = turn.phase.isActive && initial.id == turn.id ? observation : nil
            // A rotated rollout can lose its only copy of an answer before
            // the paginated store catches up. Never resurrect the old alert.
            if turn.phase.isActive, let key = turn.id {
                if initial.id == key, recheck.contains(record.id) {
                    turn.asyncQuestions.mergeAnswers(initial.asyncQuestions)
                }
                if let prior = indexed[record.id], prior.path == record.rollout, prior.turn.id == key {
                    turn.asyncQuestions.mergeAnswers(prior.turn.asyncQuestions)
                }
            }
            if history != nil || serverIDs.contains(record.id) {
                nextIndex[record.id] = IndexedTurn(path: record.rollout, updated: record.updated, turn: turn,
                    revision: record.revision, confirmedByServer: selected.origin == .server)
            }
            let update = max(record.updated,turn.updated ?? .distantPast)
            var since = turn.requestedAt ?? turn.updated
            var phase = turn.phase.verifiedWait(since:since,now:now)
            if targets[record.id] != nil {
                (phase, since) = liveStatus.resolve(record.id,before:initial,current:turn,live:live,at:now)
            }
            var question = phase == .running ? turn.asyncQuestions.pending(at:now) : nil
            if question != nil, let target = targets[record.id], target == turn.id {
                if let server,serverIDs.contains(record.id),
                   let checked=try? server.queued(turn.asyncQuestions,thread:record.id,now:now) {
                    question=checked.pending(at:now)
                } else if !serverOnly {
                    question = turn.asyncQuestions.pending(at:now,desktopThread:record.id,queue:inputQueue)
                }
            } else {
                // CLI and manager-owned threads must keep their original jump
                // route, even when their rollout contains the same tool.
                question?.form = nil
            }
            let stale = phase == .running && live == nil && question == nil && now.timeIntervalSince(update) > 900
            var session = AgentSession(provider:.codex,id:record.id,client:record.client,
                title:record.title,cwd:record.cwd,turnID:turn.id,
                phase:stale ? .unknown : phase,message:turn.message,
                read:record.receipt(for:turn.id),started:turn.started,updated:update,prompt:turn.prompt,
                progress:turn.summary.map(AgentProgress.reasoningSummary),
                asyncQuestion:question,waitingSince:since,nativeProjectID:record.projectID,
                messageID:turn.messageID)
            if !serverOnly, update > cutoff, let key = turn.id {
                // Bootstrap once per turn. A live turn may precede the index;
                // the normal snapshot also supplies that start to QuotaUsage.
                if quotaHistory[record.id]?.turn != key {
                    quotaHistory[record.id] = usageIndex?.quotaTurns(record.id, since: cutoff).map { (key, $0) }
                }
                session.quotaTurns = quotaHistory[record.id]?.starts ?? []
            }
            if let project=record.projectID,serverIDs.contains(record.id) {
                session.registeredProject=server?.projects[project]
            }
            sessions.append(StreamedSession(session, replies: turn.replies))
        }
        if !recovering {
            indexed = nextIndex
            readers = keep
        }
        return sessions.sorted(by: StreamedSession.recentFirst)
    }
}

extension CodexAdapter: HistoryReading {
    func readHistory(_ batch: HistoryBatch) throws {
        defer {server?.finish()}
        let rows = try records()
        let requested=rows.filter{batch.wants($0.id,client:$0.client)}
        var missing=requested.filter{!serverIDs.contains($0.id)}
        if let server {
            let active=requested.filter{serverIDs.contains($0.id)}
            let workers=server.historyReaders(count:active.count)
            // Limit memory to one window. Results and HistoryWorker's cache
            // stay on the caller's serial queue, in descending activity order.
            let width=workers.count*2
            for start in stride(from:0,to:active.count,by:width) {
                guard !batch.cancelled() else{return}
                let end=min(start+width,active.count)
                let lock=NSLock()
                var documents=[String:HistoryDocument]()
                DispatchQueue.concurrentPerform(iterations:workers.count) { index in
                    let worker=workers[index]
                    for i in stride(from:start+index,to:end,by:workers.count) {
                        guard !batch.cancelled() else{return}
                        let id=active[i].id
                        if let doc=try? worker.history(id,cancelled:batch.cancelled,bulk:workers.count>1),!doc.turns.isEmpty {
                            lock.withLock {documents[id]=doc}
                        }
                    }
                }
                for row in active[start..<end] {
                    guard !batch.cancelled() else{return}
                    if let document=documents[row.id] {batch.emit(row.id,document)}
                    else {missing.append(row)}
                }
            }
        }
        guard !serverOnly, !missing.isEmpty, !batch.cancelled() else{return}
        var remaining=Set(missing.map(\.id))
        let fallback=HistoryBatch(sessions:batch.sessions,cancelled:batch.cancelled) { id,doc in
            if !self.serverIDs.contains(id) || (!doc.partial && !doc.turns.isEmpty) {
                remaining.remove(id)
                batch.emit(id,doc)
            }
        }
        do {
            if let history=try CodexHistory(home:home) {try history.read(fallback,catalog:missing)}
        } catch { if server==nil {throw error} }
        // A schema change during search must not truncate the official read.
        if let server {
            for row in missing where remaining.contains(row.id) && serverIDs.contains(row.id) {
                guard !batch.cancelled() else{return}
                if let doc=try? server.history(row.id,cancelled:batch.cancelled) {batch.emit(row.id,doc)}
            }
        }
    }
}
