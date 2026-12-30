import Foundation

struct CodexTurn {
  let id:String?
  let phase:AgentPhase
  let message:String
  let started:Date?
  let updated:Date?
  var prompt:String? = nil
  var requestedAt:Date? = nil
  var requestID:String? = nil
  var summary:String? = nil
  var isFinal=false
  var asyncQuestions=CodexQuestions()
  var messageID:String? = nil
  var replies = ReplyStream()

  // Both sources expose a separate, user-facing summary. Never fall back to
  // content, text or encrypted_content on the reasoning item itself.
  static func publicSummary(_ raw:String)->String? {
    let text=sanitizeVisibleText(String(raw.prefix(2048)))
      .replacingOccurrences(of:"**",with:"")
      .split(whereSeparator:\.isWhitespace).joined(separator:" ")
    return text.isEmpty ? nil:String(text.prefix(512))
  }
}

/// Incremental reader for one Codex JSONL rollout. It keeps only a bounded tail
/// and visible text for the current turn. Never project tool output or raw reasoning.
final class CodexRollout {
  private var offset:UInt64=0
  private var pending=Data()
  private var resourceID:AnyHashable?
  private var initialized=false
  private var lastID:String?
  private var retiredTurns=Set<String>()
  private var phase:AgentPhase = .unknown
  private struct Request {
    let id: String?
    let phase: AgentPhase
    let at: Date
  }
  private var requests = [Request]()
  private var resolved = Set<String>()
  private var asyncQuestions=CodexQuestions()
  private var message=""
  private var messageID:String?
  private var replies = ReplyStream()
  private var completedReplies:ReplyStream?
  private var summary:String?
  private var isFinal=false
  private var prompt:String?
  private var started:Date?
  private var updated:Date?
  private var fileModifiedAt:Date?
  private let maxRead=1_048_576
  private let maxLine=2_097_152
  private var tailLimit:UInt64 {expandedTurn == nil ? 262_144:UInt64(maxRead)}
  private var watch: (turn:String, question:AsyncQuestion, source:DispatchSourceFileSystemObject)?

  private let expandedTurn:String?
  init(expandedTurn:String?=nil) { self.expandedTurn=expandedTurn }
  deinit { stopWatching() }

  func stopWatching() {
    watch?.source.cancel()
    watch=nil
  }

