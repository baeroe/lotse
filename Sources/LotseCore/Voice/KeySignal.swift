import Foundation

/// Sprechtaste (Design 5.8): eine einzelne Modifier-Taste mit Seite, fn, F1–F20 oder Modifier + Taste.
/// In der Datei `{"keyCode": 49, "modifiers": 262144}`; die alten Namen („rightOption“ …) laden weiter.
public struct PushToTalkKey: Codable, Hashable, Sendable {
    public var keyCode: Int
    /// ⌘⌥⌃⇧ der Kombination (geräteunabhängige Bits); 0 bei einer einzelnen Taste.
    public var modifiers: UInt64

    public init(keyCode: Int, modifiers: UInt64) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let rightOption = PushToTalkKey(keyCode: 61, modifiers: 0)
    public static let rightCommand = PushToTalkKey(keyCode: 54, modifiers: 0)
    public static let rightControl = PushToTalkKey(keyCode: 62, modifiers: 0)
    public static let fn = PushToTalkKey(keyCode: 63, modifiers: 0)

    private static let legacy = ["rightOption": rightOption, "rightCommand": rightCommand, "rightControl": rightControl, "fn": fn]

    public static let shiftFlag: UInt64 = 0x20000, controlFlag: UInt64 = 0x40000
    public static let optionFlag: UInt64 = 0x80000, commandFlag: UInt64 = 0x100000
    /// ⌘⌥⌃⇧ in den Event-Flags; Caps Lock, fn und Geräte-Bits gehören nicht dazu.
    public static let modifierMask = shiftFlag | controlFlag | optionFlag | commandFlag

    /// F1–F20 (tippen allein nichts).
    static let functionKeys: [Int: Int] = [
        122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10,
        103: 11, 111: 12, 105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20,
    ]
    private static var keyNames: [Int: String] { [
        49: L("Leertaste"), 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: L("Pos1"), 119: L("Ende"), 116: L("Bild↑"), 121: L("Bild↓"),
    ] }
    /// Symbol und Seite je Modifier-Tastencode.
    private static var modifierKeyNames: [Int: String] { [
        58: L("⌥ links"), 61: L("⌥ rechts"), 55: L("⌘ links"), 54: L("⌘ rechts"),
        59: L("⌃ links"), 62: L("⌃ rechts"), 56: L("⇧ links"), 60: L("⇧ rechts"), 63: "fn",
    ] }

    /// Gerätespezifisches Gedrückt-Bit, wenn die Sprechtaste eine Modifier-Taste ist.
    public var flagMask: UInt64 { KeyClassifier.modifierPressedBits[keyCode] ?? 0 }
    public var isModifierKey: Bool { flagMask != 0 }

    /// Warum die Taste nicht als Sprechtaste taugt (Text für den Nutzer); nil, wenn sie taugt.
    public var problem: String? {
        if isModifierKey { return modifiers == 0 ? nil : L("Eine Modifier-Taste allein oder Modifier + Taste.") }
        if keyCode == KeyClassifier.escapeKeyCode { return L("Esc geht nicht, Esc bricht ab.") }
        if keyCode == KeyClassifier.capsLockKeyCode { return L("Die Feststelltaste geht nicht.") }
        guard (0..<128).contains(keyCode), modifiers & ~Self.modifierMask == 0 else { return L("Ungültige Taste.") }
        if keyCode == KeyClassifier.returnKeyCode || keyCode == KeyClassifier.enterKeyCode {
            return L("↩ geht nicht – damit bestätigst du Rückfragen.")
        }
        if Self.functionKeys[keyCode] != nil { return nil }
        // Ohne ⌘ oder ⌃ tippt die Taste etwas (⌥L = @, ⌥7 = | auf der deutschen Tastatur).
        guard modifiers & (Self.commandFlag | Self.controlFlag) == 0 else { return nil }
        if modifiers == 0 { return L("Diese Taste tippt – bitte mit ⌘ oder ⌃ kombinieren.") }
        if modifiers == Self.shiftFlag { return L("⇧ + Taste tippt Großbuchstaben – bitte ⌘ oder ⌃ dazunehmen.") }
        return L("⌥ + Taste tippt Sonderzeichen (⌥L = @) – bitte ⌘ oder ⌃ dazunehmen.")
    }

    /// Anzeige wie „⌥ rechts“, „F13“, „⌃Leertaste“, „⌥⌘P“. `keyName`: Zeichen der Taste in der aktuellen Belegung.
    public func label(keyName: String?) -> String {
        if let name = Self.modifierKeyNames[keyCode] { return name }
        let symbols = [(Self.controlFlag, "⌃"), (Self.optionFlag, "⌥"), (Self.shiftFlag, "⇧"), (Self.commandFlag, "⌘")]
            .filter { modifiers & $0.0 != 0 }.map(\.1).joined()
        let key = Self.functionKeys[keyCode].map { "F\($0)" } ?? Self.keyNames[keyCode]
            ?? keyName.map { $0.uppercased() }.flatMap { $0.isEmpty ? nil : $0 } ?? L("Taste %lld", keyCode)
        return symbols + key
    }

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            guard let key = Self.legacy[name] else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unbekannte Sprechtaste \(name)"))
            }
            self = key
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(Int.self, forKey: .keyCode)
        modifiers = try c.decodeIfPresent(UInt64.self, forKey: .modifiers) ?? 0
    }
}

