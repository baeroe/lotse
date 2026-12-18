import Foundation
import os

/// Liest die endgültige Antwort vor (Apple auf dem Gerät oder ein Endpunkt). Engines in LotseMac.
@MainActor public protocol Speaking: AnyObject {
    /// Liest gerade vor oder holt die Audiodaten dafür.
    var isSpeaking: Bool { get }
    /// Bricht Laufendes ab und liest `text` vor (ohne Markdown, `SpeechText.plain`). `started` kommt höchstens einmal, sobald
    /// die Wiedergabe beginnt. Kehrt zurück, wenn alles gespielt (Endpunkt, Satz für Satz) bzw. an die Sprachausgabe übergeben
    /// ist (Apple) oder abgebrochen wurde; wirft, wenn der Endpunkt scheitert, auch erst bei einem späteren Satz.
    func speak(_ text: String, language: String, started: @escaping @MainActor () -> Void) async throws
    /// Bricht sofort ab (Sprechtaste, Esc): Wiedergabe und alle offenen Anfragen; Audio, das danach noch ankommt, wird nicht
    /// mehr gespielt.
    func stop()
}

extension Speaking {
    public func speak(_ text: String, language: String) async throws {
        try await speak(text, language: language, started: {})
    }
}

/// Teile zum Vorlesen über einen Endpunkt: Sätze nach den Regeln der Antwortsprache (`CFStringTokenizer` mit Locale, kennt
/// Abkürzungen wie „z. B.“/„Dr.“ bzw. „Mr.“/„e.g.“ und trennt nie in Zahlen wie „9.30“), Zeilenumbrüche trennen auch. Stücke unter
/// `minCharacters` Zeichen hängen am nächsten Satz, ein kurzes letztes am vorigen: keine Anfrage je Zwei-Wort-Stück.
public enum SpeechParts {
    public static let minCharacters = 25

    public static func split(_ text: String, language: String) -> [String] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: ns.length),
                                                kCFStringTokenizerUnitSentence, Locale(identifier: language) as CFLocale)
        // Satzgrenzen als Anfänge der Sätze: nichts zwischen zwei Sätzen geht verloren.
        var ends: [Int] = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if r.location > 0, ends.last != r.location { ends.append(r.location) }
        }
        ends.append(ns.length)
        func piece(_ from: Int, _ to: Int) -> String {
            ns.substring(with: NSRange(location: from, length: to - from)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var parts: [String] = []
        var starts: [Int] = []
        var start = 0
        for end in ends where end > start {
            let p = piece(start, end)
            guard p.count >= minCharacters || end == ns.length else { continue }
            if p.isEmpty { break }
            if p.count < minCharacters, let last = starts.last { // kurzes Ende: an den vorigen Teil
                parts[parts.count - 1] = piece(last, end)
            } else {
                parts.append(p)
                starts.append(start)
            }
            start = end
        }
        return parts
    }
}

/// Vorlesen in Teilen: holt die Teile der Reihe nach, immer nur eine Anfrage zur Zeit, und höchstens `ahead` Teile über den
/// gerade gespielten hinaus; gespielt wird streng in Reihenfolge, der nächste, sobald der vorige zu Ende ist. Scheitert ein
/// Teil, endet das Vorlesen nach dem Teil davor mit dem Fehler; spätere werden nicht mehr angefragt. Abbruch des Aufrufers
/// bricht alle offenen Anfragen ab.
public enum ReadAloudPipeline {
    /// Teile, die bereitliegen oder geholt werden dürfen, während einer spielt.
    public static let ahead = 2

    public static func run<Audio: Sendable>(
        _ parts: [String], ahead: Int = ahead, fetch: @escaping @Sendable (String) async throws -> Audio,
        play: (Int, Audio) async throws -> Void, isolation: isolated (any Actor)? = #isolation
    ) async throws {
        let fetches = Fetches<Audio>()
        defer { fetches.cancelAll() }
        try await withTaskCancellationHandler {
            for i in parts.indices {
                while fetches.count <= min(i + max(ahead, 0), parts.count - 1) { fetches.append(parts[fetches.count], fetch: fetch) }
                let audio = try await fetches.value(i)
                try Task.checkCancellation()
                try await play(i, audio)
            }
        } onCancel: {
            fetches.cancelAll()
        }
    }

