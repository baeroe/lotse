import Foundation
import LotseCore
import Observation

/// Zustand des Reiters „Sprache“: Engine, Adresse, Modell und Stimme für Spracherkennung und Vorlesen, dazu „Testen“.
/// Gespeichert wird über `SettingsViewModel` (gleiche Datei, gleiche Reihenfolge); im Reiter Gesetztes gilt als bestätigt.
@Observable public final class VoiceViewModel {
    public enum TestState: Equatable, Sendable {
        case idle, running(String), done(String), failed(String)
    }

    private let settingsModel: SettingsViewModel
    @ObservationIgnored private let makeTranscriber: (VoiceSettings.STT) -> any Transcribing
    @ObservationIgnored private let makeSpeaker: (VoiceSettings.TTS) -> any Speaking
    @ObservationIgnored private let secrets: any SecretStoring
    @ObservationIgnored private let appleVoices: (String) -> [AppleVoice]
    @ObservationIgnored private let wordsStore: any WordsStoring
    /// Nach dem Speichern der eigenen Wörter (die App lädt ihren wirksamen Stand neu).
    @ObservationIgnored public var onWordsChanged: () -> Void = {}
    /// „Prüfen …“ beim Hinweis auf eine wartende Änderung von außen.
    @ObservationIgnored public var onReview: (() -> Void)?
    /// Wie lange „Testen“ aufnimmt.
    @ObservationIgnored let recordFor: Duration
    @ObservationIgnored private var speaker: (any Speaking)?

    public private(set) var sttTest = TestState.idle
    public private(set) var ttsTest = TestState.idle
    public private(set) var urlError: String?
    /// Secrets im Schlüsselbund (nur Namen), für den Hinweis auf den API-Schlüssel.
    public private(set) var secretNames: [String] = []
    /// Eigene Wörter, wie sie gelten (`words.md`, bestätigter Stand).
    public private(set) var words = WordsState()
    /// Text im Feld „Eigene Wörter“; folgt dem gespeicherten Stand, solange er nicht geändert ist.
    public var wordsDraft = ""
    public private(set) var wordsError: String?

    public static func sampleSentence(_ language: AppLanguage) -> String { L10n.string("Hallo, so klinge ich beim Vorlesen.", language: language) }

    public init(settings: SettingsViewModel, makeTranscriber: @escaping (VoiceSettings.STT) -> any Transcribing,
                makeSpeaker: @escaping (VoiceSettings.TTS) -> any Speaking, secrets: any SecretStoring = KeychainSecrets(),
                appleVoices: @escaping (String) -> [AppleVoice] = { AppleSpeaker.voices(for: $0) },
                words: any WordsStoring = InMemoryWords(), recordFor: Duration = .seconds(3)) {
        settingsModel = settings
        self.makeTranscriber = makeTranscriber
        self.makeSpeaker = makeSpeaker
        self.secrets = secrets
        self.appleVoices = appleVoices
        wordsStore = words
        self.recordFor = recordFor
    }

    public var voice: VoiceSettings { settingsModel.settings.voice }
    public var language: String { settingsModel.settings.language }
    public var saveError: String? { settingsModel.saveError }

    public func reload() async {
        await settingsModel.reload()
        secretNames = secrets.names()
        await reloadWords()
    }

    // MARK: Eigene Wörter

    /// Wirksamer Stand der eigenen Wörter (nach Änderungen von außen, Übernehmen, Speichern); ein angefangener Text bleibt.
    public func reloadWords() async {
        let store = wordsStore
        let state = await Task.detached { store.load() }.value // liest und hasht die Datei
        if wordsDraft == words.text { wordsDraft = state.text }
        words = state
    }

    /// Die gespeicherte Liste, für die Hinweise auf ignorierte Zeilen.
    public var wordList: WordList { WordList(words.text) }

    /// Speichert das Feld (gilt sofort als bestätigt, auch über eine wartende Änderung von außen hinweg).
    public func saveWords() async {
        let store = wordsStore, text = wordsDraft
        do {
            try await Task.detached { try store.save(text) }.value
            wordsError = nil
        } catch {
            wordsError = L("Nicht gespeichert: %@", error.localizedDescription)
            return
        }
        await reloadWords()
        onWordsChanged()
    }

