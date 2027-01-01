import Foundation

func verifyConfigPatchManager(_ check: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("kajo-config-patch-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    do {
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let support = fakeHome.appendingPathComponent("Library/Application Support/Kajo", isDirectory: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let manager = ConfigPatchManager(
            home: fakeHome,
            supportRoot: support,
            executablePath: "/Applications/Kajo.app/Contents/MacOS/Kajo",
            now: { now }
        )

        try verifyAdditionalHooks(manager,check)

        // 1. Fresh install on missing hooks.json -> revert deletes newly created file.
        check(manager.activeCount() == 0 && manager.status(for: .traeHooks) == .notApplied,
              "config ledger starts empty")
        let entryNew = try manager.apply(.traeHooks)
        let traeTarget = ManagedConfigKind.traeHooks.targetURL(home: fakeHome)
        check(fm.fileExists(atPath: traeTarget.path) && !entryNew.existedBefore && manager.activeCount() == 1,
              "apply creates missing trae hooks.json and logs entry")
        if case .applied(let stored) = manager.status(for: .traeHooks) {
            check(stored.targetPath.hasSuffix("/.trae/hooks.json") && stored.marker == "--record-hook trae",
                  "applied status reports exact path and marker")
        } else { check(false, "expected applied status for trae") }
        let revertNew = try manager.revert(.traeHooks)
        check(!fm.fileExists(atPath: traeTarget.path) && manager.activeCount() == 0 && revertNew.mode.contains("删除"),
              "reverting newly created config removes file cleanly")

        // 2. Existing hooks.json (e.g., Agent HUD) -> preserves existing hooks + idempotent re-apply + byte-exact revert.
        let cnTarget = ManagedConfigKind.traeCNHooks.targetURL(home: fakeHome)
        try fm.createDirectory(at: cnTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalText = """
        {
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  {
                    "command": "'/Applications/Agent HUD.app/Contents/MacOS/Agent HUD' --completion-hook trae-cn",
                    "timeout": 5,
                    "type": "command"
                  }
                ]
              }
            ]
          }
        }
        """
        let originalData = Data(originalText.utf8)
        try originalData.write(to: cnTarget)

        let cnEntry1 = try manager.apply(.traeCNHooks)
        let cnEntry2 = try manager.apply(.traeCNHooks)
        check(cnEntry1.afterSHA256 == cnEntry2.afterSHA256 && cnEntry2.existedBefore,
              "re-applying patch is idempotent and preserves original existedBefore flag")
        let patchedText = try String(contentsOf: cnTarget, encoding: .utf8)
        check(patchedText.contains("Agent HUD.app") && patchedText.contains("--record-hook trae-cn") &&
              patchedText.contains("UserPromptSubmit") && patchedText.contains("Notification") &&
              patchedText.contains("ask_user_question") && patchedText.contains("document_review") &&
              patchedText.contains("browser_interaction") && patchedText.contains("idle_prompt") &&
              patchedText.contains("SessionStart") && patchedText.contains("\"version\" : 1"),
              "patched hooks.json coexists with Agent HUD, sets version 1, and subscribes ask_user_question")
        let revertExact = try manager.revert(.traeCNHooks)
        check(try Data(contentsOf: cnTarget) == originalData && revertExact.mode.contains("逐字节"),
              "unmodified file reverts byte-for-byte to original backup")

        // 3. External edit after apply -> revert strips ONLY Kajo entries (exact marker boundary) and keeps user's new edits.
        _ = try manager.apply(.traeHooks)
        let intlTarget = ManagedConfigKind.traeHooks.targetURL(home: fakeHome)
        var intlObj = try JSONSerialization.jsonObject(with: Data(contentsOf: intlTarget)) as! [String: Any]
        var intlHooks = intlObj["hooks"] as! [String: Any]
        intlHooks["CustomEvent"] = [["hooks": [["type": "command", "command": "/usr/local/bin/tool --record-hook trae-cn"]]]]
        intlObj["hooks"] = intlHooks
        try JSONSerialization.data(withJSONObject: intlObj, options: [.prettyPrinted, .sortedKeys]).write(to: intlTarget)
        _ = try manager.revert(.traeHooks)
        let intlAfter = try String(contentsOf: intlTarget, encoding: .utf8)
        check(!intlAfter.contains("Kajo") && intlAfter.contains("--record-hook trae-cn"),
              "trae revert never deletes third-party command with trae-cn suffix")
        try fm.removeItem(at: intlTarget)

        _ = try manager.apply(.traeCNHooks)
        var modified = try JSONSerialization.jsonObject(with: Data(contentsOf: cnTarget)) as! [String: Any]
        modified["customUserSetting"] = true
        var hooks = modified["hooks"] as! [String: Any]
        hooks["CustomEvent"] = [["hooks": [["type": "command", "command": "/usr/local/bin/my-tool"]]]]
        modified["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: modified, options: [.prettyPrinted, .sortedKeys]).write(to: cnTarget)
        if case .appliedModifiedExternally = manager.status(for: .traeCNHooks) {
            check(true, "detects external edits after apply")
        } else { check(false, "expected appliedModifiedExternally") }
        let revertMerged = try manager.revert(.traeCNHooks)
        let afterMerge = try String(contentsOf: cnTarget, encoding: .utf8)
        check(revertMerged.mode.contains("保留外部新编辑") &&
              !afterMerge.contains("--record-hook trae-cn") &&
              afterMerge.contains("Agent HUD.app") &&
              afterMerge.contains("customUserSetting") &&
              afterMerge.contains("/usr/local/bin/my-tool"),
              "external-edit revert removes only Kajo hooks while keeping Agent HUD and user edits")

        // 3b. Backup SHA verification, corrupted ledger refusal, atomic ledger-first failure, and recorder privacy/symlink checks.
        _ = try manager.apply(.traeCNHooks)
        let bakURL = manager.backupsDir.appendingPathComponent("trae-cn-hooks.bak")
        let savedBak = try Data(contentsOf: bakURL)
        try Data("tampered".utf8).write(to: bakURL)
        var backupRejected = false
        do { _ = try manager.revert(.traeCNHooks) } catch ConfigPatchError.backupCorrupted { backupRejected = true }
        check(backupRejected && fm.fileExists(atPath: bakURL.path), "revert verifies backup SHA-256 before restoring")
        try savedBak.write(to: bakURL)
        _ = try manager.revert(.traeCNHooks)

        try Data("{corrupt".utf8).write(to: manager.ledgerURL)
        var corruptRejected = false
        do { _ = try manager.apply(.traeHooks) } catch ConfigPatchError.corruptedLedger { corruptRejected = true }
        check(corruptRejected && manager.isLedgerCorrupted && !fm.fileExists(atPath: traeTarget.path),
              "corrupted ledger blocks external writes instead of overwriting ledger as empty")
        try fm.removeItem(at: manager.ledgerURL)

        let toolPayload = Data("""
            {"hook_event_name":"PostToolUse","session_id":"priv1","tool_name":"Bash","tool_use_id":"u1","tool_response":"SECRET_OUTPUT","tool_input":{"cmd":"secret"}}
            """.utf8)
        check(KajoHookRecorder.runCLI(edition: "trae-cn", stdin: toolPayload, supportRoot: support, now: now),
              "hook recorder accepts PostToolUse")
        let recordedLog = try String(contentsOf: support.appendingPathComponent("hooks/trae-cn.jsonl"), encoding: .utf8)
        check(!recordedLog.contains("SECRET_OUTPUT") && !recordedLog.contains("tool_response") && recordedLog.contains("\"tool_use_id\":\"u1\""),
              "hook recorder strips raw tool_response/tool_input while keeping tool_use_id")
        try fm.removeItem(at: support.appendingPathComponent("hooks/trae-cn.jsonl"))

        let symSupport = root.appendingPathComponent("sym-support", isDirectory: true)
        let sentinel = root.appendingPathComponent("sentinel", isDirectory: true)
        try fm.createDirectory(at: symSupport, withIntermediateDirectories: true)
        try fm.createDirectory(at: sentinel, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symSupport.appendingPathComponent("hooks"), withDestinationURL: sentinel)
        let sentinelEmpty = (try fm.contentsOfDirectory(atPath: sentinel.path)).isEmpty
        check(!KajoHookRecorder.runCLI(edition: "trae-cn", stdin: toolPayload, supportRoot: symSupport, now: now) &&
              sentinelEmpty,
              "hook recorder blocks intermediate hooks directory symlink")

        // 4. Reject symlink targets and corrupted existing JSON.
        let outside = root.appendingPathComponent("outside.json")
        try Data("{}".utf8).write(to: outside)
        let badDir = fakeHome.appendingPathComponent(".trae", isDirectory: true)
        try fm.createDirectory(at: badDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: traeTarget, withDestinationURL: outside)
        var symlinkRejected = false
        do { _ = try manager.apply(.traeHooks) } catch ConfigPatchError.unsafeSymlink { symlinkRejected = true }
        check(symlinkRejected, "config patch rejects symlinked target file")
        try fm.removeItem(at: traeTarget)

        try Data("not-json".utf8).write(to: traeTarget)
        var badJSONRejected = false
        do { _ = try manager.apply(.traeHooks) } catch ConfigPatchError.invalidExistingJSON { badJSONRejected = true }
        let intact = try String(contentsOf: traeTarget, encoding: .utf8)
        check(badJSONRejected && intact == "not-json",
              "config patch refuses to overwrite corrupted JSON")

        // 5. End-to-end hook recorder -> TraeAdapter snapshot roundtrip.
        let t1 = now.addingTimeInterval(-20)
        let t2 = now.addingTimeInterval(-12)
        let t3 = now.addingTimeInterval(-5)
        let startPayload = Data("""
            {"hook_event_name":"UserPromptSubmit","session_id":"sess-e2e","prompt":"检查配置中心","workspace_roots":["/tmp/demo"]}
            """.utf8)
        let waitPayload = Data("""
            {"hook_event_name":"Notification","notification_type":"agent_needs_input","session_id":"sess-e2e","message":"请确认方案","workspace_roots":["/tmp/demo"]}
            """.utf8)
        let stopPayload = Data("""
            {"hook_event_name":"Stop","session_id":"sess-e2e","last_assistant_message":"全部完成","workspace_roots":["/tmp/demo"]}
            """.utf8)
        check(KajoHookRecorder.runCLI(edition: "trae-cn", stdin: startPayload, supportRoot: support, now: t1),
              "hook recorder accepts UserPromptSubmit")
        let traeAdapter = TraeAdapter(home: fakeHome, now: { now })
        let liveRunning = try traeAdapter.snapshot()
        check(liveRunning.count == 1 && liveRunning[0].phase == .running && liveRunning[0].title == "检查配置中心",
              "TraeAdapter immediately reads recorded UserPromptSubmit as running")

        check(KajoHookRecorder.runCLI(edition: "trae-cn", stdin: waitPayload, supportRoot: support, now: t2),
              "hook recorder accepts agent_needs_input Notification")
        let liveQuestion = try traeAdapter.snapshot()
        check(liveQuestion.count == 1 && liveQuestion[0].phase == .question && liveQuestion[0].message == "请确认方案",
              "TraeAdapter maps agent_needs_input notification to question")

        check(KajoHookRecorder.runCLI(edition: "trae-cn", stdin: stopPayload, supportRoot: support, now: t3),
              "hook recorder accepts Stop")
        let liveDone = try traeAdapter.snapshot()
        check(liveDone.count == 1 && liveDone[0].phase == .completed && liveDone[0].message == "全部完成",
              "TraeAdapter immediately reads recorded Stop as completed")

        // 6. Verify ConfigLedgerWindow Auto Layout has non-overlapping, full-width cards.
        let apps=fakeHome.appendingPathComponent("Applications")
        let cli=fakeHome.appendingPathComponent("bin")
        let discovery=AgentDiscovery(home:fakeHome,applications:[apps],bins:[cli])
        check(discovery.scan(ledger:[]).isEmpty,"stale config directories never imply an installed app")
        try fm.createDirectory(at:cli,withIntermediateDirectories:true)
        for name in ["agy","kimi","mcode","grok"] {
            let url=cli.appendingPathComponent(name)
            try Data("fixture".utf8).write(to:url)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
        }
        let ledgerUI = ConfigLedgerWindow(manager:manager,discovery:discovery,onChanged:{})
        let (_, stack) = ledgerUI.makeLayoutRootForCheck()
        let cards = stack.arrangedSubviews
        check(cards.count == 4, "only detected clients appear")
        var noOverlap = cards.count >= 2
        var minHeightOK = true
        var minWidthOK = true
        for i in 0..<cards.count {
            let f = cards[i].frame
            if f.height < 50 { minHeightOK = false }
            if f.width < 430 { minWidthOK = false }
            for j in (i + 1)..<cards.count {
                if f.intersects(cards[j].frame) { noOverlap = false }
            }
        }
        check(minHeightOK && minWidthOK && noOverlap,
              "config ledger cards have full width, readable height, and zero vertical overlap")
    } catch {
        check(false, "config patch verification threw: \(error)")
    }
}

private func verifyAdditionalHooks(_ manager:ConfigPatchManager, _ check:(Bool,String)->Void) throws {
    typealias Object=[String:Any]
    let fm=FileManager.default
    let kinds:[ManagedConfigKind]=[.antigravityHooks,.grokHooks,.zcodeHooks,.kimiHooks]
    let privateValue="unrelated-fixture-value"
    for kind in kinds {
        let url=kind.targetURL(home:manager.home)
        let preview=manager.previewDiff(for:kind)
        check(!fm.fileExists(atPath:url.path) && preview.after.contains(kind.marker),"preview is read-only")
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        var baseline:Object=["thirdParty":privateValue]
        let original:Data
        if kind == .kimiHooks {
            original=Data("mode=\"\(privateValue)\"\r\n[[hooks]]\r\nevent=\"Stop\"\r\ncommand=\"other\"".utf8)
        } else {
            if kind == .zcodeHooks {baseline["hooks"]=["enabled":true,"timeoutMs":8000]}
            original=try JSONSerialization.data(withJSONObject:baseline)
        }
        try original.write(to:url)
        let initial=try manager.apply(kind)
        let fresh=try manager.apply(kind)
        let bytes=try Data(contentsOf:url)
        let text=String(decoding:bytes,as:UTF8.self)
        check(initial.afterSHA256==fresh.afterSHA256 && text.components(separatedBy:kind.marker).count==kind.events.count+1,
              "idempotent \(kind.rawValue) commands")
        let summary=manager.previewDiff(for:kind)
        check(!summary.before.contains(privateValue) && !summary.after.contains(privateValue) &&
              !initial.beforePreview.contains(privateValue) && !initial.afterPreview.contains(privateValue),
              "unrelated settings never copied to UI or ledger")
        if kind == .kimiHooks {
            check(bytes.starts(with:original) && text.contains("[[hooks]]\nevent = \"TurnStarted\"") &&
                  text.contains("PermissionResult") && text.contains("StopFailure"),"Kimi TOML preserves prefix")
        } else {
            let root=try JSONSerialization.jsonObject(with:bytes) as? Object
            let hooks=root?["hooks"] as? Object
            check(root?["thirdParty"] as? String == privateValue && root?["version"]==nil,"preserves unrelated configuration")
            if kind == .antigravityHooks {
                let named=root?["kajo-session-sidebar"] as? Object
                let post=(named?["PostToolUse"] as? [Object])?.first
                check((named?["Stop"] as? [Object])?.first?["command"] as? String == initial.ownedCommand &&
                      post?["matcher"] as? String == ".*" &&
                      (post?["hooks"] as? [Object])?.first?["command"] as? String == initial.ownedCommand,
                      "Antigravity named hook uses distinct direct and tool groups")
            } else if kind == .grokHooks {
                check((hooks?["Notification"] as? [Object])?.first?["matcher"] as? String=="permission_prompt" &&
                      hooks?["StopCancelled"] != nil && url.lastPathComponent=="kajo.json","Grok CLI approval matcher")
            } else {
                let zEvents=hooks?["events"] as? Object
                let action=(zEvents?["PermissionRequest"] as? [Object])?.first?["hooks"] as? [Object]
                check(hooks?["enabled"] as? Bool==true && hooks?["timeoutMs"] as? Int==8000 &&
                      action?.first?["async"] as? Bool==true,"ZCode honors shared settings and observes asynchronously")
            }
        }
        try manager.revert(kind)
        check(try Data(contentsOf:url)==original,"byte-exact original restored")

        try manager.apply(kind)
        if kind == .kimiHooks {
            var external=bytes
            external.append(Data("\n[user]\nkeep = true\n".utf8))
            try external.write(to:url)
        } else {
            var modified=try JSONSerialization.jsonObject(with:bytes) as! Object
            modified["keep"]=true
            try JSONSerialization.data(withJSONObject:modified).write(to:url)
        }
        try manager.apply(kind)
        try manager.revert(kind)
        let remaining=try String(contentsOf:url,encoding:.utf8)
        check(remaining.contains("keep") && remaining.contains(privateValue) && !remaining.contains(kind.marker),
              "reapply and rollback keep intervening edits")
        try fm.removeItem(at:url)
    }
    for (kind,source) in [(ManagedConfigKind.zcodeHooks,#"{"hooks":{"enabled":false}}"#),
                          (.antigravityHooks,#"{"kajo-session-sidebar":{"enabled":false}}"#),
                          (.kimiHooks,"hooks = []\n"), (.kimiHooks,"not a document"), (.kimiHooks,"[broken"),(.grokHooks,#"{"hooks":{"Stop":"bad"}}"#)] {
        let url=kind.targetURL(home:manager.home)
        let old=Data(source.utf8)
        try old.write(to:url)
        var rejected=false
        do {try manager.apply(kind)} catch {rejected=true}
        check(rejected && (try? Data(contentsOf:url))==old && manager.activeCount()==0,
              "unsupported or conflicting configuration is preserved")
        try fm.removeItem(at:url)
    }
    let kimi=ManagedConfigKind.kimiHooks.targetURL(home:manager.home)
    try manager.apply(.kimiHooks)
    let generated=try String(contentsOf:kimi,encoding:.utf8)
    let changed=generated.replacingOccurrences(of:"timeout = 2",with:"timeout = 3")
    try Data(changed.utf8).write(to:kimi)
    var refused=false
    do { _=try manager.revert(.kimiHooks) } catch { refused=true }
    check(refused && manager.activeCount()==1 && (try? Data(contentsOf:kimi))==Data(changed.utf8),
          "ambiguous edits inside managed TOML preserve both file and ledger")
    try Data(generated.utf8).write(to:kimi)
    try manager.revert(.kimiHooks)
    for kind in kinds {try manager.apply(kind)}
    check(try manager.revertAll().count==kinds.count,"all new integrations support group revert")
    check(kinds.allSatisfy{!fm.fileExists(atPath:$0.targetURL(home:manager.home).path)},"remove created files only")
    print("PASS official Hook definitions, exact backups, private previews, hand edits and rollback")
}
