import Foundation
import LotseCore
import Observation

/// Reiter „Pakete“ (V2 Aufgabe 11): installierte Pakete mit Version, Herkunft, Teilen und Zustand; Installieren über eine
/// Quelle, Aktualisieren, Entfernen; Suche auf GitHub (Topic `lotse-pack`) nur auf Klick. Die Arbeit macht `PackManager`
/// (git, Dateien) abseits des Main Actors; Neues wartet danach wie jede Änderung im Reiter „Änderungen“ (das
/// zeigt die App von selbst, sobald sich tools/, skills/ oder mcp.json ändern).
@Observable public final class PacksViewModel {
    public enum Status: Equatable, Sendable {
        case active
        /// So viele Teile warten auf Bestätigung.
        case waiting(Int)
        /// Teile fehlen, sind ungültig oder lokal geändert.
        case attention(String)
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let version: String
        public let description: String
        public let origin: String
        /// „Tool roll-dice · Skill ticket · MCP-Server demo“.
        public let parts: String
        public let linked: Bool
        public let status: Status
    }

    private let manager: PackManager?
    private let searcher: PackSearch
    public private(set) var rows: [Row] = []
    /// Was gerade läuft („Installiere …“); nil, wenn nichts.
    public private(set) var busy: String?
    public private(set) var message: String?
    public private(set) var messageIsError = false
    /// Suchergebnisse (gesetzt nur nach einer Suche; `--render-shots` setzt Beispiele).
    public var hits: [PackSearch.Hit] = []
    public private(set) var searched = false
    public var source = ""
    public var query = ""
    /// Wechselt zum Reiter „Änderungen“.
    @ObservationIgnored public var onReview: (() -> Void)?

    /// `manager` nil: nur Anzeige ohne Zuhause (Tests).
    public init(manager: PackManager?, search: PackSearch = PackSearch()) {
        self.manager = manager
        self.searcher = search
    }

    public var canInstall: Bool { busy == nil && manager != nil && !source.trimmingCharacters(in: .whitespaces).isEmpty }

    public func reload() async {
        guard let manager else { rows = []; return }
        let result = await Task.detached { Result(catching: { () throws(HomeEditor.Failure) in try manager.list() }) }.value
        switch result {
        case .success(let listed): rows = listed.map(Self.row)
        case .failure(let e): rows = []; show(L("Pakete nicht lesbar: %@", e.localized), error: true)
        }
    }

    static func row(_ p: PackManager.Listed) -> Row {
        let parts = p.parts.map { part in
            switch part.kind {
            case .tool: L("Tool %@", part.name)
            case .skill: L("Skill %@", part.name)
            case .mcpServer: L("MCP-Server %@", part.name)
            }
        }.joined(separator: " · ")
        let status: Status
        let modified = p.parts.filter(\.modified).map(\.name)
        if p.problems > 0 {
            status = .attention(p.problems == 1 ? L("1 Teil fehlt oder ist ungültig") : L("%lld Teile fehlen oder sind ungültig", p.problems))
        } else if p.waiting > 0 {
            status = .waiting(p.waiting)
        } else if !modified.isEmpty, !p.record.linked {
            status = .attention(L("Lokal geändert: %@", modified.joined(separator: ", ")))
        } else {
            status = .active
        }
        return Row(name: p.name, version: p.record.version, description: p.record.description, origin: p.record.origin,
                   parts: parts, linked: p.record.linked, status: status)
    }

    /// „Installieren“ (Feld oder Suchtreffer).
    public func install(_ text: String? = nil) async {
        let source = (text ?? self.source).trimmingCharacters(in: .whitespaces)
        guard let manager, busy == nil, !source.isEmpty else { return }
        await run(L("Installiere %@ …", source)) { () throws(HomeEditor.Failure) -> String in
            let r = try manager.install(source)
            return ([L("„%@“ installiert (%@). Nichts davon läuft, bevor du es im Reiter „Änderungen“ übernommen hast.", r.name, r.origin)]
                + r.warnings.map { L("Hinweis: %@", $0.localized) }).joined(separator: "\n")
        }
        if !messageIsError, text == nil { self.source = "" }
    }

    /// „Aktualisieren“ für ein Paket, nil: alle.
    public func update(_ name: String? = nil) async {
        guard let manager, busy == nil else { return }
        await run(name.map { L("Aktualisiere %@ …", $0) } ?? L("Aktualisiere alle Pakete …")) { () throws(HomeEditor.Failure) -> String in
            let results = try manager.update(name)
            var lines: [String] = []
            var failures: [String] = []
            for (n, result) in results {
                switch result {
                case .success(let r) where r.upToDate: lines.append(L("„%@“ ist aktuell.", n))
                case .success(let r):
                    lines.append(L("„%@“ aktualisiert auf %@. Änderungen warten auf deine Bestätigung.", n, String((r.commit ?? "").prefix(7))))
                case .failure(let e): failures.append("\(n): \(e.localized)")
                }
            }
            if !failures.isEmpty { throw HomeEditor.Failure((lines + failures).joined(separator: "\n")) } // schon in der Oberflächensprache
            return lines.isEmpty ? L("Keine Pakete installiert.") : lines.joined(separator: "\n")
        }
    }

    /// „Entfernen“: gilt sofort; geänderte Teile bleiben stehen.
    public func uninstall(_ name: String) async {
        guard let manager, busy == nil else { return }
        await run(L("Entferne %@ …", name)) { () throws(HomeEditor.Failure) -> String in
            let r = try manager.uninstall(name)
            let kept = r.parts.filter { if case .kept = $0.action { true } else { false } }.map(\.name)
            let head = kept.isEmpty ? L("„%@“ entfernt.", name)
                : L("„%@“ entfernt. Stehen gelassen: %@", name, kept.joined(separator: ", "))
            return ([head] + r.warnings.map { L("Hinweis: %@", $0.localized) }).joined(separator: "\n")
        }
    }

    /// „Suchen“: nur auf Klick, ohne Token.
    public func search() async {
        guard busy == nil else { return }
        busy = L("Suche auf GitHub …")
        defer { busy = nil }
        do {
            hits = try await searcher.search(query)
            searched = true
            message = nil
        } catch {
            hits = []
            searched = false
            show(error.message, error: true)
        }
    }

    private func run(_ label: String, _ work: @escaping @Sendable () throws(HomeEditor.Failure) -> String) async {
        busy = label
        message = nil
        let result = await Task.detached { Result(catching: { () throws(HomeEditor.Failure) in try work() }) }.value
        busy = nil
        switch result {
        case .success(let text): show(text, error: false)
        case .failure(let e): show(L("Fehlgeschlagen: %@", e.localized), error: true)
        }
        await reload()
    }

    private func show(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }
}
