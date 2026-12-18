import Foundation

/// Spracherkennung und Sprachausgabe (`Settings.voice`, Toolkit-Design „Spracherkennung (STT) und Sprachausgabe (TTS)“):
/// Apple auf dem Gerät oder ein OpenAI-kompatibler Endpunkt (z. B. eigener whisper.cpp- oder Kokoro-Server).
public struct VoiceSettings: Codable, Equatable, Sendable {
    public enum STTEngine: String, Codable, CaseIterable, Sendable {
        case apple
        case openAICompatible = "openai-compatible"
    }

    public enum TTSEngine: String, Codable, CaseIterable, Sendable {
        case off, apple
        case openAICompatible = "openai-compatible"
    }

    public struct STT: Codable, Equatable, Sendable {
        public var engine = STTEngine.apple
        /// Basisadresse des Servers (`<url>/v1/audio/transcriptions`); nur bei `openai-compatible`.
        public var url = ""
        public var model = "whisper-1"
        /// Zwischentext beim Endpunkt (`InterimTranscription`): nil heißt Standard, an nur für Hosts im eigenen Netz (bei einem
        /// bezahlten Dienst kostete jede Aufnahme ein Vielfaches). Keine Lockerung: es geht nur dieselbe Aufnahme an denselben
        /// Server, öfter.
        public var interim: Bool?

        public init(engine: STTEngine = .apple, url: String = "", model: String = "whisper-1", interim: Bool? = nil) {
            self.engine = engine; self.url = url; self.model = model; self.interim = interim
        }

        private enum CodingKeys: String, CodingKey { case engine, url, model, interim }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = STT()
            engine = try c.decodeIfPresent(STTEngine.self, forKey: .engine) ?? d.engine
            url = try c.decodeIfPresent(String.self, forKey: .url) ?? d.url
            model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
            interim = try c.decodeIfPresent(Bool.self, forKey: .interim)
        }

        /// Wirksam: der Schalter, sonst an genau für Endpunkte im eigenen Netz (`VoiceEndpoint.isLocalNetwork`).
        public var interimEnabled: Bool {
            interim ?? VoiceEndpoint.isLocalNetwork(host: VoiceEndpoint.base(url)?.host() ?? "")
        }

        /// Endpunkt, an den die Aufnahme geht; nil bei Apple. Leere oder ungültige Adresse zählt als Ziel (sie ändert sich ja).
        public var target: String? { engine == .openAICompatible ? VoiceEndpoint.normalized(url) : nil }
    }

    public struct TTS: Codable, Equatable, Sendable {
        public var engine = TTSEngine.off
        /// Basisadresse des Servers (`<url>/v1/audio/speech`); nur bei `openai-compatible`.
        public var url = ""
        public var model = "tts-1"
        /// Stimme des Endpunkts (z. B. „alloy“, bei Kokoro „af_bella“).
        public var voice = "alloy"
        /// Apple-Stimme je Sprache (Sprachcode wie „de“ → Kennung der Stimme); fehlt sie, die Standardstimme der Sprache.
        public var appleVoices: [String: String] = [:]
        /// Sprechtempo für beide Engines (1 = normal), immer in `rateRange`. Beim Endpunkt spielt Lotse schneller ab (Tonhöhe
        /// bleibt); an den Server geht kein `speed`.
        public var rate = 1.0 {
            didSet { if rate != Self.clampedRate(rate) { rate = Self.clampedRate(rate) } }
        }

        public static let rateRange = 0.8...2.0

        /// In `rateRange`; ungültige Zahlen (NaN) werden 1.
        public static func clampedRate(_ v: Double) -> Double {
            v.isNaN ? 1 : min(max(v, rateRange.lowerBound), rateRange.upperBound)
        }

        public init(engine: TTSEngine = .off, url: String = "", model: String = "tts-1", voice: String = "alloy",
                    appleVoices: [String: String] = [:], rate: Double = 1) {
            self.engine = engine; self.url = url; self.model = model; self.voice = voice; self.appleVoices = appleVoices
            self.rate = Self.clampedRate(rate)
        }

        private enum CodingKeys: String, CodingKey { case engine, url, model, voice, appleVoices, rate }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = TTS()
            engine = try c.decodeIfPresent(TTSEngine.self, forKey: .engine) ?? d.engine
            url = try c.decodeIfPresent(String.self, forKey: .url) ?? d.url
            model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
            voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? d.voice
            appleVoices = try c.decodeIfPresent([String: String].self, forKey: .appleVoices) ?? d.appleVoices
            rate = Self.clampedRate(try c.decodeIfPresent(Double.self, forKey: .rate) ?? d.rate) // alte Dateien ohne `rate`: 1
        }

        /// Endpunkt, an den der Antworttext geht; nil bei Apple oder aus.
        public var target: String? { engine == .openAICompatible ? VoiceEndpoint.normalized(url) : nil }

        /// Gewählte Apple-Stimme für `language` (BCP 47 wie „de-DE“ oder nur „de“).
        public func appleVoice(for language: String) -> String? {
            appleVoices[VoiceEndpoint.languageCode(language)].flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    public var stt = STT()
    public var tts = TTS()

    public init(stt: STT = STT(), tts: TTS = TTS()) { self.stt = stt; self.tts = tts }

    private enum CodingKeys: String, CodingKey { case stt, tts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stt = try c.decodeIfPresent(STT.self, forKey: .stt) ?? STT()
        tts = try c.decodeIfPresent(TTS.self, forKey: .tts) ?? TTS()
    }
}

