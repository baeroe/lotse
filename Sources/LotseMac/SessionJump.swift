import AppKit
import ApplicationServices
import Foundation
import LotseCore
import os

/// Zur Sitzung springen (Design-Nachtrag Leitstelle, Abschnitt 4): die Sprung-Leiter aus Core mit echten Seiteneffekten. Lotse
/// sendet dafür keine Tasten und klickt nichts: tmux nur `select-window`/`select-pane`/`switch-client`, AppleScript nur
/// Lesen und Fokus, Bedienungshilfen nur „Fenster heben“.
public enum SessionJump {
    private nonisolated static let log = Logger(subsystem: "dev.hauss.lotse", category: "sessions")

    public static func perform(_ location: SessionLocation, folder: String?) {
        let name = folder.map { URL(fileURLWithPath: $0).lastPathComponent }
        Task.detached {
            let outcome = await JumpLadder.run(location, folderName: name, actions: SystemJumpActions())
            log.info("Sprung: \(outcome.steps.map(\.rawValue).joined(separator: ","), privacy: .public) (\(outcome.host?.bundleID ?? "keine App", privacy: .public))")
        }
    }
}

/// Echte Seiteneffekte der Sprung-Leiter.
public struct SystemJumpActions: JumpActions {
    private nonisolated static let log = Logger(subsystem: "dev.hauss.lotse", category: "sessions")

    public init() {}

    // MARK: tmux

    static func tmuxBinary() -> String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static func tmux(_ bin: String, _ socket: String, _ args: [String]) async -> String? {
        var env = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        env["HOME"] = NSHomeDirectory()
        let request = ScriptRequest(executable: bin, directory: "/", arguments: ["-S", socket] + args, environment: env, timeout: .seconds(2))
        guard case .success(let out) = await ProcessScriptRunner().run(request), out.exitCode == 0 else { return nil }
        return out.stdout
    }

    public nonisolated func tmuxSelect(socket: String, pane: String) async -> (tty: String?, pid: Int32?)? {
        guard let bin = Self.tmuxBinary(), let session = await Self.tmux(bin, socket, ["display-message", "-p", "-t", pane, "#{session_id}"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), session.hasPrefix("$") else { return nil }
        _ = await Self.tmux(bin, socket, ["select-window", "-t", pane])
        _ = await Self.tmux(bin, socket, ["select-pane", "-t", pane])
        let clients = (await Self.tmux(bin, socket, ["list-clients", "-F", "#{client_activity} #{client_tty} #{client_pid} #{session_id}"]) ?? "")
            .split(separator: "\n").compactMap { line -> (activity: Int, tty: String, pid: Int32, session: String)? in
                let f = line.split(separator: " ")
                guard f.count == 4, let a = Int(f[0]), let p = Int32(f[2]) else { return nil }
                return (a, String(f[1]), p, String(f[3]))
            }
        let mine = clients.filter { $0.session == session }.max { $0.activity < $1.activity }
        if let mine { return (SessionLocation.validTTY(mine.tty) ? mine.tty : nil, mine.pid) }
        // Kein Client an dieser Sitzung: den zuletzt aktiven Client dorthin umschalten.
        guard let any = clients.max(by: { $0.activity < $1.activity }), SessionLocation.validTTY(any.tty) else { return (nil, nil) }
        _ = await Self.tmux(bin, socket, ["switch-client", "-c", any.tty, "-t", pane])
        return (any.tty, any.pid)
    }

    // MARK: Prozesse, Apps

    public nonisolated func ancestors(of pid: Int32) -> [Int32] { ProcessScan.ancestors(of: pid) }

    public nonisolated func tty(of pid: Int32) -> String? { ProcessScan.tty(of: pid) }

    public nonisolated func app(pid: Int32) async -> HostApp? {
        await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, let id = app.bundleIdentifier else { return nil }
            return HostApp(pid: pid, bundleID: id)
        }
    }

