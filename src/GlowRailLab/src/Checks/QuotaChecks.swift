import Foundation

func verifyQuota(_ check: (Bool, String) -> Void) {
  let now = Date(timeIntervalSince1970: 1000)
  let week: [String: Any] = ["windowDurationMins": 10080, "usedPercent": 34, "resetsAt": 2000]
  let short: [String: Any] = ["windowDurationMins": 300, "usedPercent": 0, "resetsAt": 1100]
  let windows = CodexQuotaAdapter.parse(["rateLimits": ["primary": short, "secondary": week]])
  let both = QuotaReading(.codex, windows, now: now)
  check(both?.windows.map(\.used) == [34, 0], "quota outer week, inner zero")
  let single = CodexQuotaAdapter.parse(["rateLimits": ["primary": week, "secondary": NSNull()]])
  check(QuotaReading(.codex, single, now: now)?.windows.map(\.minutes) == [10080], "quota weekly only")
  check(QuotaReading(.codex, windows, now: now.addingTimeInterval(100))?.windows == single, "quota drops reset window")
  check(QuotaReading(.codex, windows, now: now.addingTimeInterval(1000)) == nil, "quota expired")
  check(QuotaReading(.codex, [.init(minutes: 300, used: .nan, reset: nil)], now: now) == nil, "quota invalid")
  struct Fixture: QuotaAdapter {
    let provider: AgentProvider
    func read() throws -> [QuotaWindow] {
      if provider == .kimi { throw SourceIssue.unavailable }
      return [.init(minutes: 300, used: 100, reset: nil)]
    }
  }
  let registry = QuotaRegistry(adapters: [AgentProvider.kimi,.codex,.codex,.minimax,.trae].map(Fixture.init))
  check(registry.readings(for: [.kimi,.codex,.minimax], now: now).map(\.provider) == [.codex,.minimax],
        "quota provider filtering, failure isolation and deduplication")
  verifyQuotaPresentation(check)
}

private func verifyQuotaPresentation(_ check: (Bool, String) -> Void) {
  func reading(_ provider: AgentProvider, _ group: String, _ used: Double) -> QuotaReading {
    QuotaReading(provider, [.init(minutes: 300, used: used, reset: nil, group: group)], now: Date())!
  }
  let a = reading(.antigravity, "Gemini Models", 0)
  let b = reading(.antigravity, "Claude and GPT models", 100)
  let c = reading(.codex, "", 0.1)
  let order = [c.pool, a.pool, b.pool]
  var carousel = QuotaCarousel()
  carousel.update([b], order: order)
  carousel.update([b, c, a], order: order)
  check(carousel.current == c, "late preferred provider wins startup")
  for expected in [a, b, c, a, b] {
    carousel.update([b, c, a], order: order, advance: true)
    check(carousel.current == expected && carousel.readings == [c, a, b],
          "quota cursor cannot reorder details")
  }
  let changed = reading(.antigravity, "Claude and GPT models", 99.9)
  carousel.update([a, changed, c], order: order)
  check(carousel.current == changed && carousel.readings == [c, a, changed], "quota refresh preserves model identity")
  check(carousel.readings.map { $0.windows[0].percent } == ["<1%", "0%", ">99%"], "quota rounding preserves endpoints")
  carousel.update([c, changed, a], order: [a.pool, b.pool, c.pool])
  check(carousel.readings == [a, changed, c] && carousel.current == changed, "quota reranks unchanged provider set")
  carousel.update(carousel.readings, order: [a.pool, b.pool, c.pool], advance: true)
  check(carousel.current == c, "next quota tick follows new rank")
  carousel.update([a], order: order)
  check(carousel.readings == [a], "quota removed source disappears")
  carousel.update([], order: [])
  check(carousel.current == nil && carousel.readings.isEmpty, "quota empty after expiry")
  let trae = reading(.trae, "CN · 本地快照", 70)
  let global = [c.pool, a.pool, trae.pool, b.pool]
  carousel.update([b, c, trae, a], order: global)
  check(carousel.readings == [c, a, trae, b], "independent model groups interleave with other agents")
  carousel.update([a, b, c, trae], order: global.reversed())
  check(carousel.readings == [b, trae, a, c], "pool order can reverse without provider changes")
  verifyQuotaUsage(check)
  verifyQuotaGroups(check)

  for area in [boxAt(0, 0, 1512, 900), boxAt(-1280, 35, 1280, 720), boxAt(400, -410, 450, 410)] {
    for left in [false, true] {
      for y in [area.maxY-56, area.midY, area.minY+10] {
        let anchor = boxAt(left ? area.minX+14 : area.maxX-52, y, 38, 38)
        for height: CGFloat in [62, 246, 1800] {
          let layout = QuotaLayout(anchor: anchor, screen: area, contentHeight: height)
          let target = layout.target
          check(layout.frame(at: 0) == anchor && layout.frame(at: 1) == target, "quota transition endpoints")
          check(area.contains(target) && (left ? target.midX > anchor.midX : target.midX < anchor.midX),
                "quota details stay on the display and open inward")
          if y == area.maxY-56 && height == 62 {
            check(!layout.detached && target.maxY == anchor.maxY && target.contains(anchor),
                  "quota expands down from circle")
          }
          if y == area.minY+10 {
            check(layout.detached && !target.intersects(anchor), "quota avoids covering rail at Dock")
          }
          for i in 1...9 {
            let frame = layout.frame(at: CGFloat(i)/10)
            check(area.contains(frame) && frame.width > anchor.width && frame.width < target.width,
                  "quota intermediate frame stays inside display")
          }
        }
      }
    }
  }
  print("PASS stable quota order, model groups, percentage boundaries and mirrored popover placement")
}