    // MARK: Ändern

    public func setSTTEngine(_ e: VoiceSettings.STTEngine) async {
        sttTest = .idle
        await settingsModel.update { $0.voice.stt.engine = e }
    }

    public func setTTSEngine(_ e: VoiceSettings.TTSEngine) async {
        stopSpeaking()
        await settingsModel.update { $0.voice.tts.engine = e }
    }

    /// Leer oder http/https mit Host; sonst bleibt der alte Wert und der Reiter zeigt den Fehler.
    public func setURL(_ raw: String, for kind: VoiceEndpointChange.Kind) async {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.isEmpty || VoiceEndpoint.base(value) != nil else {
            urlError = L("Nur http- oder https-Adressen mit Host, ohne Benutzername und Passwort.")
            return
        }
        urlError = nil
        await settingsModel.update { kind == .stt ? ($0.voice.stt.url = value) : ($0.voice.tts.url = value) }
    }

    /// Zwischentext beim Endpunkt; gespeichert wird immer der Wert (auch wenn er dem Standard der Adresse entspricht).
    public func setInterim(_ v: Bool) async { await settingsModel.update { $0.voice.stt.interim = v } }
    public func setSTTModel(_ v: String) async { await settingsModel.update { $0.voice.stt.model = v.trimmingCharacters(in: .whitespaces) } }
    public func setTTSModel(_ v: String) async { await settingsModel.update { $0.voice.tts.model = v.trimmingCharacters(in: .whitespaces) } }
    public func setTTSVoice(_ v: String) async { await settingsModel.update { $0.voice.tts.voice = v.trimmingCharacters(in: .whitespaces) } }

    /// Sprechtempo für beide Engines, auf Hundertstel gerundet und in `VoiceSettings.TTS.rateRange`; gilt ab der nächsten Antwort.
    public func setRate(_ v: Double) async {
        let rate = VoiceSettings.TTS.clampedRate((v * 100).rounded() / 100)
        guard rate != voice.tts.rate else { return }
        await settingsModel.update { $0.voice.tts.rate = rate }
    }

    /// „1,2×“ (Zahl im Format der Oberflächensprache).
    public static func rateText(_ rate: Double, language: AppLanguage = L10n.language) -> String {
        rate.formatted(.number.precision(.fractionLength(1...2)).locale(Locale(identifier: language.rawValue))) + "×"
    }

    /// Apple-Stimme für die aktuelle Sprache; nil = Standardstimme.
    public func setAppleVoice(_ id: String?) async {
        let code = VoiceEndpoint.languageCode(language)
        await settingsModel.update { $0.voice.tts.appleVoices[code] = id }
    }

    public var appleVoiceChoices: [AppleVoice] { appleVoices(language) }
    public var selectedAppleVoice: String? { voice.tts.appleVoice(for: language) }

    // MARK: Hinweise

    /// „Deine Aufnahme wird an <Host> gesendet.“, sobald ein Endpunkt gewählt ist.
    public var sttNotice: String? {
        voice.stt.engine == .openAICompatible ? VoiceTexts.sttLeavesMac(VoiceEndpoint.host(voice.stt.url)) : nil
    }

    public var ttsNotice: String? {
        voice.tts.engine == .openAICompatible ? VoiceTexts.ttsLeavesMac(VoiceEndpoint.host(voice.tts.url)) : nil
    }

    public func keyNotice(_ kind: VoiceEndpointChange.Kind) -> String {
        let name = kind == .stt ? VoiceClient.sttKeyName : VoiceClient.ttsKeyName
        return secretNames.contains(name)
            ? L("Mit API-Schlüssel aus dem Schlüsselbund (Secret %@).", name)
            : L("Ohne API-Schlüssel. Braucht der Server einen, lege im Reiter „MCP-Server“ das Secret %@ an.", name)
    }

    // MARK: Testen