/// Adressen der OpenAI-kompatiblen Endpunkte: nur http/https mit Host, ohne Anmeldedaten in der Adresse.
public enum VoiceEndpoint {
    public static let transcriptionsPath = "v1/audio/transcriptions"
    public static let speechPath = "v1/audio/speech"

    /// Vergleichswert für „Endpunkt geändert“: getrimmt, ohne Schrägstrich am Ende.
    static func normalized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Geprüfte Basisadresse; nil, wenn sie nicht taugt.
    public static func base(_ raw: String) -> URL? {
        let s = normalized(raw)
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let url = c.url else { return nil }
        return url
    }

    /// `<basis>/v1/audio/…`; endet die Basis schon auf `/v1` (übliche Schreibweise für OpenAI-kompatible Server), ohne doppeltes v1.
    public static func url(_ raw: String, path: String) -> URL? {
        guard var url = base(raw) else { return nil }
        var rest = path
        if url.lastPathComponent == "v1", rest.hasPrefix("v1/") { rest.removeFirst(3) }
        for part in rest.split(separator: "/") { url.appendPathComponent(String(part)) }
        return url
    }

    /// Längster Host in Hinweisen; längere werden links gekürzt.
    static let maxHostChars = 100

    /// Host für Hinweise, Rückfragen und Protokoll: ganzer Host (IDN als Punycode, klein), Port, wenn nicht der übliche. Zu
    /// lang wird links gekürzt, damit die Domain am Ende sichtbar bleibt.
    public static func host(_ raw: String) -> String {
        guard let url = base(raw) else { return normalized(raw).isEmpty ? "?" : ChangeText.visible(String(normalized(raw).prefix(60))) }
        var t = (url.host() ?? "").lowercased()
        if let port = url.port, port != (url.scheme?.lowercased() == "http" ? 80 : 443) { t += ":\(port)" }
        return t.count > maxHostChars ? "…" + t.suffix(maxHostChars - 1) : t
    }

    /// Host im eigenen Netz: Loopback, privates IPv4 (10/8, 172.16/12, 192.168/16), Tailscale/CGNAT (100.64/10), IPv6 ULA
    /// (fc00::/7), `.local` oder ein Name ohne Punkt. Zahlen-Schreibweisen (`2130706433`, `0x7f000001`, `127.1`) zählen als
    /// IPv4-Adresse, nie als Name. Nur dorthin geht ein API-Schlüssel auch über unverschlüsseltes http.
    public static func isLocalNetwork(host raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        switch ipv4(host) {
        case .address(let a):
            let o = [UInt8(a >> 24), UInt8(a >> 16 & 0xFF)]
            return o[0] == 127 || o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
                || (o[0] == 100 && (64...127).contains(o[1]))
        case .unclear: return false
        case .name: break
        }
        if host.contains(":") { // IPv6: fc00::/7
            guard let first = host.split(separator: ":", omittingEmptySubsequences: false).first, first.count == 4,
                  let v = UInt16(first, radix: 16) else { return false }
            return v & 0xFE00 == 0xFC00
        }
        return host.hasSuffix(".local") || !host.contains(".")
    }

