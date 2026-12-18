import Foundation

public enum AgentEvent: Equatable, Sendable {
    case status(String), textDelta(String)
    case toolStarted(name: String, summary: String), toolFinished(name: String, ok: Bool)
    /// `outOfSteps`: der Zug kam nicht zum Ende (`Settings.maxSteps`), statt eines Fehlers.
    case finished(text: String), cancelled, failed(message: String, outOfSteps: Bool = false)
    /// Der Schutz gegen erfundene Aktionen hat eine Antwort zurückgehalten (`claim`: die behauptete Aktion); das Modell antwortet neu.
    case guarded(claim: String)
    /// Gelungener `screenshot`: kleine Vorschau (JPEG) für die Insel, nach `toolFinished`; nicht im Verlauf, nicht ans Modell.
    case screenshot(preview: Data)
}