  // Use the existing incremental parser on the monitor's serial queue. A
  // filesystem notification only wakes the normal projection for a matched
  // reply; it never clears a card by itself. Polling still covers rotation,
  // absent files and the paginated store.
  func watchAnswer(in url:URL, turn:String, question:AsyncQuestion, on queue:DispatchQueue,
                   refresh:@escaping ()->Void) {
    if watch?.turn==turn,watch?.question==question {return}
    stopWatching()
    let fd=Darwin.open(url.path,O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else{return}
    var info=stat()
    guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_uid == getuid() else {
      Darwin.close(fd);return
    }
    let source=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete],queue:queue)
    source.setCancelHandler {Darwin.close(fd)}
    source.setEventHandler { [weak self] in
      guard let self,let current=self.watch,current.turn==turn,current.question==question else{return}
      if !current.source.data.isDisjoint(with:[.rename,.delete]) {
        self.stopWatching();return
      }
      let event=self.read(url)
      guard event.id==turn,event.asyncQuestions.answered(question) else{return}
      self.stopWatching()
      refresh()
    }
    watch=(turn,question,source)
    source.resume()
  }

  func read(_ url:URL) -> CodexTurn {
    guard let attrs=try? FileManager.default.attributesOfItem(atPath:url.path),
          let size=(attrs[.size] as? NSNumber)?.uint64Value else { reset(); return snapshot() }
    let rid=(try? url.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier).map{AnyHashable(String(describing:$0))}
    let rotated = initialized && ((rid != nil && resourceID != nil && rid != resourceID) || size < offset)
    if !initialized || rotated {
      reset()
      initialized=true
      resourceID=rid
      let start=size > tailLimit ? size-tailLimit : 0
      offset=start
      if start > 0 { pending.removeAll(keepingCapacity:true) }
    } else if rid != nil { resourceID=rid }
    fileModifiedAt=attrs[.modificationDate] as? Date

    guard size > offset, let handle=try? FileHandle(forReadingFrom:url) else { return snapshot() }
    defer { try? handle.close() }
    do { try handle.seek(toOffset:offset) } catch { return snapshot() }
    var remaining=min(size-offset,UInt64(maxRead))
    while remaining > 0 {
      guard let block=try? handle.read(upToCount:min(65_536,Int(remaining))), !block.isEmpty else { break }
      offset += UInt64(block.count); remaining -= UInt64(block.count)
      consume(block)
    }
    return snapshot()
  }

  private func clearRequests() {
    requests.removeAll(keepingCapacity:true)
    resolved.removeAll(keepingCapacity:true)
    asyncQuestions=CodexQuestions()
    summary=nil
    replies=ReplyStream()
    completedReplies=nil
  }

  private func reset() {
    clearRequests()
    isFinal=false
    offset=0; pending.removeAll(keepingCapacity:true); lastID=nil; retiredTurns.removeAll(keepingCapacity:true); initialized=false; resourceID=nil
    phase = .unknown; message=""; messageID=nil; prompt=nil; started=nil; updated=nil; fileModifiedAt=nil
  }

  private func consume(_ data:Data) {
    pending.append(data)
    while let nl=pending.firstIndex(of:10) {
      let line=pending.prefix(upTo:nl)
      if line.count <= maxLine { process(Data(line),position:offset-UInt64(pending.count)) }
      pending.removeSubrange(...nl)
    }
    if pending.count > maxLine { pending.removeAll(keepingCapacity:true) }
  }

  private func process(_ data:Data,position:UInt64) {
    guard let obj=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else { return }
    let outerType=obj["type"] as? String ?? ""
    let payload=obj["payload"] as? [String:Any] ?? [:]
    let date=parseDate(obj["timestamp"])
    let ordinal=(obj["ordinal"] as? NSNumber).map { "ordinal:\($0)" } ?? "offset:\(position)"
    let eventType=outerType == "event_msg" ? (payload["type"] as? String ?? "") : ""
    // A complete user reply can be visible before item_completed. A start
    // marker alone cannot select a turn, change the prompt or clear a wait.
    if eventType == "item_started", let item=payload["item"] as? [String:Any],
       let kind=item["type"] as? String, ["UserMessage","userMessage"].contains(kind) {
      guard let lastID, payload["turn_id"] as? String == lastID else {return}
      absorbItem(item,date:date,ordinal:ordinal)
      return
    }
    // Summaries can enrich an active turn, never establish or advance its identity.
    let completedItem=eventType == "item_completed" ? payload["item"] as? [String:Any]:nil
    if let item=completedItem ?? (outerType == "response_item" ? payload:nil),
       let kind=item["type"] as? String,kind=="reasoning" || kind=="Reasoning" {
      guard let lastID,phase == .running,!isFinal,requests.isEmpty,
            let at=parseDate(payload["completed_at_ms"]) ?? date,at >= (updated ?? .distantPast),
            let parts=item["summary"] as? [Any] else{return}
      for scope in [payload,item] {
        for key in ["turn_id","turnId"] {
          if let id=scope[key] as? String,id != lastID {return}
        }
      }
      for part in parts.reversed() {
        let block=part as? [String:Any]
        let value=block?["type"] as? String == "summary_text" ? block?["text"] as? String:part as? String
        if let value,let visible=CodexTurn.publicSummary(value) {
          summary=visible
          updated=at
          break
        }
      }
      return
    }
    // A response belongs only to a known request in the current turn. It
    // cannot select a different turn or resolve a parallel request.
    if ["serverRequest/resolved","approval_resolved","user_input_resolved",
        "exec_approval_response","request_user_input_response"].contains(eventType) ||
       (outerType == "response_item" && payload["type"] as? String == "function_call_output") {
      if let turn=payload["turn_id"] as? String, turn != lastID { return }
      guard let id=requestID(payload), let index=requests.firstIndex(where:{$0.id==id}),
            (date ?? .distantFuture) >= requests[index].at else { return }
      requests.remove(at:index)
      resolved.insert(id)
      if let date { updated=max(updated ?? date,date) }
      return
    }
    if let id=payload["turn_id"] as? String, id != lastID {
      // Never let a late terminal event from a retired turn clobber the active turn.
      if retiredTurns.contains(id) { return }
      let incomingTime=parseDate(payload["started_at"]) ?? parseDate(payload["completed_at"]) ?? date
      if lastID != nil, eventType != "task_started",
         let currentStart=started ?? updated, let incomingTime, incomingTime <= currentStart {
        retiredTurns.insert(id)
        return
      }
      if let previous=lastID { retiredTurns.insert(previous) }
      clearRequests()
      phase = .unknown; message=""; messageID=nil; isFinal=false; prompt=nil; started=nil; updated=nil; lastID=id
    }

    switch outerType {
    case "event_msg":
      switch eventType {
      case "task_started":
        let when=parseDate(payload["started_at"]) ?? date
        if payload["turn_id"] as? String == nil {
          guard let when, when > (updated ?? .distantPast) else { return }
          if let previous=lastID { retiredTurns.insert(previous) }
          lastID=nil
          clearRequests()
        } else if phase.isTerminal || started != nil { return }
        started=when; updated=when; message=""; messageID=nil; isFinal=false; prompt=nil; phase = .running
      case "user_message":
        if let text=payload["message"] as? String {absorbRequest(text,at:date)}
      case "task_complete":
        let expanded=expandedTurn != nil && expandedTurn==lastID
        let prior=replies
        clearRequests()
        let when=parseDate(payload["completed_at"]) ?? date
        updated=when
        if !isFinal,let lastMsg=(payload["last_agent_message"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !lastMsg.isEmpty {
          message=expanded ? lastMsg:String(lastMsg.prefix(4000))
          messageID=nil
          isFinal=true
        }
        if expanded {
          completedReplies=prior
          if !message.isEmpty,prior.messages.last?.text != sanitizeVisibleText(message) {
            completedReplies?.put(id:messageID ?? ordinal,text:message,keepTurn:true)
          }
        }
        phase = payload["error"] == nil || payload["error"] is NSNull ? .completed : .failed
      case "turn_aborted":
        clearRequests()
        updated=date ?? parseDate(payload["completed_at"]); phase = .interrupted
      default: break
      }
    case "response_item":
      absorbItem(payload,date:date,ordinal:ordinal)
    default: break
    }

    if outerType == "event_msg", (payload["type"] as? String) == "item_completed",
       let item=payload["item"] as? [String:Any] {
      absorbItem(item,date:parseDate(payload["completed_at_ms"]) ?? date,ordinal:ordinal)
    }
  }

  private func requestID(_ item:[String:Any]) -> String? {
    for key in ["request_id","requestId","call_id","callId"] {
      if let id=item[key] as? String, !id.isEmpty { return id }
      if let number=item[key] as? Int { return String(number) }
    }
    return nil
  }

  private func absorbRequest(_ text:String,at date:Date?) {
    guard lastID != nil,!phase.isTerminal else{return}
    if text.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix(CodexQuestions.replyTag) {
      asyncQuestions.answer(text,at:date)
      return
    }
    let request=CardContent.request(text)
    guard !request.isEmpty else{return}
    prompt=request
    summary=nil
  }

  private func absorbItem(_ item:[String:Any],date:Date?,ordinal:String) {
    let type=item["type"] as? String
    if type=="UserMessage" || type=="userMessage" || (type=="message" && item["role"] as? String=="user") {
      guard let lastID, !phase.isTerminal,let parts=item["content"] as? [[String:Any]] else{return}
      if let key=(item["turn_id"] ?? item["turnId"]) as? String,key != lastID {return}
      for part in parts {
        guard let kind=part["type"] as? String,["text","Text","input_text"].contains(kind),
              let text=part["text"] as? String else{continue}
        absorbRequest(text,at:date)
      }
      return
    }
    guard type=="AgentMessage" || (type=="message" && item["role"] as? String=="assistant") else { return }
    let p=item["phase"] as? String ?? ""
    let approval=["awaiting_approval","approval_required"].contains(p)
    if approval || ["awaiting_user_input","user_question","question"].contains(p) {
      guard !phase.isTerminal, lastID != nil, let date, date >= (updated ?? .distantPast) else { return }
      let id=requestID(item)
      if let id, resolved.contains(id) || requests.contains(where:{$0.id==id}) { return }
      requests.removeAll { $0.id == nil }
      requests.append(Request(id:id,phase:approval ? .approval : .question,at:date))
      summary=nil
      updated=date
      phase = .running
      return
    }
    // Suppress internal reasoning and non-user-facing channel variants.
    let visible=["final_answer","final","partial_answer","commentary"].contains(p)
    let asynchronous=item["delivery"] as? String=="async"
    // Codex delivers a question as an async final_answer while work continues.
    // It is neither the turn's final message nor a blocking tool invocation.
    if asynchronous,visible || p.isEmpty,let items=item["questions"] as? [Any],!items.isEmpty {
      guard lastID != nil,!phase.isTerminal else{return}
      asyncQuestions.add(id:item["id"] as? String,items:items,at:date)
      if phase == .unknown,asyncQuestions.pending(at:Date()) != nil {phase = .running}
      return
    }
    guard visible else {return}
    let text=extractText(item["content"])
    guard !text.isEmpty else { return }
    if summary != nil,let date,let updated,date < updated,p != "final_answer",p != "final" {return}
    summary=nil
    isFinal = !asynchronous && (p=="final" || p=="final_answer")
    let expanding=expandedTurn != nil && expandedTurn==lastID
    message=expanding ? text:String(text.prefix(4000))
    messageID=(item["id"] as? String).flatMap{$0.isEmpty ? nil:$0}
    if !phase.isTerminal {
      replies.put(id:messageID ?? ordinal,text:message,keepTurn:expanding)
    }
    if let date {
      // Progress can retire an anonymous phase marker, never a named request.
      requests.removeAll { $0.id == nil && date > $0.at }
      updated=max(updated ?? date,date)
    }
    if let status=item["status"] as? String, ["incomplete","failed","error"].contains(status) { clearRequests(); phase = .failed }
    // A plain function call or message is not evidence of a pending approval/question.
  }

  private func extractText(_ raw:Any?) -> String {
    guard let parts=raw as? [[String:Any]] else { return "" }
    return parts.compactMap { part -> String? in
      guard let type=part["type"] as? String, ["output_text","text","Text"].contains(type),
            let text=part["text"] as? String else { return nil }
      return text
    }.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
  }

  private func parseDate(_ raw:Any?) -> Date? {
    if let n=raw as? NSNumber { let x=n.doubleValue; return Date(timeIntervalSince1970:x > 10_000_000_000 ? x/1000 : x) }
    guard let s=raw as? String else { return nil }
    let f=ISO8601DateFormatter(); f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    return f.date(from:s) ?? ISO8601DateFormatter().date(from:s)
  }

  private func snapshot() -> CodexTurn {
    let now=Date()
    let request=requests.last { $0.phase.verifiedWait(since:$0.at,now:now).isWaiting }
    var shown=request?.phase ?? (requests.isEmpty ? phase : .unknown)
    // A crash or stale task_started record must not look active forever.
    if shown == .running, let modified=fileModifiedAt, now.timeIntervalSince(modified) > 900,
       asyncQuestions.pending(at:now) == nil { shown = .unknown }
    return CodexTurn(id:lastID,phase:shown,message:message,started:started,updated:updated,prompt:prompt,
                     requestedAt:request?.at,requestID:request?.id,summary:shown == .running ? summary:nil,isFinal:isFinal,
                     asyncQuestions:asyncQuestions,messageID:messageID,replies:completedReplies ?? replies)
  }
}
