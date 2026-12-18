import Foundation

/// Die Insel zeigt nur den laufenden Zug (Gedächtnis/Verlauf-Design, Abschnitt 5): `user` ist die neueste Nachricht des
/// Nutzers, `status` was Lotse gerade tut, `text` der Text des laufenden Modellschritts (nur bis zur nächsten Aktion; ein
/// neuer Schritt ersetzt ihn, statt anzuhängen). Die Antwort ist nur der Schlusstext des Zugs.
/// Der Pegel des Mikrofons läuft nicht durch den Zustand (12–47 Werte je Sekunde würden jedes Mal das Textlayout anstoßen),
/// sondern über `IslandModel.level` direkt an den Indikator (Insel-Entwurf `docs/design/island/SWIFT.md`, Datenfluss 1).
public enum IslandMode: Equatable, Sendable {
    case idle, listening(transcript: LiveTranscript)
    /// Aufnahme beendet, der Server der Spracherkennung (Endpunkt) arbeitet noch; Sprechtaste oder Esc brechen ab. Der zuletzt
    /// mitgeschriebene Text bleibt (gedämpft) stehen.
    case recognizing(transcript: LiveTranscript)
    case working(user: String, status: String, text: String)
    /// `user`: Nachricht des Zugs, die Lotse gerade fragen lässt (klein über der Karte).
    case confirm(user: String, card: ConfirmCard)
    /// `notice`: Vorlesen der Antwort gescheitert (`readAloudFailed`); steht unter der Antwort, die sichtbar bleibt.
    case answer(user: String, text: String, notice: String? = nil)
    case error(message: String)
    /// Meldung einer Wache (Treffer, Erinnerung, Hinweis zum Ende); `id`: Wache, die „Stopp“ beendet (nil: kein Knopf).
    case watch(id: String?, title: String, text: String)
    /// Meldung von außen (Agenten, `Lotse notify`, ntfy; `Notice.island`): `title` klein oben, `text` groß; `link`: Knopf
    /// „Öffnen“ (öffnet nur auf Klick); `urgent`: dringend (Ton, Punkt in der Menüleiste).
    case notice(id: String, title: String, text: String, link: Bool, urgent: Bool)
}

public enum IslandEvent: Sendable {
    case pttShow, transcript(LiveTranscript), pttFinish(text: String), pttDiscard
    /// Losgelassen, die Erkennung läuft noch (Endpunkt); danach kommt `pttFinish` oder `speechFailed`, Esc schließt (`dismiss`).
    case pttRecognizing
    case agent(AgentEvent), confirmAsked(ConfirmCard), confirmResolved, dismiss, timeout
    /// Die Rückfrage lief ohne Antwort ab: nichts ausgeführt, der Zug läuft weiter (das Modell erfährt es).
    case confirmExpired
    /// Aufnahme oder Erkennung ließ sich nicht starten; Text für die Insel.
    case speechFailed(String)
    /// Hinweis außerhalb eines Zugs (z. B. Umzug gescheitert); nur, wenn die Insel ruht.
    case notice(String)
    /// Vorlesen gescheitert (Endpunkt nicht erreichbar, Fehler vom Server, auch bei einem späteren Satz); fertiger Text. Steht die
    /// Antwort noch da, kommt er unter sie; ruht die Insel schon, als Fehler. Hört Lotse zu, arbeitet oder fragt, nicht (dann
    /// ist längst etwas Neues dran; ein Unterbrechen per Sprechtaste/Esc ist ohnehin kein Fehler).
    case readAloudFailed(String)
    /// Meldung einer Wache; nur, wenn die Insel ruht (die App hält sie bis dahin zurück).
    case watchNotice(id: String?, title: String, text: String)
    /// Meldung von außen; nur, wenn die Insel ruht (die App hält sie wie die der Wachen zurück).
    case noticeArrived(id: String, title: String, text: String, link: Bool, urgent: Bool)
    /// Die Vorschau eines Screenshots ist abgelaufen (`IslandState.previewSeconds`).
    case previewEnded
}

