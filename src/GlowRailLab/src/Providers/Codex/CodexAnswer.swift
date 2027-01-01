import Foundation

/// The actionable identity includes the original question index. An index
/// into the visible cards or a filtered list of choices is never enough.
struct CodexAnswerTarget: Equatable {
    struct Key: Hashable {
        let thread, turn, question: String
    }
    let key: Key
    let form: CodexQuestionForm

    init?(_ row: Row) {
        guard row.s == 2, let live = row.live, live.provider == .codex, live.client == .desktop,
              live.phase == .question, let item = live.asyncQuestion, let form = item.form,
              form.reference == item.id, UUID(uuidString:live.nativeID) != nil,
              let turn = live.turnID, UUID(uuidString:turn) != nil else { return nil }
        key = Key(thread:live.nativeID,turn:turn,question:item.id)
        self.form = form
    }
}

struct CodexAnswer {
    enum Input { case option(Int), text(String) }
    enum Status {
        case sending, submitted, uncertain, changed, unavailable, tooLong
        var locked: Bool {
            switch self {
            case .sending, .submitted, .uncertain, .changed: return true
            case .unavailable, .tooLong: return false
            }
        }
        var message: String {
            switch self {
            case .sending: return "正在发送…"
            case .submitted: return "已提交，等待 Codex 同步"
            case .uncertain: return "未收到确认，请在 Codex 核对"
            case .changed: return "问题已变化，请在 Codex 核对"
            case .unavailable: return "未发送，请重试或在 Codex 回答"
            case .tooLong: return "内容过长，请缩短或在 Codex 回答"
            }
        }
    }
    let target: CodexAnswerTarget
    let value: String

    init?(_ target: CodexAnswerTarget, _ input: Input) {
        self.target = target
        switch input {
        case .option(let i):
            guard target.form.options.indices.contains(i) else { return nil }
            value = target.form.options[i]
        case .text(let text):
            value = text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
        }
    }

    private func parameters() throws -> [String:Any] {
        let form = target.form
        let ref: [Any] = ["request_user_input_async",form.callID,form.index]
        let id = try JSONSerialization.data(withJSONObject:ref,options:.withoutEscapingSlashes)
        let replies = [["questionItemId":String(decoding:id,as:UTF8.self),"question":form.title,"answer":value]]
        let data = try JSONSerialization.data(withJSONObject:replies)
        let text = CodexQuestions.replyTag + "\n" + String(decoding:data,as:UTF8.self) + "\n</send_user_message_question_reply>"
        let input: [String:Any] = ["type":"text","text":text,"text_elements":[Any]()]
        return ["threadId":target.key.thread, "expectedTurnId":target.key.turn,
                "clientUserMessageId":UUID().uuidString.lowercased(), "input":[input]]
    }

    // Enforce the same current-account and native-desktop boundary as the rail
    // again, after the server checks. An old card is not proof of a live wait.
    func current(in home: URL, request: CodexAppServer.Request? = nil) throws -> Bool {
        let key = target.key
        let server=CodexAppServer(home:home,request:request)
        defer {server.finish()}
        do {
            guard let row=try server.current(key.thread),
                  ["codex desktop","codex_work_desktop"].contains((row["originator"] as? String ?? "").lowercased()),
                  row["source"] as? String=="vscode", !(row["parentThreadId"] is String),
                  !(row["attachedToThreadId"] is String),
                  CodexSessionAdmission.userCreated(row["threadSource"] as? String),
                  let status=row["status"] as? [String:Any],status["type"] as? String=="active",
                  (status["activeFlags"] as? [String])?.isEmpty==true else {return false}
            let page = try server.latestPage(key.thread)
            // A partial page is useful for display but cannot prove the form
            // is still open. Do not let a stale local form undo this decision.
            return page.complete && page.turn.id == key.turn && page.turn.phase == .running
                && page.turn.asyncQuestions.isOpen(target.form, at: Date())
        } catch {
            // Preserve the previous local preflight for unsupported read methods.
        }
        let catalog = CodexCatalog(home:home)
        guard let record = try catalog.load().first(where: { $0.id == key.thread && $0.nativeDesktop }),
              let page = try CodexHistory(home:home)?.latest(key.thread),
              page.id == key.turn, page.phase == .running else { return false }
        var questions = page.asyncQuestions
        let event = CodexRollout().read(record.rollout)
        if event.id == key.turn {
            guard !event.phase.isWaiting, !event.phase.isTerminal else { return false }
            questions.merge(event.asyncQuestions)
        }
        return questions.isOpen(target.form,at:Date())
    }

