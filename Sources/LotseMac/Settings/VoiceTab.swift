import LotseCore
import SwiftUI

/// Reiter „Stimme“: Spracherkennung und Vorlesen, je mit „Testen“. Ein Endpunkt zeigt deutlich, wohin Aufnahme bzw.
/// Antworttext gehen.
public struct VoiceTab: View {
    let model: VoiceViewModel
    @State private var sttURL = ""
    @State private var ttsURL = ""
    @State private var sttModel = ""
    @State private var ttsModel = ""
    @State private var ttsVoice = ""
    @State private var rate = 1.0
    @State private var draggingRate = false
    private enum Field { case sttURL, sttModel, ttsURL, ttsModel, ttsVoice }
    @FocusState private var focus: Field?

    public init(model: VoiceViewModel) { self.model = model }

    private var interim: Binding<Bool> {
        Binding(get: { model.voice.stt.interimEnabled }, set: { v in Task { await model.setInterim(v) } })
    }

    private var sttEngine: Binding<VoiceSettings.STTEngine> {
        Binding(get: { model.voice.stt.engine }, set: { e in Task { await model.setSTTEngine(e) } })
    }

    private var ttsEngine: Binding<VoiceSettings.TTSEngine> {
        Binding(get: { model.voice.tts.engine }, set: { e in Task { await model.setTTSEngine(e) } })
    }

    private var wordsDraft: Binding<String> {
        Binding(get: { model.wordsDraft }, set: { model.wordsDraft = $0 })
    }

    private var appleVoice: Binding<String> {
        Binding(get: { model.selectedAppleVoice ?? "" }, set: { id in Task { await model.setAppleVoice(id.isEmpty ? nil : id) } })
    }

