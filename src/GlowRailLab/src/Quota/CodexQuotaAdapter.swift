import Foundation

struct CodexQuotaAdapter: QuotaAdapter {
  let provider = AgentProvider.codex

  func read() throws -> [QuotaWindow] {
    let server = CodexAppServer(home: codexHome())
    defer { server.finish() }
    return Self.parse(try server.read("account/rateLimits/read", [:]))
  }

  static func parse(_ response: [String: Any]) -> [QuotaWindow] {
    guard let limits = response["rateLimits"] as? [String: Any] else { return [] }
    return ["primary", "secondary"].compactMap { key in
      guard let value = limits[key] as? [String: Any],
            let minutes = value["windowDurationMins"] as? Int,
            let percent = value["usedPercent"] as? NSNumber,
            CFGetTypeID(percent) != CFBooleanGetTypeID() else { return nil }
      var reset: Date?
      if let raw = value["resetsAt"], !(raw is NSNull) {
        guard let seconds = raw as? NSNumber, CFGetTypeID(seconds) != CFBooleanGetTypeID(),
              seconds.doubleValue.isFinite else { return nil }
        reset = Date(timeIntervalSince1970: seconds.doubleValue)
      }
      return QuotaWindow(minutes: minutes, used: percent.doubleValue, reset: reset)
    }
  }
}
