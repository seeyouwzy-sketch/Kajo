import Foundation

enum ReminderLevel: String, Codable, CaseIterable {
  case quiet, focus, standard, strong
  var title: String {
    switch self {
    case .quiet: return "静默"
    case .focus: return "专注"
    case .standard: return "标准"
    case .strong: return "强烈"
    }
  }
  var explanation: String {
    switch self {
    case .quiet: return "仅更新状态和计数，不播放主动提醒光效。"
    case .focus: return "仅待审批、待回答和失败等需要介入的事件亮边。"
    case .standard: return "保留运行和完成光效，需要介入时加强提醒。"
    case .strong: return "增强屏幕边缘光效和需要介入时的提醒。"
    }
  }
}

enum RecentRange: Int, Codable, CaseIterable {
  case hour = 1, sixHours = 6, day = 24, threeDays = 72, unlimited = 0
  var title: String {
    switch self {
    case .threeDays: return "3 天"
    case .unlimited: return "不限时间"
    default: return "\(rawValue) 小时"
    }
  }
  func includes(_ row: Row) -> Bool {
    self == .unlimited || (row.age ?? row.wait) < rawValue * 60
  }
}

extension Row {
  // Manager-only rows already use the canonical provider key. Keep the raw
  // row ID for opening the client, even when its UUID spelling is different.
  var preferenceID:String {
    guard let live,let key=SessionBinding.canonical(live.nativeID),key != live.nativeID else{return id}
    return "\(live.provider.rawValue)/\(key)"
  }

  var searchLabels: [String] { [title, folder, project?.source ?? ""] + taskLabels }

  func matchesSnapshot(_ term: String) -> Bool {
    searchLabels.contains { $0.localizedStandardContains(term) } ||
      live?.prompt?.localizedStandardContains(term) == true ||
      live?.message.localizedStandardContains(term) == true
  }
}

// Use the same provider-scoped identity as the live feed. No copied session data.
struct SessionPreferences: Codable, Equatable {
  var reminders: ReminderLevel = .standard
  var recentRange: RecentRange = .day
  private(set) var bookmarks: [String] = []
  private(set) var blocked: Set<String> = []

  init() {}

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    reminders = try values.decodeIfPresent(ReminderLevel.self, forKey: .reminders) ?? .standard
    recentRange = try values.decodeIfPresent(RecentRange.self, forKey: .recentRange) ?? .day
    // A legacy mute never meant consent to hide a conversation.
    blocked = try values.decodeIfPresent(Set<String>.self, forKey: .blocked) ?? []
    let saved = try values.decodeIfPresent([String].self, forKey: .bookmarks) ?? []
    var seen=blocked
    for id in saved {
      let parts=id.split(separator:"/",maxSplits:1)
      let key:String
      if parts.count==2,AgentProvider(rawValue:String(parts[0])) != nil,
         !parts[1].hasPrefix("opaque-"),let canonical=SessionBinding.canonical(String(parts[1])) {
        key="\(parts[0])/\(canonical)"
      } else {key=id}
      if seen.insert(key).inserted {bookmarks.append(key)}
    }
  }

  mutating func toggleBookmark(_ id: String) {
    guard !blocked.contains(id) else { return }
    if bookmarks.contains(id) { bookmarks.removeAll { $0 == id } }
    else { bookmarks.insert(id, at: 0) }
  }
  mutating func block(_ id: String) {
    blocked.insert(id)
    bookmarks.removeAll { $0 == id }
  }
  mutating func unblock(_ id: String, restoringBookmarkAt index: Int? = nil) {
    guard blocked.remove(id) != nil, let index else { return }
    bookmarks.insert(id, at: min(index, bookmarks.count))
  }
  func allowsReminder(for row: Row) -> Bool {
    reminders != .quiet && (reminders != .focus || row.urgent) &&
      (blocked.isEmpty || !blocked.contains(row.preferenceID))
  }
  func markedRows(in rows: [Row]) -> [Row] {
    guard !bookmarks.isEmpty else { return [] }
    var byID = Dictionary(rows.map { ($0.preferenceID, $0) },uniquingKeysWith:{ first,_ in first })
    return bookmarks.compactMap { byID.removeValue(forKey: $0) }
  }
  func recentRows(in rows: [Row], query: String = "") -> [Row] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return rows.filter { row in
      guard row.s == 8 else { return false }
      if term.isEmpty { return recentRange.includes(row) }
      return row.matchesSnapshot(term)
    }.sorted { $0.wait < $1.wait }
  }

  static func read(from file: URL) -> Self {
    guard let data = try? Data(contentsOf: file),
          let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    return decoded
  }
  func save(to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: file, options: .atomic)
  }
}

extension Feed {
  // All windows, history search and project listings start from this same snapshot.
  func excluding(_ blocked: Set<String>, reapplying: Bool = false) -> Feed {
    guard !blocked.isEmpty || reapplying else { return self }
    let rows = blocked.isEmpty ? visible : visible.filter { !blocked.contains($0.preferenceID) }
    return Feed(visible: rows, dark: dark, closed: closed, replace: !reapplying && replace,
                slow: slow, agent: agent, preparedFolders: rows.count == visible.count ? preparedFolders : SessionFolders(rows))
  }
}
