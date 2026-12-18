import Foundation

/// Entscheidet, wann aufgenommen und wann verworfen wird (Design 5.3, 5.8).
public struct PushToTalkMachine: Sendable {
    public enum State: Equatable, Sendable { case idle, pending, recording }
    public enum Input: Sendable { case keyDown, keyUp, otherKey, holdElapsed }
    public enum Effect: Equatable, Sendable { case startAudio, showListening, finish, discard }

    public static let holdThreshold: Duration = .milliseconds(200)

    public private(set) var state: State

    public init() { state = .idle }

    init(state: State) { self.state = state }

    public mutating func handle(_ input: Input) -> [Effect] {
        switch (state, input) {
        case (.idle, .keyDown):
            state = .pending
            return [.startAudio]
        case (.pending, .holdElapsed):
            state = .recording
            return [.showListening]
        case (.pending, .keyUp), (.pending, .otherKey), (.recording, .otherKey):
            state = .idle
            return [.discard]
        case (.recording, .keyDown): // Loslassen ging verloren (Abgriff kurz aus): nichts Altes ans Modell
            state = .pending
            return [.discard, .startAudio]
        case (.recording, .keyUp):
            state = .idle
            return [.finish]
        default:
            return []
        }
    }
}
