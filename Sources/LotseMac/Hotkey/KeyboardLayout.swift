import Carbon
import CoreGraphics
import LotseCore

/// Zeichen je Tastencode in der aktuellen Tastaturbelegung, für die Anzeige der Sprechtaste
/// (auf der deutschen Tastatur liegen z und y anders als im US-Layout).
public struct KeyboardLayout: Sendable {
    private let chars: [String: CGKeyCode]

    /// ASCII-fähige Belegung wie macOS bei Kurzbefehlen (bei kyrillischer o. ä. Belegung gilt die lateinische). TIS nur auf dem Hauptthread.
    public static func current() -> KeyboardLayout {
        var chars: [String: CGKeyCode] = [:]
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return KeyboardLayout(chars: chars) }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var length = 0
                var buffer = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, buffer.count, &length, &buffer)
                guard status == noErr, length > 0 else { continue }
                let s = String(utf16CodeUnits: buffer, count: length).lowercased()
                // Kleinster Code gewinnt: Hauptreihe vor Ziffernblock.
                if chars[s] == nil { chars[s] = CGKeyCode(code) }
            }
        }
        return KeyboardLayout(chars: chars)
    }

    /// Zeichen auf der Taste in dieser Belegung, klein (für die Anzeige der Sprechtaste).
    public func character(for keyCode: Int) -> String? {
        chars.first { Int($0.value) == keyCode }?.key
    }
}

extension PushToTalkKey {
    /// Anzeige mit dem Zeichen der Haupttaste in der aktuellen Belegung (⌥⌘P, ⌃Leertaste, ⌥ rechts).
    public var displayName: String {
        label(keyName: isModifierKey ? nil : KeyboardLayout.current().character(for: keyCode))
    }
}
