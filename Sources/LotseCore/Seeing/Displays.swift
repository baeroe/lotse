import CoreGraphics
import Foundation

/// Ein Bildschirm: Kennung (`CGDirectDisplayID`), Name aus dem System, Rahmen in Bildschirmpunkten (Ursprung oben links,
/// wie Accessibility und CGEvent) und ob er eine Notch hat.
public struct DisplayInfo: Equatable, Sendable {
    public var id: UInt32
    public var name: String
    public var frame: CGRect
    public var notch: Bool
    public init(id: UInt32, name: String, frame: CGRect, notch: Bool = false) {
        self.id = id; self.name = name; self.frame = frame; self.notch = notch
    }
}

/// Alle Bildschirme in fester Reihenfolge (`Displays.ordered`), dazu der mit dem vorderen Fenster und der mit dem Mauszeiger.
public struct DisplayList: Equatable, Sendable {
    public var displays: [DisplayInfo]
    /// Index des Bildschirms mit dem vorderen Fenster; nil = kein Fenster.
    public var active: Int?
    /// Index des Bildschirms mit dem Mauszeiger.
    public var pointer: Int?

    /// Ordnet `displays` selbst; `window` und `pointer` in Bildschirmpunkten (oben links).
    public init(_ displays: [DisplayInfo], window: CGRect? = nil, pointer: CGPoint? = nil) {
        self.displays = Displays.ordered(displays)
        let frames = self.displays.map(\.frame)
        active = window.flatMap { Displays.largestOverlap(frames, with: $0) }
        self.pointer = pointer.flatMap { Displays.containing(frames, point: $0) }
    }
}

/// Reine Geometrie über mehrere Bildschirme: Reihenfolge, Lage („left“, „top right“), welcher gemeint ist (`screenshot` mit
/// `display`) und auf welchem gerade gearbeitet wird (Insel).
public enum Displays {
    /// Links nach rechts, bei übereinander liegenden (ihre Breiten überlappen sich) oben nach unten.
    public static func ordered(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        displays.sorted { a, b in
            let overlapX = min(a.frame.maxX, b.frame.maxX) - max(a.frame.minX, b.frame.minX)
            if overlapX > 0, a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return a.frame.minY < b.frame.minY
        }
    }

    /// Index des Bildschirms, den `rect` am stärksten überlappt; nil ohne Überlappung.
    public static func largestOverlap(_ frames: [CGRect], with rect: CGRect) -> Int? {
        func area(_ f: CGRect) -> CGFloat {
            let i = f.intersection(rect)
            return i.isNull ? 0 : i.width * i.height
        }
        guard let best = frames.indices.max(by: { area(frames[$0]) < area(frames[$1]) }), area(frames[best]) > 0 else { return nil }
        return best
    }

    /// Index des Bildschirms, auf dem `point` liegt (rechter und unterer Rand gehören zum Nachbarn).
    public static func containing(_ frames: [CGRect], point: CGPoint) -> Int? {
        frames.firstIndex { $0.contains(point) }
    }

    /// Lage je Bildschirm relativ zu den anderen: „left“, „right“, „top“, „bottom“, „middle“ oder zusammen („top left“);
    /// nil für einen einzelnen oder einen, der sich nicht abgrenzen lässt.
    public static func positions(_ frames: [CGRect]) -> [String?] {
        frames.indices.map { i in
            let f = frames[i], others = frames.indices.filter { $0 != i }.map { frames[$0] }
            guard !others.isEmpty else { return nil }
            func word(before: Bool, after: Bool, _ first: String, _ last: String) -> String? {
                switch (before, after) {
                case (false, true): first
                case (true, false): last
                case (true, true): "middle"
                case (false, false): nil
                }
            }
            // Ein anderer liegt links, wenn seine Mitte links vom eigenen Rand liegt (ein breiter darunter zählt nicht).
            let h = word(before: others.contains { $0.midX <= f.minX }, after: others.contains { $0.midX >= f.maxX }, "left", "right")
            let v = word(before: others.contains { $0.midY <= f.minY }, after: others.contains { $0.midY >= f.maxY }, "top", "bottom")
            switch (v, h) {
            case (nil, nil): return nil
            case (let v?, nil): return v
            case (nil, let h?): return h
            case (let v?, let h?): return v == "middle" && h == "middle" ? "middle" : [v, h].filter { $0 != "middle" }.joined(separator: " ")
            }
        }
    }

