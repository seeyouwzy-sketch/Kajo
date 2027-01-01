import Foundation

struct MiniMaxQuotaAdapter: QuotaAdapter {
  let provider = AgentProvider.minimax
  var home = MiniMaxAdapter.dataDirectory(ProcessInfo.processInfo.environment)

  private func account(_ region:String) -> (String,Date)? {
    let base = home.appendingPathComponent("auth/prod/\(region)/mcode-public")
    let runtime = VendorQuota.file(home.appendingPathComponent("cli-auth/prod/\(region)/local-runtime.auth.json"))
    let state = VendorQuota.file(base.appendingPathComponent("auth-state.json"))
    let oauth = VendorQuota.file(base.appendingPathComponent("auth.json"))
    let anonymous = state.flatMap { VendorQuota.json($0.data)?["status"] as? String } == "anonymous"
    let cutoff = anonymous ? state?.modified : oauth?.modified
    if let runtime, runtime.modified > (cutoff ?? .distantPast),
       let auth = VendorQuota.json(runtime.data)?["auth"] as? QuotaJSON,
       let token = auth["accessToken"] as? String, !token.isEmpty { return (token,runtime.modified) }
    guard !anonymous, let oauth, let root = VendorQuota.json(oauth.data), root["schemaVersion"] as? Int == 1,
          let records = root["records"] as? QuotaJSON else { return nil }
    let matches = records.compactMap { key,value -> QuotaJSON? in
      guard key.hasPrefix("com.minimax.mcode.oauth.prod.\(region)\0"), let row = value as? QuotaJSON,
            (row["clientId"] as? String ?? "mcode-public") == "mcode-public" else { return nil }
      return row
    }
    guard let record = matches.max(by:{ (VendorQuota.number($0["generation"]) ?? 0) < (VendorQuota.number($1["generation"]) ?? 0) }),
          let token = record["accessToken"] as? String, !token.isEmpty,
          (VendorQuota.date(record["expiresAtMs"]) ?? .distantFuture) > Date() else { return nil }
    return (token,oauth.modified)
  }

  // Accept only MiniMax's simple, explicit minimax_api mapping. Never use
  // keys from custom providers or construct a destination from configuration.
  static func settings(_ text:String) -> (key:String?,region:String?,apiRegion:String?) {
    var section = false, indent: Int?
    var key:String?, region:String?, base:String?
    for line in text.split(whereSeparator: \.isNewline) {
      let depth = line.prefix { $0 == " " }.count
      let value = line.dropFirst(depth)
      if value.isEmpty || value.hasPrefix("#") { continue }
      let parts = value.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
      if depth == 0 { section = parts.first == "minimax_api"; indent = nil }
      guard parts.count == 2 else { continue }
      var scalar = parts[1].trimmingCharacters(in:.whitespaces)
      if scalar.count >= 2, scalar.first == scalar.last, scalar.first == "'" || scalar.first == "\"" {
        scalar = String(scalar.dropFirst().dropLast())
      }
      if depth == 0 && parts[0] == "region" { region = scalar }
      guard section, depth > 0 else { continue }
      if indent == nil { indent = depth }
      guard depth == indent else { continue }
      if parts[0] == "apiKey", !scalar.isEmpty, !["null","~"].contains(scalar),
         !scalar.contains("$"), !scalar.contains("#") { key = scalar }
      if parts[0] == "baseURL" { base = scalar }
    }
    var apiRegion:String?
    if let base, !base.isEmpty {
      switch URL(string:base)?.host?.lowercased() {
      case "api.minimaxi.com": apiRegion = "cn"
      case "api.minimax.io": apiRegion = "en"
      default: key = nil
      }
    }
    return (key,region,apiRegion)
  }

  func read() throws -> [QuotaWindow] {
    let preferences = VendorQuota.object(home.appendingPathComponent("preferences/mcode-region.json"))
    let text = VendorQuota.file(home.appendingPathComponent("config.yaml")).flatMap { String(data:$0.data,encoding:.utf8) }
    let config = Self.settings(text ?? "")
    let forced = ProcessInfo.processInfo.environment["MAVIS_REGION"]
    let preferred = (preferences?["regions"] as? QuotaJSON)?["prod"] as? String
    let region = (forced ?? config.region ?? config.apiRegion ?? preferred)?.lowercased()
    let global = region == "en" || region == "global"
    if let key = config.key {
      let destination = config.apiRegion.map { $0 == "en" } ?? global
      return Self.parse(try VendorQuota.get(.miniKey(global:destination),bearer:key))
    }
    let first = account(global ? "en" : "cn")
    let second = forced == nil && (region == nil || first == nil) ? account(global ? "cn" : "en") : nil
    let useSecond = (second?.1 ?? .distantPast) > (first?.1 ?? .distantPast)
    guard let token = (useSecond ? second : first)?.0 else { return [] }
    return Self.parse(try VendorQuota.get(.miniAccount(global:global != useSecond),bearer:token))
  }

  static func parse(_ root:QuotaJSON) -> [QuotaWindow] {
    guard (VendorQuota.number((root["base_resp"] as? QuotaJSON)?["status_code"]) ?? 0) == 0,
          let pools = root["model_remains"] as? [QuotaJSON],
          let pool = pools.first(where: { $0["model_name"] as? String == "general" })
          ?? pools.first(where: { !(($0["model_name"] as? String ?? "").lowercased().contains("video")) }) else { return [] }
    return [("current_weekly",10080,"weekly_end_time"),("current_interval",300,"end_time")].compactMap { prefix,minutes,key in
      guard VendorQuota.number(pool[prefix+"_status"]) != 3 else { return nil }
      var left = VendorQuota.number(pool[prefix+"_remaining_percent"])
      if left == nil, let total = VendorQuota.number(pool[prefix+"_total_count"]), total > 0,
         let remaining = VendorQuota.number(pool[prefix+"_usage_count"]) { left = remaining/total*100 }
      guard let left, (0...100).contains(left) else { return nil }
      return QuotaWindow(minutes:minutes,used:100-left,reset:VendorQuota.date(pool[key]))
    }
  }
}
