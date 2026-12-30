import Foundation

/// In-memory, process-local search fallback. Retain only public turns received
/// during this run, and require the visible session's current turn as an anchor.
final class HookHistory {
  static let live = HookHistory()
  private let lock = NSLock()
  private struct Item {
    let session: String
    let turn: String
    let prompt: String?
    let answer: String?
    let time: Date
  }
  private var tail = [Item]()

  func update(
    _ provider: AgentProvider, _ session: String, turn: String,
    prompt: String?, answer: String?, time: Date
  ) {
    let key = provider.rawValue + "/" + session
    lock.withLock {
      tail.removeAll { $0.session == key && $0.turn == turn }
      tail.append(Item(session: key, turn: turn, prompt: prompt, answer: answer, time: time))
      if tail.count > 512 { tail.removeFirst(tail.count - 512) }
    }
  }

  func discard(_ provider: AgentProvider, _ session: String, turn: String) {
    let key = provider.rawValue + "/" + session
    lock.withLock { tail.removeAll { $0.session == key && $0.turn == turn } }
  }

  func remove(_ provider: AgentProvider, _ session: String) {
    let key = provider.rawValue + "/" + session
    lock.withLock { tail.removeAll { $0.session == key } }
  }

  func document(_ detail: LiveDetail) -> HistoryDocument? {
    let key = detail.provider.rawValue + "/" + detail.nativeID
    let entries = lock.withLock { tail.filter { $0.session == key } }
    guard let last = entries.last, last.turn == detail.turnID else { return nil }
    let doc = HistoryDocument()
    for item in entries {
      doc.add(item.turn, question: item.prompt, reply: item.answer, at: item.time)
    }
    guard !doc.turns.isEmpty else { return nil }
    // A hook never promises that older turns or the entire response exist.
    doc.partial = true
    return doc
  }
}
