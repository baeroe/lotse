import Foundation
import os

/// Was ein Zug festhält: das letzte gelungene Bild von `screenshot` und die Dateien, die Lotse im Scratchpad angelegt hat
/// (Freiheit-Design B1). `ToolExecutor.beginTurn` leert es; `SeeTools` schreibt, `SaveTools` liest das Bild, der Verlauf die
/// Dateien.
public final class TurnRecord: Sendable {
    private struct State { var shot: Screenshot?; var files: [String] = [] }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func reset() { state.withLock { $0 = State() } }
    public func recordScreenshot(_ shot: Screenshot) { state.withLock { $0.shot = shot } }
    public var screenshot: Screenshot? { state.withLock { $0.shot } }
    public func recordFile(_ path: String) { state.withLock { $0.files.append(path) } }
    /// Dateien dieses Zugs in der Reihenfolge des Anlegens.
    public var files: [String] { state.withLock { $0.files } }
}

/// Grund einer Ablehnung, als Fehlertyp für `Result`.
struct Refusal: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