/// Nimmt in den Einstellungen die nächste Taste bzw. Kombination auf. Eine Modifier-Taste allein gilt beim Loslassen,
/// eine Kombination beim Drücken der Haupttaste; Esc bricht ab.
public struct PushToTalkRecorder: Sendable {
    public enum Outcome: Equatable, Sendable { case recorded(PushToTalkKey), cancelled, rejected(String) }

    /// Gerade gedrückte Modifier-Tasten (Tastencodes).
    private var down: Set<Int> = []
    /// Seit dem ersten Modifier waren mehrere gleichzeitig gedrückt.
    private var several = false

    public init() {}

    public mutating func feed(_ e: RawInputEvent) -> Outcome? {
        switch e.kind {
        case .keyDown:
            down = []
            several = false
            if e.keyCode == KeyClassifier.escapeKeyCode { return .cancelled }
            return check(PushToTalkKey(keyCode: e.keyCode, modifiers: e.flags & PushToTalkKey.modifierMask))
        case .flagsChanged:
            if e.keyCode == KeyClassifier.capsLockKeyCode { return .rejected(L("Die Feststelltaste geht nicht.")) }
            guard let bit = KeyClassifier.modifierPressedBits[e.keyCode] else { return nil }
            if e.flags & bit != 0 {
                down.insert(e.keyCode)
                if down.count > 1 { several = true }
                return nil
            }
            guard down.remove(e.keyCode) != nil, down.isEmpty else { return nil }
            defer { several = false }
            if several { return .rejected(L("Nur eine Modifier-Taste allein – oder Modifier + Taste.")) }
            return check(PushToTalkKey(keyCode: e.keyCode, modifiers: 0))
        case .keyUp:
            return nil
        }
    }

    private func check(_ key: PushToTalkKey) -> Outcome {
        key.problem.map(Outcome.rejected) ?? .recorded(key)
    }
}

/// Was der globale Tasten-Abgriff an Lotse meldet.
public enum KeySignal: Equatable, Sendable {
    case pttDown, pttUp, otherKeyDown, escape, confirmYes
    /// Kürzel für das Panel „Das musst du tun“ (`sessions.listKey`).
    case listKey
}

/// Ein Eingabe-Ereignis ohne CoreGraphics-Typen, damit die Einordnung testbar bleibt.
public struct RawInputEvent: Sendable {
    public enum Kind: Sendable { case keyDown, keyUp, flagsChanged }

    public var kind: Kind
    public var keyCode: Int
    public var flags: UInt64

    public init(kind: Kind, keyCode: Int, flags: UInt64) {
        self.kind = kind
        self.keyCode = keyCode
        self.flags = flags
    }
}

public struct KeyClassifier: Sendable {
    static let escapeKeyCode = 53
    static let returnKeyCode = 36
    static let enterKeyCode = 76
    static let capsLockKeyCode = 57

    /// Gedrückt-Bit je Modifikator-Tastencode (gerätespezifische Flags).
    static let modifierPressedBits: [Int: UInt64] = [
        59: 0x1, 56: 0x2, 60: 0x4, 55: 0x8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000, 63: 0x800000,
    ]

    public var pttKey: PushToTalkKey {
        didSet { if pttKey != oldValue { comboHeld = false } }
    }
    /// Kürzel für das Panel (nur Kombinationen); nil: aus.
    public var listKey: PushToTalkKey?

    /// Die Kombination ist gerade gedrückt (nur bei Modifier + Taste bzw. F-Taste).
    private var comboHeld = false

    public init(pttKey: PushToTalkKey) { self.pttKey = pttKey }

    /// Sprechtaste gerade gehalten (für „Sprechtaste+↩“).
    private func pttHeld(_ e: RawInputEvent) -> Bool {
        pttKey.isModifierKey ? e.flags & pttKey.flagMask != 0 : comboHeld
    }

    public mutating func classify(_ e: RawInputEvent) -> KeySignal? {
        switch e.kind {
        case .flagsChanged:
            if e.keyCode == pttKey.keyCode, pttKey.isModifierKey {
                return e.flags & pttKey.flagMask != 0 ? .pttDown : .pttUp
            }
            // Loslassen eines Modifiers der Kombination beendet sie.
            if comboHeld, e.flags & pttKey.modifiers != pttKey.modifiers {
                comboHeld = false
                return .pttUp
            }
            if e.keyCode == Self.capsLockKeyCode { return .otherKeyDown }
            // Loslassen eines Modifikators ist keine Eingabe (z. B. ⌥ nach ⌥+L oder nach Sprechtaste+↩).
            guard let bit = Self.modifierPressedBits[e.keyCode] else { return .otherKeyDown }
            return e.flags & bit != 0 ? .otherKeyDown : nil
        case .keyDown:
            // Repeats kommen hier nicht an (EventTap); ein neues keyDown bei gehaltener Kombination heißt: ihr keyUp ging verloren.
            if !pttKey.isModifierKey, e.keyCode == pttKey.keyCode {
                if e.flags & PushToTalkKey.modifierMask == pttKey.modifiers {
                    comboHeld = true
                    return .pttDown
                }
            }
            if let listKey, !listKey.isModifierKey, e.keyCode == listKey.keyCode,
               e.flags & PushToTalkKey.modifierMask == listKey.modifiers {
                return .listKey
            }
            switch e.keyCode {
            case Self.escapeKeyCode: return .escape
            case Self.returnKeyCode, Self.enterKeyCode: return pttHeld(e) ? .confirmYes : .otherKeyDown
            default: return .otherKeyDown
            }
        case .keyUp:
            guard comboHeld, e.keyCode == pttKey.keyCode else { return nil }
            comboHeld = false
            return .pttUp
        }
    }
}
