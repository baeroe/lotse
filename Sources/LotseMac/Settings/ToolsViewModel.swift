import AppKit
import Foundation
import LotseCore
import Observation

/// Reiter „Tools“: alle Ordner im Tool-Verzeichnis mit Schalter, Status gegenüber dem bestätigten Stand, Beschreibung und
/// Argumenten. Abgeschaltet ist, was in `Settings.disabledTools` steht (Standard: jedes bestätigte Tool an); aus dem Reiter gilt
/// es sofort, über `SettingsViewModel` in die Datei.
@Observable public final class ToolsViewModel {
    public enum Status: Equatable, Sendable {
        case approved
        /// Wartet auf Bestätigung (neu oder geändert): inaktiv.
        case waiting
        /// Inhalt nicht bestätigbar oder Ordner ungültig, mit Grund: inaktiv.
        case invalid(String)
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        /// Beschreibung gekürzt, bei ungültigen der Grund.
        public let summary: String
        /// Tooltip: ganze Beschreibung und Ort.
        public let detail: String
        public let enabled: Bool
        public let status: Status
        /// Je Argument eine Zeile: „ort (Text, Pflicht) – Stadt“.
        public let arguments: [String]
        /// „Fragt vor dem Lauf“ usw., dazu „nur lesend“.
        public let behavior: String
        /// Name im Modell, wenn er wegen einer Kollision anders lautet (oder fehlt).
        public let collision: String?
        /// Kein Name im Modell frei: das Tool läuft nicht, auch wenn es an und bestätigt ist.
        public let unavailable: Bool
        public let link: String?
        public let path: URL
        /// Aus einem Paket: Herkunft (`github:user/repo@abc1234`, „lokal: …“).
        public var origin: PackOrigin? = nil

        public var isValid: Bool { if case .invalid = status { false } else { true } }
        public var isWaiting: Bool { status == .waiting }
        /// Ungültige laufen nie: Schalter aus und gesperrt (der Eintrag in `disabledTools` bleibt, wie er ist).
        public var canToggle: Bool { isValid }
        /// Was der Schalter zeigt.
        public var isOn: Bool { enabled && isValid }
        public var statusText: String {
            switch status {
            case .approved: L("Bestätigt")
            case .waiting: ApprovalTexts.statusWaiting
            case .invalid(let reason): reason
            }
        }
    }

    static let summaryLimit = 160

    private let catalog: ToolCatalog
    private let settings: SettingsViewModel
    /// Bestätigter Stand (nil in Tests und Bildern: alles gilt als bestätigt).
    private let approved: ApprovedState?
    /// Namen der eingebauten und MCP-Werkzeuge (für die Kollision mit `tool_`).
    private let reserved: @Sendable () async -> Set<String>
    private let reveal: (URL) -> Void
    private let shownRoot: String?
    public private(set) var entries: [ToolEntry] = []
    private var statuses: [String: ApprovalStatus] = [:]
    private var taken: Set<String> = []
    /// Herkunft aus Paketen je Tool.
    private var origins: [String: PackOrigin] = [:]
    public private(set) var createError: String?
    /// Wechselt zum Reiter „Änderungen“.
    @ObservationIgnored public var onReview: (() -> Void)?

