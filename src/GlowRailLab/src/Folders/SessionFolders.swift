import Foundation

// Real rows enter this index only through an explicit project binding.
// The simulator has no provider registry and owns its mock paths.
struct SessionFolders {
  private(set) var projects = [ProjectRoot]()
  private(set) var rows = [ProjectRoot:[Row]]()
  private(set) var labels = [ProjectRoot:String]()
  private(set) var projectForID = [String:ProjectRoot]()

  init(_ input:[Row] = [], simulated:Bool = false) {
    for row in input {
      guard projectForID[row.id] == nil,
            let project = row.project?.root ?? (simulated ? ProjectRoot(row.dir,name:row.folder,simulated:true) : nil)
      else {continue}
      if rows[project] == nil {
        projects.append(project)
        labels[project] = project.name
      }
      projectForID[row.id] = project
      rows[project,default:[]].append(row)
    }
    // Only explicitly registered projects with the same name AND root combine.
    // Keep the name visible when disambiguating two different registrations.
    for group in Dictionary(grouping:projects, by:\.name).values where group.count > 1 {
      let parts = group.map { $0.path.split(separator:"/").map(String.init) }
      for i in group.indices {
        var depth = 1
        while depth < parts[i].count && parts.indices.contains(where:{
          $0 != i && parts[$0].suffix(depth).elementsEqual(parts[i].suffix(depth))
        }) {depth += 1}
        let suffix = parts[i].suffix(depth)
        let qualifier = suffix.last == group[i].name ? suffix.dropLast() : suffix
        labels[group[i]] = group[i].name + " · " + (qualifier.isEmpty ? "/" : qualifier.joined(separator:"/"))
      }
    }
  }

  static func path(_ raw:String, simulated:Bool = false) -> String? {
    guard !raw.isEmpty, raw.rangeOfCharacter(from:.controlCharacters) == nil,
          simulated || raw.hasPrefix("/") else {return nil}
    let parts = raw.split(separator:"/").filter { $0 != "." }
    guard !parts.isEmpty, !parts.contains("..") else {return nil}
    let key = (raw.hasPrefix("/") ? "/" : "") + parts.joined(separator:"/")
    guard simulated || CardContent.validProjectPath(key) else {return nil}
    return key
  }

  func sessions(in project:ProjectRoot) -> [Row] {
    // The incoming feed is already newest first. Keep that order within a state.
    func priority(_ row:Row) -> Int {
      if row.urgent {return 0}
      if row.blue {return 1}
      return row.s == 8 ? 3:2
    }
    return (rows[project] ?? []).sorted { priority($0) < priority($1) }
  }
}
