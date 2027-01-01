import Foundation

func verifyCodexAdmission(_ check: @escaping (Bool,String) -> Void) {
    typealias Object = CodexAppServer.Object
    let ids = (0..<11).map { _ in UUID().uuidString.lowercased() }
    var version = 1
    var queried = [String:Int]()
    let api = CodexAppServer(home:FileManager.default.temporaryDirectory) { method,args in
        switch method {
        case "thread/list":
            if args["attachedToThreadId"] != nil { return ["data":[Object]()] }
            let rows = ids.enumerated().map { index,id -> Object in
                var row: Object = ["id":id,"source":"vscode","originator":"Codex Desktop","name":"fixture",
                                   "threadSource":NSNull(),"status":["type":"active"],"updatedAt":version]
                switch index {
                case 0: row["name"] = "You are an expert at upholding safety and compliance standards"
                case 1: row["threadSource"] = "future_kind"
                case 2: row["threadSource"] = "agent_created_thread"
                case 3: row["threadSource"] = "agent_forked_thread"
                case 4: row["ephemeral"] = true
                case 5: row["threadSource"] = "user"; row["parentThreadId"] = ids[0]
                case 6: row["threadSource"] = "user"; row["forkedFromId"] = ids[0]
                case 7: row["threadSource"] = "user"; row["source"] = ["subAgent":"test"]
                default: break
                }
                return row
            }
            return ["data":rows]
        case "thread/read":
            guard let id = args["threadId"] as? String else { throw SourceIssue.incompatible }
            check(args["includeTurns"] as? Bool == false,"source lookup never requests turns")
            queried[id,default:0] += 1
            var detail: Object = ["id":id,"updatedAt":version,"threadSource":"user"]
            if id == ids[8] && version == 1 { detail["threadSource"] = NSNull() }
            if id == ids[9] { detail["ephemeral"] = true }
            if id == ids[10] { detail["threadSource"] = "automation" }
            return ["thread":detail]
        default: throw SourceIssue.incompatible
        }
    }
    do {
        let first = try api.list(managers:[:])
        let expected: Set<String> = [ids[0],ids[6]]
        check(Set(first.map(\.id)) == expected && api.active == expected && api.visible == expected,
              "only verified user threads including user forks appear or count")
        check(api.listed == Set(ids),"denied threads remain excluded from secondary imports")
        _ = try api.list(managers:[:])
        check(queried.count == 4 && queried.values.allSatisfy { $0 == 1 },"cache detail and reject explicit non-user sources")
        version += 1
        let next = try api.list(managers:[:])
        check(Set(next.map(\.id)) == expected.union([ids[8]]) && queried[ids[0]] == 1,
              "unknown retried, established source retained")
        print("PASS Codex user-only admission, detail lookup, caching and active counts")
    } catch { check(false,"Codex admission fixture: \(error)") }
}