    /// Zeile für das Modell, nur bei mehreren Bildschirmen (sonst leer): Nummer, Name, Lage, vorderes Fenster, Mauszeiger.
    /// Namen sind Fremdinhalt der Geräte und werden maskiert.
    public static func describe(_ list: DisplayList) -> String {
        guard list.displays.count > 1 else { return "" }
        let places = positions(list.displays.map(\.frame))
        let items = list.displays.indices.map { i in
            var notes = [places[i]].compactMap { $0 }
            if list.active == i { notes.append("front window") }
            if list.pointer == i { notes.append("mouse pointer") }
            let name = "\(i + 1) \"\(ForeignText.line(list.displays[i].name, limit: 60))\""
            return notes.isEmpty ? name : "\(name) (\(notes.joined(separator: ", ")))"
        }
        return "Displays: " + items.joined(separator: "; ") + "."
    }

    /// Was `screenshot` mit `display` aufnimmt.
    public enum Choice: Equatable, Sendable {
        /// Wie ohne Angabe: das vordere Fenster auf seinem Bildschirm.
        case front
        /// Jeder Bildschirm als eigenes Bild, in der Reihenfolge der Liste.
        case all
        /// Ein ganzer Bildschirm (Index in der Liste).
        case one(Int)
    }

    /// `request`: leer/„front“ = vorderes Fenster, „all“, eine Nummer aus der Liste, eine Lage („left“, „top right“, auch
    /// deutsch) oder ein Teil des Namens (ohne Groß/klein). Bei nur einem Bildschirm immer `front` (außer „all“).
    /// nil = nicht eindeutig oder unbekannt.
    public static func choose(_ request: String?, in list: DisplayList) -> Choice? {
        let r = (request ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["", "front", "active", "current", "default"].contains(r) { return .front }
        if ["all", "every", "both", "alle", "beide"].contains(r) { return .all }
        let n = list.displays.count
        if n <= 1 { return .front }  // nur ein Bildschirm: jede Angabe meint ihn
        if let k = Int(r.hasPrefix("#") ? String(r.dropFirst()) : r) { return k >= 1 && k <= n ? .one(k - 1) : nil }
        if r == "pointer" || r == "mouse" { return list.pointer.map { .one($0) } }
        let german = ["links": "left", "rechts": "right", "oben": "top", "unten": "bottom", "mitte": "middle"]
        let words = Set(r.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).map { german[String($0)] ?? String($0) })
        let places = positions(list.displays.map(\.frame))
        let byPosition = places.indices.filter { i in
            guard let p = places[i] else { return false }
            return !words.isEmpty && words.isSubset(of: Set(p.split(separator: " ").map(String.init)))
        }
        if byPosition.count == 1 { return .one(byPosition[0]) }
        let byName = list.displays.indices.filter { list.displays[$0].name.lowercased().contains(r) }
        if byName.count == 1 { return .one(byName[0]) }
        return nil
    }

    /// Bildschirm, an dem der Nutzer gerade arbeitet (Insel): der mit dem größten Teil des vorderen Fensters, sonst der mit
    /// dem Mauszeiger, sonst `fallback` (Hauptbildschirm), sonst der erste. Rahmen in gleichen Koordinaten wie `window`/`pointer`.
    public static func working(_ frames: [CGRect], window: CGRect?, pointer: CGPoint?, fallback: Int? = nil) -> Int? {
        guard !frames.isEmpty else { return nil }
        if let window, let i = largestOverlap(frames, with: window) { return i }
        if let pointer, let i = containing(frames, point: pointer) { return i }
        if let fallback, frames.indices.contains(fallback) { return fallback }
        return 0
    }
}
