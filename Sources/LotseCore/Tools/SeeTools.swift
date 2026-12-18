import Foundation

/// Werkzeug `screenshot`: Bild des vorderen Fensters, des Fensters einer App oder ganzer Bildschirme (`display`: „all“, Nummer,
/// Lage, Name; `Displays`). Bei mehreren Bildschirmen nennt das Ergebnis alle (Lage, vorderes Fenster, Mauszeiger). Nur lesend.
public struct SeeTools: ToolProvider {
    private let reader: any ScreenReading
    /// Merkt das letzte gelungene Bild für `save_screenshot` und die abgelegten Dateien für den Verlauf.
    private let turn: TurnRecord?
    /// Jedes Bild landet hier als Datei (B1); nil: nirgends.
    private let scratch: Scratchpad?
    private let now: @Sendable () -> Date

    public init(reader: any ScreenReading, turn: TurnRecord? = nil, scratch: Scratchpad? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.reader = reader; self.turn = turn; self.scratch = scratch; self.now = now
    }

    public func specs() async -> [ToolSpec] {
        [ToolSpec(name: "screenshot", description: "Takes a picture of the front window, of an app's window or of whole displays. Only you see the picture; a copy is kept in the scratchpad (path in the result) for other tools. To give it to the user, call save_screenshot.",
                  parameters: .object(["type": .string("object"), "properties": .object([
                      "app": .object(["type": .string("string"), "description": .string(
                          "Optional: name of the app. Captures its frontmost window, even in the background or on another display.")]),
                      "display": .object(["type": .string("string"), "description": .string(
                          "Optional, with several displays: \"all\" for one picture per display, or one whole display by number, position (left, right, top, bottom) or name as listed in an earlier screenshot result. Without it: the front window.")]),
                  ])]), readOnly: true)]
    }

    /// `app`, ohne Leerraum am Rand; leer zählt wie nicht angegeben.
    private static func app(_ call: ToolCall) -> String? {
        guard let a = call.arguments["app"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty else { return nil }
        return a
    }

    /// `display` als Text (auch eine Zahl); nil = nicht angegeben.
    private static func display(_ call: ToolCall) -> String? {
        switch call.arguments["display"] {
        case .string(let s): s
        case .number(let n): n == n.rounded() ? String(Int(n)) : String(n)
        default: nil
        }
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        if let app = Self.app(call).map({ ForeignText.line($0, limit: 60) }) {
            return ActionDescription(kind: .look, summary: L("Schaue auf das Fenster von %@", app))
        }
        let all = Self.display(call).map { ["all", "every", "both", "alle", "beide"].contains($0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? false
        return ActionDescription(kind: .look, summary: all ? L("Schaue auf alle Bildschirme") : L("Schaue auf den Bildschirm"))
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard call.name == "screenshot" else { return .error("Unknown tool: \(ForeignText.line(call.name))") }
        do {
            let list = await reader.displays()
            let displays = Displays.describe(list)
            func label(_ i: Int) -> String { "\(i + 1) \"\(ForeignText.line(list.displays[i].name, limit: 60))\"" }
            func on(_ shot: Screenshot) -> String {
                guard list.displays.count > 1, let i = Displays.largestOverlap(list.displays.map(\.frame), with: shot.captureRect) else { return "" }
                return " on display \(label(i))"
            }
            func finish(_ text: String, _ shots: [Screenshot], shown: Screenshot) -> ToolResult {
                turn?.recordScreenshot(shown)
                var text = displays.isEmpty ? text : text + " " + displays
                let files = store(shots)
                if !files.isEmpty { text += " Saved as " + files.joined(separator: ", ") + "." }
                return .ok(text, images: shots.map(\.jpeg), observation: true, preview: shown.preview)
            }
            if let app = Self.app(call) {
                let shot = try await reader.screenshot(app: app)
                var what = shot.window.map { "of the window \"\(ForeignText.line($0.title))\"" } ?? "of the whole screen"
                if shot.background, let w = shot.window { what += " of \(ForeignText.line(w.app, limit: 60)) (in the background)" }
                return finish("Screenshot \(what)\(shot.background ? "" : on(shot)).", [shot], shown: shot)
            }
            let request = Self.display(call)
            guard let choice = list.displays.isEmpty ? .front : Displays.choose(request, in: list) else {
                let numbers = list.displays.indices.map { String($0 + 1) }
                return .error(ToolError.invalidArguments("screenshot", [.other("display", "matches no single display (got \"\(ForeignText.line(request ?? "", limit: 40))\")")],
                                                         hint: "Use \"all\", a number (\(numbers.joined(separator: ", "))) or a name from this list. \(displays)"))
            }
            switch choice {
            case .front:
                let shot = try await reader.screenshot()
                let what = shot.window.map { "of the window \"\(ForeignText.line($0.title))\"" } ?? "of the whole screen"
                return finish("Screenshot \(what)\(on(shot)).", [shot], shown: shot)
            case .one(let i):
                let shot = try await reader.screenshot(display: list.displays[i].id)
                return finish("Screenshot of the whole display \(label(i)).", [shot], shown: shot)
            case .all:
                var shots: [Screenshot] = []
                for d in list.displays { shots.append(try await reader.screenshot(display: d.id)) }
                guard let first = shots.first else { throw CapabilityError.failed("No display found.") }
                // Vorschau und save_screenshot: der Bildschirm mit dem vorderen Fenster, sonst der erste.
                let shown = list.active.flatMap { shots.indices.contains($0) ? shots[$0] : nil } ?? first
                let order = list.displays.indices.map(label).joined(separator: ", ")
                return finish("Screenshots of all \(shots.count) displays, one picture each in this order: \(order).", shots, shown: shown)
            }
        } catch let e as CapabilityError {
            return .error(e.modelText)
        } catch {
            return .error(CapabilityError.failed("\(error)").modelText)
        }
    }

    /// Legt jedes Bild im Scratchpad ab (PNG, sonst das JPEG) und merkt die Pfade im Zug. Scheitert das, bleibt der Screenshot
    /// gültig, nur ohne Pfad.
    private func store(_ shots: [Screenshot]) -> [String] {
        guard let scratch else { return [] }
        let date = now()
        return shots.compactMap { shot in
            let (data, ext) = shot.png().map { ($0, "png") } ?? (shot.jpeg, "jpg")
            guard let path = try? scratch.write(data, prefix: "screenshot", ext: ext, date: date) else { return nil }
            turn?.recordFile(path)
            return path
        }
    }
}
