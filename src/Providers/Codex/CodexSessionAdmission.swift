import Foundation

/// Only the native thread's creation source grants admission. Originator,
/// project membership, a userMessage or UserPromptSubmit alone do not.
enum CodexSessionAdmission {
    static func userCreated(_ source: String?) -> Bool {
        source == "user"
    }

    // Keep the existing guard for older, mislabeled memory jobs. Text can
    // veto a result but can never establish ownership.
    static func internalHeading(_ titles: String?...) -> Bool {
        titles.compactMap { $0 }.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("## Memory Writing Agent: Phase ")
        }
    }

    // A missing list field may be resolved via thread/read. An explicit veto
    // must survive enrichment, even when the other response looks ordinary.
    static func disqualified(_ row: [String:Any]) -> Bool {
        if let source = row["threadSource"], !(source is NSNull),
           !userCreated(source as? String) { return true }
        if row["ephemeral"] as? Bool == true || row["parentThreadId"] is String
            || row["archived"] as? Bool == true { return true }
        if let source = row["source"] as? [String:Any] {
            if source["subAgent"] != nil || source["subagent"] != nil { return true }
        }
        let kind = (row["source"] as? String ?? "").lowercased().replacingOccurrences(of:"_",with:"")
        return kind.contains("subagent") || internalHeading(row["name"] as? String, row["preview"] as? String)
    }
}
