import AppKit

// Host-specific selection follows Agent Visor v2.9.3 NativeTerminalController.
// Only select an existing pane. In particular, never inject an OSC marker,
// keystrokes, a resume command or text into a user's terminal.
enum TerminalFocus {
    static func authorize(_ target: CodexTerminal) throws {
        guard target.isCurrent else { throw JumpIssue.stale }
        let app = NSAppleEventDescriptor(processIdentifier: target.app.pid)
        switch AEDeterminePermissionToAutomateTarget(app.aeDesc, typeWildCard, typeWildCard, true) {
        case noErr: return
        case OSStatus(procNotFound): throw JumpIssue.missingPane
        default: throw JumpIssue.permission
        }
    }

    static func focus(_ target: CodexTerminal) throws {
        guard CodexTerminal.validTTY(target.tty), target.isCurrent else { throw JumpIssue.stale }
        let script = Process(), pipe = Pipe(), finished = DispatchSemaphore(value: 0)
        script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        script.arguments = ["-e", source(target.host), target.tty]
        script.environment = ["PATH": "/usr/bin:/bin"]
        script.standardInput = FileHandle.nullDevice
        script.standardOutput = pipe
        script.standardError = FileHandle.nullDevice
        script.terminationHandler = { _ in finished.signal() }
        do { try script.run() } catch { throw JumpIssue.unsupported }
        if finished.wait(timeout: .now() + 2.5) == .timedOut {
            if script.isRunning { script.terminate() }
            throw JumpIssue.timeout
        }
        guard script.terminationStatus == 0 else { throw JumpIssue.unsupported }
        let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // AppKit can report the previous front app briefly after a Space or
        // native tab switch. Never replay the activation to verify it.
        if result == "ok" {
            for _ in 0..<5 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.app.pid,
                   target.isCurrent { return }
                Thread.sleep(forTimeInterval: 0.03)
            }
        }
        try verify(result, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == target.app.pid,
                   stillCurrent: target.isCurrent)
    }

    static func verify(_ result: String, frontmost: Bool, stillCurrent: Bool) throws {
        switch result {
        case "permission": throw JumpIssue.permission
        case "timeout": throw JumpIssue.timeout
        case "missing": throw JumpIssue.missingPane
        case "unsupported": throw JumpIssue.unsupported
        case "ok" where frontmost && stillCurrent: return
        default: throw JumpIssue.focusMismatch
        }
    }

    static func source(_ host: TerminalHost) -> String {
        let select: String
        switch host {
        case .iterm:
            select = """
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is sought then
                            set sid to id of s
                            set wid to id of w
                            activate
                            -- Activation can restore a different window. Wait for
                            -- the app, then reacquire the window and pane by ID.
                            repeat 28 times
                                if frontmost then exit repeat
                                delay 0.03
                            end repeat
                            if not frontmost then return "mismatch"
                            set dest to window id wid
                            if miniaturized of dest then set miniaturized of dest to false
                            select dest
                            set didSelect to false
                            repeat with matchTab in tabs of dest
                                if sid is in (id of every session of matchTab) then
                                    select matchTab
                                    repeat with pane in sessions of matchTab
                                        if id of pane is sid and tty of pane is sought then
                                            select pane
                                            set didSelect to true
                                            exit repeat
                                        end if
                                    end repeat
                                    exit repeat
                                end if
                            end repeat
                            if not didSelect then return "missing"
                            repeat 32 times
                                try
                                    if frontmost and id of current window is wid then
                                        set actual to current session of current window
                                        if id of actual is sid and tty of actual is sought then return "ok"
                                    end if
                                on error number -1728
                                    -- iTerm can briefly have no current session while switching.
                                end try
                                delay 0.03
                            end repeat
                            return "mismatch"
                        end if
                    end repeat
                end repeat
            end repeat
            """
        case .terminal:
            select = """
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is sought then
                        set wid to id of w
                        activate
                        repeat 32 times
                            if frontmost then
                                set targetWindow to window id wid
                                if miniaturized of targetWindow then set miniaturized of targetWindow to false
                                repeat with targetTab in tabs of targetWindow
                                    if tty of targetTab is sought then
                                        set selected of targetTab to true
                                        set frontmost of targetWindow to true
                                        exit repeat
                                    end if
                                end repeat
                                if frontmost of targetWindow and id of front window is wid then
                                    if tty of selected tab of front window is sought then return "ok"
                                end if
                            end if
                            delay 0.03
                        end repeat
                        return "mismatch"
                    end if
                end repeat
            end repeat
            """
        case .ghostty:
            // Only versions exposing a terminal's TTY can be resolved safely.
            select = """
            repeat with s in terminals
                if tty of s is sought then
                    set sid to id of s
                    focus s
                    activate
                    repeat 32 times
                        if frontmost then
                            set actual to focused terminal of selected tab of front window
                            if id of actual is sid and tty of actual is sought then return "ok"
                        end if
                        delay 0.03
                    end repeat
                    return "mismatch"
                end if
            end repeat
            """
        }
        return """
        on run argv
            set sought to item 1 of argv
            try
                if application id "\(host.rawValue)" is not running then return "missing"
                with timeout of 1 second
                    tell application id "\(host.rawValue)"
                        \(select)
                    end tell
                end timeout
                return "missing"
            on error number n
                if n is -1743 or n is -10004 then return "permission"
                if n is -1712 then return "timeout"
                if n is -1728 or n is -600 then return "missing"
                return "unsupported"
            end try
        end run
        """
    }
}