    /// Nimmt `recordFor` lang auf (nur auf Knopfdruck) und zeigt den erkannten Text.
    public func testSTT() async {
        guard !sttTest.isRunning else { return }
        let stt = voice.stt
        let t = makeTranscriber(stt)
        let list = wordList // wie in der App: Begriffe als Hinweis, Ersetzungen auf den Text
        sttTest = .running(L("Sprich jetzt … (%lld s)", Int(recordFor.components.seconds)))
        do {
            let stream = try await t.start(locale: settingsModel.settings.appLanguage.speechLocale(), terms: list.terms)
            let drain = Task { for await _ in stream {} }
            try? await Task.sleep(for: recordFor)
            sttTest = .running(stt.engine == .apple ? L("Erkenne …") : L("Sende an %@ …", VoiceEndpoint.host(stt.url)))
            let text = list.apply(to: try await t.finish())
            drain.cancel()
            sttTest = .done(text.isEmpty ? L("Nichts erkannt.") : L("Erkannt: „%@“", text))
        } catch {
            await t.cancel()
            sttTest = .failed(Self.message(error, kind: .stt, host: VoiceEndpoint.host(stt.url)))
        }
    }

    /// Spricht einen Beispielsatz mit der gewählten Engine.
    public func testTTS() async {
        stopSpeaking()
        let tts = voice.tts
        guard tts.engine != .off else { return }
        let s = makeSpeaker(tts)
        speaker = s
        ttsTest = .running(tts.engine == .apple ? L("Spricht …") : L("Hole Audio von %@ …", VoiceEndpoint.host(tts.url)))
        do {
            // Beispielsatz in der eingestellten Sprache (die Oberfläche wechselt erst nach dem Neustart), passend zur Stimme.
            let lang = settingsModel.settings.appLanguage
            try await s.speak(Self.sampleSentence(lang), language: lang.speechLocale().identifier, started: { [weak self] in
                if self?.speaker === s { self?.ttsTest = .done(L("Spricht.")) }
            })
            if speaker === s { ttsTest = .done(L("Spricht.")) }
        } catch {
            if speaker === s { ttsTest = .failed(Self.message(error, kind: .tts, host: VoiceEndpoint.host(tts.url))) }
        }
    }

    public func stopSpeaking() {
        speaker?.stop()
        speaker = nil
        ttsTest = .idle
    }

    private static func message(_ error: any Error, kind: VoiceEndpointChange.Kind, host: String) -> String {
        if let e = error as? VoiceEndpointError { return VoiceTexts.failure(e, kind: kind, host: host) }
        if kind == .stt { return SpeechError.islandMessage(for: error, microphoneGranted: Permissions.status(.microphone) == .granted) }
        return (error as? VoiceFailure)?.message ?? L("Vorlesen fehlgeschlagen: %@", error.localizedDescription)
    }
}

extension VoiceViewModel {
    /// Mit den echten Engines (Mikrofon, Apple-Stimmen, Endpunkte mit Schlüssel aus dem Schlüsselbund).
    public static func live(settings: SettingsViewModel, words: any WordsStoring = InMemoryWords()) -> VoiceViewModel {
        let client = VoiceClient.live
        return VoiceViewModel(
            settings: settings,
            makeTranscriber: { $0.engine == .apple ? SpeechEngine() as any Transcribing : EndpointTranscriber(settings: $0, client: client) },
            makeSpeaker: { tts in
                tts.engine == .openAICompatible ? EndpointSpeaker(settings: tts, client: client) as any Speaking : AppleSpeaker(voice: { tts.appleVoice(for: $0) }, rate: tts.rate)
            },
            words: words)
    }
}

extension VoiceClient {
    /// API-Schlüssel nur aus dem Schlüsselbund (Dienst `dev.hauss.lotse`, Secret-Namensregel).
    public static var live: VoiceClient { VoiceClient(key: { try Keychain.lookup($0).get() }) }
}

extension VoiceViewModel.TestState {
    var isRunning: Bool { if case .running = self { true } else { false } }
}
