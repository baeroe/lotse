import Foundation

/// Kontextzeile eines Zugs, wie sie ans Modell geht, und ob sie Fremdinhalt trägt (Freiheit-Design A1: Markierung oder
/// Webadresse; App- und Fenstername nicht).
public struct TurnContext: Equatable, Sendable {
    public var line: String
    public var foreign: Bool

    public init(line: String, foreign: Bool) {
        self.line = line
        self.foreign = foreign
    }

    /// Keine Kontextzeile (Prüfstand ohne Kontext, Tests).
    public static let none = TurnContext(line: "", foreign: false)
}

public enum ContextLine {
    /// Längste Adresse in der Zeile; was darüber hinausgeht, wird gekürzt.
    public static let urlLimit = 300

    /// Bezeichnungen der Zeilen in der Fassung des Systemprompts (der Prompt erklärt sie mit genau diesen Wörtern).
    struct Labels { var now, context, app, window, url, selection: String; var open, close: Character }

    static func labels(_ variant: SystemPrompt.Variant) -> Labels {
        switch variant {
        case .de: Labels(now: "Jetzt", context: "Kontext", app: "App", window: "Fenster", url: "URL", selection: "Auswahl", open: "„", close: "“")
        case .en: Labels(now: "Now", context: "Context", app: "app", window: "window", url: "URL", selection: "selection", open: "\"", close: "\"")
        }
    }

    /// Fenstertitel, Adresse und Markierung kommen von außen; Fremdtext wird maskiert
    /// (`ForeignText`, auch gerade Anführungszeichen). Bezeichnungen in der Fassung des Prompts (`variant`).
    public static func make(_ c: FrontContext, variant: SystemPrompt.Variant = .de) -> String {
        let l = labels(variant)
        func q(_ s: String) -> String { "\(l.open)\(s)\(l.close)" }
        var parts = ["\(l.app) " + q(ForeignText.line(c.app))]
        if !c.window.isEmpty { parts.append("\(l.window) " + q(ForeignText.line(c.window))) }
        if let u = c.url, WebAddress.url(u) != nil { parts.append("\(l.url) " + q(ForeignText.line(u, limit: urlLimit))) }
        if let s = c.selectedText, !s.isEmpty { parts.append("\(l.selection): " + q(ForeignText.line(s, limit: 2000))) }
        return "[\(l.context): " + parts.joined(separator: ", ") + "]"
    }

    /// Zeile samt Marke: fremd sind nur die Markierung und eine gültige Webadresse (beide stammen aus fremden Seiten oder
    /// Dokumenten). Der Fenstertitel bleibt unmarkiert: gekürzt, einzeilig, maskiert, und der Prüfer sieht ihn nie (A1, A3).
    public static func turn(_ c: FrontContext, variant: SystemPrompt.Variant = .de) -> TurnContext {
        let url = c.url.flatMap { WebAddress.url($0) } != nil
        let selection = !(c.selectedText ?? "").isEmpty
        return TurnContext(line: make(c, variant: variant), foreign: url || selection)
    }

    /// Zeitzeile für jeden Zug: „[Jetzt: Mittwoch, 16.12.2026, 21:30]“, Wochentag, Datum und Uhrzeit im Format der Sprache.
    /// Kein Fremdinhalt (kommt von Lotse); ohne sie rechnete das Modell „übermorgen“ nur über ein MCP-Werkzeug, und das unsicher.
    /// Bezeichnung „Jetzt“/„Now“ in der Fassung des Prompts (Standard: die zur Sprache).
    public static func now(_ date: Date, language: String, timeZone: TimeZone, variant: SystemPrompt.Variant? = nil) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: language)
        f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate("EEEEddMMyyyyHHmm")
        return "[\(labels(variant ?? .forLanguage(language)).now): \(f.string(from: date))]"
    }

    /// Wachenzeile für jeden Zug mit aktiven Wachen: „[Wachen: „Wasser“ (w1) Erinnerung alle 20 min bis 23:00; …]“, leer ohne.
    /// Ohne sie wusste das Modell bei „Hör mit dem Wasser auf“ nichts von der Wache und schaltete etwas aus. Kein Fremdinhalt
    /// (Zustand von Lotse), die Titel stammen aber vom Modell und werden wie Fremdtext maskiert. Nicht im Systemprompt, damit
    /// dessen Cache bleibt; Fassung wie die Zeitzeile.
    public static func watches(_ watches: [Watch], now: Date, calendar: Calendar, variant: SystemPrompt.Variant) -> String {
        guard !watches.isEmpty else { return "" }
        let de = variant == .de
        let parts = watches.map { w in
            let title = de ? "„\(ForeignText.line(w.title, limit: WatchRequest.titleLimit))“" : "\"\(ForeignText.line(w.title, limit: WatchRequest.titleLimit))\""
            let every = w.interval % 60 == 0 ? "\(w.interval / 60) h" : "\(w.interval) min"
            let clock = WatchTime.clock(w.end, calendar: calendar)
            let end = calendar.isDate(w.end, inSameDayAs: now) ? clock : (de ? "morgen \(clock)" : "tomorrow \(clock)")
            let what = switch (w.kind, de) {
            case (.reminder, true): "Erinnerung alle \(every) bis \(end)"
            case (.reminder, false): "reminder every \(every) until \(end)"
            case (.until, true): "bis zum Treffer (prüft alle \(every), längstens bis \(end))"
            case (.until, false): "until the first hit (checks every \(every), at most until \(end))"
            case (.every, true): "jeder Treffer (prüft alle \(every) bis \(end))"
            case (.every, false): "every hit (checks every \(every) until \(end))"
            }
            return "\(title) (\(w.id)) \(what)"
        }
        return "[\(de ? "Wachen" : "Watches"): " + parts.joined(separator: "; ") + "]"
    }

    /// Dateien, die Lotse in einem früheren Zug angelegt hat (Screenshots im Scratchpad, B1), unter dessen Antwort im
    /// Kontextfenster: „[Dateien: /…/screenshot-….png]“ bzw. „[Files: …]“, leer ohne. Stammt von Lotse, kein Fremdinhalt.
    public static func files(_ paths: [String], variant: SystemPrompt.Variant) -> String {
        guard !paths.isEmpty else { return "" }
        return "[\(variant == .de ? "Dateien" : "Files"): " + paths.map { ForeignText.line($0, limit: 400) }.joined(separator: ", ") + "]"
    }
}
