import Foundation

public struct ToolResult: Equatable, Sendable {
    public var text: String
    public var images: [Data]
    public var isError: Bool
    /// Ergebnis enthält Fremdinhalt (Bild oder Text, Freiheit-Design A1): setzt die Marke des Zugs.
    public var isObservation: Bool
    /// Der Text des Ergebnisses ist fremd (nicht von Lotse formuliert): `ToolExecutor` rahmt ihn ein (A2). MCP-Ergebnisse
    /// gelten immer als fremd; ein Screenshot ist fremd (`isObservation`), sein Text aber von Lotse.
    public var foreignText: Bool
    /// Lotses eigener Hinweis zum Ergebnis (was das Modell jetzt tun soll): steht hinter dem Rahmen um fremden Text, damit er
    /// nicht als Fremdinhalt gilt. `ToolExecutor` setzt ihn an (`plainText` ohne Rahmen).
    public var note: String?
    /// Kleines Bild für die Insel (`screenshot`); geht nie ans Modell, nur als `AgentEvent.screenshot` hinaus.
    public var preview: Data?

    public init(text: String, images: [Data] = [], isError: Bool = false, isObservation: Bool = false, preview: Data? = nil,
                foreignText: Bool = false, note: String? = nil) {
        self.text = text
        self.note = note
        self.foreignText = foreignText
        self.images = images
        self.isError = isError
        self.isObservation = isObservation
        self.preview = preview
    }

    public static func ok(_ text: String, images: [Data] = [], observation: Bool = false, preview: Data? = nil,
                          foreignText: Bool = false) -> ToolResult {
        ToolResult(text: text, images: images, isObservation: observation, preview: preview, foreignText: foreignText)
    }

    public static func error(_ text: String) -> ToolResult { ToolResult(text: text, isError: true) }

    /// Fehler eines MCP-Servers: sein Text (fremd) und Lotses Hinweis dahinter (`ToolError.serverHint`).
    public static func serverError(_ text: String) -> ToolResult {
        ToolResult(text: text, isError: true, isObservation: true, foreignText: true, note: ToolError.serverHint)
    }

    /// Text und Hinweis ohne Rahmen, wie vor A2 (Tests, Anzeige).
    public var plainText: String { [text, note ?? ""].filter { !$0.isEmpty }.joined(separator: "\n") }
}

/// `skill`: eine eingeschaltete Skill lesen (frei, kein Fremdinhalt). `script`: ein eigenes Skript-Tool (Rückfrage nach
/// `ActionDescription.scriptConfirm`, Fremdinhalt und Stufe). `save`: Screenshot auf dem Mac ablegen (nur angekündigt).
/// `watch`: Wache starten oder stoppen (nur angekündigt, schreibt nichts außerhalb von Lotse). `shell`: Befehl in der Sandbox
/// (Freiheit-Design B2; Einstufung nach `ActionDescription.shell`).
/// `attention`: springen/abhaken in der Leitstelle (nur angekündigt). `agentAnswer`: Antwort an einen Agenten, fragt in jedem
/// Modus den Nutzer, nie den Prüfer und nie im Hintergrund (Design-Nachtrag Leitstelle, Abschnitt 6).
public enum ActionKind: Sendable { case look, openApp, openURL, mcp, remember, save, skill, script, watch, shell, attention, agentAnswer, invalid }

/// Was ein Lauf der Shell darf, über die Sandbox hinaus: Netz, neue Dateien in Schreibtisch/Downloads/Dokumente.
public struct ShellAccess: Equatable, Sendable {
    public var network: Bool
    public var write: Bool
    public init(network: Bool = false, write: Bool = false) { self.network = network; self.write = write }
    /// Nur Lesen und Schreiben im Scratchpad, ohne Netz: Seatbelt garantiert, dass nichts hinausgeht.
    public var isPure: Bool { !network && !write }
}

public struct ActionDescription: Equatable, Sendable {
    public var kind: ActionKind
    /// Von Lotse formuliert, nie aus Modelltext.
    public var summary: String
    /// Ganzer Text für die Rückfrage (`remember`: der Eintrag, MCP: die Argumente).
    public var text: String?
    public var url: String?
    public var mcpAutoApproved: Bool
    /// Nur bei `script`: `confirm` aus TOOL.md.
    public var scriptConfirm: ToolConfirm
    /// Zeile der Rückfrage-Karte, wenn sie anders lauten soll als `summary` (MCP, eigene Tools); auch von Lotse formuliert.
    public var title: String?
    /// Name des Werkzeugs, wie das Modell es aufruft (setzt `ToolExecutor`); klein in der Rückfrage-Karte.
    public var tool: String?
    /// Nur bei `shell`: was der Lauf darf.
    public var shell: ShellAccess?
    /// Lesend oder schreibend für genau diesen Aufruf (Schutz gegen erfundene Aktionen, Beleg); nil = aus `ToolSpec.readOnly`.
    public var readOnly: Bool?

    public init(kind: ActionKind, summary: String, text: String? = nil, url: String? = nil, mcpAutoApproved: Bool = false,
                scriptConfirm: ToolConfirm = .ask, title: String? = nil, shell: ShellAccess? = nil, readOnly: Bool? = nil) {
        self.title = title
        self.shell = shell
        self.readOnly = readOnly
        self.kind = kind
        self.summary = summary
        self.text = text
        self.url = url
        self.mcpAutoApproved = mcpAutoApproved
        self.scriptConfirm = scriptConfirm
    }
}

public protocol ToolProvider: Sendable {
    func specs() async -> [ToolSpec]
    func describe(_ call: ToolCall) async -> ActionDescription
    func run(_ call: ToolCall) async -> ToolResult
    /// Weicht den Namen aller anderen Werkzeuge aus (Skript-Tools): `ToolExecutor` fragt es zuletzt, mit `specs(avoiding:)`.
    var yieldsNames: Bool { get }
    /// `taken`: Namen der anderen Werkzeuge.
    func specs(avoiding taken: Set<String>) async -> [ToolSpec]
    /// Einstufung des Werkzeugs ohne bestimmte Argumente, für die Auswahl in Hintergrund-Prüfungen
    /// (`ToolExecutor.backgroundSpecs`). Standard: `describe` mit leeren Argumenten.
    func probe(_ name: String) async -> ActionDescription
}

public extension ToolProvider {
    var yieldsNames: Bool { false }
    func specs(avoiding taken: Set<String>) async -> [ToolSpec] { await specs() }
    func probe(_ name: String) async -> ActionDescription { await describe(ToolCall(id: "probe", name: name, arguments: .object([:]))) }
}
