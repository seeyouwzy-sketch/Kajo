import CryptoKit
import Foundation

private func receiptDigest(_ value: String) -> String {
    Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
}

// A timestamp on the session can also mean a rename, a heartbeat or a native
// read flag change. Only the turn and its visible answer identify a result.
struct ReplyStamp: Codable {
    private let turn: String?
    private let started: Date?
    private let answer: String?

    init(turnID: String?, started: Date?, visibleMessage: String) {
        turn = turnID.flatMap { $0.isEmpty ? nil : receiptDigest($0) }
        self.started = started
        answer = visibleMessage.isEmpty ? nil : receiptDigest(visibleMessage)
    }

    func covers(_ current: Self) -> Bool {
        if let turn, let other = current.turn {
            guard turn == other else { return false }
        } else if let started, let other = current.started, started != other {
            return false
        }
        // A partial snapshot can lose the text. Its absence is not a new reply.
        return current.answer == nil || answer == current.answer
    }

    var hasAnswer: Bool { answer != nil }

    // A fallback data source may temporarily show an older turn. A better
    // estimate of the same turn's start time does not change its identity.
    func precedes(_ other: Self) -> Bool {
        guard let started, let later = other.started, started < later else { return false }
        return turn == nil || turn != other.turn
    }
}

extension LiveDetail {
    var replyStamp: ReplyStamp {
        ReplyStamp(turnID: historyTurnID ?? turnID, started: started, visibleMessage: message)
    }
}

// One last viewed result per provider/session, shared by all displays and
// routes. Only the live monitor supplies a file. Fixtures stay in memory.
final class LocalReadReceipts {
    private let file: URL?
    private var records = [String: ReplyStamp]()
    private var lastSuccess = [String: DispatchTime]()
    private(set) var unsaved = false

    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String: ReplyStamp].self, from: data) {
            records = stored
        }
    }

    func receipt(for key: String) -> ReplyStamp? {
        records.isEmpty ? nil : records[receiptDigest(key)]
    }

    func mark(_ stamp: ReplyStamp, for key: String, requestedAt: DispatchTime) {
        let id = receiptDigest(key)
        // Order successful jumps by the click, not by callback arrival. A
        // missing session during a poll must not let an old callback win.
        if let last = lastSuccess[id], last > requestedAt { return }
        lastSuccess[id] = requestedAt
        // A second click on a partial snapshot must not erase a known answer.
        if let saved = records[id], saved.covers(stamp) || stamp.precedes(saved) { return }
        records[id] = stamp
        unsaved = file != nil
        flush()
    }

    func flush() {
        guard unsaved, let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: file, options: .atomic)
            unsaved = false
        } catch {
            // Still honor the click in memory. The menu reports the failure.
            unsaved = true
        }
    }
}
