import AppKit

// Browsing and option clicks never need the keyboard. Only user-initiated
// text editing may make this nonactivating panel key.
final class SessionPanel: NSPanel {
  var editingSearch = false
  var editingAnswer = false
  override var canBecomeKey: Bool { editingSearch || editingAnswer }
  override var canBecomeMain: Bool { false }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if canBecomeKey, let text = firstResponder as? NSTextView,
       event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
      switch event.charactersIgnoringModifiers {
      case "a": text.selectAll(nil)
      case "c": text.copy(nil)
      case "v": text.pasteAsPlainText(nil)
      case "x": text.cut(nil)
      default: return super.performKeyEquivalent(with:event)
      }
      return true
    }
    return super.performKeyEquivalent(with:event)
  }
}

final class RecentSearch: SessionSearch {
  let anchor: String?
  let index: Int
  let pinned: Bool
  private weak var lab: Lab?

  init(_ lab: Lab) {
    self.lab = lab
    anchor = lab.archive.current?.id
    index = lab.archive.index
    pinned = lab.pinned
    super.init(source: .recent, frame: boxAt(76,27,244,24), tipFrame: boxAt(322,27,23,24),
               worker: lab.monitor == nil ? nil : HistoryWorker())
    field.placeholderString = "搜索会话和历史消息 · 不限时间"
    field.setAccessibilityLabel("搜索全部最近会话")
    onChange = { [weak lab, weak self] reset in
      guard let lab, let self, lab.archive.search === self else { return }
      lab.filterRecent(reset: reset)
    }
    onCancel = { [weak lab] in lab?.endSearch() }
  }

  func rows(in visible: [Row], preferences: SessionPreferences) -> [Row] {
    let rows = matching(visible.filter { $0.s == 8 })
    return term.isEmpty ? preferences.recentRows(in: rows) : rows.sorted { $0.wait < $1.wait }
  }

  func step(_ id: String, by offset: Int) {
    guard let lab, lab.archive.search === self, let row = lab.archive.current,
          row.id == id, advance(row, by: offset) else { return }
    lab.archive.update()
  }
}

extension Lab {
  func beginSearch() {
    guard isLive, active == .recent, archive.search == nil, let panel = panel as? SessionPanel else { return }
    hoverWork?.cancel()
    let search = RecentSearch(self)
    archive.search = search
    pinned = true
    archive.addSubview(search.field)
    archive.update()
    panel.editingSearch = true
    panel.makeKey()
    panel.makeFirstResponder(search.field)
  }
  func recentRows(_ preferences: SessionPreferences) -> [Row] {
    archive.search?.rows(in: data.visible, preferences: preferences) ?? preferences.recentRows(in: data.visible)
  }
  func filterRecent(reset: Bool = true, restoring search:RecentSearch? = nil) {
    let rows = recentRows(sessions)
    entry.groups[Lane.recent.rawValue] = rows
    archive.configure(rows,reset:reset)
    if let search {archive.restore(search.anchor,fallback:search.index)}
    archive.update()
    entry.refresh()
  }
  func endSearch() {
    guard let search = archive.search else {return}
    search.cancel()
    archive.search = nil
    search.field.delegate = nil
    panel.makeFirstResponder(nil)
    search.field.removeFromSuperview()
    if panel.isKeyWindow { panel.resignKey() }
    (panel as? SessionPanel)?.editingSearch = false
    pinned = search.pinned
    filterRecent(restoring:search)
    entry.pinned = pinned
  }
}

extension Studio {
  func recentHeader() {
    let palette = ink
    if let search {
      let box = boxAt(36,20,399,38)
      let result = String(items.count)
      let status = search.loading ? "ellipsis" : nil
      bands.place(box,active:true) {
        Mark.draw("magnifyingglass",at:CGPoint(x:58,y:39),size:17,tone:palette.detail)
        if let status { Mark.draw(status,at:CGPoint(x:334,y:39),size:12,tone:palette.muted) }
        textAt(result,344,39,44,13,palette.detail,.medium,.right)
        Mark.draw("xmark.circle.fill",at:CGPoint(x:413,y:39),size:17,tone:palette.muted)
      }
      zones.append((boxAt(394,20,41,38),.closeSearch))
    } else {
      SectionHeader.place(in:bands,lane:.recent,count:items.count,ink:palette,title:"最近会话")
      let box = boxAt(210,20,38,38)
      bands.place(box,active:under == .search) {
        Mark.draw("magnifyingglass",at:CGPoint(x:229,y:39),size:18,tone:palette.title)
      }
      zones.append((box,.search))
    }
    bands.searchHeader(field:search?.field,title:"最近会话",count:String(items.count),result:String(items.count))
  }
}