public struct IslandState: Equatable, Sendable {
    public private(set) var mode: IslandMode = .idle
    /// Rückfrage samt Nachricht des Zugs, solange sie offen ist (auch während per Sprache darauf geantwortet wird).
    private var pending: (card: ConfirmCard, user: String)?
    /// Antwortkarte, die das Zuhören verdeckt; verworfenes oder leeres Zuhören zeigt sie wieder. Einen laufenden Zug bricht
    /// die Sprechtaste ab (Design 5.3), dahin gibt es kein Zurück.
    private var covered: IslandMode?
    /// Vorschau des letzten Screenshots (kleines JPEG), nur beim Arbeiten; endet nach `previewSeconds` oder mit der nächsten
    /// Änderung des Modus. Der Modus selbst bleibt dabei gleich.
    public private(set) var preview: Data?

    public init() {}

    /// Anzeigedauer der Vorschau in Sekunden.
    public static let previewSeconds = 1.8

    private static var thinking: String { L("Denke nach …") }
    public static var recognizing: String { L("Erkenne …") }
    public static var expired: String { L("Keine Antwort – nichts ausgeführt") }

    public static func == (a: IslandState, b: IslandState) -> Bool {
        a.mode == b.mode && a.pending?.card == b.pending?.card && a.pending?.user == b.pending?.user
            && a.covered == b.covered && a.preview == b.preview
    }

    /// Offene Rückfrage samt Nachricht des Zugs, auch während per Sprache geantwortet wird (die Insel zeigt die Karte weiter).
    public var pendingConfirm: (user: String, card: ConfirmCard)? { pending.map { ($0.user, $0.card) } }

    /// Ein Zug läuft: Lotse arbeitet oder fragt (auch während per Sprache auf die Frage geantwortet wird).
    private var inTurn: Bool {
        switch mode {
        case .working, .confirm: true
        case .listening, .recognizing: pending != nil
        default: false
        }
    }

