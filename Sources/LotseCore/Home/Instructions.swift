import Foundation
import os

/// Eigene Anweisungen für den Reiter „Allgemein“: lesen (wirksamer Stand) und speichern (gilt sofort).
public protocol InstructionsStoring: Sendable {
    /// Was gerade in den Prompt geht.
    func current() -> String
    func save(_ text: String) throws
}

/// `instructions.md` unter `LotseHome`. Aus dem Reiter Gespeichertes ist vom Nutzer und gilt gleich als bestätigt; eine
/// wartende Änderung von außen wird dabei überschrieben (der Nutzer hat den bestätigten Text gesehen und neu geschrieben).
public struct HomeInstructions: InstructionsStoring {
    private let approved: ApprovedState
    public init(approved: ApprovedState) { self.approved = approved }

    public func current() -> String { approved.instructions }

    public func save(_ text: String) throws {
        let value = String(text.prefix(InstructionsSource.maxCharacters))
        let data = Data(value.utf8)
        try Snapshot.replaceFile(approved.home.instructionsFile, with: data)
        try approved.approveWritten(.instructions, InstructionsSource.key, .single(InstructionsSource.fileName, data))
    }
}

/// Nur im Speicher (Tests, Bilder).
public final class InMemoryInstructions: InstructionsStoring, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: "")
    public init(_ text: String = "") { lock.withLock { $0 = text } }
    public func current() -> String { lock.withLock { $0 } }
    public func save(_ text: String) throws {
        let value = String(text.prefix(InstructionsSource.maxCharacters))
        lock.withLock { $0 = value }
    }
}
