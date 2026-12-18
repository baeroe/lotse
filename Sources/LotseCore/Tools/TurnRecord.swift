import Foundation
import os

/// Was ein Zug festhält: das letzte gelungene Bild von `screenshot`. `ToolExecutor.beginTurn` leert es; `SeeTools` schreibt,
/// `SaveTools` liest.
public final class TurnRecord: Sendable {
    private let state = OSAllocatedUnfairLock<Screenshot?>(initialState: nil)

    public init() {}

    public func reset() { state.withLock { $0 = nil } }
    public func recordScreenshot(_ shot: Screenshot) { state.withLock { $0 = shot } }
    public var screenshot: Screenshot? { state.withLock { $0 } }
}

/// Grund einer Ablehnung, als Fehlertyp für `Result`.
struct Refusal: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