private func verifyQuotaUsage(_ check: (Bool, String) -> Void) {
  let now = Date(timeIntervalSince1970: 2_000_000)
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kajo-quota-" + UUID().uuidString)
  let file = folder.appendingPathComponent("usage.json")
  defer { try? FileManager.default.removeItem(at: folder) }
  func row(_ provider: AgentProvider, _ id: String, _ turn: String, _ age: TimeInterval?) -> Row {
    AgentSession(provider: provider, id: id, client: .desktop, title: "private-title", cwd: "",
      turnID: turn, phase: .completed, message: "private-answer", read: .read,
      started: age.map { now.addingTimeInterval(-$0) }, updated: now, prompt: "private-prompt").row(now: now)
  }
  let codex = row(.codex, "private-thread", "first-turn", 180)
  let newer = row(.codex, "private-thread", "second-turn", 90)
  let mini = row(.minimax, "mini", "task", 30)
  let inactive = [row(.antigravity, "old", "full", QuotaUsage.interval),
                  row(.antigravity, "metadata", "heartbeat", nil), row(.kimi, "bad", "future", -3600),
                  row(.trae, "trae:global", "global", 1)]
  let usage = QuotaUsage(file: file)
  for _ in 0..<6 { usage.observe(inactive + [mini, codex, codex], now: now) }
  check(usage.ranked(at: now).map(\.provider) == [.minimax, .codex], "tie uses recency, no polling, duplicate, stale or foreign credit")
  usage.observe(inactive + [newer, mini], now: now)
  check(usage.ranked(at: now).map(\.provider) == [.codex, .minimax], "multiple turns in the same thread count, recent frequency wins")
  usage.observe([row(.codex, "private-thread", "second-turn", nil), mini], now: now)
  check(usage.ranked(at: now).map(\.provider) == [.codex, .minimax], "partial snapshot preserves confirmed starts")
  usage.flush()
  let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
  check(!text.isEmpty && !text.contains("private-") && !text.contains("first-turn"), "quota cache excludes raw identifiers and content")
  let resumed = QuotaUsage(file: file)
  resumed.observe([mini, newer], now: now)
  check(resumed.ranked(at: now).map(\.provider) == [.codex, .minimax], "quota history survives restart")
  let later = now.addingTimeInterval(QuotaUsage.interval-120)
  check(resumed.ranked(at: later).map(\.provider) == [.minimax, .codex], "old turns age out even without a new feed")
  resumed.observe([newer], now: later)
  check(resumed.ranked(at: later).map(\.provider) == [.codex], "hidden sessions excluded")
  resumed.observe([newer], now: now.addingTimeInterval(QuotaUsage.interval))
  check(resumed.ranked(at: now.addingTimeInterval(QuotaUsage.interval)).isEmpty, "rolling usage expires")
  resumed.flush()
  print("PASS quota frequency, ties, deduplication, expiration, restart and private cache")
}

