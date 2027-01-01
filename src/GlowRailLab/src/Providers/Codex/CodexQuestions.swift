import Foundation
import SQLite3

struct CodexQuestionForm: Equatable, Codable {
    let callID: String
    let index: Int
    let title: String
    let options: [String]
    var reference: String { "\(callID)/\(index)" }

    // A label must describe exactly what the click will send. Unknown or
    // malformed shapes stay visible as read-only questions in the deck.
    init?(callID: String, index: Int, item: Any) {
        guard !callID.isEmpty, index >= 0, let fields = item as? [String:Any],
              let raw = fields["title"] as? String, raw.count <= 4000,
              !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              sanitizeVisibleText(raw) == raw.trimmingCharacters(in:.whitespacesAndNewlines) else { return nil }
        var choices = [String]()
        if let options = fields["options"], !(options is NSNull) {
            guard let values = options as? [String], values.allSatisfy({ value in
                let trimmed = value.trimmingCharacters(in:.whitespacesAndNewlines)
                return !trimmed.isEmpty && sanitizeVisibleText(value) == trimmed
            }) else { return nil }
            choices = values
        }
        self.callID = callID
        self.index = index
        title = raw
        options = choices
    }
}

/// One turn's structured user-facing questions. The tool acknowledgement only
/// confirms delivery. An answer names the message and an index within it.
struct CodexQuestions {
    static let replyTag = "<send_user_message_question_reply>"
    private static let endTag = "</send_user_message_question_reply>"
    private var questions = [AsyncQuestion]()
    private var answers = [String: Date]()

    private static func title(_ raw: String) -> String {
        sanitizeVisibleText(String(raw.prefix(4000)))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // Keep the original positions even if one entry is malformed. Never use
    // the title as an identity, or infer a request from ordinary message text.
    mutating func add(id: String?, items: [Any], at date: Date?) {
        guard let id, !id.isEmpty, let date else { return }
        for (index, item) in items.enumerated() {
            guard let raw = (item as? [String: Any])?["title"] as? String else { continue }
            let title = Self.title(raw)
            guard !title.isEmpty else { continue }
            insert(AsyncQuestion(id: "\(id)/\(index)", title: title, askedAt: date,
                form:CodexQuestionForm(callID:id,index:index,item:item)))
        }
    }

    private mutating func insert(_ question: AsyncQuestion) {
        if let i = questions.firstIndex(where: { $0.id == question.id }) {
            if questions[i].askedAt > question.askedAt { questions[i] = question }
        } else {
            questions.append(question)
        }
    }

    mutating func answer(_ text: String, at date: Date?, queued: Bool = false) {
        guard text.contains(Self.replyTag) else { return }
        let wrapped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let date, wrapped.hasPrefix(Self.replyTag), wrapped.hasSuffix(Self.endTag) else { return }
        let json = wrapped.dropFirst(Self.replyTag.count).dropLast(Self.endTag.count)
        guard let replies = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else { return }
        for reply in replies {
            guard let entry = reply as? [String: Any], entry["answer"] is String,
                  let raw = entry["questionItemId"] as? String,
                  let key = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Any],
                  key.count == 3, key[0] as? String == "request_user_input_async",
                  let id = key[1] as? String, !id.isEmpty,
                  let n = key[2] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let index = n as? Int, index >= 0 else { continue }
            let reference = "\(id)/\(index)"
            // Queued input is scoped to a thread, not a turn. Require the
            // current question as well as its original call ID and index.
            if queued {
                guard let prompt = entry["question"] as? String else { continue }
                let title = Self.title(prompt)
                guard questions.contains(where: { $0.id == reference && $0.title == title }) else { continue }
            }
            answers[reference] = max(date, answers[reference] ?? .distantPast)
        }
    }

    // A tail may contain just the reply, while the page still contains just
    // the question (or vice versa). Union both before selecting a reminder.
    mutating func merge(_ other: Self) {
        for question in other.questions { insert(question) }
        mergeAnswers(other)
    }

    mutating func mergeAnswers(_ other: Self) {
        answers.merge(other.answers, uniquingKeysWith: max)
    }

    func answered(_ question: AsyncQuestion) -> Bool {
        (answers[question.id] ?? .distantPast) >= question.askedAt
    }

    // A matching turn/steer acknowledgement is scoped to this one form.
    // It can arrive well before a busy desktop writes its user message.
    mutating func submitted(_ form: CodexQuestionForm, at now: Date) {
        guard let original = questions.first(where: { $0.form == form }) else { return }
        answers[original.id] = max(now,original.askedAt)
    }

    func isOpen(_ form: CodexQuestionForm, at now: Date) -> Bool {
        questions.contains { item in
            item.form == form && !answered(item) &&
                AgentPhase.question.verifiedWait(since:item.askedAt,now:now).isWaiting
        }
    }

    func pending(at now: Date) -> AsyncQuestion? {
        questions.lazy.filter {
            !answered($0) &&
                AgentPhase.question.verifiedWait(since: $0.askedAt, now: now).isWaiting
        }.min { $0.askedAt < $1.askedAt }
    }

    // A desktop reply may still be queued while the current turn is busy.
    // Project it for this scan only. If withdrawn, the question is open again.
    func pending(at now: Date, desktopThread id: String, queue: ReadOnlySQLiteConnection?) -> AsyncQuestion? {
        guard let first = pending(at: now) else { return nil }
        guard let queue else { return first }
        guard (try? SQLitePolicy.verify(queue.handle,.queue,queue.url)) != nil else { return first }
        let sql = """
            SELECT q.created_at_ms, json_extract(p.value,'$.text')
            FROM queued_items q, json_each(CASE WHEN json_valid(q.payload_json)
                THEN q.payload_json END,'$.UserInput.content') p
            WHERE q.thread_id=?1 AND q.created_at_ms BETWEEN ?2 AND ?3
              AND instr(q.payload_json,'send_user_message_question_reply')>0
              AND json_valid(q.payload_json)
              AND json_type(q.payload_json,'$.UserInput.client_id')='text'
              AND length(json_extract(q.payload_json,'$.UserInput.client_id'))>0
              AND p.type='object' AND json_extract(p.value,'$.type')='text'
              AND json_type(p.value,'$.text')='text'
            """
        var statement: OpaquePointer?
        guard SQLitePolicy.prepare(queue.handle,sql,-1,&statement,nil) == SQLITE_OK,
              let statement else { return first }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement,1,id,-1,unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        sqlite3_bind_double(statement,2,floor(first.askedAt.timeIntervalSince1970 * 1000))
        sqlite3_bind_double(statement,3,now.timeIntervalSince1970 * 1000)
        var visible = self
        while true {
            switch SQLitePolicy.step(statement) {
            case SQLITE_ROW:
                guard let bytes = sqlite3_column_text(statement,1) else { continue }
                let date = Date(timeIntervalSince1970:sqlite3_column_double(statement,0)/1000)
                visible.answer(String(cString:bytes),at:date,queued:true)
            case SQLITE_DONE: return visible.pending(at:now)
            default: return first
            }
        }
    }
}
