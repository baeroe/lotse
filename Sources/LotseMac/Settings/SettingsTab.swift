import CoreGraphics
import LotseCore

/// Reiter des Einstellungsfensters: Titel (auch Fenstertitel), SF Symbol in der Fensterleiste und Inhaltshöhe.
/// Der Rohwert ist `SettingsWindowController.Selection.tab`.
public enum SettingsTab: Int, CaseIterable, Sendable {
    /// `changes` zuletzt: Allgemein bleibt erster Reiter und Standard (Rohwert 0). Die Rohwerte werden nirgends gespeichert.
    case general, voice, notices, approvals, memory, log, mcp, skills, tools, packs, permissions, changes

    /// Schlüssel für das Werkzeug `open_settings` (`SettingsTools.tabs`).
    public var key: String { "\(self)" }
    public init?(key: String) {
        guard let tab = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = tab
    }

    /// Alle Reiter gleich breit, wie in Apples Einstellungsfenstern; breit genug, dass alle zwölf Reiter in die Leiste passen (auch auf Französisch und Spanisch).
    public static let width: CGFloat = 860

    public var title: String {
        switch self {
        case .general: L("Allgemein")
        case .voice: L("Stimme")
        case .notices: L("Meldungen")
        case .approvals: L("Rückfragen")
        case .memory: L("Gedächtnis")
        case .log: L("Protokoll")
        case .mcp: L("MCP-Server")
        case .skills: L("Skills")
        case .tools: L("Tools")
        case .packs: L("Pakete")
        case .permissions: L("Berechtigungen")
        case .changes: L("Änderungen")
        }
    }

    public var symbol: String {
        switch self {
        case .general: "gearshape"
        case .voice: "waveform"
        case .notices: "bell"
        case .approvals: "checkmark.shield"
        case .memory: "brain"
        case .log: "list.bullet.rectangle"
        case .mcp: "puzzlepiece.extension"
        case .skills: "book"
        case .tools: "wrench.and.screwdriver"
        case .packs: "shippingbox"
        case .permissions: "lock"
        case .changes: "checkmark.seal"
        }
    }

    /// Höhe des Inhalts (ohne Titel- und Reiterleiste) beim Öffnen des Reiters.
    public var height: CGFloat {
        switch self {
        case .general: 640
        case .voice: 650
        case .notices: 780
        case .approvals: 520
        case .memory: 400
        case .log: 560
        case .mcp: 520
        case .skills: 470
        case .tools: 520
        case .packs: 600
        case .permissions: 210
        case .changes: 460
        }
    }

    /// Nur das Protokoll darf höher werden; alle anderen Reiter haben eine feste Größe.
    public var isResizable: Bool { self == .log }

    /// Kleinste Inhaltshöhe; beim Protokoll die Untergrenze beim Ziehen.
    public var minHeight: CGFloat { isResizable ? 360 : height }

    /// Neuer Fensterrahmen für diesen Reiter: Oberkante und linke Kante bleiben stehen (AppKit-Koordinaten, Ursprung unten links),
    /// `chrome` ist die Höhe von Titel- und Reiterleiste. `visible` ist der nutzbare Bereich des Bildschirms: höher wird das Fenster
    /// nicht (der Inhalt scrollt dann), und ragte es unten heraus, rückt es nach oben.
    public func frame(from current: CGRect, contentHeight: CGFloat? = nil, chrome: CGFloat, visible: CGRect? = nil) -> CGRect {
        var total = max(contentHeight ?? height, minHeight) + chrome
        var y = current.maxY - total
        if let visible {
            total = min(total, visible.height)
            y = min(max(current.maxY - total, visible.minY), visible.maxY - total)
        }
        return CGRect(x: current.minX, y: y, width: Self.width, height: total)
    }
}
