import Foundation
import Testing
@testable import LotseCore

private let cmd: UInt64 = 0x100000, opt: UInt64 = 0x80000, ctrl: UInt64 = 0x40000, shift: UInt64 = 0x20000

private func ev(_ kind: RawInputEvent.Kind, _ keyCode: Int, _ flags: UInt64 = 0) -> RawInputEvent {
    RawInputEvent(kind: kind, keyCode: keyCode, flags: flags)
}

@Suite struct PushToTalkKeyTests {
    @Test func legacyNamesStillLoad() throws {
        for (name, code) in [("rightOption", 61), ("rightCommand", 54), ("rightControl", 62), ("fn", 63)] {
            let s = try Settings.decode(Data(#"{"pushToTalkKey":"\#(name)"}"#.utf8))
            #expect(s.pushToTalkKey == PushToTalkKey(keyCode: code, modifiers: 0))
        }
        #expect(throws: SettingsError.self) { try Settings.decode(Data(#"{"pushToTalkKey":"leftFoot"}"#.utf8)) }
    }

    @Test func comboRoundTrip() throws {
        var s = Settings()
        s.pushToTalkKey = PushToTalkKey(keyCode: 49, modifiers: ctrl)
        let back = try Settings.decode(JSONEncoder().encode(s))
        #expect(back.pushToTalkKey == s.pushToTalkKey)
    }

    @Test func invalidKeyInFileIsRejected() {
        // Ein „a“ als Sprechtaste würde jedes a verschlucken.
        #expect(throws: SettingsError.self) { try Settings.decode(Data(#"{"pushToTalkKey":{"keyCode":0,"modifiers":0}}"#.utf8)) }
    }

    @Test(arguments: [
        (61, UInt64(0)), (58, 0), (54, 0), (55, 0), (62, 0), (59, 0), (60, 0), (56, 0), (63, 0),
        (105, 0), (122, 0), (90, 0), (79, cmd),         // F13, F1, F20, ⌘F18
        (49, ctrl), (35, opt | cmd), (0, shift | cmd), (37, opt | ctrl), (37, opt | shift | cmd),
    ] as [(Int, UInt64)])
    func allowed(keyCode: Int, modifiers: UInt64) {
        #expect(PushToTalkKey(keyCode: keyCode, modifiers: modifiers).problem == nil)
    }

    @Test(arguments: [
        (0, UInt64(0)), (18, 0), (49, 0), (36, 0), (48, 0), (123, 0), // a, 1, Leertaste, Return, Tab, ←
        (53, 0), (53, cmd), (53, ctrl | opt),                           // Esc in jeder Form
        (0, shift), (18, shift), (49, shift),                           // nur ⇧ + Zeichen
        (37, opt), (26, opt), (49, opt), (37, opt | shift),             // ⌥L = @, ⌥7 = |, ⌥Leertaste
        (36, ctrl), (76, cmd),                                           // ↩/⌤: Sprechtaste+↩ wäre unerreichbar
        (57, 0),                                                         // Feststelltaste
        (61, cmd),                                                       // Modifier-Taste mit Modifiern
        (49, ctrl | 0x800000),                                           // fremde Bits
    ] as [(Int, UInt64)])
    func forbidden(keyCode: Int, modifiers: UInt64) {
        #expect(PushToTalkKey(keyCode: keyCode, modifiers: modifiers).problem != nil)
    }

    @Test func labels() {
        #expect(PushToTalkKey.rightOption.label(keyName: nil) == "⌥ rechts")
        #expect(PushToTalkKey(keyCode: 58, modifiers: 0).label(keyName: nil) == "⌥ links")
        #expect(PushToTalkKey(keyCode: 56, modifiers: 0).label(keyName: nil) == "⇧ links")
        #expect(PushToTalkKey.fn.label(keyName: nil) == "fn")
        #expect(PushToTalkKey(keyCode: 105, modifiers: 0).label(keyName: nil) == "F13")
        #expect(PushToTalkKey(keyCode: 49, modifiers: ctrl).label(keyName: " ") == "⌃Leertaste")
        #expect(PushToTalkKey(keyCode: 35, modifiers: opt | cmd).label(keyName: "p") == "⌥⌘P")
        #expect(PushToTalkKey(keyCode: 36, modifiers: ctrl | shift).label(keyName: nil) == "⌃⇧↩")
    }
}

@Suite struct PushToTalkRecorderTests {
    func run(_ events: [RawInputEvent]) -> [PushToTalkRecorder.Outcome?] {
        var r = PushToTalkRecorder()
        return events.map { r.feed($0) }
    }

    @Test func singleModifierIsTakenOnRelease() {
        #expect(run([ev(.flagsChanged, 61, opt | 0x40), ev(.flagsChanged, 61, 0)])
            == [nil, .recorded(PushToTalkKey(keyCode: 61, modifiers: 0))])
        #expect(run([ev(.flagsChanged, 63, 0x800000), ev(.flagsChanged, 63, 0)]).last == .recorded(.fn))
    }

    @Test func comboIsTakenOnKeyDown() {
        #expect(run([ev(.flagsChanged, 59, ctrl | 0x1), ev(.keyDown, 49, ctrl | 0x1)])
            == [nil, .recorded(PushToTalkKey(keyCode: 49, modifiers: ctrl))])
        // Caps Lock und Geräte-Bits zählen nicht als Modifier.
        #expect(run([ev(.keyDown, 35, opt | cmd | 0x10000 | 0x48)]) == [.recorded(PushToTalkKey(keyCode: 35, modifiers: opt | cmd))])
        #expect(run([ev(.keyDown, 105, 0x800000)]) == [.recorded(PushToTalkKey(keyCode: 105, modifiers: 0))])
    }

    @Test func escapeCancels() {
        #expect(run([ev(.keyDown, 53)]) == [.cancelled])
        #expect(run([ev(.keyDown, 53, cmd)]) == [.cancelled])
    }

    @Test func forbiddenKeysAreRejectedAndRecordingGoesOn() {
        var r = PushToTalkRecorder()
        if case .rejected(let message)? = r.feed(ev(.keyDown, 0)) { #expect(!message.isEmpty) } else { Issue.record("a angenommen") }
        if case .rejected? = r.feed(ev(.keyDown, 0, shift | 0x2)) {} else { Issue.record("⇧A angenommen") }
        #expect(r.feed(ev(.keyUp, 0)) == nil)
        #expect(r.feed(ev(.keyDown, 35, cmd)) == .recorded(PushToTalkKey(keyCode: 35, modifiers: cmd)))
    }

    @Test func twoModifiersAloneAreRejected() {
        let out = run([ev(.flagsChanged, 58, opt | 0x20), ev(.flagsChanged, 55, opt | cmd | 0x28),
                       ev(.flagsChanged, 55, opt | 0x20), ev(.flagsChanged, 58, 0)])
        #expect(out.prefix(3) == [nil, nil, nil])
        if case .rejected? = out[3] {} else { Issue.record("zwei Modifier angenommen") }
    }

    @Test func capsLockIsRejected() {
        if case .rejected? = run([ev(.flagsChanged, 57, 0x10000)])[0] {} else { Issue.record("Feststelltaste angenommen") }
    }
}
