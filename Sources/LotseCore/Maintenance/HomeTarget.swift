import Foundation

/// Die einzige Stelle, über die Lotse in `tools/`, `skills/` oder `packs/` anlegt, ersetzt oder löscht (V2 Aufgabe 11,
/// Fix-Runden 1 und 2, Gesamt-Review I2): Pakete (Installieren, Aktualisieren, Verknüpfen, Entfernen, Aufräumen), `HomeEditor`
/// (Lotses MCP-Server), „Verwerfen“ im Reiter „Änderungen“ (`FolderSource.restore`) und die Vorlage „Neues Tool…“
/// (`ToolCatalog.createTemplate`). Genau ein Eintrag direkt im Bereich, damit weder eine von außen geschriebene
/// `packs.lock.json` noch ein Agent mit Schreibrecht im Zuhause etwas anderswo trifft. Ein Bereich, der eine Verknüpfung ist,
/// wird gelesen (Katalog, bestätigter Stand), aber nie beschrieben.
///
/// - Name nach der Regel der Art (`PackPartKind.validName`, Pakete wie Skills): kein „/“, „..“, nichts Absolutes, keine
///   Steuerzeichen. Verwerfen nimmt jeden Namen, der genau ein Eintrag im Bereich ist (`resolve(entry:in:home:)`).
/// - Pfade über das aufgelöste Zuhause; jeder Aufruf geht über `SafeFS` und schlägt fehl, sobald auf dem Weg eine Verknüpfung
///   liegt, auch wenn jemand den Bereich erst nach der Prüfung gegen eine tauscht.
/// - Das Ziel selbst wird nie verfolgt: Löschen nimmt eine Verknüpfung weg, Umbenennen betrifft den Eintrag im Bereich.
struct HomeTarget {
    enum Area: String, Sendable { case tools, skills, packs }

    let area: Area
    let name: String
    /// Aufgelöster Bereich und Ziel darin.
    let root: URL
    let url: URL

    static func area(for kind: PackPartKind) -> Area { kind == .tool ? .tools : .skills }

    static func validPackName(_ name: String) -> Bool { SkillCatalog.validName(name) }

    /// Nur für Tests: läuft nach jeder Prüfung eines Bereichs, bevor irgendetwas angefasst wird (dort tauschen Tests den
    /// Bereich gegen eine Verknüpfung).
    @TaskLocal static var afterCheck: (@Sendable (Area) -> Void)?

    /// Prüft Name und Bereich; `create` legt einen fehlenden Bereich an (0700). Fehler, wenn etwas nicht stimmt (dann wird
    /// nichts angefasst).
    static func resolve(_ area: Area, _ name: String, home: LotseHome, create: Bool = false) throws(HomeEditor.Failure) -> HomeTarget {
        let nameOK = switch area {
        case .tools: PackPartKind.tool.validName(name)
        case .skills: PackPartKind.skill.validName(name)
        case .packs: validPackName(name)
        }
        guard nameOK else {
            throw .text("„%@“ ist kein gültiger Name in %@/; Lotse fasst dort nichts an.", ForeignText.line(name, limit: 64), area.rawValue)
        }
        let root = try areaRoot(area, home: home, create: create)
        return HomeTarget(area: area, name: name, root: root, url: root.appendingPathComponent(name, isDirectory: true))
    }

