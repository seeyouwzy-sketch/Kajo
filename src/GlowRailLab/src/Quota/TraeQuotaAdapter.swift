import Foundation
import SQLite3

struct TraeQuotaAdapter: QuotaAdapter {
  let provider = AgentProvider.trae
  var support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")

  func read() throws -> [QuotaWindow] {
    for name in TraeEdition.china.names {
      let url = support.appendingPathComponent(name + "/User/globalStorage/state.vscdb")
      guard let db = ReadOnlySQLiteConnection(url:url) else { continue }
      defer { db.close() }
      var statement: OpaquePointer?
      let sql = """
      SELECT json_extract(value,'$.usage') FROM ItemTable
      WHERE key='icube.cnCreditsUsage.lastSuccess' AND length(value)<=65536 AND json_valid(value) LIMIT 1
      """
      guard (try? SQLitePolicy.verify(db.handle, .traeQuota, url)) != nil,
            SQLitePolicy.prepare(db.handle,sql,-1,&statement,nil) == SQLITE_OK, let statement else { continue }
      defer { sqlite3_finalize(statement) }
      guard SQLitePolicy.step(statement) == SQLITE_ROW, let bytes = sqlite3_column_text(statement,0) else { continue }
      let data = Data(bytes:bytes,count:Int(sqlite3_column_bytes(statement,0)))
      if let window = Self.parse(data) { return [window] }
    }
    return []
  }

  static func parse(_ data: Data) -> QuotaWindow? {
    struct Usage: Decodable {
      let limit, used, expireTime: Double
      let isCreditsBilling: Bool
    }
    guard let value = try? JSONDecoder().decode(Usage.self,from:data), value.isCreditsBilling,
          value.limit > 0, value.used >= 0, value.used <= value.limit, value.expireTime > 0 else { return nil }
    // The cached credit pool specifies expiry, not a fixed weekly duration.
    return QuotaWindow(minutes:0, used:value.used/value.limit*100,
                       reset:Date(timeIntervalSince1970:value.expireTime), group:"CN · 本地快照", period:"积分")
  }
}
