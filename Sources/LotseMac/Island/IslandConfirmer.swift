import Foundation
import LotseCore

/// Rückfrage in der Insel (Design 5.7). Antworten kommen per Hotkey oder Sprache über `resolve`.
/// Jede offene Frage endet: mit einer Antwort, nach `timeout` als abgelaufen (`expired`, die Insel sagt „Keine Antwort“) oder
/// mit Nein, wenn der wartende Zug abgebrochen wird. Eine Antwort gilt nur für die Frage, die gerade offen ist (`ask`).
@MainActor
public final class IslandConfirmer: Confirming {
    private let island: IslandModel
    private let timeout: Duration
    private var pending: CheckedContinuation<ConfirmationAnswer, Never>?
    private var askID = 0
    private var timer: Task<Void, Never>?

    public var isPending: Bool { pending != nil }
    /// Nummer der offenen Frage; eine gesprochene Antwort gilt nur für die Frage, die beim Drücken der Taste offen war.
    public var currentAsk: Int? { pending != nil ? askID : nil }

    public init(island: IslandModel, timeout: Duration = .seconds(60)) {
        self.island = island
        self.timeout = timeout
    }

    public func confirm(_ action: ActionDescription, reason: String) async -> ConfirmationAnswer {
        if pending != nil || Task.isCancelled { return .no }
        askID += 1
        let id = askID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                pending = cont
                island.send(.confirmAsked(ConfirmCard.make(for: action, reason: reason)))
                timer = Task { [weak self, timeout] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.resolve(.expired, ask: id)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, askID == id else { return }
                resolve(.no)
            }
        }
    }

    /// `ask`: nur diese Frage beantworten; ist inzwischen eine andere offen, passiert nichts.
    public func resolve(_ answer: ConfirmationAnswer, ask: Int? = nil) {
        guard let cont = pending, ask == nil || ask == askID else { return }
        pending = nil
        timer?.cancel()
        timer = nil
        island.send(answer == .expired ? .confirmExpired : .confirmResolved)
        cont.resume(returning: answer)
    }

    /// Frage als ein Text (`ConfirmCard.question`); die Insel zeigt sie als Karte (`ConfirmCard.make`).
    static func question(for action: ActionDescription, reason: String = "") -> String {
        ConfirmCard.question(for: action, reason: reason)
    }
}