    public var body: some View {
        Form {
            Section {
                Picker(L("Erkennung"), selection: sttEngine) {
                    Text(L("Apple (auf diesem Mac)")).tag(VoiceSettings.STTEngine.apple)
                    Text(L("OpenAI-kompatibler Server")).tag(VoiceSettings.STTEngine.openAICompatible)
                }
                .pickerStyle(.menu)
                if model.voice.stt.engine == .openAICompatible {
                    TextField(L("Adresse"), text: $sttURL, prompt: Text(verbatim: "http://whisper.local:8080"))
                        .focused($focus, equals: .sttURL)
                        .onSubmit { commit(.sttURL) }
                    TextField(L("Modell"), text: $sttModel)
                        .focused($focus, equals: .sttModel)
                        .onSubmit { commit(.sttModel) }
                    Toggle(L("Zwischentext beim Sprechen"), isOn: interim)
                }
                testRow(state: model.sttTest, label: L("Testen (3 s aufnehmen)")) { Task { await model.testSTT() } }
            } header: {
                Text(L("Spracherkennung"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let notice = model.sttNotice {
                        Notice(text: notice)
                        Text(model.keyNotice(.stt)).foregroundStyle(.secondary)
                        Text(L("Zwischentext schickt die Aufnahme beim Sprechen etwa jede Sekunde an den Server. Standard: an im eigenen Netz, sonst aus."))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L("Die Aufnahme verlässt den Mac nicht. Zwischentext erscheint schon beim Sprechen.")).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Picker(L("Vorlesen"), selection: ttsEngine) {
                    Text(L("Aus")).tag(VoiceSettings.TTSEngine.off)
                    Text(L("Apple (auf diesem Mac)")).tag(VoiceSettings.TTSEngine.apple)
                    Text(L("OpenAI-kompatibler Server")).tag(VoiceSettings.TTSEngine.openAICompatible)
                }
                .pickerStyle(.menu)
                switch model.voice.tts.engine {
                case .off:
                    EmptyView()
                case .apple:
                    Picker(L("Stimme"), selection: appleVoice) {
                        Text(L("Standard")).tag("")
                        ForEach(model.appleVoiceChoices) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                case .openAICompatible:
                    TextField(L("Adresse"), text: $ttsURL, prompt: Text(verbatim: "http://kokoro.local:8880"))
                        .focused($focus, equals: .ttsURL)
                        .onSubmit { commit(.ttsURL) }
                    TextField(L("Modell"), text: $ttsModel)
                        .focused($focus, equals: .ttsModel)
                        .onSubmit { commit(.ttsModel) }
                    TextField(L("Stimme"), text: $ttsVoice)
                        .focused($focus, equals: .ttsVoice)
                        .onSubmit { commit(.ttsVoice) }
                }
                if model.voice.tts.engine != .off {
                    LabeledContent(L("Sprechtempo")) {
                        HStack {
                            Slider(value: $rate, in: VoiceSettings.TTS.rateRange, step: 0.05, onEditingChanged: { editing in
                                draggingRate = editing
                                if !editing { Task { await model.setRate(rate) } }
                            })
                            .accessibilityLabel(L("Sprechtempo"))
                            .accessibilityValue(VoiceViewModel.rateText(rate))
                            .onChange(of: rate) { if !draggingRate { Task { await model.setRate(rate) } } } // Tastatur
                            Text(VoiceViewModel.rateText(rate)).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                        }
                    }
                    testRow(state: model.ttsTest, label: L("Beispielsatz sprechen")) { Task { await model.testTTS() } }
                }
            } header: {
                Text(L("Antworten vorlesen"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let notice = model.ttsNotice {
                        Notice(text: notice)
                        Text(model.keyNotice(.tts)).foregroundStyle(.secondary)
                    }
                    Text(L("Vorgelesen wird nur die fertige Antwort; die Sprechtaste unterbricht.")).foregroundStyle(.secondary)
                    if let error = model.urlError { FormError(error) }
                    if let error = model.saveError { FormError(error) }
                }
            }
            wordsSection
        }
        .formStyle(.grouped)
        .onAppear {
            syncFields()
            Task { await model.reload() }
        }
        .onChange(of: model.voice) { syncFields() }
        // Fokus weg: das verlassene Feld sichern (wie „Eigene Anweisungen“).
        .onChange(of: focus) { old, _ in if let old { commit(old) } }
        .onDisappear {
            if let focus { commit(focus) }
            model.stopSpeaking()
        }
    }

    /// Eigene Wörter (`words.md`): Feld, kurze Anleitung mit Beispiel je Art, „Sichern“, wartende Änderung und ignorierte Zeilen.
    private var wordsSection: some View {
        Section {
            TextEditor(text: wordsDraft)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 72)
                .accessibilityLabel(L("Eigene Wörter"))
        } header: {
            Text(L("Eigene Wörter"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("Ein Eintrag je Zeile: ein Begriff wie „%@“ hilft der Erkennung, „%@“ ersetzt danach im Text. Zeilen, die mit # beginnen, zählen nicht.",
                           "SHOP-59", "Ticketshop 59 → SHOP-59"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Sichern")) { Task { await model.saveWords() } }.disabled(model.wordsDraft == model.words.text)
                }
                if model.words.waiting { WaitingBadge(ApprovalTexts.statusWaiting, review: model.onReview) }
                if let problem = model.words.problem { FormError(problem) }
                ForEach(Array(model.wordList.problems.enumerated()), id: \.offset) { _, p in
                    Label(p.message, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.wordsError { FormError(error) }
            }
        }
    }

    private func commit(_ field: Field) {
        let v = model.voice
        switch field {
        case .sttURL where sttURL != v.stt.url: Task { await model.setURL(sttURL, for: .stt) }
        case .sttModel where sttModel != v.stt.model: Task { await model.setSTTModel(sttModel) }
        case .ttsURL where ttsURL != v.tts.url: Task { await model.setURL(ttsURL, for: .tts) }
        case .ttsModel where ttsModel != v.tts.model: Task { await model.setTTSModel(ttsModel) }
        case .ttsVoice where ttsVoice != v.tts.voice: Task { await model.setTTSVoice(ttsVoice) }
        default: break
        }
    }

    /// Felder aus dem gespeicherten Stand; das Feld mit Fokus nicht, sonst überschriebe das Speichern eines anderen Felds
    /// (oder eine Änderung von außen) gerade Getipptes.
    private func syncFields() {
        let v = model.voice
        if focus != .sttURL { sttURL = v.stt.url }
        if focus != .sttModel { sttModel = v.stt.model }
        if focus != .ttsURL { ttsURL = v.tts.url }
        if focus != .ttsModel { ttsModel = v.tts.model }
        if focus != .ttsVoice { ttsVoice = v.tts.voice }
        if !draggingRate { rate = v.tts.rate }
    }

    private func testRow(state: VoiceViewModel.TestState, label: String, action: @escaping () -> Void) -> some View {
        LabeledContent {
            Button(label, action: action).disabled(state.isRunning)
        } label: {
            switch state {
            case .idle: Text(L("Test")).foregroundStyle(.secondary)
            case .running(let s): HStack(spacing: 6) { ProgressView().controlSize(.small); Text(s) }
            case .done(let s): Text(s).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            case .failed(let s): FormError(s)
            }
        }
    }
}

/// Deutlicher Hinweis, dass Daten den Mac verlassen (Symbol und Text, nicht nur Farbe).
private struct Notice: View {
    let text: String
    var body: some View {
        Label {
            Text(text).foregroundStyle(.primary).fontWeight(.semibold)
        } icon: {
            Image(systemName: "network").foregroundStyle(.orange)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
