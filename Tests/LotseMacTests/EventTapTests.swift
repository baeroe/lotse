import CoreGraphics
import Testing
import LotseCore
@testable import LotseMac

/// Rechte ⌥ gedrückt (geräteunabhängiges und gerätespezifisches Bit).
private let rightOptionHeld: CGEventFlags = [.maskAlternate, CGEventFlags(rawValue: 0x40)]

/// Nur erzeugte, nie gesendete Ereignisse; der Abgriff wird nicht gestartet.
@Suite struct EventTapTests {
    func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) -> CGEvent {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        e.flags = flags
        return e
    }

    @Test func swallowsKeyUpOfSwallowedEscapeOnce() {
        let tap = EventTap(pttKey: .rightOption, shouldSwallow: { _ in true }, onSignal: { _, _ in })
        #expect(tap.handle(type: .keyDown, event: key(53, down: true)))
        #expect(tap.handle(type: .keyUp, event: key(53, down: false)))
        #expect(!tap.handle(type: .keyUp, event: key(53, down: false)))
    }

    @Test func swallowsReturnKeyUpAfterOptionReturn() {
        let tap = EventTap(pttKey: .rightOption, shouldSwallow: { _ in true }, onSignal: { _, _ in })
        #expect(tap.handle(type: .keyDown, event: key(36, down: true, flags: rightOptionHeld)))
        #expect(tap.handle(type: .keyUp, event: key(36, down: false)))
    }

    @Test func passesKeyUpWhenDownWasNotSwallowed() {
        let tap = EventTap(pttKey: .rightOption, shouldSwallow: { _ in false }, onSignal: { _, _ in })
        #expect(!tap.handle(type: .keyDown, event: key(53, down: true)))
        #expect(!tap.handle(type: .keyUp, event: key(53, down: false)))
    }

    /// Autorepeat bestätigt nie: Sprechtaste+↩ gehalten wird kein zweites Ja, und ein Repeat des verschluckten Returns bleibt verschluckt.
    @Test func autorepeatNeverConfirms() {
        let tap = EventTap(pttKey: .rightOption, shouldSwallow: { _ in true }, onSignal: { _, _ in })
        let repeated = key(36, down: true, flags: rightOptionHeld)
        repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(!tap.handle(type: .keyDown, event: repeated))
        #expect(tap.handle(type: .keyDown, event: key(36, down: true, flags: rightOptionHeld)))
        #expect(tap.handle(type: .keyDown, event: repeated))
        #expect(tap.handle(type: .keyUp, event: key(36, down: false)))
    }

    /// Die Haupttaste einer Kombination erreicht die vordere App nie, auch nicht ihr Repeat und ihr keyUp.
    @Test func comboMainKeyIsSwallowed() {
        let tap = EventTap(pttKey: PushToTalkKey(keyCode: 49, modifiers: 0x40000), shouldSwallow: { _ in false }, onSignal: { _, _ in })
        let space = key(49, down: true, flags: .maskControl)
        #expect(tap.handle(type: .keyDown, event: space))
        let repeated = key(49, down: true, flags: .maskControl)
        repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.handle(type: .keyDown, event: repeated))
        #expect(!tap.handle(type: .flagsChanged, event: key(59, down: false))) // ⌃ zuerst los
        #expect(tap.handle(type: .keyUp, event: key(49, down: false)))
        #expect(!tap.handle(type: .keyDown, event: key(49, down: true))) // Leertaste allein tippt
    }

    @Test func comboKeyUpStaysSwallowedAfterEscape() {
        let tap = EventTap(pttKey: PushToTalkKey(keyCode: 49, modifiers: 0x40000), shouldSwallow: { _ in true }, onSignal: { _, _ in })
        #expect(tap.handle(type: .keyDown, event: key(49, down: true, flags: .maskControl)))
        #expect(tap.handle(type: .keyDown, event: key(53, down: true, flags: .maskControl)))
        #expect(tap.handle(type: .keyUp, event: key(53, down: false, flags: .maskControl)))
        #expect(tap.handle(type: .keyUp, event: key(49, down: false, flags: .maskControl)))
    }

    /// Während die Sprechtaste aufgenommen wird, reagiert der Abgriff auf nichts.
    @Test func pausedTapIgnoresEverything() {
        var signals: [KeySignal] = []
        let tap = EventTap(pttKey: PushToTalkKey(keyCode: 49, modifiers: 0x40000), shouldSwallow: { _ in true }, onSignal: { s, _ in signals.append(s) })
        tap.paused = true
        #expect(!tap.handle(type: .keyDown, event: key(49, down: true, flags: .maskControl)))
        #expect(!tap.handle(type: .keyDown, event: key(53, down: true)))
        tap.paused = false
        #expect(tap.handle(type: .keyDown, event: key(49, down: true, flags: .maskControl)))
    }

    /// Leertaste gehalten (an die App), dann ⌃ dazu: der Repeat wird keine Sprechtaste, die App bekommt ihr keyUp.
    @Test func autorepeatNeverStartsCombo() {
        let tap = EventTap(pttKey: PushToTalkKey(keyCode: 49, modifiers: 0x40000), shouldSwallow: { _ in false }, onSignal: { _, _ in })
        #expect(!tap.handle(type: .keyDown, event: key(49, down: true)))
        let repeated = key(49, down: true, flags: .maskControl)
        repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(!tap.handle(type: .keyDown, event: repeated))
        #expect(!tap.handle(type: .keyUp, event: key(49, down: false, flags: .maskControl)))
    }

    /// Ging das keyUp der Kombination verloren, verschluckt der Abgriff nicht das keyUp der nächsten normalen Leertaste.
    @Test func lostComboKeyUpDoesNotSwallowLaterKeyUp() {
        let tap = EventTap(pttKey: PushToTalkKey(keyCode: 49, modifiers: 0x40000), shouldSwallow: { _ in false }, onSignal: { _, _ in })
        #expect(tap.handle(type: .keyDown, event: key(49, down: true, flags: .maskControl)))
        #expect(!tap.handle(type: .flagsChanged, event: key(59, down: false))) // ⌃ los, keyUp der Leertaste fehlt
        #expect(!tap.handle(type: .keyDown, event: key(49, down: true)))
        #expect(!tap.handle(type: .keyUp, event: key(49, down: false)))
    }

    /// Nach einer Pause mitten im Halten beginnt der Abgriff frisch: die nächste Kombination löst wieder aus.
    @Test func pauseForgetsHeldCombo() {
        let tap = EventTap(pttKey: PushToTalkKey(keyCode: 49, modifiers: 0x40000), shouldSwallow: { _ in false }, onSignal: { _, _ in })
        #expect(tap.handle(type: .keyDown, event: key(49, down: true, flags: .maskControl)))
        tap.paused = true
        tap.paused = false
        #expect(!tap.handle(type: .keyUp, event: key(53, down: false)))
        #expect(tap.handle(type: .keyDown, event: key(49, down: true, flags: .maskControl)))
    }

    @Test func keepTryingStopsAtFirstSuccess() async {
        var calls = 0
        let ok = await EventTap.keepTrying(every: .milliseconds(1)) { calls += 1; return calls == 3 }
        #expect(ok && calls == 3)
    }

    @Test func keepTryingEndsWhenCancelled() async {
        let t = Task { await EventTap.keepTrying(every: .milliseconds(1)) { false } }
        t.cancel()
        #expect(await t.value == false)
    }
}
