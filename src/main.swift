import AppKit

if CommandLine.arguments.contains("--kajo-minimax-mcp") {
  KajoMiniMaxBridge.run()
  exit(0)
}

if let hookIndex = CommandLine.arguments.firstIndex(of: "--record-hook"),
   CommandLine.arguments.indices.contains(hookIndex + 1) {
  let name=CommandLine.arguments[hookIndex+1]
  guard ProviderHook.provider(name) != nil else {exit(1)}
  let data=FileHandle.standardInput.readData(ofLength:(1<<20)+1)
  if name == "codex" {
    if CodexHook.receive(data) {
      if !ProviderHook.receive(name,data:data) { ProviderHook.stamp(name) }
    }
  } else if TraeEdition(rawValue:name) != nil {
    if ProviderHook.receive(name,data:data) || ProviderHook.decode(name,data:data,now:Date()) != nil {
      _ = KajoHookRecorder.runCLI(edition:name,stdin:data)
    }
  } else {
    ProviderHook.receive(name,data:data)
  }
  // Observer hooks never block or inject a prompt. Some hosts interpret
  // even a plain JSON object on stdout as additional model context.
  if name=="codex" || name=="agy" {print("{}")}
  if name == "grok-window" {
    // The prompt observer must never veto a submission or add model context.
    let event = (try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["hook_event_name"] as? String
    print(event == "beforeSubmitPrompt" ? #"{"continue":true}"# : "{}")
  }
  exit(0)
}

let application = NSApplication.shared
let controller = DisplayController()
application.setActivationPolicy(.regular)
application.delegate = controller
application.run()