    /// Die gestarteten Abrufe; jeder wartet auf den vorigen, bevor er anfragt.
    private final class Fetches<Audio: Sendable>: Sendable {
        private let tasks = OSAllocatedUnfairLock<[Task<Audio, Error>]>(initialState: [])

        var count: Int { tasks.withLock { $0.count } }

        func append(_ text: String, fetch: @escaping @Sendable (String) async throws -> Audio) {
            tasks.withLock { list in
                let previous = list.last
                list.append(Task {
                    if let previous { _ = try await previous.value } // scheitert der vorige, fragt dieser nicht mehr an
                    try Task.checkCancellation()
                    return try await fetch(text)
                })
            }
        }

        func value(_ i: Int) async throws -> Audio { try await tasks.withLock { $0[i] }.value }

        func cancelAll() { tasks.withLock { $0.forEach { $0.cancel() } } }
    }
}

/// Wer gerade vorlesen darf: jeder Auftrag bekommt eine Nummer, `interrupt` (Sprechtaste) macht alle bisherigen ungültig.
/// So spielt ein Endpunkt, dessen Audio erst nach dem Drücken der Sprechtaste ankommt, nichts mehr ab.
public struct ReadAloudMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable { case idle, fetching(Int), playing(Int) }

    public private(set) var state = State.idle
    private var next = 0

    public init() {}

    public var isActive: Bool { state != .idle }

    /// Auftrag `id` läuft noch (holt oder spielt).
    public func runs(_ id: Int) -> Bool { state == .fetching(id) || state == .playing(id) }

    /// Neuer Auftrag; ersetzt einen laufenden.
    public mutating func begin() -> Int {
        next += 1
        state = .fetching(next)
        return next
    }

    /// Audio für `id` ist da (der erste oder ein weiterer Teil): nur abspielen, wenn genau dieser Auftrag noch läuft.
    public mutating func audioReady(_ id: Int) -> Bool {
        guard runs(id) else { return false }
        state = .playing(id)
        return true
    }

    /// Wiedergabe oder Abruf von `id` ist zu Ende (auch mit Fehler); ein neuerer Auftrag bleibt.
    public mutating func finished(_ id: Int) {
        if state == .fetching(id) || state == .playing(id) { state = .idle }
    }

    /// Sprechtaste, Esc oder neuer Zug: alles Laufende endet.
    public mutating func interrupt() { state = .idle }
}

/// Text zum Vorlesen: Markdown-Reste weg (Überschriften, Hervorhebung, Code, Links, Aufzählungszeichen, Tabellenstriche).
public enum SpeechText {
    public static func plain(_ markdown: String) -> String {
        var lines: [String] = []
        var inFence = false
        for raw in markdown.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            if !inFence {
                if line.wholeMatch(of: /[-*_=|: ]{3,}/) != nil, line.contains(where: { "-*_=".contains($0) }) { continue } // Trennlinie
                line = line.replacing(/^#{1,6}\s+/, with: "")
                line = line.replacing(/^>\s?/, with: "")
                line = line.replacing(/^(?:[-*+•]|\d+[.)])\s+/, with: "")
                line = line.replacing(/^\[[ xX]\]\s+/, with: "")
            }
            line = line.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
            line = line.replacing(/(\*\*|__)(.+?)\1/) { String($0.output.2) }
            line = line.replacing(/(^|[^\w*])[*_]([^\s*_](?:[^*_]*[^\s*_])?)[*_](?=$|[^\w*])/) { $0.output.1 + $0.output.2 }
            line = line.replacing(/~~(.+?)~~/) { String($0.output.1) }
            line = line.replacing("`", with: "")
            if line.hasPrefix("|") || line.hasSuffix("|") {
                line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            if !line.isEmpty { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }
}