    /// Für einen Eintrag, der schon im Bereich liegt (Verwerfen): jeder Name, der genau ein Eintrag direkt im Bereich ist
    /// (nicht leer, kein „.“/„..“, kein „/“, kein NUL), auch wenn er nicht den Katalog-Regeln folgt.
    static func resolve(entry name: String, in area: Area, home: LotseHome) throws(HomeEditor.Failure) -> HomeTarget {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw .text("„%@“ ist kein gültiger Name in %@/; Lotse fasst dort nichts an.", ForeignText.line(name, limit: 64), area.rawValue)
        }
        let root = try areaRoot(area, home: home)
        return HomeTarget(area: area, name: name, root: root, url: root.appendingPathComponent(name, isDirectory: true))
    }

    static func resolve(_ kind: PackPartKind, _ name: String, home: LotseHome, create: Bool = false) throws(HomeEditor.Failure) -> HomeTarget {
        try resolve(area(for: kind), name, home: home, create: create)
    }

    /// Der aufgelöste Bereich, ein echter Ordner im aufgelösten Zuhause (`create`: fehlt er, wird er angelegt, 0700).
    static func areaRoot(_ area: Area, home: LotseHome, create: Bool = false) throws(HomeEditor.Failure) -> URL {
        guard let homeRoot = SkillCatalog.canonical(home.root.path) else {
            throw .text("Den Lotse-Ordner %@ gibt es noch nicht. Starte Lotse zuerst einmal. Nichts wurde geschrieben.", home.root.path)
        }
        let root = URL(fileURLWithPath: homeRoot, isDirectory: true).appendingPathComponent(area.rawValue, isDirectory: true)
        var ok = false
        do throws(SafeFS.Failure) {
            switch try SafeFS.entry(root.path) {
            case .directory: ok = true
            case .missing where create:
                do throws(SafeFS.Failure) { try SafeFS.makeDirectory(root.path) } catch where error.code == EEXIST {}
                ok = try SafeFS.entry(root.path) == .directory
            default: break
            }
        } catch {}
        guard ok else { throw areaFailure(area) }
        afterCheck?(area)
        return root
    }

    static func areaFailure(_ area: Area) -> HomeEditor.Failure {
        .text("%@/ im Lotse-Ordner ist eine Verknüpfung oder kein Ordner; Lotse arbeitet nur in echten Ordnern.", area.rawValue)
    }

    /// Was dort liegt, ohne Verknüpfungen zu verfolgen. Nicht erreichbar (Verknüpfung auf dem Weg): `.other`.
    enum Entry: Equatable {
        case missing
        case link(String)
        case folder
        case other
    }

    var entry: Entry {
        switch try? SafeFS.entry(url.path) {
        case .missing: .missing
        case .link: (try? SafeFS.readLink(url.path)).map { .link($0) } ?? .other
        case .directory: .folder
        default: .other
        }
    }

    /// Weg damit: eine Verknüpfung (oder Datei) wird gelöscht, ein Ordner erst im Bereich beiseite umbenannt, dann über
    /// Deskriptoren gelöscht. Nichts davon folgt einer Verknüpfung.
    func remove() throws(HomeEditor.Failure) {
        do throws(SafeFS.Failure) {
            switch try SafeFS.entry(url.path) {
            case .missing: return
            case .directory:
                let gone = root.appendingPathComponent(".\(name).deleted-\(UUID().uuidString)", isDirectory: true)
                try SafeFS.rename(url.path, gone.path, exclusive: true)
                try? SafeFS.removeTree(gone.path) // liegt schon versteckt beiseite; Reste räumt `sweep` bzw. der nächste Lauf weg
            default:
                try SafeFS.unlink(url.path)
            }
        } catch {
            throw .text("%@ konnte nicht entfernt werden: %@.", english: ["\(area.rawValue)/\(name)", error.text],
                        localized: ["\(area.rawValue)/\(name)", error.localizedText])
        }
    }

    /// Ersetzt den Eintrag ganz durch einen neuen Ordner mit `files`: daneben bauen (versteckt), dann in einem Schritt
    /// eintauschen (`RENAME_SWAP`) bzw. umbenennen, wenn es ihn noch nicht gab; die App sieht nie einen halben Ordner. Eine
    /// Verknüpfung oder Datei an der Stelle: Fehler (`replaceLink` nimmt eine Verknüpfung vorher weg).
    func replace(with files: [SnapshotFile], replaceLink: Bool = false) throws(HomeEditor.Failure) {
        let label = "\(area.rawValue)/\(name)"
        var exists = false
        switch entry {
        case .missing: break
        case .folder: exists = true
        case .link where replaceLink: try remove()
        case .link: throw .text("%@ ist eine Verknüpfung auf einen Ordner anderswo; Lotse schreibt dort nicht.", label)
        case .other: throw .text("%@ gibt es, ist aber kein Ordner.", label)
        }
        let fresh = root.appendingPathComponent(".\(name).new-\(UUID().uuidString)", isDirectory: true)
        do throws(SafeFS.Failure) { try SafeFS.writeNewFolder(fresh.path, files: files) } catch {
            try? SafeFS.removeTree(fresh.path)
            throw .text("Die Dateien konnten nicht geschrieben werden: %@", english: [error.text], localized: [error.localizedText])
        }
        do throws(SafeFS.Failure) {
            try SafeFS.rename(fresh.path, url.path, swap: exists, exclusive: !exists)
        } catch {
            try? SafeFS.removeTree(fresh.path)
            throw .text("Der Ordner konnte nicht eingesetzt werden: %@. Nichts wurde geändert.", english: [error.text], localized: [error.localizedText])
        }
        // Nach dem Tausch liegt unter `fresh` der alte Inhalt (bei einem Tausch in letzter Sekunde auch eine Verknüpfung:
        // `removeTree` nimmt dann nur sie weg).
        if exists { try? SafeFS.removeTree(fresh.path) }
    }

    /// Verknüpfung `url` → `destination` (die Stelle muss frei sein).
    func link(to destination: String) throws(SafeFS.Failure) {
        try SafeFS.symlink(destination, at: url.path)
    }

    /// Einen fertigen Ordner (im selben Bereich) hierher bringen; ein älterer Ordner wird eingetauscht und liegt danach unter
    /// `source`, eine Verknüpfung oder Datei an der Stelle fällt vorher weg.
    func place(_ source: URL) throws(HomeEditor.Failure) {
        let current = entry
        if current != .folder, current != .missing { try remove() }
        do throws(SafeFS.Failure) {
            try SafeFS.rename(source.path, url.path, swap: current == .folder, exclusive: current != .folder)
        } catch {
            throw .text("Der Checkout ließ sich nicht einsetzen: %@.", english: [error.text], localized: [error.localizedText])
        }
    }

    /// Reste abgebrochener Paketvorgänge in `packs/` (`.incoming-…`, `.<name>.deleted-…`) wegräumen. Nur unter der
    /// Paket-Sperre (nur Paketvorgänge schreiben in `packs/`).
    static func sweepPacks(home: LotseHome) {
        guard let root = try? areaRoot(.packs, home: home), let names = try? SafeFS.list(root.path) else { return }
        for n in names where n.hasPrefix(".incoming-") || (n.hasPrefix(".") && n.contains(".deleted-")) {
            try? SafeFS.removeTree(root.appendingPathComponent(n).path)
        }
    }
}
