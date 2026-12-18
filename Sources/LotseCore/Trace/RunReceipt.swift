import Foundation

/// Beleg eines Laufs (ein Nutzer-Zug oder eine Prüfung einer Wache) für das Messprotokoll: was ihn ausgelöst hat, Modell und
/// Denkstufe, die Rückfrage-Stufe, je möglicherweise schreibendem Aufruf wie er freigegeben wurde, ob er gelang und ein
/// Beleg aus dem Ergebnis (Adresse oder Kennung), und wie der Lauf endete. Nie Argumente.
public struct RunReceipt: Equatable, Sendable {
    public enum Trigger: Equatable, Sendable {
        /// Sprechtaste; `key` wie in der Oberfläche („⌥ rechts“).
        case talk(key: String)
        case watch(id: String, title: String)
        /// Sonst (Prüfstand, Selbsttest).
        case other(String)
    }

    /// Wie ein Aufruf freigegeben (oder nicht) wurde.
    public enum Authorization: String, Equatable, Sendable {
        /// Auf die Rückfrage „Ja“ (gesprochen oder Sprechtaste+↩).
        case yes
        /// „Ja, immer“.
        case yesAlways
        /// Hätte in „Auto“ gefragt oder den Prüfer gebraucht; der Modus „Bypass“ hat es nur angekündigt. (Vor den drei
        /// Modi hieß das `noQuestions`.)
        case bypass
        /// Der Prüfer hat es erlaubt („Auto“), nur angekündigt.
        case judged
        /// Ein Argument zeigt auf einen gesperrten Ort (`SecretPaths`), nicht ausgeführt.
        case blocked
        /// MCP-Werkzeug mit früherem „Ja, immer“ (`autoApprove`).
        case autoApproved
        /// Braucht keine Rückfrage, nur angekündigt.
        case announced
        /// Braucht weder Rückfrage noch Ankündigung.
        case free
        case declined
        /// Rückfrage ohne Antwort abgelaufen.
        case expired
        /// Esc während Ankündigung oder Rückfrage.
        case cancelled
        /// Hintergrund-Prüfung: hätte fragen müssen, darum nicht ausgeführt.
        case refused
        /// Ungültige Argumente, nicht ausgeführt.
        case invalid
    }

    public struct Write: Equatable, Sendable {
        public var tool: String
        public var authorization: Authorization
        public var ok: Bool
        /// Adresse oder Kennung aus dem Ergebnis (gekürzt), wenn es eine gibt.
        public var evidence: String?
        /// Entscheidung des Prüfers (`allow`/`ask`), wenn er gefragt wurde.
        public var judge: String?

        public init(tool: String, authorization: Authorization, ok: Bool, evidence: String? = nil, judge: String? = nil) {
            self.tool = tool; self.authorization = authorization; self.ok = ok; self.evidence = evidence; self.judge = judge
        }
    }

    public var trigger: Trigger
    public var provider: String
    public var model: String
    public var think: String
    public var level: String
    public var writes: [Write]
    /// Nutzer-Zug: done, cancelled, error, maxSteps; Wache: found, notFound, failed, cancelled.
    public var end: String

    public init(trigger: Trigger, model: String, think: String, level: String, writes: [Write], end: String) {
        let selection = ModelSelection.parse(model)
        self.trigger = trigger
        provider = selection.provider.rawValue
        self.model = selection.id
        self.think = think
        self.level = level
        self.writes = writes
        self.end = end
    }

    static let evidenceLimit = 80
    private static var url: Regex<Substring> { /https?:\/\/[^\s"'<>\)\]\}]+/ }
    private static var id: Regex<(Substring, Substring)> { /(?i)"?\b(?:id|key|identifier|number)"?\s*[:=]\s*"?([A-Za-z0-9][A-Za-z0-9_.\-]{0,39})/ }
    private static var ticketKey: Regex<Substring> { /\b[A-Z][A-Z0-9]{1,9}-\d{1,7}\b/ }

    /// Beleg aus einem Ergebnis: die erste Adresse, sonst eine Kennung (`"id": "…"`, `Id: w1`, sonst ein Schlüssel wie `SHOP-12`); höchstens 80 Zeichen.
    public static func evidence(in text: String) -> String? {
        let head = String(text.prefix(8000))
        let found: String? = if let m = head.firstMatch(of: url) {
            String(m.output).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:"))
        } else if let m = head.firstMatch(of: id) {
            String(m.output.1).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        } else if let m = head.firstMatch(of: ticketKey) {
            String(m.output)
        } else {
            nil
        }
        guard let found, !found.isEmpty else { return nil }
        return found.count > evidenceLimit ? String(found.prefix(evidenceLimit)) + "…" : found
    }
}
