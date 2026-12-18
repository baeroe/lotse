import Foundation
import os

/// Bestätigter Stand der maßgeblichen Felder aus settings.json (Modus und Prüfer-Modell, Skills, abgeschaltete Tools,
/// Spracherkennung und Vorlesen, Modell samt Anbieter) im bestätigten Stand (`ApprovedState`, Art `settings`). Schließt die Lücke „bei beendetem
/// Lotse geändert“: beim Start gilt der bestätigte Stand, nicht die Datei; was die Datei lockert, wartet in „Änderungen
/// bestätigen“, was sie verschärft, gilt sofort (beides über `ApprovalRules.applyExternal`).
///
/// Bestätigt ist immer, was in `ApprovalRules.effective` gilt: `record` schreibt es nach jeder Änderung der Regeln.
public final class ApprovedSettings: Sendable {
    public static let key = "settings"
    static let fileName = "settings.json"

    /// Die maßgeblichen Felder, wie sie in der Kopie stehen.
    struct Fields: Codable, Equatable {
        var approvals: ApprovalSettings
        var skills: [String]
        var disabledTools: [String]
        /// Fehlt in Kopien von vor Paket B (damals gab es keine Shell): aus.
        var shell: Bool?
        var voice: VoiceSettings
        /// Fehlt in Kopien von vor dem Cloud-Nachtrag (damals immer Ollama).
        var model: ModelSelection?
        /// Fehlt in Kopien von vor dem Meldungen-Nachtrag (damals kein Feed).
        var ntfy: NoticeSettings.Ntfy?

        init(_ s: Settings) {
            approvals = s.approvals; skills = s.skills; disabledTools = s.disabledTools; shell = s.shell; voice = s.voice; model = s.model
            ntfy = s.notices.ntfy
        }

        /// Ohne bestätigtes Modell gilt ein Ollama-Modell aus der Datei, ein Cloud-Modell dort nicht (es wartet dann).
        func applied(to settings: Settings) -> Settings {
            var s = settings
            s.approvals = approvals; s.skills = skills; s.disabledTools = disabledTools; s.shell = shell ?? false; s.voice = voice
            s.model = model ?? (settings.model.provider.isCloud ? Settings().model : settings.model)
            s.notices.ntfy = ntfy ?? NoticeSettings.Ntfy() // ohne bestätigten Feed wartet einer aus der Datei
            return s
        }
    }

    public let approved: ApprovedState
    /// Lesen der Regeln und Schreiben in einem Schritt: das letzte `record` schreibt immer den neuesten Stand.
    private let lock = NSLock()
    private static let log = Logger(subsystem: "dev.hauss.lotse", category: "approved")

    public init(_ approved: ApprovedState) { self.approved = approved }

    static func snapshot(_ settings: Settings) -> Snapshot {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return .single(fileName, (try? enc.encode(Fields(settings))) ?? Data())
    }

    /// Bestätigte Felder; nil, wenn nichts bestätigt ist oder die Kopie fehlt bzw. nicht passt.
    func fields() -> Fields? {
        guard let data = approved.approvedSnapshot(.settings, Self.key)?.file(Self.fileName)?.data else { return nil }
        return try? JSONDecoder().decode(Fields.self, from: data)
    }

    /// Ausgangsstand beim Start, bevor die Datei wie eine Änderung von außen bewertet wird: die Datei mit den bestätigten
    /// Feldern. Erster Start (`firstStart`): die Datei gilt als bestätigt. Sonst ohne bestätigte Felder (approved.json kaputt,
    /// ältere Version ohne Art `settings`): die strengen Werte (Modus „Alles fragen“, keine Skills,
    /// Apple-Spracherkennung, Vorlesen aus). Dateizugriffe: nicht auf dem Main Actor.
    public func startBase(file: Settings, loaded: ApprovedState.LoadResult) -> Settings {
        if case .firstStart = loaded {
            lock.lock(); defer { lock.unlock() }
            store(file)
            return file
        }
        if let f = fields() { return f.applied(to: file) }
        Self.log.error("Keine bestätigten Einstellungen: es gelten die strengen Standardwerte, bis du Lockerungen bestätigst")
        var strict = Settings()
        strict.approvals.level = .askAll  // seit drei Modi ist der Standard („Auto“) nicht mehr der strengste
        return Fields(strict).applied(to: file)
    }

    /// Den wirksamen Stand der Regeln als bestätigt festhalten (nach Reiter, Übernehmen, Verschärfen von außen und Start).
    /// Dateizugriffe: nicht auf dem Main Actor.
    public func record(_ rules: ApprovalRules) {
        lock.lock(); defer { lock.unlock() }
        store(rules.effective)
    }

    private func store(_ settings: Settings) {
        let s = Self.snapshot(settings)
        guard approved.approvedHash(.settings, Self.key) != s.hash else { return }
        do { try approved.approveWritten(.settings, Self.key, s) } catch {
            Self.log.error("Bestätigte Einstellungen nicht gespeichert: \(error.localizedDescription, privacy: .public)")
        }
    }
}
