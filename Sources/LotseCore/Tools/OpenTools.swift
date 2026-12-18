import Foundation

/// Werkzeug `open`: App oder http(s)-Adresse öffnen. Adressen, die der Nutzer nicht genannt hat, fragen nach (`ApprovalPolicy`).
/// App-Namen werden vorher aufgelöst (`Opening.resolve`): geöffnet wird nur eine eindeutig passende, installierte App.
public struct OpenTools: ToolProvider {
    private let opener: any Opening

    public init(opener: any Opening) { self.opener = opener }

    private struct Invalid: Error { let text: String }
    private enum Target { case app(String), url(URL) }

    public func specs() async -> [ToolSpec] {
        func s(_ d: String) -> JSONValue { .object(["type": .string("string"), "description": .string(d)]) }
        return [ToolSpec(name: "open", description: "Opens an app (by name) or an http(s) address.",
                         parameters: .object(["type": .string("object"), "properties": .object([
                             "app": s("Name of the app, e.g. Safari"), "url": s("http or https address"),
                         ])]))]
    }

    /// Kein Pfad, kein Schema, keine Option: nur Namen. Gilt hier und noch einmal in der Umsetzung (`Opening`).
    public static func isValidAppName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains(":") && !name.hasPrefix("-")
    }

    private static func target(_ call: ToolCall) throws(Invalid) -> Target {
        if let u = call.arguments["url"]?.stringValue {
            guard let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else {
                throw Invalid(text: ToolError.invalidArguments("open", [.type("url", "an http or https address", got: .string(u))]))
            }
            return .url(url)
        }
        if let a = call.arguments["app"]?.stringValue, !a.isEmpty {
            guard isValidAppName(a) else {
                throw Invalid(text: ToolError.invalidArguments("open", [.type("app", "the plain name of an app, e.g. Safari (no path, scheme or option)", got: .string(a))]))
            }
            return .app(a)
        }
        throw Invalid(text: ToolError.invalidArguments("open", [.missing("app or url", "the name of an app or an http(s) address")]))
    }

    public func describe(_ call: ToolCall) async -> ActionDescription {
        guard call.name == "open" else { return ActionDescription(kind: .invalid, summary: "Unknown tool: \(ForeignText.line(call.name))") }
        do {
            switch try Self.target(call) {
            case .app(let name):
                // Schon den Namen zeigen, der geöffnet wird („chrome“ → „Google Chrome“).
                let shown = if case .found(let app) = await opener.resolve(app: name) { app } else { name }
                return ActionDescription(kind: .openApp, summary: L("Öffne App „%@“", ForeignText.line(shown)))
            case .url(let url):
                return ActionDescription(kind: .openURL, summary: L("Öffne „%@“", ForeignText.line(url.absoluteString, limit: 200)), url: url.absoluteString)
            }
        } catch {
            return ActionDescription(kind: .invalid, summary: error.text)
        }
    }

    public func run(_ call: ToolCall) async -> ToolResult {
        guard call.name == "open" else { return .error("Unknown tool: \(ForeignText.line(call.name))") }
        do {
            switch try Self.target(call) {
            case .app(let name):
                switch await opener.resolve(app: name) {
                case .found(let app):
                    try await opener.open(app: app)
                    return .ok("\"\(ForeignText.line(app))\" is open.")
                case .ambiguous(let apps): return .error(ToolError.ambiguousApp(name, apps))
                case .notFound(let suggestions): return .error(ToolError.appNotFound(name, suggestions: suggestions))
                }
            case .url(let url):
                try await opener.open(url: url)
                return .ok("Opened in the browser.")
            }
        } catch let e as Invalid {
            return .error(e.text)
        } catch let e as CapabilityError {
            return .error(e.modelText)
        } catch {
            return .error("\(error)")
        }
    }
}
