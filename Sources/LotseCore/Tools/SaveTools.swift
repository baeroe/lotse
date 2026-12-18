import Foundation

/// Legt das Bild von `save_screenshot` ab. Ort und Dateiname wählt die Umsetzung, nie das Modell.
public protocol ScreenshotSaving: Sendable {
    /// Neue Datei auf dem Schreibtisch (nie überschrieben); liefert ihren Namen.
    func saveToDesktop(png: Data, date: Date) async throws -> String
    func copyToClipboard(png: Data) async throws
}

/// Neue PNG-Datei „Lotse Screenshot JJJJ-MM-TT HH.MM.SS.png“ in `folder`, bei Gleichstand „… 2.png“ usw.; überschreibt nie
/// und folgt keiner Verknüpfung am Zielnamen.
public enum ScreenshotFile {
    public static func save(_ png: Data, in folder: URL, date: Date) throws -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "Lotse Screenshot \(f.string(from: date))"
        for n in 1...100 {
            let name = n == 1 ? "\(base).png" : "\(base) \(n).png"
            let fd = open(folder.appendingPathComponent(name).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            if fd < 0 {
                if errno == EEXIST { continue }
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: png)
            return name
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

/// Werkzeug `save_screenshot(to)`: legt das letzte Bild von `screenshot` aus diesem Zug auf den Schreibtisch oder in die
/// Zwischenablage. Bleibt auf dem Mac, darum nur angekündigt.
public struct SaveTools: ToolProvider {
    public static let name = "save_screenshot"
    public static let targets = ["desktop", "clipboard"]
    public static let needsScreenshot = "Call screenshot first, in this turn."
    static func needsTarget(_ got: JSONValue?) -> String {
        got == nil ? ToolError.invalidArguments(name, [.missing("to", "desktop or clipboard")])
                   : ToolError.invalidArguments(name, [.notAllowed("to", targets, got: got)])
    }

    private let turn: TurnRecord
    private let saver: any ScreenshotSaving
    private let now: @Sendable () -> Date

    public init(turn: TurnRecord, saver: any ScreenshotSaving, now: @escaping @Sendable () -> Date = { Date() }) {
        self.turn = turn; self.saver = saver; self.now = now
    }

    public func specs() async -> [ToolSpec] {
        [ToolSpec(name: Self.name, description: "Gives the user the image of the last screenshot of this turn: saves it as a file on the Desktop or copies it to the clipboard.",
                  parameters: .object(["type": .string("object"), "properties": .object([
                      "to": .object(["type": .string("string"), "enum": .array(Self.targets.map(JSONValue.string)),
                                     "description": .string("desktop: new PNG file on the Desktop; clipboard: copy the image to the clipboard")]),
                  ]), "required": .array([.string("to")])]))]
    }

    private func check(_ call: ToolCall) -> Result<(to: String, shot: Screenshot), Refusal> {
        guard let to = call.arguments["to"]?.stringValue, Self.targets.contains(to) else {
            let got = call.arguments["to"]
            return .failure(Refusal(Self.needsTarget(got == .null ? nil : got)))
        }
        guard let shot = turn.screenshot else { return .failure(Refusal(Self.needsScreenshot)) }
        return .success((to, shot))
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        switch check(call) {
        case .failure(let r): return ActionDescription(kind: .invalid, summary: r.message)
        case .success(let t):
            return ActionDescription(kind: .save, summary: t.to == "desktop" ? L("Lege den Screenshot auf den Schreibtisch")
                                                                              : L("Kopiere den Screenshot in die Zwischenablage"))
        }
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard call.name == Self.name else { return .error("Unknown tool: \(ForeignText.line(call.name))") }
        let t: (to: String, shot: Screenshot)
        switch check(call) {
        case .failure(let r): return .error(r.message)
        case .success(let v): t = v
        }
        guard let png = t.shot.png() else { return .error("The image could not be saved as PNG.") }
        do {
            if t.to == "desktop" {
                let name = try await saver.saveToDesktop(png: png, date: now())
                return .ok("Saved on the Desktop as \"\(name)\".")
            }
            try await saver.copyToClipboard(png: png)
            return .ok("Copied to the clipboard.")
        } catch {
            return .error("Saving failed: \(ForeignText.line("\(error.localizedDescription)", limit: 200)). Nothing saved.")
        }
    }
}
