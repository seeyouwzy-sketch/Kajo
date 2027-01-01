import AppKit

// A search owns a field, a serial reader and ephemeral hits. Only its host
// decides which rows can be searched or opened. No results are shared by panels.
class SessionSearch: NSObject, NSTextFieldDelegate, NSViewToolTipOwner {
  let field: NSTextField
  private let source: HistoryWorker.Scope
  private let tipFrame: CGRect
  var onChange: ((_ newQuery: Bool) -> Void)?
  var onCancel: (() -> Void)?
  private let queue = OperationQueue()
  private var pending: DispatchWorkItem?
  private var statusTip: NSView.ToolTipTag?
  private var generation = 0
  private var scope = [String: LiveDetail]()
  private var snapshotIDs = Set<String>()
  private var titles = [String: [String]]()
  private var results = [String: HistoryResult]()
  private var selected = [String: String]()
  private(set) var term = ""
  private(set) var loading = false
  var worker: HistoryWorker?

  init(source: HistoryWorker.Scope, frame: CGRect, tipFrame: CGRect, worker: HistoryWorker?) {
    self.source = source
    self.field = NSTextField(frame: frame)
    self.tipFrame = tipFrame
    self.worker = worker
    super.init()
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.font = .systemFont(ofSize: 15)
    field.delegate = self
  }
  func controlTextDidChange(_ obj: Notification) {
    if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
    onChange?(true)
  }

  deinit { cancel() }

  func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
            userData data: UnsafeMutableRawPointer?) -> String {
    loading ? "正在搜索历史消息" : field.toolTip ?? ""
  }

  func cancel() {
    generation += 1
    pending?.cancel()
    pending = nil
    queue.cancelAllOperations()
    loading = false
    field.toolTip = nil
    if let statusTip { field.superview?.removeToolTip(statusTip); self.statusTip = nil }
  }

  func matching(_ candidates: [Row]) -> [Row] {
    let next = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if next != term, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
      term = next
      selected.removeAll()
      results.removeAll()
      scope.removeAll()
      titles.removeAll()
      snapshotIDs.removeAll()
      cancel()
    }
    guard !term.isEmpty else { return candidates }
    let current = Dictionary(uniqueKeysWithValues: candidates.compactMap { row in row.live.map { (row.id, $0) } })
    let names = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.searchLabels) })
    if current != scope || names != titles {
      titles = names
      snapshotIDs = Set(candidates.filter { $0.matchesSnapshot(term) }.map(\.id))
      // Progress updates must not starve a long scan. Finish the current pass
      // for the same sessions, then re-evaluate the latest snapshot on completion.
      // A changed target set or query cancels the old reader immediately.
      func sameSession(_ id: String) -> Bool {
        guard let old = scope[id], let new = current[id] else { return false }
        return old.provider == new.provider && old.nativeID == new.nativeID && old.client == new.client
      }
      if current != scope && (!loading || current.count != scope.count || !current.keys.allSatisfy(sameSession)) {
        cancel()
        results = results.filter { sameSession($0.key) }
        selected = selected.filter { sameSession($0.key) }
        scope = current
        if let worker, !current.isEmpty {
          schedule(candidates, worker: worker)
        }
      }
    }
    return candidates.filter { snapshotIDs.contains($0.id) || results[$0.id]?.hits.isEmpty == false }
  }

  private func schedule(_ rows: [Row], worker: HistoryWorker) {
    let request = generation, query = term, source = self.source
    loading = true
    statusTip = field.superview?.addToolTip(tipFrame,owner:self,userData:nil)
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.generation == request else { return }
      let job = BlockOperation()
      job.addExecutionBlock { [weak job, weak self] in
        worker.search(rows: rows, term: query, scope: source, cancelled: { [weak job] in job?.isCancelled != false }) {
          [weak self] changes, finished in
          DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == request else { return }
            // A batch with no new matches need not interrupt a scroll.
            let redraw = finished || changes.contains { id, value in
              !value.hits.isEmpty || self.results[id]?.hits.isEmpty == false
            }
            self.results.merge(changes) { _, new in new }
            guard redraw else { return }
            self.loading = !finished
            if finished, let tip = self.statusTip {
              self.field.superview?.removeToolTip(tip)
              self.statusTip = nil
            }
            self.onChange?(false)
          }
        }
      }
      self.queue.addOperation(job)
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }

  func focus(_ row: Row) -> SearchFocus? {
    guard !term.isEmpty else { return nil }
    let matches = results[row.id]
    let hits = matches?.hits ?? []
    let index = selected[row.id].flatMap { key in hits.firstIndex { $0.key == key } } ?? 0
    return SearchFocus(term: term, hit: hits.isEmpty ? nil : hits[index],
                       index: index, count: hits.count, fragments: matches?.fragments == true)
  }

  func advance(_ row: Row, by offset: Int) -> Bool {
    guard let focus = focus(row), focus.count > 1, let hits = results[row.id]?.hits else { return false }
    selected[row.id] = hits[(focus.index + offset + hits.count) % hits.count].key
    return true
  }

  func enqueueReader(_ job:Operation) {queue.addOperation(job)}

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      if textView.hasMarkedText() { return false }
      onCancel?()
      return true
    }
    return selector == #selector(NSResponder.insertNewline(_:))
  }
}
