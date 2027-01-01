import Foundation
import Darwin

typealias QuotaJSON = [String:Any]

enum VendorQuota {
  static func number(_ value: Any?) -> Double? {
    if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite { return n.doubleValue }
    if let text = value as? String, let n = Double(text), n.isFinite { return n }
    return nil
  }

  static func date(_ value: Any?) -> Date? {
    if let n = number(value), n > 0 { return Date(timeIntervalSince1970:n > 1e11 ? n/1000 : n) }
    return (value as? String).flatMap(QuotaWindow.date)
  }

  // Only user-owned regular files, without symlinks or any write access.
  static func file(_ url: URL) -> (data:Data, modified:Date)? {
    let fd = open(url.path,O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd,&info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG,
          info.st_size > 0, info.st_size <= 1048576,
          let data = try? handle.read(upToCount:1048577), data.count == info.st_size else { return nil }
    return (data,Date(timeIntervalSince1970:Double(info.st_mtimespec.tv_sec)+Double(info.st_mtimespec.tv_nsec)/1e9))
  }

  static func json(_ data: Data) -> QuotaJSON? {
    try? JSONSerialization.jsonObject(with:data) as? QuotaJSON
  }

  static func object(_ url: URL) -> QuotaJSON? {
    file(url).flatMap { json($0.data) }
  }

  enum Endpoint {
    case miniAccount(global:Bool), miniKey(global:Bool), kimi(global:Bool)
    var address: String {
      switch self {
      case .miniAccount(let global):
        return (global ? "https://platform.minimax.io" : "https://www.minimaxi.com")
          + "/v1/api/openplatform/coding_plan/remains?business=Agent&device_platform=mcode"
      case .miniKey(let global):
        return (global ? "https://api.minimax.io" : "https://api.minimaxi.com") + "/v1/token_plan/remains"
      case .kimi(let global):
        return (global ? "https://api.kimi.ai" : "https://api.kimi.com") + "/coding/v1/usages"
      }
    }
  }

  // Synchronous entry point for the registry's per-provider background queues.
  static func get(_ endpoint: Endpoint, bearer: String) throws -> QuotaJSON {
    guard !bearer.isEmpty, bearer.utf8.count < 32768, bearer.utf8.allSatisfy({ (33...126).contains($0) }),
          let url = URL(string:endpoint.address) else { throw SourceIssue.unavailable }
    var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:10)
    request.setValue("Bearer "+bearer,forHTTPHeaderField:"Authorization")
    request.setValue("application/json",forHTTPHeaderField:"Accept")
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForResource = 12
    let receiver = QuotaReceiver()
    let session = URLSession(configuration:config,delegate:receiver,delegateQueue:nil)
    defer { session.invalidateAndCancel() }
    session.dataTask(with:request).resume()
    guard receiver.done.wait(timeout:.now()+13) == .success, receiver.success,
          let result = json(receiver.data) else { throw SourceIssue.unavailable }
    return result
  }
}

private final class QuotaReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  let done = DispatchSemaphore(value:0)
  private(set) var data = Data()
  private(set) var success = false
  func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                  newRequest request:URLRequest, completionHandler:@escaping (URLRequest?)->Void) {
    completionHandler(nil)
  }
  func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive bytes:Data) {
    guard data.count+bytes.count <= 1048576 else { dataTask.cancel(); return }
    data.append(bytes)
  }
  func urlSession(_ session:URLSession, task:URLSessionTask, didCompleteWithError error:Error?) {
    success = error == nil && (task.response as? HTTPURLResponse)?.statusCode == 200
    done.signal()
  }
}
