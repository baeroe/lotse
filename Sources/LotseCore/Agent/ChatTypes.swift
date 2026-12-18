import Foundation

public struct ToolSpec: Equatable, Sendable {
    public var name: String
    public var description: String
    public var parameters: JSONValue
    /// Liest nur (Toolkit-Design, Entscheidung 1; geht nicht ans Modell): `screenshot`, `read_history`, `skill`, MCP mit
    /// `readOnlyHint`, Skript-Tools mit `readonly`. Die eine Einteilung für den Schutz gegen erfundene Aktionen
    /// (`ToolExecutor.writeState`) und die Wertung im Prüfstand (`ToolExecutor.isWrite`), nie für Rückfragen.
    public var readOnly: Bool

    public init(name: String, description: String, parameters: JSONValue, readOnly: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.readOnly = readOnly
    }
}

public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct ChatMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case system, user, assistant, tool }

    public var role: Role
    public var content: String
    public var images: [Data]
    public var toolCalls: [ToolCall]
    public var toolName: String?
    public var toolCallID: String?
    /// Nur intern, wird nicht gesendet.
    public var isObservation: Bool
    /// Die Antwort in der eigenen Form des Cloud-Anbieters, der sie geliefert hat (`ChatChunk.providerData`): Anthropic die
    /// Inhaltsblöcke samt Denkblöcken, OpenAI die `output`-Elemente der Responses API, Gemini die rohen `tool_calls`. Nur
    /// derselbe Client liest es und sendet es unverändert zurück (Denkblöcke, verschlüsseltes Nachdenken und Gemini-Signaturen
    /// müssen im Zug unverändert zurück); Ollama übergeht es.
    public var providerData: JSONValue?

    public init(
        role: Role, content: String = "", images: [Data] = [], toolCalls: [ToolCall] = [],
        toolName: String? = nil, toolCallID: String? = nil, isObservation: Bool = false, providerData: JSONValue? = nil
    ) {
        self.providerData = providerData
        self.role = role
        self.content = content
        self.images = images
        self.toolCalls = toolCalls
        self.toolName = toolName
        self.toolCallID = toolCallID
        self.isObservation = isObservation
    }
}

public struct ChatRequest: Sendable {
    public var model: String
    public var messages: [ChatMessage]
    public var tools: [ToolSpec]
    public var think: JSONValue
    public var keepAlive: String
    public var options: [String: JSONValue]
    /// Ollama `format`: JSON-Schema der Antwort (Prüfer, Freiheit-Design A3); Cloud-Clients übergehen es.
    public var format: JSONValue?

    public init(
        model: String, messages: [ChatMessage], tools: [ToolSpec] = [],
        think: JSONValue = .bool(false), keepAlive: String = "30m", options: [String: JSONValue] = [:], format: JSONValue? = nil
    ) {
        self.format = format
        self.model = model
        self.messages = messages
        self.tools = tools
        self.think = think
        self.keepAlive = keepAlive
        self.options = options
    }
}

public struct ChatStats: Equatable, Sendable {
    public var promptTokens: Int
    public var cachedPromptTokens: Int
    public var outputTokens: Int
    public var promptMs: Int
    public var evalMs: Int
    public var loadMs: Int
    /// Neu in den Prompt-Cache geschriebene Tokens (Anthropic und OpenAI melden sie; kosten dort mehr als normale Eingabe).
    public var cacheWriteTokens: Int

    public init(
        promptTokens: Int = 0, cachedPromptTokens: Int = 0, outputTokens: Int = 0,
        promptMs: Int = 0, evalMs: Int = 0, loadMs: Int = 0, cacheWriteTokens: Int = 0
    ) {
        self.cacheWriteTokens = cacheWriteTokens
        self.promptTokens = promptTokens
        self.cachedPromptTokens = cachedPromptTokens
        self.outputTokens = outputTokens
        self.promptMs = promptMs
        self.evalMs = evalMs
        self.loadMs = loadMs
    }
}

public enum ChatChunk: Equatable, Sendable {
    case text(String)
    case toolCall(ToolCall)
    /// Die Antwort in der Form des Cloud-Anbieters (`ChatMessage.providerData`), vor `done`; Ollama liefert das nie.
    case providerData(JSONValue)
    case done(ChatStats)
}

public enum LLMError: Error, Equatable {
    case unreachable(String)
    case modelMissing(String)
    case http(Int, String)
    /// Fehler eines Cloud-Anbieters. Texte darin nennen nie den API-Schlüssel (`CloudHTTP.redacted`).
    case cloud(ModelProvider, CloudFailure)
}

/// Was bei einem Cloud-Anbieter schiefging, für die Meldung in der Insel (`AgentLoop.message(for:)`).
public enum CloudFailure: Equatable, Sendable {
    /// Kein Schlüssel im Schlüsselbund (bzw. in der Umgebung beim Prüfstand); es ging keine Anfrage hinaus.
    case missingKey
    /// Adresse nicht https: es ging keine Anfrage hinaus.
    case insecure
    /// 401/403 (bei Gemini auch 400 `API_KEY_INVALID`) mit dem Status: Schlüssel abgelehnt (der Text des Servers wird
    /// verworfen, er kann Teile des Schlüssels nennen).
    case unauthorized(Int)
    /// 429, auch nach den Wiederholungen (`CloudRetry`).
    case rateLimited
    /// 429 `insufficient_quota`: Guthaben bzw. Kontingent erschöpft; Wiederholen hilft nicht.
    case quotaExceeded
    /// 529/503: überlastet, auch nach den Wiederholungen.
    case overloaded
    case unknownModel(String)
    /// `stop_reason: refusal` bzw. `refusal`/`content_filter`.
    case refused
    /// `max_tokens` bzw. `length`: die Antwort ist abgeschnitten.
    case truncated
    case unreachable(String)
    case http(Int, String)
    case invalidResponse(String)
}
