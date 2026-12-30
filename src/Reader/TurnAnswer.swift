import Foundation

// A reader belongs to one public turn on one display. Neither the poller's
// bounded tail nor the search cache is widened when the reader opens.
struct TurnAnswer: Equatable {
  typealias Part = ReplyStream.Message
  let parts:[Part]
  let partial:Bool
  var text:String {parts.map(\.text).joined(separator:"\n\n")}

  init(_ parts:[Part],partial:Bool) {
    self.parts=parts
    self.partial=partial
  }

  init(snapshot row:Row) {
    if let messages=row.replyStream?.messages,!messages.isEmpty {
      parts=messages
    } else if !row.liveMessage.isEmpty {
      parts=[Part(id:row.live?.messageID ?? "",text:row.liveMessage)]
    } else {parts=[]}
    partial=true
  }

  // A stale page must not replace newer text, or attach another message
  // just because it has the same timestamp.
  func matches(_ row:Row)->Bool {
    guard let last=parts.last,let live=row.live,!live.message.isEmpty else{return false}
    if let id=live.messageID,!id.isEmpty,!last.id.isEmpty,id != last.id {return false}
    if last.text==live.message {return true}
    let minimum = live.provider == .zcode ? 512 : 2000
    guard live.message.utf16.count >= minimum else {return false}
    let tail = live.provider == .antigravity || live.provider == .kimi ||
      (live.provider == .grok && live.client == .cli)
    return last.text.hasPrefix(live.message) || (tail && last.text.hasSuffix(live.message))
  }

  func updating(_ tail:TurnAnswer,previous:TurnAnswer)->TurnAnswer {
    guard let first=tail.parts.first,!first.id.isEmpty,
          let start=parts.firstIndex(where:{$0.id==first.id}) else{return tail}
    // Preserve full older messages across bounded snapshots, but never keep
    // a stale suffix when the provider shortens or corrects its own output.
    var combined=Array(parts.prefix(start))
    for (index,item) in tail.parts.enumerated() {
      let old=start+index
      if parts.indices.contains(old),parts[old].id==item.id,previous.parts.contains(item) {
        combined.append(parts[old])
      } else {combined.append(item)}
    }
    return TurnAnswer(combined,partial:partial)
  }

  static func fromHistory(_ doc:HistoryDocument,key:String) -> TurnAnswer? {
    guard let item=doc.turns.first(where:{$0.key==key}) else{return nil}
    let lines=item.replies.isEmpty ? item.questions:item.replies
    guard !lines.isEmpty else{return nil}
    return TurnAnswer(lines.map{Part(id:"",text:$0)},partial:doc.partial || doc.fragments)
  }

  static func read(_ row:Row,cancelled:@escaping ()->Bool) -> TurnAnswer? {
    guard !cancelled(),let live=row.live,!live.phase.isWaiting,
          let turn=live.historyTurnID ?? live.turnID,!turn.isEmpty else{return nil}
    if live.provider == .codex {
      return codex(row,live:live,turn:turn,home:codexHome(),cancelled:cancelled)
    }
    guard live.provider != .trae,
          let candidate=historical(row,key:turn,cancelled:cancelled),candidate.matches(row) else{return nil}
    return candidate
  }

  static func historical(_ row:Row,key:String,cancelled:@escaping ()->Bool) -> TurnAnswer? {
    guard !cancelled(),let live=row.live,
          let reader=AdapterRegistry.makeAdapter(named:live.provider.rawValue) as? HistoryReading else{return nil}
    if let codex=reader as? CodexAdapter,let project=row.project {
      codex.projectManagers=[live.nativeID.lowercased():Set(project.managers.map{$0.rawValue.lowercased()})]
    }
    var answer:TurnAnswer?
    let batch=HistoryBatch(sessions:[live.nativeID:live],cancelled:cancelled) { id,doc in
      guard id==live.nativeID,!cancelled() else{return}
      answer=fromHistory(doc,key:key)
    }
    try? reader.readHistory(batch)
    return answer
  }

  static func codex(_ row:Row,live:LiveDetail,turn:String,home:URL,cancelled:()->Bool)->TurnAnswer? {
    let managers=Set((row.project?.managers ?? []).map{$0.rawValue.lowercased()})
    let scope=managers.isEmpty ? [:]:[live.nativeID.lowercased():managers]
    guard !cancelled() else{return nil}
    let server=CodexAppServer(home:home)
    defer {server.finish()}
    do {
      if try server.current(live.nativeID) != nil {
        let value=try server.replies(live.nativeID,turn:turn,cancelled:cancelled)
        if value.matches(row) {return value}
      }
    } catch is CancellationError {return nil}
    catch { /* Older history stores can lack item pagination. */ }
    guard !cancelled(), SQLitePolicy.allowed, let records=try? CodexCatalog(home:home).load(managers:scope),!cancelled(),
          let record=records.first(where:{$0.id==live.nativeID && $0.client==live.client}) else{return nil}
    if let history=try? CodexHistory(home:home),
       let items=try? history.publicReplies(record.id,turnID:turn,cancelled:cancelled) {
      let result=TurnAnswer(items,partial:false)
      if result.matches(row) {return result}
    }
    guard !cancelled(),SQLitePolicy.allowed else{return nil}
    let event=CodexRollout(expandedTurn:turn).read(record.rollout)
    guard event.id==turn,!event.phase.isWaiting else{return nil}
    let result=TurnAnswer(event.replies.messages,partial:true)
    return result.matches(row) ? result:nil
  }
}
