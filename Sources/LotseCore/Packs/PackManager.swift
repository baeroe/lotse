import Foundation
import os

/// Pakete installieren, verknüpfen, aktualisieren, entfernen und auflisten (V2 Aufgabe 11, Toolkit-Design „Paket-Marketplace“),
/// gleich für CLI (`Lotse pack …`), Reiter „Pakete“ und Lotse-MCP-Server.
///
/// - Checkout unter `packs/<name>/` (git, auf einen Commit festgeschrieben); installierte Teile werden **kopiert** nach
///   `tools/<name>`, `skills/<name>` (atomarer Ordnertausch wie beim Lotse-MCP-Server), MCP-Einträge in `mcp.json` (unter
///   `MCPConfigLock`). `link` legt stattdessen Verknüpfungen auf den Entwicklungsordner an.
/// - Aktiv wird nichts davon von selbst: der bestätigte Stand (`ApprovedState`) sieht neue und geänderte Teile wie jede
///   Änderung von außen, sie warten im Reiter „Änderungen“ (Skripte mit vollem Code, Updates als Diff).
/// - Kollision mit einem vorhandenen Namen → Fehler, außer der Teil gehört laut `packs.lock.json` demselben Paket.
/// - Entfernen wirkt sofort und nimmt nur Teile weg, die laut Lock zum Paket gehören und seitdem unverändert sind.
/// - Schreibt nur in ein eingerichtetes Zuhause (`HomeEditor.requireReady`), nie nach `state/`.
///
/// Synchron (git läuft blockierend): die App ruft es abseits des Main Actors.
public struct PackManager: Sendable {
    public typealias Failure = HomeEditor.Failure

    public enum Action: Equatable, Sendable {
        case installed, updated, unchanged, linked, removed
        /// Schon weg (von Hand gelöscht).
        case gone
        /// Stehen gelassen, mit Grund (englisch).
        case kept(String)
    }

    public struct PartReport: Equatable, Sendable {
        public let kind: PackPartKind
        public let name: String
        public let action: Action
    }

    public struct Report: Equatable, Sendable {
        public let name: String
        public let version: String
        public let origin: String
        public let previousCommit: String?
        public let commit: String?
        public let parts: [PartReport]
        /// Hinweise (z. B. Werte, die wie Geheimnisse aussehen), englisch und in der Oberflächensprache.
        public let warnings: [Failure]
        /// `update`: kein neuer Commit.
        public let upToDate: Bool
    }

    /// Zustand eines installierten Teils.
    public enum PartState: String, Sendable {
        case active, waiting, invalid, missing
    }

    public struct Listed: Equatable, Sendable {
        public struct Part: Equatable, Sendable {
            public let kind: PackPartKind
            public let name: String
            public let state: PartState
            /// Seit dem Installieren verändert (bleibt beim Entfernen stehen).
            public let modified: Bool
        }

        public let name: String
        public let record: PackLock.Record
        public let parts: [Part]

