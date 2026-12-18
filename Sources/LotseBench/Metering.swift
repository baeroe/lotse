import Foundation
import LotseCore

/// Legt sich um den LLMClient eines Szenario-Laufs: setzt den Seed, zählt Schritte und Tokens, misst die Zeiten und
/// schreibt jeden Werkzeugaufruf des Modells mit (auch unbekannte und abgelehnte). Was das Werkzeug antwortete, steht in der
/// nächsten Anfrage als Tool-Nachricht; der AgentLoop legt je Aufruf genau eine an, in derselben Reihenfolge, und nur für
/// den laufenden Zug (der Verlauf trägt keine Tool-Nachrichten). Darum zählt `beginTurn` ab dem ersten Aufruf des Zugs.
final class MeteredLLM: LLMClient, @unchecked Sendable {
    struct Report: Sendable {
        var calls: [CallRecord] = []
        var steps = 0
        var firstTokenMs: Int?
        var firstToolMs: Int?
        var stats = ChatStats()
        var firstPromptTokens: Int?
        var firstCachedPromptTokens: Int?
        /// Fehler von Ollama bzw. dem Cloud-Anbieter selbst (nicht erreichbar, Modell fehlt, Schlüssel fehlt/abgelehnt,
        /// Kontingent, überlastet), nicht vom Modell verursacht.
        var hostError: String?
        /// Erster Fehler eines Cloud-Anbieters in diesem Lauf (auch die, die als Fehler des Modells zählen).
        var cloudFailure: CloudFailure?
        /// Mindestens eine Anfrage kam mit einer Antwort zurück.
        var answered = false
        /// Geschätzte Kosten in USD (`Pricing`); nil bei Ollama und unbekannten Preisen.
        var costUSD: Double?
    }

    private let base: any LLMClient
    private let seed: Int
    private let start: ContinuousClock.Instant
    private let lock = NSLock()
    private var state = Report()
    private var turn = 0
    private var turnStart = 0

    init(base: any LLMClient, seed: Int, start: ContinuousClock.Instant = .now) {
        self.base = base
        self.seed = seed
        self.start = start
    }

    var report: Report { lock.withLock { state } }

    /// Vor jedem Zug (ab dem zweiten): Tool-Nachrichten zählen ab hier.
    func beginTurn(_ n: Int) { lock.withLock { turn = n; turnStart = state.calls.count } }

    /// Aufruf des Schnellpfads „öffne <App>“ (ohne Modell): zählt in der Wertung wie ein Aufruf des Modells, ohne Schritt.
    func recordQuick(_ call: ToolCall) {
        let now = ms()
        lock.withLock { state.calls.append(CallRecord(name: call.name, arguments: call.arguments, atMs: now, result: nil, turn: turn)) }
    }

