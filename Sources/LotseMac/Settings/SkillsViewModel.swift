import Foundation
import LotseCore
import Observation

/// Reiter „Skills“: alle Ordner im Skill-Verzeichnis mit Schalter. Was eingeschaltet ist, steht in `Settings.skills` und geht
/// über `SettingsViewModel` in die Datei (aus dem Reiter gilt es sofort; von außen zugeschaltet erst nach Bestätigung).
@Observable public final class SkillsViewModel {
    public struct Row: Equatable, Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        /// Beschreibung gekürzt, bei ungültigen der Grund.
        public let summary: String
        /// Tooltip: ganze Beschreibung und Ort.
        public let detail: String
        public let problem: String?
        public let enabled: Bool
        /// Ziel, wenn der Ordner eine Verknüpfung ist (mit `~`).
        public var link: String? = nil
        /// Inhalt wartet auf Bestätigung oder ist nicht bestätigbar (dann ist die Skill nicht aktiv, auch wenn eingeschaltet).
        public var approval: String? = nil
        /// Wartet auf Bestätigung (dann gibt es „Prüfen …“).
        public var isWaiting = false
        /// Aus einem Paket: Herkunft (`github:user/repo@abc1234`, „lokal: …“).
        public var origin: PackOrigin? = nil
        public var isValid: Bool { problem == nil }
        /// Ungültige lassen sich nur ausschalten.
        public var canToggle: Bool { isValid || enabled }
    }

    static let summaryLimit = 160

    private let catalog: SkillCatalog
    private let settings: SettingsViewModel
    /// Bestätigter Stand (nil in Tests und Bildern: alles gilt als bestätigt).
    private let approved: ApprovedState?
    public private(set) var entries: [SkillEntry] = []
    /// Wechselt zum Reiter „Änderungen“ (Knopf neben „Wartet auf Bestätigung“).
    @ObservationIgnored public var onReview: (() -> Void)?
    /// Zustand je Skill gegenüber dem bestätigten Stand.
    private var statuses: [String: ApprovalStatus] = [:]
    /// Herkunft aus Paketen je Skill.
    private var origins: [String: PackOrigin] = [:]
    /// Angezeigter Ordner statt des echten (nur `--render-shots`, dort liegt er im Temp-Ordner).
    private let shownRoot: String?

    public init(catalog: SkillCatalog, settings: SettingsViewModel, shownRoot: String? = nil, approved: ApprovedState? = nil) {
        self.catalog = catalog
        self.settings = settings
        self.shownRoot = shownRoot
        self.approved = approved
    }

    /// Ordner zum Anzeigen, mit `~` statt Home.
    public var rootHint: String { shownRoot ?? Self.abbreviated(catalog.root.path) }

    /// Gefundene Ordner, dahinter eingeschaltete Namen ohne Ordner (zum Ausschalten).
    public var rows: [Row] {
        let on = settings.settings.skills
        var rows = entries.map { e in
            let link = e.linkTarget.map { Self.abbreviated($0.path) }
            let place = rootHint + "/" + e.name + (link.map { " → " + $0 } ?? "")
            let summary = e.problem ?? (e.description.count > Self.summaryLimit
                ? String(e.description.prefix(Self.summaryLimit - 1)).trimmingCharacters(in: .whitespaces) + "…" : e.description)
            var approval: String?
            switch statuses[e.name] {
            case .new?, .changed?: approval = ApprovalTexts.statusWaiting
            case .invalid(let reason)?: approval = ApprovalTexts.statusInvalid(reason)
            default: approval = nil
            }
            return Row(name: e.name, summary: summary, detail: e.description.isEmpty ? place : e.description + "\n\n" + place,
                       problem: e.problem, enabled: on.contains(e.name), link: link, approval: approval,
                       isWaiting: statuses[e.name]?.isWaiting == true, origin: origins["skill/\(e.name)"])
        }
        for name in on where !entries.contains(where: { $0.name == name }) {
            let shown = ChangeText.visible(String(name.prefix(SkillCatalog.maxNameLength)))
            rows.append(Row(name: shown, summary: L("Nicht gefunden"), detail: rootHint + "/" + shown, problem: L("Nicht gefunden"),
                            enabled: true))
        }
        return rows
    }

    public var enabledCount: Int { rows.filter { $0.enabled && $0.isValid }.count }

    /// Liest den Ordner neu und nennt ungültige Skills im Systemlog.
    public func reload() async {
        let catalog = catalog, approved = approved
        (entries, statuses) = await Self.scan(catalog, approved)
        origins = if let approved { await PackManager.origins(of: approved.home) } else { [:] }
        SkillCatalog.logProblems(entries)
        await settings.reload()
    }

    /// Ordner lesen und jeden Skill-Ordner hashen: ausdrücklich nicht auf dem Main Actor.
    @concurrent nonisolated static func scan(_ catalog: SkillCatalog, _ approved: ApprovedState?) async
        -> (entries: [SkillEntry], statuses: [String: ApprovalStatus]) {
        let entries = catalog.scan()
        var statuses: [String: ApprovalStatus] = [:]
        if let approved { for e in entries { statuses[e.name] = approved.status(.skill, e.name) } }
        return (entries, statuses)
    }

    public func setEnabled(_ on: Bool, for row: Row) async {
        // Der echte Name: bei „Nicht gefunden“ steht in `row.name` die sichtbar gemachte Fassung.
        let name = settings.settings.skills.first { ChangeText.visible(String($0.prefix(SkillCatalog.maxNameLength))) == row.name } ?? row.name
        if on, !row.isValid { return }
        await settings.update { s in
            if on {
                if !s.skills.contains(name) { s.skills.append(name) }
            } else {
                s.skills.removeAll { $0 == name }
            }
        }
    }

    public var saveError: String? { settings.saveError }

    public static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
