import Foundation
import Security
import Darwin

// Only run signed vendor clients at known paths. No shell, inherited service
// tokens, private configuration files or diagnostic output.
final class QuotaProcess {
  private let child = Process()
  private let output = Pipe()
  private var pending = Data()
  private var budget = 2 << 20
  private let deadline: TimeInterval

  init(url: URL, team: String, identifier: String, args: [String], timeout: TimeInterval) throws {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    let rule = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\""
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
          let requirement, SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    else { throw SourceIssue.unavailable }
    deadline = ProcessInfo.processInfo.systemUptime + timeout
    child.executableURL = url
    child.arguments = args
    let home = FileManager.default.homeDirectoryForCurrentUser
    child.currentDirectoryURL = home
    child.environment = ["HOME":home.path, "PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "LANG":"en_US.UTF-8"]
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = output
    child.standardError = FileHandle.nullDevice
    try child.run()
  }

  func close() {
    if child.isRunning { child.terminate() }
  }

  func receive() throws -> Data {
    let fd = output.fileHandleForReading.fileDescriptor
    while true {
      let left = deadline - ProcessInfo.processInfo.systemUptime
      var event = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
      guard left > 0, poll(&event,1,Int32(left * 1000)) > 0 else { throw SourceIssue.unavailable }
      var block = [UInt8](repeating:0,count:16384)
      let count = Darwin.read(fd,&block,block.count)
      if count == 0 { return pending }
      guard count > 0, count <= budget else { throw SourceIssue.unavailable }
      pending.append(contentsOf:block.prefix(count))
      budget -= count
    }
  }
}
