import Foundation

/// Schrift der Antwort in der Textblase (Insel-Entwurf): 15/21 pt, bei voller Höhe in ganzen Schritten bis 12/17 pt; reicht
/// auch das nicht, ganze Zeilen in 12 pt und darunter „Antwort gekürzt". Reine Rechnung; gemessen wird außerhalb (`height`).
/// Während eine Antwort strömt, wächst sie nur: die größte passende Stufe wird darum von selbst nie wieder größer.
public enum AnswerFit {
    /// Schriftgröße und Zeilenhöhe je Stufe, groß nach klein.
    public static let steps: [(font: Double, line: Double)] = [(15, 21), (14, 20), (13, 18), (12, 17)]
    /// Höchste Textblase.
    public static let maxHeight = 280.0
    /// Breiteste Textblase und ihr Innenabstand links/rechts.
    public static let maxWidth = 420.0
    public static let paddingX = 16.0
    /// Breite des Texts in der breitesten Blase.
    public static var textWidth: Double { maxWidth - 2 * paddingX }

    public struct Result: Equatable, Sendable {
        /// Index in `steps`.
        public var step: Int
        /// Gekürzt: so viele ganze Zeilen zeigen (in der kleinsten Stufe), sonst nil.
        public var lines: Int?

        public init(step: Int, lines: Int? = nil) { self.step = step; self.lines = lines }

        public var font: Double { AnswerFit.steps[step].font }
        public var lineHeight: Double { AnswerFit.steps[step].line }
        public var isCut: Bool { lines != nil }
    }

    /// `rest`: Höhe von allem anderen in der Blase (Innenabstand, Frage darüber, Hinweis darunter, Abstände). `cutNote`: Höhe
    /// der Zeile „Antwort gekürzt" samt Abstand. `height(step)`: Höhe der ganzen Antwort in dieser Stufe.
    public static func fit(rest: Double, cutNote: Double, maxHeight: Double = maxHeight, height: (Int) -> Double) -> Result {
        for step in steps.indices where rest + height(step) <= maxHeight + 0.5 {
            return Result(step: step)
        }
        let last = steps.count - 1
        let room = maxHeight - rest - cutNote
        return Result(step: last, lines: max(1, Int((room / steps[last].line).rounded(.down))))
    }
}
