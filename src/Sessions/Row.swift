import Foundation

struct Row:Decodable,Equatable {
  let id,title,dir:String
  let s,a,wait:Int
  var minutes:Int?=nil,age:Int?=nil
  var live:LiveDetail?=nil
  var suppressArrival:Bool?=nil
  // Live-only. Simulated input and saved layouts do not carry session history.
  var replyStream:ReplyStream?=nil
  private enum CodingKeys:String,CodingKey {
    case id,title,dir,s,a,wait,minutes,age,live,suppressArrival,project,viewedState
  }
  static let agentNames=AgentProvider.allCases.map(\.rawValue)
  var project:ProjectBinding?=nil
  var agent:String {project?.agent ?? (Self.agentNames.indices.contains(a) ? Self.agentNames[a] : Self.agentNames[0])}
  var indexedOnly:Bool {project != nil && live == nil}
  var viewedState:Int?=nil
  var status:String {indexedOnly ? "仅项目索引":live != nil && s==8 ? (live?.phase == .unknown ? "状态未知":"最近会话"):["待审批","待接入","待回答","失败","完成未读","执行中 · 有进展","执行中","状态未知","最近查看"][s]}
  var blue:Bool { s == 4 }
  var folder:String {
    if let project {return project.name}
    if live != nil {return ""}
    let folder=dir.hasSuffix("工作台") ? dir : (dir as NSString).lastPathComponent
    return folder
  }
  var origin:String { folder.isEmpty ? (liveSource ?? agent) : (liveSource ?? agent)+" · "+folder }
  var urgent:Bool {s<4}
  var liveSource:String? {
    if let source=project?.source {return source}
    guard let live else{return nil}
    return live.provider.rawValue + (live.client == .desktop ? " Desktop":" CLI")
  }
  var liveMessage:String {
    guard let live else{return ""}
    return live.message.trimmingCharacters(in:.whitespacesAndNewlines)
  }
}
struct Feed:Decodable {
  let visible:[Row]
  let dark,closed,replace,slow:Bool
  var agent:Int?=nil
  // Only local projections carry the shared index. The simulator supplies rows.
  var preparedFolders:SessionFolders?=nil
  private enum CodingKeys:String,CodingKey {case visible,dark,closed,replace,slow,agent}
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
