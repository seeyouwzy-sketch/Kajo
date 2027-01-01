import Foundation

struct AntigravityQuotaAdapter: QuotaAdapter {
  let provider = AgentProvider.antigravity

  func read() throws -> [QuotaWindow] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let candidates = [home.appendingPathComponent(".local/bin/agy"),
                      URL(fileURLWithPath:"/opt/homebrew/bin/agy"), URL(fileURLWithPath:"/usr/local/bin/agy")]
    guard let url = candidates.first(where: { FileManager.default.isExecutableFile(atPath:$0.path) })
    else { return [] }
    let client = try QuotaProcess(url:url.resolvingSymlinksInPath(), team:"EQHXZ8M8AV", identifier:"cli",
                                  args:["usage","--json"], timeout:15)
    defer { client.close() }
    return try Self.parse(client.receive())
  }

  static func parse(_ data: Data) throws -> [QuotaWindow] {
    typealias Object = [String:Any]
    guard let root = try JSONSerialization.jsonObject(with:data) as? Object,
          let command = root["command"] as? Object, command["name"] as? String == "usage",
          let body = command["data"] as? Object, let groups = body["groups"] as? [Object] else { return [] }
    var result = [QuotaWindow]()
    for group in groups {
      guard let name = group["name"] as? String, !name.isEmpty,
            let buckets = group["buckets"] as? [Object] else { continue }
      for bucket in buckets {
        guard let key = bucket["window"] as? String,
              let minutes = ["weekly":10080,"5h":300,"daily":1440][key] else { continue }
        let reset = (bucket["reset_time"] as? String).flatMap(QuotaWindow.date)
        if bucket["reset_time"] is String && reset == nil { continue }
        let remaining: Double
        if let raw = bucket["remaining_fraction"] as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID() {
          remaining = raw.doubleValue
        } else if bucket["disabled"] as? Bool == true {
          remaining = 0
        } else { continue }
        guard (0...1).contains(remaining) else { continue }
        result.append(QuotaWindow(minutes:minutes, used:(1-remaining)*100, reset:reset, group:name))
      }
    }
    return result
  }
}
