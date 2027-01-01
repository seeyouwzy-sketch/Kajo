import Darwin
import Foundation

// A bounded line buffer, even for tool output larger than one read. The source
// adapter, never a value from a chat message, supplies the authorized file URL.
enum HistoryLines {
    static func scan(
        _ path: String, document: HistoryDocument, format: AgentLogFormat,
        maxRecord: Int = 4 << 20, cancelled: () -> Bool,
        consume: (AgentLogFormat.Object, Int) throws -> Void
    ) throws {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid()
        else { throw CocoaError(.fileReadUnknown) }
        var line = Data()
        var skip = false
        var index = 0
        var remaining = info.st_size
        while remaining > 0 && !cancelled() {
            guard let block = try file.read(upToCount: min(Int(remaining), 65536)), !block.isEmpty
            else { throw CocoaError(.fileReadUnknown) }
            remaining -= off_t(block.count)
            var rest = block[...]
            while !rest.isEmpty {
                let end = rest.firstIndex(of: 10) ?? rest.endIndex
                if line.count + end - rest.startIndex > maxRecord {
                    if line.first == 123 { throw AgentLogFormat.Failure.incompatible }
                    skip = true
                    document.partial = true
                }
                if !skip { line.append(rest[..<end]) }
                if end == rest.endIndex { break }
                if !skip, let row = try format.decode(line) { try consume(row, index) }
                index += 1
                line.removeAll(keepingCapacity: true)
                skip = false
                rest = rest[(end + 1)...]
            }
        }
        if !skip, !cancelled(), let row = try format.decode(line, final: true) { try consume(row, index) }
    }
}