        public var waiting: Int { parts.filter { $0.state == .waiting }.count }
        public var problems: Int { parts.filter { $0.state == .invalid || $0.state == .missing }.count }
    }

    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "packs")

    public let home: LotseHome
    public let legacy: URL?
    public let git: PackGit
    let now: @Sendable () -> Date

    public init(home: LotseHome, legacy: URL? = nil, git: PackGit = PackGit(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.home = home; self.legacy = legacy; self.git = git; self.now = now
    }

    var editor: HomeEditor { HomeEditor(home: home, legacy: legacy) }
    public var packsDirectory: URL { home.root.appendingPathComponent("packs", isDirectory: true) }

    // MARK: Installieren

    public func install(_ source: String, cwd: URL? = nil) throws(Failure) -> Report {
        try editor.requireReady()
        let src = try PackSource.parse(source, cwd: cwd)
        return try PackLock.withLock(home) { () throws(Failure) in
            var lock = try PackLock.read(home)
            return try fetchAndApply(src, lock: &lock, expectedName: nil, previousCommit: nil)
        }
    }

    /// Holen, prüfen, einspielen; unter der Paket-Sperre.
    private func fetchAndApply(_ src: PackSource, lock: inout PackLock, expectedName: String?,
                               previousCommit: String?) throws(Failure) -> Report {
        let packs = try HomeTarget.areaRoot(.packs, home: home, create: true) // geprüfter Bereich (echter Ordner im Zuhause)
        HomeTarget.sweepPacks(home: home)
        let tmp = packs.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        defer { try? SafeFS.removeTree(tmp.path) }
        let commit = try git.checkout(url: src.url, ref: src.ref, into: tmp)
        if let expectedName, let previousCommit, commit == previousCommit, let record = lock.packs[expectedName] {
            return Report(name: expectedName, version: record.version, origin: record.origin, previousCommit: previousCommit,
                          commit: commit, parts: [], warnings: [], upToDate: true)
        }
        let root = src.subpath.map { URL(fileURLWithPath: tmp.path).appendingPathComponent($0, isDirectory: true) } ?? tmp
        if let sub = src.subpath { _ = try PackPlan.realPath(sub, in: tmp.path, last: S_IFDIR) }
        let plan = try PackPlan.read(root: root, derivedName: src.derivedName, home: home)
        if let expectedName, plan.name != expectedName {
            throw .text("Das Paket unter %@ heißt jetzt „%@“ statt „%@“. Entferne %@ und installiere es neu.", src.spec, plan.name, expectedName, expectedName)
        }
        if let existing = lock.packs[plan.name], existing.linked || existing.source != src.spec {
            throw .text("Ein Paket „%@“ ist schon installiert (aus %@). Entferne es zuerst.", plan.name, existing.origin)
        }
        // Zeitpunkt der ersten Installation bleibt beim Aktualisieren.
        let record = PackLock.Record(source: src.spec, kind: src.kind, ref: src.ref, commit: commit, linked: false, version: plan.version,
                                     description: plan.description, installedAt: lock.packs[plan.name]?.installedAt ?? now(), parts: [])
        let parts = try apply(plan, record: record, lock: &lock, link: false)
        try place(tmp, as: plan.name)
        return Report(name: plan.name, version: plan.version, origin: lock.packs[plan.name]?.origin ?? record.origin,
                      previousCommit: previousCommit, commit: commit, parts: parts, warnings: plan.warnings, upToDate: false)
    }

    // MARK: Verknüpfen

    /// Entwicklung: Tools und Skills als Verknüpfung auf `folder/tools/<name>` bzw. `folder/skills/<name>`, MCP-Einträge kopiert.
    /// Änderungen im Ordner warten wie jede Änderung auf Bestätigung.
    public func link(_ folder: String, cwd: URL? = nil) throws(Failure) -> Report {
        try editor.requireReady()
        let path = try Self.resolveFolder(folder, cwd: cwd)
        return try PackLock.withLock(home) { () throws(Failure) in
            var lock = try PackLock.read(home)
            return try linkLocked(path, lock: &lock)
        }
    }

    static func resolveFolder(_ folder: String, cwd: URL?) throws(Failure) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url: URL
        if folder == "~" { url = home } else if folder.hasPrefix("~/") { url = home.appendingPathComponent(String(folder.dropFirst(2))) } else if folder.hasPrefix("/") {
            url = URL(fileURLWithPath: folder)
        } else if let cwd {
            url = cwd.appendingPathComponent(folder)
        } else {
            throw .text("Gib einen absoluten Pfad zum Paketordner an.")
        }
        guard let canonical = SkillCatalog.canonical(url.path), SkillCatalog.isDirectory(canonical) else {
            throw .text("%@ ist kein Ordner.", ForeignText.line(folder, limit: 120))
        }
        return canonical
    }

    private func linkLocked(_ path: String, lock: inout PackLock) throws(Failure) -> Report {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let plan = try PackPlan.read(root: root, derivedName: PackSource.sanitized(root.lastPathComponent), home: home)
        if plan.parts.contains(where: { $0.item.path == "." }) {
            throw .text("Zum Verknüpfen müssen Skills in skills/<name>/ liegen (oder es gibt eine %@); eine SKILL.md oben im Ordner lässt sich nur installieren.", PackManifest.fileName)
        }
        if let existing = lock.packs[plan.name], !existing.linked || existing.source != path {
            throw .text("Ein Paket „%@“ ist schon installiert (aus %@). Entferne es zuerst.", plan.name, existing.origin)
        }
        let previous = lock.packs[plan.name]
        let record = PackLock.Record(source: path, kind: .local, ref: nil, commit: nil, linked: true, version: plan.version,
                                     description: plan.description, installedAt: previous?.installedAt ?? now(), parts: [])
        let parts = try apply(plan, record: record, lock: &lock, link: true)
        return Report(name: plan.name, version: plan.version, origin: record.origin, previousCommit: nil, commit: nil, parts: parts,
                      warnings: plan.warnings, upToDate: false)
    }

    // MARK: Aktualisieren

    /// Holt den Ref, mit dem das Paket installiert wurde (sonst den Standard-Branch), neu. Gibt es einen neuen Commit, wird
    /// er wie beim Installieren eingespielt: geänderte Teile warten mit Diff auf Bestätigung, bis dahin bleibt ein Tool oder
    /// eine Skill inaktiv (ein MCP-Eintrag behält die bestätigte Fassung). Verknüpfte Pakete lesen ihren Ordner neu.
    /// `name` nil: alle Pakete.
    public func update(_ name: String? = nil) throws(Failure) -> [(name: String, result: Result<Report, Failure>)] {
        try editor.requireReady()
        let names: [String]
        if let name {
            guard HomeTarget.validPackName(name), try PackLock.read(home).packs[name] != nil else { throw Self.notInstalled(name) }
            names = [name]
        } else {
            names = try PackLock.read(home).packs.keys.sorted()
        }
        return names.map { n in
            let result = Result<Report, Failure>(catching: { () throws(Failure) -> Report in
                try PackLock.withLock(home) { () throws(Failure) in
                    var lock = try PackLock.read(home)
                    guard let record = lock.packs[n] else { throw Self.notInstalled(n) }
                    if record.linked { return try linkLocked(record.source, lock: &lock) }
                    let parsed = try PackSource.parse(record.source)
                    let src = PackSource(kind: parsed.kind, url: parsed.url, subpath: parsed.subpath, ref: record.ref, spec: parsed.spec,
                                         localPath: parsed.localPath)
                    return try fetchAndApply(src, lock: &lock, expectedName: n, previousCommit: record.commit)
                }
            })
            return (n, result)
        }
    }

    // MARK: Entfernen

    /// Wirkt sofort. Entfernt nur Teile, die laut Lock zum Paket gehören und seitdem unverändert sind; geänderte bleiben mit
    /// Hinweis stehen. Danach sind Checkout und Lock-Eintrag weg.
    public func uninstall(_ name: String) throws(Failure) -> Report {
        try editor.requireReady()
        return try PackLock.withLock(home) { () throws(Failure) in
            var lock = try PackLock.read(home)
            guard HomeTarget.validPackName(name), let record = lock.packs[name] else { throw Self.notInstalled(name) }
            // Jeder Teil für sich: scheitert einer (etwa weil skills/ inzwischen eine Verknüpfung ist), bleibt er mit Grund
            // stehen, die übrigen werden trotzdem entfernt und das Ergebnis nennt genau, was weg ist.
            var reports: [PartReport] = [], warnings: [Failure] = []
            for part in record.parts {
                let action: Action
                do throws(Failure) { action = try remove(part) } catch {
                    action = .kept(error.message)
                    warnings.append(error.prefixed(english: "\(part.kind.label) \(part.name)", localized: "\(Self.kindTitle(part.kind)) \(part.name)"))
                }
                reports.append(PartReport(kind: part.kind, name: part.name, action: action))
            }
            do throws(Failure) { try HomeTarget.resolve(.packs, name, home: home).remove() } catch {
                warnings.append(error.prefixed("packs/\(name)"))
            }
            lock.packs[name] = nil
            try lock.write(home)
            Self.log.info("Paket \(name, privacy: .public) entfernt")
            return Report(name: name, version: record.version, origin: record.origin, previousCommit: record.commit, commit: nil,
                          parts: reports, warnings: warnings, upToDate: false)
        }
    }

    /// `origins()` abseits des Main Actors.
    public static func origins(of home: LotseHome) async -> [String: PackOrigin] {
        await Task.detached { PackManager(home: home).origins() }.value
    }

    static func notInstalled(_ name: String) -> Failure {
        .text("Es ist kein Paket „%@“ installiert.", ForeignText.line(name, limit: 64))
    }

    // MARK: Auflisten

    public func list() throws(Failure) -> [Listed] {
        let lock = try PackLock.read(home)
        let approvals = ApprovedState.standard(home)
        approvals.load(approveExisting: false)
        let mcp = try? editor.readMCPConfig()
        return lock.packs.keys.sorted().map { name in
            let record = lock.packs[name]!
            let parts = record.parts.map { p -> Listed.Part in
                let state: PartState = switch approvals.status(p.kind.approvalKind, p.name) {
                case .approved: .active
                case .new, .changed: .waiting
                case .invalid: .invalid
                case .deleted: .missing
                }
                let current = current(p, mcp: mcp)
                let modified = current != .missing && !Self.matches(p, current)
                return Listed.Part(kind: p.kind, name: p.name, state: state, modified: modified)
            }
            return Listed(name: name, record: record, parts: parts)
        }
    }

    // MARK: Einspielen

    private func root(_ kind: PackPartKind) -> URL { kind == .tool ? home.toolsDirectory : home.skillsDirectory }

    /// Was jetzt dort steht, wo ein Teil hingehört.
    enum Current: Equatable {
        case missing
        /// Eine Verknüpfung mit diesem Ziel.
        case link(String)
        /// Ordner-Hash bzw. Hash des MCP-Eintrags ohne Schalter.
        case hash(String)
        /// Da, aber nicht lesbar (zu groß, kaputte Verknüpfung darin, ungültiger Name …): zählt nie als unverändert.
        case unreadable
    }

    func current(_ part: PackLock.Part, mcp: MCPConfigFile?) -> Current { current(part.kind, part.name, mcp: mcp) }

    func current(_ kind: PackPartKind, _ name: String, mcp: MCPConfigFile?) -> Current {
        switch kind {
        case .tool, .skill:
            guard let target = try? HomeTarget.resolve(kind, name, home: home) else { return .unreadable }
            switch target.entry {
            case .missing: return .missing
            case .link(let dest): return .link(dest)
            case .other: return .unreadable
            case .folder: return (try? Snapshot.folder(target.url)).map { .hash($0.hash) } ?? .unreadable
            }
        case .mcpServer:
            guard let mcp else { return .unreadable }
            return mcp.rawServers[name].map { .hash(Self.entryHash($0)) } ?? .missing
        }
    }

    /// Steht dort genau, was das Paket laut Lock hingelegt hat?
    static func matches(_ part: PackLock.Part, _ current: Current) -> Bool {
        switch current {
        case .missing, .unreadable: false
        case .link(let dest): part.linkTarget == dest
        case .hash(let h): part.linkTarget == nil && !part.hash.isEmpty && part.hash == h
        }
    }

    /// Herkunft je Teil („tool/<name>“, „skill/<name>“, „mcpServer/<name>“, wie `ApprovalEntry.id`) für Fenster und Reiter:
    /// `verified` nur, wenn der Teil jetzt genau das enthält, was das Paket hingelegt hat. Ohne (lesbare) Lock-Datei leer.
    /// Hasht die Paket-Teile: nicht auf dem Main Actor aufrufen (`origins(of:)`).
    public func origins() -> [String: PackOrigin] {
        guard let lock = try? PackLock.read(home) else { return [:] }
        let mcp = try? editor.readMCPConfig()
        var out: [String: PackOrigin] = [:]
        for record in lock.packs.values {
            for p in record.parts {
                out["\(p.kind.approvalKind.rawValue)/\(p.name)"] = Self.matches(p, current(p, mcp: mcp)) ? .verified(record.origin) : .unknown
            }
        }
        return out
    }

    /// Hash eines MCP-Eintrags ohne die Schalter (`disabled`, `disabledTools`, `tools`): Abschalten ist keine Änderung am Paket.
    static func entryHash(_ entry: JSONValue) -> String {
        guard case .object(var o) = entry else { return MCPServerSource.snapshot(of: entry).hash }
        for k in MCPServerSource.switchFields { o[k] = nil }
        return MCPServerSource.snapshot(of: .object(o)).hash
    }

    /// Prüft Kollisionen, schreibt die Teile, entfernt weggefallene eigene Teile und trägt das Paket in die Lock-Datei ein
    /// (auch nach einem Fehler mittendrin, mit den bis dahin geschriebenen Teilen).
    private func apply(_ plan: PackPlan, record: PackLock.Record, lock: inout PackLock, link: Bool) throws(Failure) -> [PartReport] {
        let previous = lock.packs[plan.name]?.parts ?? []
        let mcp = try editor.readMCPConfig()
        // Erst alles prüfen, dann schreiben.
        for part in plan.parts {
            let kind = part.item.kind, name = part.item.name
            if let owner = lock.owner(kind, name), owner != plan.name {
                throw .text("%@ „%@“ gehört zum Paket „%@“. Nichts wurde installiert.", english: [kind.label, name, owner], localized: [Self.kindTitle(kind), name, owner])
            }
            let owned = previous.contains { $0.kind == kind && $0.name == name }
            if !owned {
                let exists: Bool
                switch kind {
                case .tool, .skill: exists = FolderSource(kind: kind.approvalKind, root: root(kind)).keys()?.contains { $0.lowercased() == name.lowercased() } ?? false
                case .mcpServer: exists = mcp?.rawServers.keys.contains { $0.lowercased() == name.lowercased() } ?? false
                }
                if exists {
                    throw .text("%@ „%@“ gibt es schon, aber nicht aus diesem Paket. Benenne es um oder entferne es zuerst. Nichts wurde installiert.", english: [kind.label, name], localized: [Self.kindTitle(kind), name])
                }
            }
        }
        var written: [PackLock.Part] = [], reports: [PartReport] = []
        var failure: Failure?
        func save() throws(Failure) {
            var r = record
            r.parts = written
            lock.packs[plan.name] = r
            try lock.write(home)
        }
        do throws(Failure) {
            for part in plan.parts where part.item.kind != .mcpServer {
                let prev = previous.first { $0.kind == part.item.kind && $0.name == part.item.name }
                let (action, entry) = try writeFolderPart(part, previous: prev, link: link)
                written.append(entry)
                reports.append(PartReport(kind: part.item.kind, name: part.item.name, action: action))
            }
            let servers = plan.parts.filter { $0.item.kind == .mcpServer }
            if !servers.isEmpty {
                let results = try MCPConfigLock.withLock(home.mcpFile) { () throws(Failure) -> [(PackLock.Part, Action)] in
                    try writeServers(servers, previous: previous)
                }
                for (entry, action) in results {
                    written.append(entry)
                    reports.append(PartReport(kind: entry.kind, name: entry.name, action: action))
                }
            }
            // Teile, die das Paket nicht mehr enthält.
            for old in previous where !plan.parts.contains(where: { $0.item.kind == old.kind && $0.item.name == old.name }) {
                let action = try remove(old)
                if case .kept = action { written.append(old) }
                reports.append(PartReport(kind: old.kind, name: old.name, action: action))
            }
        } catch {
            failure = error
        }
        try save()
        if let failure { throw failure }
        Self.log.info("Paket \(plan.name, privacy: .public) eingespielt: \(reports.count, privacy: .public) Teile")
        return reports
    }

    private func writeFolderPart(_ part: PackPlan.Part, previous: PackLock.Part?,
                                 link: Bool) throws(Failure) -> (Action, PackLock.Part) {
        let kind = part.item.kind, name = part.item.name
        let target = try HomeTarget.resolve(kind, name, home: home, create: true)
        let now = current(kind, name, mcp: nil)
        if let previous, now != .missing, !Self.matches(previous, now) {
            return (.kept(now == .unreadable ? Self.unreadableReason : "changed since it was installed; your version stays (remove it to get the pack's version)"),
                    previous)
        }
        if link {
            guard let dest = part.folder?.path else { throw .text("%@: nichts zum Verknüpfen.", name) }
            if now == .link(dest) { return (.unchanged, PackLock.Part(kind: kind, name: name, hash: "", linkTarget: dest)) }
            try target.remove()
            do throws(SafeFS.Failure) { try target.link(to: dest) } catch {
                throw .text("%@ %@ ließ sich nicht verknüpfen: %@", english: [kind.label, name, error.text], localized: [Self.kindTitle(kind), name, error.localizedText])
            }
            return (.linked, PackLock.Part(kind: kind, name: name, hash: "", linkTarget: dest))
        }
        guard let snapshot = part.snapshot else { throw .text("%@: kein Inhalt.", name) }
        if now == .hash(snapshot.hash) { return (.unchanged, PackLock.Part(kind: kind, name: name, hash: snapshot.hash)) }
        try target.replace(with: snapshot.files, replaceLink: true) // war es vorher verknüpft, fällt die Verknüpfung weg
        let hash = (try? Snapshot.folder(target.url))?.hash ?? snapshot.hash
        return (previous == nil ? .installed : .updated, PackLock.Part(kind: kind, name: name, hash: hash))
    }

    static let unreadableReason = "could not be read (too large or broken), so Lotse cannot tell whether you changed it; left in place"

    /// „Tool“, „Skill“, „MCP-Server“ in der Oberflächensprache (englisch in CLI und Lotse-MCP-Server).
    static func kindTitle(_ kind: PackPartKind) -> String { ApprovalTexts.kindTitle(kind.approvalKind) }

    /// MCP-Einträge setzen (unter `MCPConfigLock`). Schalter, die der Nutzer gesetzt hat (`disabled`, `disabledTools`,
    /// `tools`), bleiben beim Aktualisieren erhalten.
    private func writeServers(_ servers: [PackPlan.Part], previous: [PackLock.Part]) throws(Failure) -> [(PackLock.Part, Action)] {
        var config = try editor.readMCPConfig() ?? .empty
        var out: [(PackLock.Part, Action)] = [], changed = false
        for part in servers {
            let name = part.item.name
            guard case .object(var entry)? = part.entry else { continue }
            let prev = previous.first { $0.kind == .mcpServer && $0.name == name }
            let disk = config.rawServers[name]
            if let prev, let disk, Self.entryHash(disk) != prev.hash {
                out.append((prev, .kept("changed since it was installed; your version stays")))
                continue
            }
            if prev != nil, let kept = disk?.objectValue {
                for k in MCPServerSource.switchFields { if let v = kept[k] { entry[k] = v } }
            }
            let value = JSONValue.object(entry)
            let hash = Self.entryHash(value)
            if let disk, Self.entryHash(disk) == hash {
                out.append((PackLock.Part(kind: .mcpServer, name: name, hash: hash), .unchanged))
                continue
            }
            config.setRaw(name, value)
            if let problem = config.errors[name] { throw Failure(problem).prefixed("mcp/\(name).json") }
            changed = true
            out.append((PackLock.Part(kind: .mcpServer, name: name, hash: hash), prev == nil ? .installed : .updated))
        }
        if changed { try editor.saveMCPConfig(config) }
        return out
    }

    /// Einen eigenen Teil entfernen, wenn er unverändert ist. Ziel nur über `HomeTarget` (gültiger Name, direkt in tools/ bzw.
    /// skills/); was sich nicht lesen lässt, bleibt stehen.
    private func remove(_ part: PackLock.Part) throws(Failure) -> Action {
        switch part.kind {
        case .tool, .skill:
            let target = try HomeTarget.resolve(part.kind, part.name, home: home)
            let now = current(part, mcp: nil)
            if now == .missing { return .gone }
            if now == .unreadable { return .kept(Self.unreadableReason) }
            guard Self.matches(part, now) else { return .kept("changed since it was installed; left in place") }
            try target.remove()
            return .removed
        case .mcpServer:
            return try MCPConfigLock.withLock(home.mcpFile) { () throws(Failure) -> Action in
                guard var config = try editor.readMCPConfig(), let disk = config.rawServers[part.name] else { return .gone }
                guard Self.matches(part, .hash(Self.entryHash(disk))) else { return .kept("changed since it was installed; left in place") }
                config.setRaw(part.name, nil)
                try editor.saveMCPConfig(config)
                return .removed
            }
        }
    }

    /// Checkout nach `packs/<name>` (tauscht einen älteren aus; der liegt danach unter `checkout` und wird dort weggeräumt).
    private func place(_ checkout: URL, as name: String) throws(Failure) {
        try HomeTarget.resolve(.packs, name, home: home).place(checkout)
    }
}