    public init(catalog: ToolCatalog, settings: SettingsViewModel, approved: ApprovedState? = nil,
                reserved: @escaping @Sendable () async -> Set<String> = { [] },
                reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }, shownRoot: String? = nil) {
        self.catalog = catalog
        self.settings = settings
        self.approved = approved
        self.reserved = reserved
        self.reveal = reveal
        self.shownRoot = shownRoot
    }

    public var rootHint: String { shownRoot ?? SkillsViewModel.abbreviated(catalog.root.path) }

    public var rows: [Row] {
        let off = Set(settings.settings.disabledTools)
        return entries.map { e in
            let status: Status
            if let problem = e.problem {
                status = .invalid(problem)
            } else {
                switch statuses[e.name] {
                case .new?, .changed?: status = .waiting
                case .invalid(let reason)?: status = .invalid(ApprovalTexts.statusInvalid(reason))
                default: status = .approved
                }
            }
            let link = e.linkTarget.map { SkillsViewModel.abbreviated($0.path) }
            let place = rootHint + "/" + e.name + (link.map { " → " + $0 } ?? "")
            let description = e.description
            let summary = e.problem ?? (description.count > Self.summaryLimit
                ? String(description.prefix(Self.summaryLimit - 1)).trimmingCharacters(in: .whitespaces) + "…" : description)
            var collision: String?, unavailable = false
            if e.isValid {
                switch ScriptTools.exposedName(e.name, taken: taken) {
                case nil: collision = L("Name belegt: nicht verfügbar"); unavailable = true
                case let n? where n != e.name: collision = L("Im Modell „%@“ (Name belegt)", n)
                default: collision = nil
                }
            }
            return Row(name: e.name, summary: summary, detail: description.isEmpty ? place : description + "\n\n" + place,
                       enabled: !off.contains(e.name), status: status, arguments: e.manifest.map(Self.argumentLines) ?? [],
                       behavior: e.manifest.map(Self.behavior) ?? "", collision: collision, unavailable: unavailable, link: link,
                       path: e.path, origin: origins["tool/\(e.name)"])
        }
    }

    public var activeCount: Int { rows.filter { $0.enabled && $0.status == .approved && !$0.unavailable }.count }

    static func argumentLines(_ m: ToolManifest) -> [String] {
        m.arguments.map { a in
            var facts = [a.kind.title]
            if a.required { facts.append(L("Pflicht")) }
            if let d = a.defaultValue { facts.append(L("Standard %@", Self.text(d))) }
            if a.minimum != nil || a.maximum != nil {
                facts.append([a.minimum.map { L("ab %@", Self.number($0)) }, a.maximum.map { L("bis %@", Self.number($0)) }].compactMap { $0 }.joined(separator: " "))
            }
            return "\(a.name) (\(facts.joined(separator: ", ")))" + (a.description.isEmpty ? "" : " – " + a.description)
        }
    }

    static func behavior(_ m: ToolManifest) -> String {
        let confirm = switch m.confirm {
        case .ask: L("Fragt vor dem Lauf")
        case .announce: L("Kündigt an")
        case .never: L("Läuft still (nach Fremdinhalt fragt Lotse trotzdem)")
        }
        return confirm + " · " + L("Zeitlimit %lld s", m.timeout) + (m.readonly ? " · " + L("nur lesend") : "")
    }

    private static func number(_ d: Double) -> String {
        d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d).replacingOccurrences(of: ".", with: ",")
    }

    private static func text(_ v: JSONValue) -> String {
        switch v {
        case .number(let d): number(d)
        case .bool(let b): b ? L("ja") : L("nein")
        case .string(let s): L("„%@“", ChangeText.visible(s))
        default: ""
        }
    }

    /// Liest den Ordner neu (abseits des Main Actors, er hasht jeden Tool-Ordner) und nennt Ungültige im Systemlog.
    public func reload() async {
        let catalog = catalog, approved = approved
        (entries, statuses) = await Self.scan(catalog, approved)
        origins = if let approved { await PackManager.origins(of: approved.home) } else { [:] }
        taken = await reserved()
        ToolCatalog.logProblems(entries)
        await settings.reload()
    }

    @concurrent nonisolated static func scan(_ catalog: ToolCatalog, _ approved: ApprovedState?) async
        -> (entries: [ToolEntry], statuses: [String: ApprovalStatus]) {
        let entries = catalog.scan()
        var statuses: [String: ApprovalStatus] = [:]
        if let approved { for e in entries { statuses[e.name] = approved.status(.tool, e.name) } }
        return (entries, statuses)
    }

    /// Schalter: aus gilt sofort; an schreibt den Namen aus `disabledTools` (aus dem Reiter ist das die Bestätigung).
    public func setEnabled(_ on: Bool, for row: Row) async {
        if on, !row.isValid { return }
        await settings.update { s in
            if on { s.disabledTools.removeAll { $0 == row.name } } else if !s.disabledTools.contains(row.name) { s.disabledTools.append(row.name) }
        }
    }

    /// Eingebaute Shell (Freiheit-Design B2), Standard aus.
    public var shellOn: Bool { settings.settings.shell }

    /// Schalter der Shell: aus gilt sofort; an aus dem Reiter ist die Bestätigung (von außen wartet es im Reiter „Änderungen“).
    public func setShell(_ on: Bool) async {
        await settings.update { $0.shell = on }
    }

    /// „Neues Tool…“: Vorlage anlegen und im Finder zeigen. Sie wartet wie jedes neue Tool auf Bestätigung.
    public func createTool() async {
        let catalog = catalog
        let result = await Task.detached { () -> Result<URL, HomeEditor.Failure> in
            do throws(HomeEditor.Failure) { return .success(try catalog.createTemplate()) } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let dir):
            createError = nil
            await reload()
            reveal(dir.appendingPathComponent(ToolCatalog.manifestFile))
        case .failure(let error):
            createError = L("Vorlage nicht angelegt: %@", error.localized)
        }
    }

    /// TOOL.md markiert, sonst der Ordner.
    public func showInFinder(_ row: Row) {
        let file = row.path.appendingPathComponent(ToolCatalog.manifestFile)
        reveal(FileManager.default.fileExists(atPath: file.path) ? file : row.path)
    }

    public var saveError: String? { createError ?? settings.saveError }
}