    // Called once, only for an explicit user selection or submission. The
    // polling connection remains read-only and never waits on an answer.
    func submit(home: URL) -> Status {
        do {
            let socket = try CodexControlSocket(home:home,desktop:true,timeout:2)
            defer { socket.closeConnection() }
            _ = try socket.call("initialize", [
                "clientInfo":["name":"kajo-answer","version":"1"],
                "capabilities":["experimentalApi":true,"requestAttestation":false]
            ])
            try socket.send(["method":"initialized","params":[String:Any]()])
            return submit(request:socket.call, current:{ try self.current(in:home) })
        } catch { return .unavailable }
    }

    func submit(request: CodexTUI.Request, current: () throws -> Bool) -> Status {
        let key = target.key, form = target.form
        let args: [String:Any]
        do {
            args = try parameters()
            let packet: [String:Any] = ["id":5,"method":"turn/steer","params":args]
            guard try JSONSerialization.data(withJSONObject:packet).count <= Int(UInt16.max) else { return .tooLong }
            let metadata = try request("thread/read",["threadId":key.thread,"includeTurns":false])
            guard let thread = metadata["thread"] as? [String:Any], thread["id"] as? String == key.thread,
                  thread["canAcceptDirectInput"] as? Bool == true,
                  let status = thread["status"] as? [String:Any], status["type"] as? String == "active",
                  (status["activeFlags"] as? [String])?.isEmpty == true else { return .changed }
            let page = try request("thread/items/read",["threadId":key.thread,"turnId":key.turn,"itemIds":[form.callID]])
            guard let rows = page["data"] as? [[String:Any]], rows.count == 1,
                  rows[0]["turnId"] as? String == key.turn, let item = rows[0]["item"] as? [String:Any],
                  item["type"] as? String == "agentMessage", item["delivery"] as? String == "async",
                  item["id"] as? String == form.callID, let items = item["questions"] as? [Any],
                  items.indices.contains(form.index),
                  CodexQuestionForm(callID:form.callID,index:form.index,item:items[form.index]) == form
            else { return .changed }
            // Queued answers can precede their appearance in the history.
            let queue = try request("thread/queue/list",["threadId":key.thread,"limit":100])
            guard let pending = queue["data"] as? [[String:Any]],
                  queue["nextCursor"] == nil || queue["nextCursor"] is NSNull else { return .unavailable }
            var questions = CodexQuestions()
            let now = Date()
            questions.add(id:form.callID,items:items,at:now)
            for entry in pending {
                guard let parts = entry["input"] as? [[String:Any]] else { return .unavailable }
                for part in parts where part["type"] as? String == "text" {
                    guard let text = part["text"] as? String else { return .unavailable }
                    questions.answer(text,at:now,queued:true)
                }
            }
            guard questions.isOpen(form,at:now), try current() else { return .changed }
        } catch { return .unavailable }
        // A disconnect after writing is ambiguous. Never retry or create a
        // successor turn; a second steer can be accepted even with the same ID.
        guard let result = try? request("turn/steer",args),
              result["turnId"] as? String == key.turn else { return .uncertain }
        return .submitted
    }
}

/// Main-thread state shared by all displays. Retain identifiers and delivery
/// state only, including while switching decks or another request takes priority.
final class CardAnswers {
    typealias Send = (CodexAnswer, @escaping (CodexAnswer.Status) -> Void) -> Void
    var send: Send?
    var changed: (() -> Void)?
    private var states = [CodexAnswerTarget.Key:(status:CodexAnswer.Status, expiry:Date)]()

    func status(for target: CodexAnswerTarget) -> CodexAnswer.Status? {
        states[target.key]?.status
    }

    // Only preflight rejections can be forgotten when the question leaves
    // the feed (for example, a queued reply that the user later withdraws).
    func reconcile(_ rows: [Row]) {
        guard !states.isEmpty else { return }
        let now = Date()
        let visible = Set(rows.compactMap { CodexAnswerTarget($0)?.key })
        states = states.filter { key, state in
            guard state.expiry > now else { return false }
            switch state.status {
            case .sending, .submitted, .uncertain: return true
            default: return visible.contains(key)
            }
        }
    }

    func submit(_ answer: CodexAnswer) {
        let now = Date()
        states = states.filter { $0.value.expiry > now }
        let key = answer.target.key
        guard let send, states[key]?.status.locked != true else { return }
        states[key] = (.sending,now.addingTimeInterval(AgentPhase.waitWindow))
        changed?()
        send(answer) { [weak self] result in
            guard let self, self.states[key]?.status == .sending else { return }
            self.states[key]?.status = result
            self.changed?()
        }
    }
}
