import Testing
@testable import LotseCore

private func event(_ kind: RawInputEvent.Kind, _ keyCode: Int = 0, flags: UInt64 = 0) -> RawInputEvent {
    RawInputEvent(kind: kind, keyCode: keyCode, flags: flags)
}

private func classify(_ e: RawInputEvent, _ key: PushToTalkKey = .rightOption) -> KeySignal? {
    var c = KeyClassifier(pttKey: key)
    return c.classify(e)
}

/// Folge von Ereignissen durch einen Klassifizierer.
private func classify(_ events: [RawInputEvent], _ key: PushToTalkKey) -> [KeySignal?] {
    var c = KeyClassifier(pttKey: key)
    return events.map { c.classify($0) }
}

private let ctrlSpace = PushToTalkKey(keyCode: 49, modifiers: 0x40000)

@Test func rightOptionDownAndUp() {
    #expect(classify(event(.flagsChanged, 61, flags: 0x80040)) == .pttDown)
    #expect(classify(event(.flagsChanged, 61, flags: 0)) == .pttUp)
}

@Test(arguments: [
    // (Tastencode, Gedrückt-Bit)
    (59, UInt64(0x1)), (56, 0x2), (60, 0x4), (55, 0x8), (54, 0x10), (58, 0x20),
    (62, 0x2000), (63, 0x800000),
])
private func otherModifierPressIsInputReleaseIsNot(keyCode: Int, pressedBit: UInt64) {
    #expect(classify(event(.flagsChanged, keyCode, flags: pressedBit)) == .otherKeyDown)
    #expect(classify(event(.flagsChanged, keyCode, flags: 0)) == nil)
}

@Test func leftOptionReleaseAfterConfirmIsNotInput() {
    // ⌥↩ bestätigt, danach wird die linke ⌥ losgelassen: kein „übernommen“.
    #expect(classify(event(.flagsChanged, 58, flags: 0x20)) == .otherKeyDown)
    #expect(classify(event(.flagsChanged, 58, flags: 0)) == nil)
}

@Test func rightOptionIsOtherKeyWhenNotPushToTalk() {
    #expect(classify(event(.flagsChanged, 61, flags: 0x40), .rightCommand) == .otherKeyDown)
    #expect(classify(event(.flagsChanged, 61, flags: 0), .rightCommand) == nil)
}

@Test func capsLockIsAlwaysOtherKey() {
    #expect(classify(event(.flagsChanged, 57, flags: 0x10000)) == .otherKeyDown)
    #expect(classify(event(.flagsChanged, 57, flags: 0)) == .otherKeyDown)
}

@Test func otherPushToTalkKeys() {
    #expect(classify(event(.flagsChanged, 54, flags: 0x10), .rightCommand) == .pttDown)
    #expect(classify(event(.flagsChanged, 54, flags: 0), .rightCommand) == .pttUp)
    #expect(classify(event(.flagsChanged, 62, flags: 0x2000), .rightControl) == .pttDown)
    #expect(classify(event(.flagsChanged, 63, flags: 0x800000), .fn) == .pttDown)
    #expect(classify(event(.flagsChanged, 63, flags: 0), .fn) == .pttUp)
}

@Test func keyDownAndUp() {
    #expect(classify(event(.keyDown, 53)) == .escape)
    #expect(classify(event(.keyDown, 36, flags: 0x80040)) == .confirmYes)
    #expect(classify(event(.keyDown, 36)) == .otherKeyDown)
    #expect(classify(event(.keyDown, 0)) == .otherKeyDown)
    #expect(classify(event(.keyUp, 53)) == nil)
    #expect(classify(event(.keyUp, 0)) == nil)
}

@Test func confirmNeedsThePushToTalkKey() {
    #expect(classify(event(.keyDown, 36, flags: 0x80020)) == .otherKeyDown) // linke ⌥ + ↩
    #expect(classify(event(.keyDown, 36, flags: 0x100010), .rightCommand) == .confirmYes)
    #expect(classify(event(.keyDown, 36, flags: 0x80040), .rightCommand) == .otherKeyDown)
    #expect(classify(event(.keyDown, 36, flags: 0x800000), .fn) == .confirmYes)
    #expect(classify(event(.keyDown, 76, flags: 0x800000), .fn) == .confirmYes) // fn+↩ ist Enter
}

