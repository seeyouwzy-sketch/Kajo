import Foundation

func verifyBatchConnection(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.path
    let root = URL(fileURLWithPath: tmp.hasPrefix("/var/") ? "/private" + tmp : tmp).appendingPathComponent(
        UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    let manager = ConfigPatchManager(
        home: home, supportRoot: root.appendingPathComponent("support"), executablePath: "/fixture/Kajo")
    do {
        let settings = ManagedConfigKind.workBuddyHooks.targetURL(home: home)
        try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = Data(
            #"{"enabledPlugins":{"other":true},"hooks":{"Stop":[{"hooks":[{"command":"leave this alone","type":"command"}]}]}}"#
                .utf8)
        try old.write(to: settings)
        let all = ManagedConfigKind.allCases
        let first = manager.connect(all)
        check(first.finished.count == all.count && first.issues.isEmpty, "one click applies hooks and local plugins")
        let later = manager.connect(all)
        check(later.issues.isEmpty && later.changed.isEmpty, "repeated connect is idempotent")
        let text = try String(contentsOf: settings, encoding: .utf8)
        check(
            text.contains("leave this alone") && text.contains("enabledPlugins")
                && text.components(separatedBy: "--record-hook workbuddy").count == KajoPluginExport.workBuddyEvents
                    .count + 1,
            "WorkBuddy direct hooks preserve app settings")
        let cli = ManagedConfigKind.miniMaxCLI.targetURL(home: home)
        let desktop = ManagedConfigKind.miniMaxDesktop.targetURL(home: home)
        check(
            fm.fileExists(atPath: desktop.appendingPathComponent(".minimax-plugin/plugin.json").path)
                && fm.fileExists(atPath: cli.appendingPathComponent(".claude-plugin/plugin.json").path),
            "two MiniMax local packages")
        let note = desktop.appendingPathComponent("my-note.txt")
        try Data("manual".utf8).write(to: note)
        let restored = manager.connect(all, remove: true)
        check(
            restored.issues.isEmpty && manager.activeCount() == 0 && (try? Data(contentsOf: settings)) == old,
            "restore every original setting exactly")
        check(
            !fm.fileExists(atPath: cli.path) && (try? Data(contentsOf: note)) == Data("manual".utf8),
            "plugin cleanup preserves added files")
        let batch = manager.connect([.miniMaxDesktop, .workBuddyHooks, .miniMaxCLI])
        check(
            batch.issues.count == 1 && batch.issues[.miniMaxDesktop] != nil && batch.finished.count == 2,
            "unmanaged plugin directory retained while other connections finish")
        let script = cli.appendingPathComponent("wake.sh")
        try Data("user edit".utf8).write(to: script)
        check(!manager.connect([.miniMaxCLI]).issues.isEmpty, "never upgrade over a modified package")
        _ = try manager.revertAll()
        check((try? Data(contentsOf: script)) == Data("user edit".utf8), "manual edits to owned files survive removal")
        try fm.removeItem(at: cli)
        try fm.createSymbolicLink(at: cli, withDestinationURL: desktop)
        check(
            manager.connect([.miniMaxCLI]).issues.count == 1
                && !fm.fileExists(atPath: desktop.appendingPathComponent("wake.sh").path),
            "linked plugin destination rejected")
        print("PASS one click all integrations, idempotency, app settings, plugin collisions, symlinks and rollback")
    } catch { check(false, "batch connection fixture: \(error)") }
}
