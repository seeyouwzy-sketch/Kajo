import Foundation

struct KimiQuotaAdapter: QuotaAdapter {
  let provider = AgentProvider.kimi
  var home: URL = {
    if let path = ProcessInfo.processInfo.environment["KIMI_CODE_HOME"], path.hasPrefix("/") {
      return URL(fileURLWithPath:path,isDirectory:true)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kimi-code")
  }()

  func read() throws -> [QuotaWindow] {
    let region = VendorQuota.file(home.appendingPathComponent("region"))
      .flatMap { String(data:$0.data,encoding:.utf8) }?.trimmingCharacters(in:.whitespacesAndNewlines)
    let preferred = region == "global"
    for global in [preferred,!preferred] {
      // Global filename is Kimi Code's namespace for auth.kimi.ai + api.kimi.ai.
      let name = global ? "kimi-code-env-0e4f99c69cc27850.json" : "kimi-code.json"
      guard let auth = VendorQuota.object(home.appendingPathComponent("credentials/"+name)),
            let access = auth["access_token"] as? String, !access.isEmpty,
            (VendorQuota.date(auth["expires_at"]) ?? .distantFuture) > Date() else { continue }
      return Self.parse(try VendorQuota.get(.kimi(global:global),bearer:access))
    }
    return []
  }

  static func parse(_ root:QuotaJSON) -> [QuotaWindow] {
    func counted(_ detail:QuotaJSON, _ minutes:Int) -> QuotaWindow? {
      guard let limit = VendorQuota.number(detail["limit"]), limit > 0,
            let spent = VendorQuota.number(detail["used"]) ?? VendorQuota.number(detail["remaining"]).map({ limit-$0 }),
            (0...limit).contains(spent) else { return nil }
      return QuotaWindow(minutes:minutes,used:spent/limit*100,reset:VendorQuota.date(detail["resetTime"] ?? detail["reset_time"]))
    }
    var windows = [Int:QuotaWindow]()
    for row in root["limits"] as? [QuotaJSON] ?? [] {
      guard let detail = row["detail"] as? QuotaJSON, let span = row["window"] as? QuotaJSON,
            let unit = span["timeUnit"] as? String, let duration = VendorQuota.number(span["duration"]),
            let multiplier = ["TIME_UNIT_MINUTE":1,"TIME_UNIT_HOUR":60,"TIME_UNIT_DAY":1440][unit],
            let minutes = Int(exactly:duration*Double(multiplier)), minutes > 0,
            let value = counted(detail,minutes) else { continue }
      windows[minutes] = value
    }
    let usages = root["usages"] as? QuotaJSON ?? [:]
    for (snake,camel,minutes) in [("limit_5h","limit5h",300),("limit_7d","limit7d",10080),
                                 ("limit_month_total","limitMonthTotal",0),("limit_month_code","limitMonthCode",0)] {
      guard let entry = (usages[snake] ?? usages[camel]) as? QuotaJSON,
            let ratio = VendorQuota.number(entry["used_ratio"] ?? entry["usedRatio"]), (0...1).contains(ratio) else { continue }
      if minutes == 0 && windows[0] != nil { continue }
      let stamp = entry["reset_time"] ?? entry["resetTime"] ?? entry["resetAt"] ?? entry["reset_at"]
      windows[minutes] = QuotaWindow(minutes:minutes,used:ratio*100,reset:VendorQuota.date(stamp),
                                    period:minutes == 0 ? "月额度" : nil)
    }
    if windows[10080] == nil, windows[0] == nil, let weekly = root["usage"] as? QuotaJSON {
      windows[10080] = counted(weekly,10080)
    }
    if windows[10080] != nil { windows.removeValue(forKey:0) }
    return windows.values.sorted { $0.minutes > $1.minutes }
  }
}
