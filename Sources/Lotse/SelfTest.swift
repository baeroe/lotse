import AppKit
import CoreGraphics
import ImageIO
import LotseCore
import LotseMac

/// `--selftest <datei>`: prüft ohne Eingaben, was Lotse am echten System liest (Sprachassistent-Design, Prüfen): Bildschirmaufnahme
/// und Kontext gegen ClickTarget, dazu der Rückfrage-Weg (ToolExecutor, IslandConfirmer, nicht angezeigtes Insel-Modell).
/// Jede Prüfung ergibt `PASS <id> …` oder `FAIL <id> …`, zuletzt `DONE`.
enum SelfTest {
    static func run(resultFile: URL, controller: AppController) async {
        var lines: [String] = []
        func put(_ line: String) { lines.append(line); try? (lines.joined(separator: "\n") + "\n").write(to: resultFile, atomically: true, encoding: .utf8) }
        func check(_ id: String, _ ok: Bool, pass: String, fail: @autoclosure () -> String) { put(ok ? "PASS \(id) \(pass)" : "FAIL \(id) \(fail())") }

        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        let exe = folder.appendingPathComponent("ClickTarget")
        let log = folder.appendingPathComponent("selftest-clicktarget.log")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else { put("FAIL S0 ClickTarget fehlt"); put("DONE"); return }
        try? FileManager.default.removeItem(at: log)
        let process = Process()
        process.executableURL = exe
        process.arguments = ["--log", log.path]
        do { try process.run() } catch { put("FAIL S0 ClickTarget startet nicht: \(error)"); put("DONE"); return }
        defer { process.terminate() }
        // Hängt ein Aufruf (z. B. blockierte Bedienungshilfen), würde `open -W` ewig warten.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(60))
            put("FAIL S0 Zeitüberschreitung")
            put("DONE")
            process.terminate()
            terminateFromRunLoop() // nicht aus einem Task oder Dispatch-Block: dort kann der Antwort-Task von applicationShouldTerminate nicht laufen
        }
        defer { watchdog.cancel() }

        var ready = false
        for _ in 0..<100 where !ready {
            ready = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").contains("ready")
            if !ready { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard ready else { put("FAIL S0 ClickTarget meldet nicht ready"); put("DONE"); return }

        // Nach vorn holen; erst dann ist es die vordere App.
        let target = NSRunningApplication(processIdentifier: process.processIdentifier)
        for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != process.processIdentifier {
            target?.activate()
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(300))

        let reader = controller.reader
        let window = await controller.ax.activeWindowFrame()
        let expected = ScreenGeometry.captureArea([CGDisplayBounds(Self.displayID(containing: window))], rect: window).area
        do {
            let shot = try await reader.screenshot()
            let width = Self.pixelWidth(shot.jpeg)
            let ok = width > 0 && width <= 1280 && shot.captureRect == expected && shot.window?.app == "ClickTarget"
            check("S1", ok, pass: "screenshot: JPEG \(width) px breit, Fenster von ClickTarget",
                  fail: "Bytes \(shot.jpeg.count), Breite \(width), captureRect \(shot.captureRect) statt \(expected), App \(shot.window?.app ?? "-")")
        } catch {
            put("FAIL S1 \((error as? CapabilityError)?.modelText ?? "\(error)")")
        }

        do {
            let shot = try await reader.screenshot(app: "clicktarget")
            let width = Self.pixelWidth(shot.jpeg)
            check("S2", width > 0 && shot.window?.app == "ClickTarget" && !shot.background,
                  pass: "screenshot mit app: Fenster von ClickTarget, vorn",
                  fail: "Breite \(width), App \(shot.window?.app ?? "-"), Hintergrund \(shot.background)")
        } catch {
            put("FAIL S2 \((error as? CapabilityError)?.modelText ?? "\(error)")")
        }

        let context = await reader.frontContext()
        check("S3", context.app == "ClickTarget" && context.window == "ClickTarget", pass: "Kontext: App und Fenster ClickTarget",
              fail: "App „\(context.app)“, Fenster „\(context.window)“")

        // Rückfrage über den ToolExecutor wie im Agenten, an einem eigenen, nicht angezeigten Insel-Modell; der Opener schreibt
        // nur mit, geöffnet wird nichts.
        let island = IslandModel()
        let confirmer = IslandConfirmer(island: island)
        let opener = RecordingOpener()
        let executor = ToolExecutor(providers: [OpenTools(opener: opener)], policy: { ApprovalPolicy() },
                                    announcer: AnnouncementPause(announceMs: { 0 }), confirmer: confirmer)
        func askOpen(answer: ConfirmationAnswer) async -> (shown: Bool, result: ToolResult) {
            island.send(.pttShow)
            island.send(.pttFinish(text: "Selbsttest"))
            await executor.beginTurn(userText: "Selbsttest")
            let run = Task { await executor.execute(ToolCall(id: "c", name: "open", arguments: .object(["url": .string("https://example.com")]))) }
            var shown = false
            for _ in 0..<30 where !shown {
                if case .confirm(_, let card) = island.state.mode { shown = card.plain.contains("example.com") }
                if !shown { try? await Task.sleep(for: .milliseconds(100)) }
            }
            confirmer.resolve(answer)
            let result = await run.value
            island.send(.agent(.cancelled))
            return (shown, result)
        }
        let no = await askOpen(answer: .no)
        check("C1", no.shown && no.result.isError && opener.urls.isEmpty, pass: "open fremde Adresse: Rückfrage im Insel-Modell, nein → Opener nicht gerufen",
              fail: "Insel \(no.shown ? "fragte" : "fragte nicht"), \(no.result.text), Opener \(opener.urls)")
        let yes = await askOpen(answer: .yes)
        check("C2", yes.shown && !yes.result.isError && opener.urls == ["https://example.com"], pass: "Antwort ja → Opener gerufen (nur aufgezeichnet)",
              fail: "Insel \(yes.shown ? "fragte" : "fragte nicht"), \(yes.result.text), Opener \(opener.urls)")
        put("DONE")
    }

    private static func pixelWidth(_ jpeg: Data) -> Int {
        CGImageSourceCreateWithData(jpeg as CFData, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            .flatMap { $0[kCGImagePropertyPixelWidth] as? Int } ?? 0
    }

    private static func displayID(containing window: CGRect?) -> CGDirectDisplayID {
        var id = CGMainDisplayID()
        var n: UInt32 = 0
        if let window, CGGetDisplaysWithRect(window, 1, &id, &n) == .success, n > 0 { return id }
        return CGMainDisplayID()
    }
}

/// Schreibt mit, was geöffnet würde, und öffnet nichts.
@MainActor
private final class RecordingOpener: Opening {
    var urls: [String] = []
    func open(app: String) async throws {}
    func resolve(app: String) async -> AppResolution { .found(app) }
    func open(url: URL) async throws { urls.append(url.absoluteString) }
}