    enum IPv4Literal: Equatable { case name, address(UInt32), unclear }

    /// Liest einen Host so, wie der Resolver Zahlen-Schreibweisen annimmt (`inet_aton`): 1 bis 4 Teile, dezimal oder `0x`-hex,
    /// die letzte Zahl füllt die restlichen Bytes (`127.1`, `2130706433`, `0x7f000001`). Sonst ein Name. Teile mit führender
    /// Null (oktal oder dezimal?), leeres `0x` und Überlauf sind `unclear`: gilt nie als eigenes Netz.
    static func ipv4(_ host: String) -> IPv4Literal {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        func numeric(_ p: Substring) -> Bool {
            if p.hasPrefix("0x") { return p.dropFirst(2).allSatisfy(\.isHexDigit) }
            return !p.isEmpty && p.allSatisfy { $0.isASCII && $0.isNumber }
        }
        guard parts.allSatisfy(numeric) else { return .name }
        guard parts.count <= 4 else { return .unclear }
        var values: [UInt64] = []
        for p in parts {
            if p.hasPrefix("0x") {
                guard p.count > 2, p.count <= 2 + 16, let v = UInt64(p.dropFirst(2), radix: 16) else { return .unclear }
                values.append(v)
            } else {
                guard p == "0" || !p.hasPrefix("0"), p.count <= 19, let v = UInt64(p) else { return .unclear }
                values.append(v)
            }
        }
        let head = values.dropLast()
        guard let last = values.last, head.allSatisfy({ $0 <= 255 }), last < (UInt64(1) << (8 * (5 - values.count))) else { return .unclear }
        var address: UInt64 = 0
        for (i, v) in head.enumerated() { address |= v << (8 * (3 - i)) }
        return .address(UInt32(address | last))
    }

    /// „de-DE“ → „de“ (ISO 639-1 für `language` der Spracherkennung und die Stimmenwahl).
    public static func languageCode(_ language: String) -> String {
        let code = Locale(identifier: language).language.languageCode?.identifier ?? language
        return code.lowercased()
    }
}

extension Settings {
    /// Endpunkte, die `self` gegenüber `old` neu setzt oder ändert (Spracherkennung, Vorlesen): Die Aufnahme bzw. der Antworttext
    /// ginge dann an einen anderen Server. Umschalten auf Apple oder aus ist keine Lockerung.
    public func newVoiceEndpoints(from old: Settings) -> [VoiceEndpointChange] {
        var out: [VoiceEndpointChange] = []
        if let t = voice.stt.target, t != old.voice.stt.target { out.append(VoiceEndpointChange(kind: .stt, target: t)) }
        if let t = voice.tts.target, t != old.voice.tts.target { out.append(VoiceEndpointChange(kind: .tts, target: t)) }
        return out
    }
}

/// Ein von außen gesetzter Endpunkt, der auf Bestätigung wartet.
public struct VoiceEndpointChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case stt, tts }
    public let kind: Kind
    public let host: String
    /// http statt https: Aufnahme bzw. Text (und ein API-Schlüssel) gingen unverschlüsselt hinaus.
    public let plainHTTP: Bool
    /// Host im eigenen Netz (`VoiceEndpoint.isLocalNetwork`): nur dann ginge ein Schlüssel auch über http.
    public let localNetwork: Bool

    public init(kind: Kind, host: String, plainHTTP: Bool = false, localNetwork: Bool = false) {
        self.kind = kind; self.host = host; self.plainHTTP = plainHTTP; self.localNetwork = localNetwork
    }

    init(kind: Kind, target: String) {
        let url = VoiceEndpoint.base(target)
        self.init(kind: kind, host: VoiceEndpoint.host(target), plainHTTP: url?.scheme?.lowercased() != "https",
                  localNetwork: VoiceEndpoint.isLocalNetwork(host: url?.host() ?? ""))
    }

    /// Konto des API-Schlüssels im Schlüsselbund.
    public var keyName: String { kind == .stt ? VoiceClient.sttKeyName : VoiceClient.ttsKeyName }
}