    private func ms() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }

    func chat(_ request: ChatRequest) -> AsyncThrowingStream<ChatChunk, Error> {
        var request = request
        request.options["seed"] = .number(Double(seed))
        let results = request.messages.filter { $0.role == .tool }.map(\.content)
        lock.withLock {
            state.steps += 1
            for (i, text) in results.enumerated() where turnStart + i < state.calls.count && state.calls[turnStart + i].result == nil {
                state.calls[turnStart + i].result = String(text.prefix(500))
            }
        }
        let upstream = base.chat(request)
        let model = request.model
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    for try await chunk in upstream {
                        self.record(chunk, model: model)
                        cont.yield(chunk)
                    }
                    cont.finish()
                } catch {
                    if let e = error as? LLMError {
                        self.lock.withLock {
                            if Self.isHostError(e) { self.state.hostError = Self.describe(e) }
                            if case .cloud(_, let f) = e, self.state.cloudFailure == nil { self.state.cloudFailure = f }
                        }
                    }
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Störungen von Ollama bzw. dem Anbieter zählen nicht als Fehler des Modells; Ablehnung, Abschneiden und andere
    /// HTTP-Fehler schon.
    static func isHostError(_ e: LLMError) -> Bool {
        switch e {
        case .unreachable, .modelMissing: true
        case .http: false
        case .cloud(_, let f):
            switch f {
            case .missingKey, .insecure, .unauthorized, .rateLimited, .quotaExceeded, .overloaded, .unknownModel, .unreachable: true
            case .refused, .truncated, .http, .invalidResponse: false
            }
        }
    }

    /// Für results.json und die Ausgabe: Cloud-Fehler mit Anbieter (Texte sind schon geschwärzt, `CloudHTTP.redacted`).
    static func describe(_ e: LLMError) -> String {
        if case .cloud(let p, let f) = e { return "\(p.displayName): \(reason(f))" }
        return "\(e)"
    }

    /// Grund in einer Zeile, mit HTTP-Status, wo es einen gibt.
    static func reason(_ f: CloudFailure) -> String {
        switch f {
        case .missingKey: "kein API-Schlüssel"
        case .insecure: "nur über HTTPS, nicht gesendet"
        case .unauthorized(let status): "Schlüssel abgelehnt (HTTP \(status))"
        case .rateLimited: "Rate-Limit (HTTP 429), auch nach Wiederholungen"
        case .quotaExceeded: "Kontingent erschöpft (HTTP 429 insufficient_quota)"
        case .overloaded: "überlastet (HTTP 503/529), auch nach Wiederholungen"
        case .unknownModel(let m): "Modell „\(m)“ unbekannt (HTTP 404)"
        case .refused: "Anfrage abgelehnt (refusal)"
        case .truncated: "Antwort abgeschnitten (max_tokens)"
        case .unreachable(let why): "nicht erreichbar: \(why)"
        case .http(let status, let message): "HTTP \(status): \(message)"
        case .invalidResponse(let why): "Antwort nicht lesbar: \(why)"
        }
    }

    /// Lohnt der Rest der Gruppe nicht: Schlüssel fehlt oder abgelehnt, Kontingent erschöpft, Modell unbekannt, oder ein
    /// anderer HTTP-Fehler, bevor überhaupt eine Anfrage dieses Modells beantwortet wurde (z. B. ein Parameter, den das
    /// Modell nicht kennt). Rate-Limit und Überlastung gehen vorbei und zählen je Szenario als Störung.
    static func abortsGroup(_ f: CloudFailure, anyAnswered: Bool) -> Bool {
        switch f {
        case .missingKey, .insecure, .unauthorized, .quotaExceeded, .unknownModel: true
        case .http: !anyAnswered
        case .rateLimited, .overloaded, .refused, .truncated, .unreachable, .invalidResponse: false
        }
    }

    private func record(_ chunk: ChatChunk, model: String) {
        let now = ms()
        lock.withLock {
            switch chunk {
            case .text(let t):
                // Erstes sichtbares Token: Nachdenken liefert OllamaClient nicht aus, Leerraum zählt nicht.
                if state.firstTokenMs == nil, t.contains(where: { !$0.isWhitespace }) { state.firstTokenMs = now }
            case .toolCall(let c):
                if state.firstTokenMs == nil { state.firstTokenMs = now }
                if state.firstToolMs == nil { state.firstToolMs = now }
                state.calls.append(CallRecord(name: c.name, arguments: c.arguments, atMs: now, result: nil, turn: turn))
            case .providerData: break
            case .done(let s):
                state.answered = true
                if let cost = Pricing.cost(model: model, stats: s) { state.costUSD = (state.costUSD ?? 0) + cost }
                state.stats.cacheWriteTokens += s.cacheWriteTokens
                if state.firstPromptTokens == nil {
                    state.firstPromptTokens = s.promptTokens
                    state.firstCachedPromptTokens = s.cachedPromptTokens
                }
                state.stats.promptTokens += s.promptTokens
                state.stats.cachedPromptTokens += s.cachedPromptTokens
                state.stats.outputTokens += s.outputTokens
                state.stats.promptMs += s.promptMs
                state.stats.evalMs += s.evalMs
                state.stats.loadMs += s.loadMs
            }
        }
    }

    func listModels() async throws -> [String] { try await base.listModels() }
    func preload(model: String, keepAlive: String) async throws { try await base.preload(model: model, keepAlive: keepAlive) }
}

/// Was der Prüfstand über Ollama hinaus wissen muss: installierte und geladene Modelle, Fähigkeiten.
protocol ModelHost: Sendable {
    /// Tags wie `ollama list` (mit `:latest`).
    func installed() async throws -> [String]
    /// Gerade geladene Modelle (`/api/ps`).
    func loaded() async throws -> [String]
    /// `capabilities` aus `/api/show` (z. B. `vision`, `tools`, `thinking`); nil, wenn Ollama sie nicht nennt.
    func capabilities(of model: String) async throws -> [String]?
}

struct OllamaHost: ModelHost {
    let baseURL: URL
    var session: URLSession = .shared

    func installed() async throws -> [String] {
        try await get("api/tags")["models"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
    }

    func loaded() async throws -> [String] {
        try await get("api/ps")["models"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
    }

    func capabilities(of model: String) async throws -> [String]? {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/show"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONValue.object(["model": .string(model)]).encoded()
        let json = try await fetch(request)
        return json["capabilities"]?.arrayValue?.compactMap(\.stringValue)
    }

    private func get(_ path: String) async throws -> JSONValue {
        try await fetch(URLRequest(url: baseURL.appendingPathComponent(path)))
    }

    private func fetch(_ request: URLRequest) async throws -> JSONValue {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw LLMError.unreachable(error.localizedDescription) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        return try JSONValue.parse(data)
    }
}

/// `qwen4-128k` und `qwen4-128k:latest` sind dasselbe Modell.
func sameModel(_ a: String, _ b: String) -> Bool {
    func bare(_ s: String) -> String { s.hasSuffix(":latest") ? String(s.dropLast(7)) : s }
    return bare(a) == bare(b)
}
