import Testing
@testable import LotseCore

private typealias S = PushToTalkMachine.State
private typealias I = PushToTalkMachine.Input
private typealias E = PushToTalkMachine.Effect

@Test(arguments: [
    // (Start, Eingabe, erwarteter Zustand, erwartete Effekte)
    (S.idle, I.keyDown, S.pending, [E.startAudio]),
    (S.pending, I.holdElapsed, S.recording, [E.showListening]),
    (S.pending, I.keyUp, S.idle, [E.discard]),        // nur angetippt
    (S.pending, I.otherKey, S.idle, [E.discard]),     // ⌥+L = @
    (S.recording, I.keyUp, S.idle, [E.finish]),
    (S.recording, I.otherKey, S.idle, [E.discard]),
    (S.idle, I.keyUp, S.idle, []), (S.idle, I.otherKey, S.idle, []), (S.idle, I.holdElapsed, S.idle, []),
    (S.recording, I.holdElapsed, S.recording, []),
    // Loslassen ging verloren (Abgriff kurz aus): alte Aufnahme verwerfen, neu beginnen.
    (S.recording, I.keyDown, S.pending, [E.discard, E.startAudio]),
])
private func transition(start: S, input: I, end: S, effects: [E]) {
    var m = PushToTalkMachine(state: start)
    #expect(m.handle(input) == effects)
    #expect(m.state == end)
}

@Test func thresholdIs200ms() { #expect(PushToTalkMachine.holdThreshold == .milliseconds(200)) }