    public nonisolated func app(bundleID: String) async -> HostApp? {
        await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first.map { HostApp(pid: $0.processIdentifier, bundleID: bundleID) }
        }
    }

    // MARK: AppleScript

    /// Skript je Terminal-App; das tty ist vorher streng geprüft (`/dev/ttys` + Ziffern) und steht nur als Vergleichswert darin.
    static func focusScript(bundleID: String, tty: String) -> String? {
        guard SessionLocation.validTTY(tty) else { return nil }
        switch bundleID {
        case "com.mitchellh.ghostty":
            return """
                tell application id "com.mitchellh.ghostty"
                    set hits to (every terminal whose tty is "\(tty)")
                    if (count of hits) is 0 then return "no"
                    focus (item 1 of hits)
                end tell
                return "ok"
                """
        case "com.apple.Terminal":
            return """
                tell application id "com.apple.Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is "\(tty)" then
                                set selected of t to true
                                set index of w to 1
                                return "ok"
                            end if
                        end repeat
                    end repeat
                end tell
                return "no"
                """
        case "com.googlecode.iterm2":
            return """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is "\(tty)" then
                                    select w
                                    select t
                                    select s
                                    return "ok"
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                return "no"
                """
        default:
            return nil
        }
    }

    public nonisolated func focus(_ host: HostApp, tty: String) async -> Bool {
        guard let source = Self.focusScript(bundleID: host.bundleID, tty: tty) else { return false }
        return await MainActor.run {
            // Nur laufende Apps: `tell application` würde eine beendete starten.
            guard NSRunningApplication(processIdentifier: host.pid) != nil, let script = NSAppleScript(source: source) else { return false }
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let error { Self.log.error("AppleScript (\(host.bundleID, privacy: .public)): \(error, privacy: .public)") }
            return result.stringValue == "ok"
        }
    }

    // MARK: Bedienungshilfen, Aktivieren

    public nonisolated func raise(_ host: HostApp, titleContains: String) async -> Bool {
        await MainActor.run {
            let app = AXUIElementCreateApplication(host.pid)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement] else { return false }
            for w in windows {
                var title: CFTypeRef?
                guard AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title) == .success, let t = title as? String,
                      t.localizedCaseInsensitiveContains(titleContains) else { continue }
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
                return AXUIElementPerformAction(w, kAXRaiseAction as CFString) == .success
            }
            return false
        }
    }

    public nonisolated func activate(_ host: HostApp) async -> Bool {
        await MainActor.run { NSRunningApplication(processIdentifier: host.pid)?.activate(from: NSRunningApplication.current) ?? false }
    }
}

/// Das Automation-Recht („Lotse darf Ghostty steuern“) für den Sprung: Stand lesen, gezielt fragen.
public enum Automation {
    public enum Status: Equatable, Sendable { case granted, denied, notDetermined, notRunning, unknown }

    /// Ohne Rückfrage. Die App muss laufen, sonst `notRunning`.
    public nonisolated static func status(bundleID: String) -> Status { determine(bundleID, ask: false) }

    /// Löst die Rückfrage von macOS aus (nicht auf dem Main Thread: der Aufruf wartet auf die Antwort).
    public nonisolated static func request(bundleID: String) async -> Status {
        await Task.detached { determine(bundleID, ask: true) }.value
    }

    nonisolated static func determine(_ bundleID: String, ask: Bool) -> Status {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        let status = AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        case OSStatus(procNotFound): return .notRunning
        default: return .unknown
        }
    }

    public static var settingsURL: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")! }

    /// Installierte Terminal-Apps, die Lotse per AppleScript fokussieren kann (Ghostty zuerst).
    public static func installedTerminals() -> [(bundleID: String, name: String)] {
        ["com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2"].compactMap { id in
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil, let name = JumpLadder.scriptable[id] else { return nil }
            return (id, name)
        }
    }
}
