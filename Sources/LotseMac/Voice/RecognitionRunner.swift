import Foundation
import LotseCore

/// Wartet außerhalb der Reihe von start/finish/cancel auf die Erkennung eines Endpunkts (Upload und Antwort des Servers),
/// damit eine neue Aufnahme nie auf den Server wartet. Höchstens eine; `cancel()` (Sprechtaste gehalten, Esc) oder eine neue
/// bricht die laufende ab (der Upload endet), ihr Ergebnis geht nirgends hin. Nicht abgebrochen kommt jedes Ergebnis an:
/// Text oder Fehler, nie stillschweigend nichts.
@MainActor
public final class RecognitionRunner {
    private var current: (id: Int, task: Task<Void, Never>)?
    private var next = 0

    public init() {}

    /// Wartet gerade eine Erkennung?
    public var isWaiting: Bool { current != nil }

    public func run(_ work: @escaping @Sendable () async throws -> String,
                    done: @escaping @MainActor (Result<String, any Error>) -> Void) {
        cancel()
        next += 1
        let id = next
        let task = Task { [weak self] in
            let result: Result<String, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            guard let self, current?.id == id else { return } // abgebrochen oder ersetzt
            current = nil
            done(result)
        }
        current = (id, task)
    }

    /// Bricht die laufende Erkennung ab; true, wenn eine lief.
    @discardableResult
    public func cancel() -> Bool {
        guard let c = current else { return false }
        current = nil
        c.task.cancel()
        return true
    }
}