func verifyVendorQuotas(_ check: (Bool,String) -> Void) {
  let now = Date(timeIntervalSince1970:1000)
  let data = Data(#"""
  {"command":{"name":"usage","data":{"groups":[
    {"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.5},{"window":"5h","remaining_fraction":1}]},
    {"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0},{"window":"5h","disabled":true,"remaining_fraction":1}]},
    {"name":"Unknown","buckets":[{"window":"weekly","remaining_fraction":2},{"window":"5h"}]}
  ]}}}
  """#.utf8)
  struct Pools: QuotaAdapter {
    let provider = AgentProvider.antigravity
    let data: Data
    func read() throws -> [QuotaWindow] { try AntigravityQuotaAdapter.parse(data) }
  }
  let readings = QuotaRegistry(adapters:[Pools(data:data)]).readings(for:[.antigravity], now:now)
  check(readings.map { $0.windows.map(\.used) } == [[100,0],[50,0]],"Antigravity independent model pools")
  let credit = TraeQuotaAdapter.parse(Data(#"{"limit":400,"used":100,"expireTime":2000,"isCreditsBilling":true}"#.utf8))
  check(credit?.label == "积分" && credit?.used == 25,"TRAE credit snapshot without invented duration")
  check(TraeQuotaAdapter.parse(Data(#"{"limit":0,"used":1,"expireTime":2000,"isCreditsBilling":true}"#.utf8)) == nil,"no unlimited pool")
  let mini = MiniMaxQuotaAdapter.parse(["model_remains":[
    ["model_name":"video","current_interval_remaining_percent":0],
    ["model_name":"general","current_weekly_remaining_percent":90,"weekly_end_time":1910000000000,
     "current_interval_total_count":200,"current_interval_usage_count":200]
  ]])
  check(mini.map(\.used) == [10,0] && mini.first?.reset?.timeIntervalSince1970 == 1910000000,
        "MiniMax general pool, remaining counts and millisecond reset")
  let unlimited: QuotaJSON = ["current_interval_status":3,"current_interval_remaining_percent":0]
  check(MiniMaxQuotaAdapter.parse(["model_remains":[unlimited]]).isEmpty,"unlimited is not exhausted")
  check(MiniMaxQuotaAdapter.parse(["base_resp":["status_code":401],"model_remains":[
    ["current_weekly_remaining_percent":90]]]).isEmpty,"failed response is not quota")
  let config = MiniMaxQuotaAdapter.settings("minimax_api:\n  apiKey: 'sample'\n  baseURL: https://api.minimax.io/v1")
  check(config.key == "sample" && config.apiRegion == "en","dedicated MiniMax key")
  check(MiniMaxQuotaAdapter.settings("provider:\n  apiKey: sample").key == nil,"ignore unrelated keys")
  check(MiniMaxQuotaAdapter.settings("minimax_api:\n  apiKey: sample\n  baseURL: https://invalid.example/").key == nil,
        "ignore custom provider")
  let counted: QuotaJSON = [
    "limits":[["window":["duration":300,"timeUnit":"TIME_UNIT_MINUTE"],"detail":["limit":40,"remaining":10]]],
    "usage":["limit":"100","used":"12"]
  ]
  check(KimiQuotaAdapter.parse(counted).map(\.used) == [12,75],"Kimi counted quota")
  let ratios: QuotaJSON = ["usages":["limit5h":["usedRatio":0.25],"limit_7d":["used_ratio":0.5],
                                      "limitMonthTotal":["usedRatio":0.75]]]
  check(KimiQuotaAdapter.parse(ratios).map(\.used) == [50,25],"Kimi weekly and short ratios")
  check(KimiQuotaAdapter.parse(["usages":["limit5h":["usedRatio":false]]]).isEmpty,"invalid ratios hidden")
  check(KimiQuotaAdapter.parse(["usage":["limit":0,"used":0]]).isEmpty,"no inferred zero")
  let unsupported: Set<AgentProvider> = [.workbuddy,.grok,.zcode]
  check(QuotaRegistry.live.adapters.allSatisfy { !unsupported.contains($0.provider) },
        "no external MCP polling for unavailable quotas")
  print("PASS vendor quota windows, model groups and credit snapshots")
}

private func verifyQuotaGroups(_ check: (Bool, String) -> Void) {
  let now = Date()
  let time = Int(now.timeIntervalSince1970)-100
  let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("kajo-groups-" + UUID().uuidString)
  let log = folder.appendingPathComponent("antigravity/brain/sample/.system_generated/logs/transcript_full.jsonl")
  let cache = folder.appendingPathComponent("quota-usage.json")
  defer { try? FileManager.default.removeItem(at: folder) }
  let lines = """
  {"type":"PLANNER_RESPONSE","created_at":\(time),"model":"claude-opus"}
  {"type":"USER_INPUT","step_index":1,"created_at":\(time)}
  {"type":"PLANNER_RESPONSE","step_index":2,"created_at":\(time),"model":"claude-opus-5-5-high"}
  {"type":"PLANNER_RESPONSE","step_index":3,"created_at":\(time),"model":"gpt-5"}
  {"type":"USER_INPUT","step_index":4,"created_at":\(time+1)}
  {"type":"PLANNER_RESPONSE","step_index":5,"created_at":\(time+2),"model":"gemini-helium-low"}
  {"type":"PLANNER_RESPONSE","step_index":6,"created_at":\(time+3),"model":"gemini-4-neon-high"}
  {"type":"USER_INPUT","step_index":7,"created_at":\(time+4)}
  {"type":"PLANNER_RESPONSE","step_index":8,"created_at":\(time+5),"model":"gemini-4-carbon-medium"}
  {"type":"USER_INPUT","step_index":9,"created_at":\(time+6)}
  {"type":"PLANNER_RESPONSE","step_index":10,"created_at":\(time+7),"model":"gemini-4-carbon-medium"}
  {"type":"USER_INPUT","step_index":11,"created_at":\(time+8),"turn_id":"pending"}
  {"type":"PLANNER_RESPONSE","step_index":12,"created_at":\(time+9),"turn_id":"earlier","model":"gpt-5"}
  {"type":"PLANNER_RESPONSE","step_index":13,"created_at":\(time+10),"content":"Gemini","model":"unclassified"}
  """
  do {
    try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(lines.utf8).write(to: log)
    let adapter = AntigravityAdapter(home: folder)
    guard let session = try adapter.snapshot().first else { check(false, "missing model fixture"); return }
    let ag = session.row(now: now)
    check(ag.quotaTurns.map(\.group) == [.claudeGPT, .gemini, .gemini, .gemini], "attribute each family once per user turn")
    let old = [HookPulse.digest(ag.preferenceID): [HookPulse.digest("unknown"): now]]
    try JSONEncoder().encode(old).write(to: cache)
    let usage = QuotaUsage(file: cache)
    let other = AgentSession(provider: .codex, id: "fixture", client: .desktop, title: "", cwd: "",
      turnID: "two", phase: .completed, message: "", read: .read, started: now, updated: now)
    var row = other.row(now: now)
    row.quotaTurns = [QuotaTurn("one", at: now.addingTimeInterval(-2)), QuotaTurn("two", at: now)]
    let gemini = QuotaPool(.antigravity, group: .gemini)
    let combined = QuotaPool(.antigravity, group: .claudeGPT)
    let order = [gemini, QuotaPool(.codex), combined]
    for _ in 0..<4 { usage.observe([ag, row], now: now) }
    check(usage.ranked(at: now) == order, "model-specific frequency beats last use across providers")
    usage.flush()
    let resumed = QuotaUsage(file: cache)
    var partial = ag
    partial.quotaTurns = []
    resumed.observe([partial, row], now: now)
    check(resumed.ranked(at: now) == order, "model cache retained through restart and missing model")
    let persisted = try JSONDecoder().decode([String: [String: Date]].self, from: Data(contentsOf: cache))
    check(persisted.count == 3 && persisted.values.map(\.count).sorted() == [1,2,3] &&
          persisted[HookPulse.digest(ag.preferenceID)] == nil, "legacy aggregate never multiplied or counted twice")
    check(AntigravityQuotaGroup(model: "gpt-5") == .claudeGPT &&
          AntigravityQuotaGroup(model: "not-gemini") == nil, "exact model family prefixes")
    print("PASS Antigravity model attribution, overlapping steps, global rank and legacy migration")
  } catch {
    check(false, "quota family fixture")
  }
}