@Test func comboHeldThenMainKeyReleased() {
    let out = classify([
        event(.flagsChanged, 59, flags: 0x40001), event(.keyDown, 49, flags: 0x40001),
        event(.keyDown, 36, flags: 0x40001), event(.keyUp, 49, flags: 0x40001), event(.flagsChanged, 59),
    ], ctrlSpace)
    #expect(out == [.otherKeyDown, .pttDown, .confirmYes, .pttUp, nil])
}

@Test func comboEndsWhenModifierIsReleased() {
    let out = classify([
        event(.keyDown, 49, flags: 0x40001), event(.flagsChanged, 59), event(.keyUp, 49),
        event(.keyDown, 36), // nach dem Loslassen keine Bestätigung mehr
    ], ctrlSpace)
    #expect(out == [.pttDown, .pttUp, nil, .otherKeyDown])
}

@Test func comboNeedsExactModifiers() {
    #expect(classify(event(.keyDown, 49), ctrlSpace) == .otherKeyDown)
    #expect(classify(event(.keyDown, 49, flags: 0xC0001), ctrlSpace) == .otherKeyDown) // ⌃⌥Leertaste
    #expect(classify(event(.keyDown, 49, flags: 0x50001), ctrlSpace) == .pttDown)     // Caps Lock an
}

@Test func otherKeyWhileComboHeldIsInput() {
    let out = classify([event(.keyDown, 49, flags: 0x40000), event(.keyDown, 0, flags: 0x40000),
                        event(.flagsChanged, 58, flags: 0x40020)], ctrlSpace)
    #expect(out == [.pttDown, .otherKeyDown, .otherKeyDown])
}

@Test func functionKeyAlone() {
    let f13 = PushToTalkKey(keyCode: 105, modifiers: 0)
    let out = classify([event(.keyDown, 105, flags: 0x800000), event(.keyUp, 105, flags: 0x800000)], f13)
    #expect(out == [.pttDown, .pttUp])
}

@Test func changingTheKeyForgetsAHeldCombo() {
    var c = KeyClassifier(pttKey: ctrlSpace)
    #expect(c.classify(event(.keyDown, 49, flags: 0x40000)) == .pttDown)
    c.pttKey = ctrlSpace // dieselbe Taste erneut gesetzt (Einstellungen neu geladen): bleibt gehalten
    #expect(c.classify(event(.keyDown, 36, flags: 0x40000)) == .confirmYes)
    c.pttKey = PushToTalkKey(keyCode: 35, modifiers: 0x40000)
    #expect(c.classify(event(.keyDown, 36, flags: 0x40000)) == .otherKeyDown)
    #expect(c.classify(event(.keyUp, 49)) == nil)
}

/// Ging das keyUp verloren, startet ein neues Drücken der Kombination wieder (Repeats filtert der EventTap vorher).
@Test func freshComboPressWhileHeldStartsAgain() {
    let out = classify([event(.keyDown, 49, flags: 0x40000), event(.keyDown, 49, flags: 0x40000)], ctrlSpace)
    #expect(out == [.pttDown, .pttDown])
}

/// Kürzel für das Panel: nur genau die Kombination, die Sprechtaste geht vor; ohne Kürzel ein normales Zeichen.
@Test func listKeyIsItsOwnSignal() {
    var c = KeyClassifier(pttKey: .rightOption)
    c.listKey = AttentionList.defaultKey
    #expect(c.classify(event(.keyDown, 0, flags: 0xC0000)) == .listKey)
    #expect(c.classify(event(.keyDown, 0, flags: 0x40000)) == .otherKeyDown)  // nur ⌃A
    #expect(c.classify(event(.keyDown, 0, flags: 0x1C0000)) == .otherKeyDown)  // ⌘⌃⌥A
    #expect(c.classify(event(.keyUp, 0, flags: 0xC0000)) == nil)
    c.listKey = nil
    #expect(c.classify(event(.keyDown, 0, flags: 0xC0000)) == .otherKeyDown)
    var same = KeyClassifier(pttKey: ctrlSpace)
    same.listKey = ctrlSpace
    #expect(same.classify(event(.keyDown, 49, flags: 0x40000)) == .pttDown)
}
