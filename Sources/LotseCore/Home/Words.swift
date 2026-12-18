import Foundation
import os

/// Was der Reiter „Stimme“ zu den eigenen Wörtern zeigt.
public struct WordsState: Equatable, Sendable {
    /// Wirksamer Text (bestätigte Fassung; ohne: leer).
    public var text: String
    /// Eine Änderung von außen wartet im Reiter „Änderungen“.
    public var waiting: Bool
    /// words.md lässt sich nicht bestätigen (zu groß, nicht lesbar); bis dahin gilt die bestätigte Fassung.
    public var problem: String?

    public init(text: String = "", waiting: Bool = false, problem: String? = nil) {
        self.text = text; self.waiting = waiting; self.problem = problem
    }
}

public enum WordsError: LocalizedError, Equatable {
    case tooLarge
    public var errorDescription: String? { L("Zu groß: höchstens %lld KB.", WordList.maxBytes / 1024) }
}

/// Eigene Wörter für den Reiter „Stimme“: lesen (wirksamer Stand) und speichern (gilt sofort).
public protocol WordsStoring: Sendable {
    func load() -> WordsState
    func save(_ text: String) throws
}

/// `words.md` unter `LotseHome`, wie `HomeInstructions`: aus dem Reiter Gespeichertes ist vom Nutzer und gilt gleich als
/// bestätigt, auch über eine wartende Änderung von außen hinweg (der Nutzer hat den bestätigten Text gesehen und neu
/// geschrieben). Liest und hasht die Datei: nicht auf dem Main Actor.
public struct HomeWords: WordsStoring {
    private let approved: ApprovedState
    public init(approved: ApprovedState) { self.approved = approved }

    public func load() -> WordsState {
        let text = WordsSource.text(approved.effective(.words, WordsSource.key))
        return switch approved.status(.words, WordsSource.key) {
        case .new, .changed: WordsState(text: text, waiting: true)
        case .invalid(let reason): WordsState(text: text, problem: ApprovalTexts.statusInvalid(reason))
        case .approved, .deleted: WordsState(text: text)
        }
    }

    public func save(_ text: String) throws {
        let data = Data(text.utf8)
        guard data.count <= WordList.maxBytes else { throw WordsError.tooLarge }
        try Snapshot.replaceFile(approved.home.wordsFile, with: data)
        try approved.approveWritten(.words, WordsSource.key, .single(WordsSource.fileName, data))
    }
}

/// Nur im Speicher (Tests, Bilder).
public final class InMemoryWords: WordsStoring, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<WordsState>
    public init(_ state: WordsState = WordsState()) { lock = OSAllocatedUnfairLock(initialState: state) }
    public func load() -> WordsState { lock.withLock { $0 } }
    public func save(_ text: String) throws {
        guard text.utf8.count <= WordList.maxBytes else { throw WordsError.tooLarge }
        lock.withLock { $0 = WordsState(text: text) }
    }
}
