import Foundation

func verifyCodexRollout(_ check:(Bool,String)->Void) {
  verifyCodexQuestions(check)
  let dir=FileManager.default.temporaryDirectory.appendingPathComponent("codex-rollout-check-\(UUID().uuidString)",isDirectory:true)
  do { try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true) }
  catch { check(false,"rollout temp setup"); return }
  defer { try? FileManager.default.removeItem(at:dir) }
  let file=dir.appendingPathComponent("sample.jsonl")
  let reader=CodexRollout()
  func line(_ type:String,_ payload:[String:Any],_ stamp:String="2026-01-01T00:00:00.000Z") -> Data {
    let obj:[String:Any] = ["type":type,"timestamp":stamp,"payload":payload]
    return (try? JSONSerialization.data(withJSONObject:obj,options:[.sortedKeys])).map{$0+Data([10])} ?? Data()
  }
  do {
    let base=line("event_msg",["type":"task_started","turn_id":"turn-simulated","started_at":"2026-01-01T00:00:00.000Z"])
      + line("response_item",["type":"message","role":"assistant","phase":"analysis","content":[["type":"output_text","text":"hidden" ]]])
      + line("response_item",["type":"function_call","name":"not-an-approval"])
      + line("response_item",["type":"message","role":"assistant","phase":"final_answer","content":[["type":"output_text","text":"visible result" ]]])
      + line("event_msg",["type":"item_completed","turn_id":"turn-simulated","item":["type":"AgentMessage","phase":"commentary","content":[["type":"Text","text":"child event result"]]]])
    try base.write(to:file)
    let first=reader.read(file)
    check(first.phase == .running,"rollout running start")
    check(first.id == "turn-simulated" && first.started != nil && first.updated != nil,"rollout turn identity and timestamps")
    check(first.message == "child event result","rollout filters internal and handles nested item event")
    check(first.replies.messages.map(\.text)==["visible result","child event result"],
          "rollout retains ordered public items even without IDs")

    let handle=try FileHandle(forWritingTo:file); try handle.seekToEnd()
    let partial=line("event_msg",["type":"task_complete","completed_at":"2026-01-01T00:00:02.000Z"])
    try handle.write(contentsOf:partial.prefix(partial.count-1)); try handle.close()
    let mid=reader.read(file)
    check(mid.phase == .running,"rollout holds incomplete line")
    let append=try FileHandle(forWritingTo:file); try append.seekToEnd(); try append.write(contentsOf:Data([10])); try append.close()
    let done=reader.read(file)
    check(done.phase == .completed && done.replies.messages.isEmpty,"rollout completes after appended line")

    let stream=dir.appendingPathComponent("progress.jsonl")
    let start=line("event_msg",["type":"task_started","turn_id":"A"])
    let comment=line("response_item",["type":"message","id":"message-a","role":"assistant","phase":"commentary",
        "content":[["type":"output_text","text":"检查中"]]])
    let summary=line("response_item",["type":"reasoning","content":[["type":"text","text":"private"]],
        "summary":[["type":"summary_text","text":"**检查索引**"],["type":"text","text":"private"]]])
    let raw=line("response_item",["type":"reasoning","summary":[],"content":"private","text":"private"])
    let foreign=line("event_msg",["type":"item_completed","turn_id":"B",
        "item":["type":"Reasoning","summary":["other"]]])
    let end=line("response_item",["type":"message","role":"assistant","phase":"final_answer",
        "content":[["type":"output_text","text":"结果"]]])
    func sample(_ data:Data)throws->CodexTurn {
      try data.write(to:stream)
      return CodexRollout().read(stream)
    }
    // Some clients never send event_msg/user_message. Both public shapes
    // below can stand alone, or arrive in the same turn in this order.
    let direct=line("response_item",["type":"message","role":"user",
      "content":[["type":"input_text","text":"ok"]]])
    let nested=line("event_msg",["type":"item_completed","turn_id":"A",
      "item":["type":"UserMessage","content":[["type":"text","text":"ok"]]]])
    let wrapper=line("response_item",["type":"message","role":"user",
      "content":[["type":"input_text","text":"<environment_context>ignored</environment_context>"]]])
    let receipt=line("response_item",["type":"message","role":"user",
      "content":[["type":"input_text","text":CodexQuestions.replyTag+"{}"]]])
    for user in [direct,nested,direct+nested] {
      let active=try sample(start+user+wrapper+receipt)
      check(active.prompt=="ok" && active.phase == .running && active.message.isEmpty,
            "visible short prompt before first token, ignoring metadata and replies")
      let finished=try sample(start+user+end+line("event_msg",["type":"task_complete","turn_id":"A"]))
      check(finished.prompt=="ok" && finished.phase == .completed && finished.message=="结果",
            "prompt stays paired after completion")
    }
    let later=try sample(start+direct+line("event_msg",["type":"task_started","turn_id":"B"]))
    check(later.prompt==nil,"never reuse the last prompt on a new turn")
    let hidden=try sample(start+raw)
    check(hidden.summary==nil && hidden.message.isEmpty,"raw reasoning never visible")
    let progress=try sample(start+comment+summary+foreign+raw)
    check(progress.id=="A" && progress.summary=="检查索引" && progress.message=="检查中" && progress.messageID=="message-a",
          "only public summary on the current turn, separate from commentary")
    let finished=try sample(start+comment+summary+end+summary)
    check(finished.isFinal && finished.summary==nil && finished.message=="结果" && finished.messageID==nil,
          "final supersedes summary without inheriting a previous message ID")
    let completed=try sample(start+comment+summary+line("event_msg",["type":"task_complete","last_agent_message":"已完成"]))
    check(completed.phase == .completed && completed.summary==nil && completed.message=="已完成",
          "completion text replaces earlier commentary when no separate final was logged")
    let next=try sample(start+comment+summary+line("event_msg",["type":"task_started","turn_id":"B"]))
    check(next.id=="B" && next.summary==nil && next.messageID==nil && next.replies.messages.isEmpty,
          "new turn clears public progress")
    let revised=line("response_item",["type":"message","id":"message-a","role":"assistant","phase":"commentary",
        "content":[["type":"output_text","text":"已修改"]]])
    let revision=try sample(start+comment+comment+revised+end)
    check(revision.replies.messages.map(\.text)==["已修改","结果"],"Codex corrects an existing message in place")

    // New reader tails a segmented/paginated file without reading its old body.
    let segment=dir.appendingPathComponent("segment.jsonl")
    try (Data(repeating:65,count:350_000) + Data([10]) + line("event_msg",["type":"task_complete","completed_at":"2026-01-01T00:00:03.000Z"])).write(to:segment)
    let paged=CodexRollout().read(segment)
    check(paged.phase == .completed,"rollout bounded tail read")

    // Rotation/truncation resets cached state rather than preserving old completion.
    try line("event_msg",["type":"task_started","started_at":"2026-01-01T00:00:04.000Z"]).write(to:file)
    let rotated=reader.read(file)
    check(rotated.phase == .running,"rollout truncation reset")
    let missing=reader.read(dir.appendingPathComponent("missing.jsonl"))
    check(missing.phase == .unknown && missing.message.isEmpty && missing.id == nil,"rollout missing file clears cached state")
  } catch { check(false,"rollout simulated IO") }
}