    public mutating func reduce(_ event: IslandEvent) {
        let before = mode
        switch (mode, event) {
        case (.confirm(let user, let card), .pttShow):
            pending = (card, user)
            mode = .listening(transcript: "")
        case (.answer, .pttShow), (.watch, .pttShow), (.notice, .pttShow):
            covered = mode
            mode = .listening(transcript: "")
        case (_, .pttShow): // aus dem Zuhören heraus bleibt die verdeckte Antwort
            mode = .listening(transcript: "")
        case (.listening, .transcript(let text)):
            mode = .listening(transcript: text)
        case (.listening(let text), .pttRecognizing):
            mode = .recognizing(transcript: text)
        case (.listening, .pttFinish(let text)), (.recognizing, .pttFinish(let text)):
            if let p = pending {
                // Antwort auf die Rückfrage: das Ergebnis meldet confirmResolved.
                if text.allSatisfy(\.isWhitespace) { mode = .confirm(user: p.user, card: p.card) }
            } else {
                let user = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if user.isEmpty {
                    mode = covered ?? .idle
                } else {
                    mode = .working(user: user, status: Self.thinking, text: "")
                }
            }
        // Nur aus dem Zuhören: ein verworfener Tastendruck während „Erkenne …“ (⌥+Taste getippt) lässt es stehen, das Ergebnis
        // kommt noch.
        case (.listening, .pttDiscard):
            if let p = pending { mode = .confirm(user: p.user, card: p.card) } else { mode = covered ?? .idle }
        case (.listening, .speechFailed(let message)), (.recognizing, .speechFailed(let message)):
            mode = .error(message: message)
        case (.listening, .dismiss), (.recognizing, .dismiss):
            // Esc schließt auch eine verdeckte Antwort.
            if let p = pending { mode = .confirm(user: p.user, card: p.card) } else { mode = .idle }
        case (.working(let user, _, _), .confirmAsked(let asked)):
            pending = (asked, user)
            mode = .confirm(user: user, card: asked)
        case (.listening, .confirmResolved) where pending != nil, (.recognizing, .confirmResolved) where pending != nil,
             (.confirm, .confirmResolved):
            mode = .working(user: pending?.user ?? "", status: Self.thinking, text: "")
            pending = nil
        // Auch während per Sprache geantwortet wird: die Frage gilt nicht mehr, ein später Text zählt nicht (`currentAsk`).
        case (.confirm, .confirmExpired), (.listening, .confirmExpired) where pending != nil, (.recognizing, .confirmExpired) where pending != nil:
            mode = .working(user: pending?.user ?? "", status: Self.expired, text: "")
            pending = nil
        // Der Zug endet, während die Rückfrage offen ist: nicht in der Frage hängen bleiben.
        case (.confirm, .agent(.failed(let m, _))):
            mode = .error(message: m)
        case (.listening, .agent(.failed(let m, _))) where pending != nil, (.recognizing, .agent(.failed(let m, _))) where pending != nil:
            mode = .error(message: m)
        case (.confirm, .agent(.cancelled)):
            mode = .idle
        case (.listening, .agent(.cancelled)) where pending != nil, (.recognizing, .agent(.cancelled)) where pending != nil:
            mode = .idle
        case (.working(let user, let status, let text), .agent(let e)):
            switch e {
            // Jede Aktion beendet den Text des Schritts; der nächste Schritt beginnt mit leerem Text.
            case .status(let s): mode = .working(user: user, status: s, text: "")
            // Der zurückgehaltene Text verschwindet; es kommt eine neue Antwort.
            case .guarded: mode = .working(user: user, status: ActionGuard.checking, text: "")
            case .toolStarted(_, let summary): mode = .working(user: user, status: summary, text: "")
            case .textDelta(let d): mode = .working(user: user, status: status, text: text + d)
            case .toolFinished: mode = .working(user: user, status: status, text: "")
            case .finished(let t):
                // Wie im Verlauf und beim Vorlesen nur der Schlusstext; ohne ihn gibt es nichts zu zeigen.
                let answer = t.trimmingCharacters(in: .whitespacesAndNewlines)
                mode = answer.isEmpty ? .idle : .answer(user: user, text: answer)
            case .failed(let m, _): mode = .error(message: m)
            case .cancelled: mode = .idle
            case .screenshot(let jpeg): preview = jpeg
            }
        case (.idle, .notice(let message)), (.idle, .readAloudFailed(let message)):
            mode = .error(message: message)
        case (.idle, .watchNotice(let id, let title, let text)):
            mode = .watch(id: id, title: title, text: text)
        case (.idle, .noticeArrived(let id, let title, let text, let link, let urgent)):
            mode = .notice(id: id, title: title, text: text, link: link, urgent: urgent)
        case (.answer(let user, let text, _), .readAloudFailed(let message)):
            mode = .answer(user: user, text: text, notice: message)
        case (.answer, .dismiss), (.answer, .timeout), (.error, .dismiss), (.error, .timeout), (.watch, .dismiss), (.watch, .timeout),
             (.notice, .dismiss), (.notice, .timeout):
            mode = .idle
        case (_, .previewEnded):
            preview = nil
        default:
            break
        }
        // Das nächste sichtbare Ereignis beendet die Vorschau.
        if mode != before { preview = nil }
        switch mode {
        case .listening, .recognizing: break
        default: covered = nil
        }
        switch mode {
        case .idle, .answer, .error, .watch, .notice: pending = nil
        default: break
        }
    }

    /// Anzeigedauer einer Antwort in Sekunden.
    public static func readingTime(for text: String) -> Double {
        min(30, 4 + 0.06 * Double(text.count))
    }
}

extension IslandMode {
    /// Ein Nutzer-Zug läuft (Zuhören, Erkennen, Arbeiten, Rückfrage): keine Prüfung einer Wache daneben.
    public var isUserTurn: Bool {
        switch self {
        case .listening, .recognizing, .working, .confirm: true
        case .idle, .answer, .error, .watch, .notice: false
        }
    }

    /// Einzeilige Zeile „was Lotse gerade tut“ beim Arbeiten: der laufende Text des Schritts, sonst der Status.
    public var workingLine: String? {
        guard case .working(_, let status, let text) = self else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? status : line
    }
}
