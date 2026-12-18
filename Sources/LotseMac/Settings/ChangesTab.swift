import AppKit
import LotseCore
import SwiftUI

/// Ein Eintrag im Reiter „Änderungen“. `accept`/`discard` gehören genau zu dem gezeigten Stand (sie tragen ihn in
/// sich); ist er inzwischen ein anderer, liefern sie einen Hinweis statt etwas Ungesehenes zu übernehmen.
public struct ReviewItem: Identifiable {
    /// Bleibt für denselben Eintrag gleich (Auswahl); `version` ändert sich mit dem Inhalt.
    public let id: String
    public let version: String
    public let title: String
    public let subtitle: String
    /// Was bis zur Antwort gilt.
    public let meanwhile: String
    /// Vollständig, scrollbar.
    public let detail: String
    public let runsCode: Bool
    /// Aus einem Paket: Herkunft (`github:user/repo@abc1234`, „lokal: …“).
    public let origin: PackOrigin?
    public let discardTitle: String
    /// Verwerfen löscht etwas (neuer Eintrag): vorher fragen.
    public let discardDeletes: Bool
    /// false: kein „Verwerfen“ (bestätigte Kopie fehlt, es gäbe nichts, worauf zurückgesetzt würde).
    public let canDiscard: Bool
    /// Fehlertext oder nil.
    public let accept: @MainActor () async -> String?
    public let discard: @MainActor () async -> String?

    public init(id: String, version: String, title: String, subtitle: String, meanwhile: String, detail: String, runsCode: Bool,
                origin: PackOrigin? = nil, discardTitle: String = ApprovalTexts.discard, discardDeletes: Bool = false, canDiscard: Bool = true,
                accept: @escaping @MainActor () async -> String?, discard: @escaping @MainActor () async -> String?) {
        self.id = id; self.version = version; self.title = title; self.subtitle = subtitle; self.meanwhile = meanwhile
        self.detail = detail; self.runsCode = runsCode; self.origin = origin; self.discardTitle = discardTitle; self.discardDeletes = discardDeletes
        self.canDiscard = canDiscard
        self.accept = accept; self.discard = discard
    }

    /// Eintrag für eine wartende Änderung im bestätigten Stand.
    /// `origin`: Herkunft aus einem Paket (`PackManager.origins`), steht unter dem Titel.
    public static func change(_ c: PendingChange, approved: ApprovedState, origin: PackOrigin? = nil,
                              after: @escaping @MainActor () async -> Void) -> ReviewItem {
        let name = ChangeText.visible(String(c.key.prefix(80)))
        let title = c.kind == .instructions || c.kind == .words ? ApprovalTexts.kindTitle(c.kind) : L("%@ „%@“", ApprovalTexts.kindTitle(c.kind), name)
        var subtitle = c.isNew ? ApprovalTexts.statusNew : c.turnsOn ? ApprovalTexts.statusTurnsOn
            : c.copyMissing ? ApprovalTexts.statusCopyMissing : ApprovalTexts.statusChanged
        if c.runsCode { subtitle += " · " + ApprovalTexts.runsCode }
        var meanwhile = c.turnsOn ? ApprovalTexts.meanwhileTurnsOn : c.copyMissing ? ApprovalTexts.meanwhileCopyMissing
            : ApprovalTexts.meanwhile(c.kind, isNew: c.isNew)
        if c.kind == .tool, c.copyMissing { meanwhile = ApprovalTexts.toolRunsCode + " " + meanwhile }
        // Hasht und schreibt Dateien: nicht auf dem Main Actor.
        let act: @Sendable (@escaping @Sendable () throws -> Bool) async -> String? = { work in
            await Task.detached {
                do { return try work() ? nil : ApprovalTexts.changedMeanwhile } catch { return ApprovalTexts.failed(Self.message(error)) }
            }.value
        }
        return ReviewItem(
            id: "\(c.kind.rawValue)/\(c.key)", version: c.new.hash + (c.approvedHash ?? ""), title: title, subtitle: subtitle,
            meanwhile: meanwhile, detail: c.diff, runsCode: c.runsCode, origin: origin, discardDeletes: c.isNew, canDiscard: !c.copyMissing,
            accept: {
                let message = await act { try approved.approve(c) }
                await after()
                return message
            },
            discard: {
                let message = await act { try approved.discard(c) }
                await after()
                return message
            })
    }

    nonisolated static func message(_ error: Error) -> String {
        (error as? SnapshotProblem)?.message ?? (error as? HomeEditor.Failure)?.localized ?? error.localizedDescription
    }
}

/// Wartende Änderungen im Reiter „Änderungen“ (Toolkit-Design, „Bestätigter Stand“): Stand, Auswahl, Meldung.
@Observable public final class ChangesModel {
    public internal(set) var items: [ReviewItem] = []
    public var selection: String?
    var message: String?
    var busy = false
    var confirmingDelete: ReviewItem?
    /// Versionen beim letzten Stand: nur Neues soll den Reiter nach vorn holen.
    private var seen: Set<String> = []

    public init() {}

    var selected: ReviewItem? { items.first { $0.id == selection } ?? items.first }
    var canAcceptAll: Bool { items.count > 1 && !items.contains(where: \.runsCode) }

    /// Neuer Stand. true, wenn etwas Neues dabei ist (neuer Eintrag oder neue Fassung eines wartenden); Wegfallendes zählt nicht.
    @discardableResult
    public func update(_ new: [ReviewItem]) -> Bool {
        items = new
        if let s = selection, !new.contains(where: { $0.id == s }) { selection = new.first?.id }
        if selection == nil { selection = new.first?.id }
        let versions = Set(new.map { "\($0.id)#\($0.version)" })
        let fresh = !versions.isSubset(of: seen)
        seen = versions
        return fresh
    }
}

/// Reiter „Änderungen“ (Toolkit-Design, „Bestätigter Stand“): alle wartenden Änderungen gesammelt, Liste links, Diff rechts,
/// Übernehmen/Verwerfen je Eintrag, „Alle übernehmen“ nur ohne ausführbaren Inhalt. Nicht modal (die App läuft mit dem
/// bestätigten Stand weiter); schließen heißt „später“, die Änderungen warten weiter.
public struct ChangesTab: View {
    @Bindable var list: ChangesModel

    public init(model: ChangesModel) { list = model }

    public var body: some View {
        if list.items.isEmpty {
            Text(ApprovalTexts.nothingWaiting).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            changes
        }
    }

    private var changes: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.shield").font(.system(size: 26)).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ApprovalTexts.header(list.items.count)).font(.headline)
                    Text(ApprovalTexts.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(14)
            Divider()
            HStack(spacing: 0) {
                List(list.items, selection: $list.selection) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 4) {
                            if item.runsCode { Image(systemName: "terminal").accessibilityHidden(true) }
                            Text(item.subtitle)
                        }
                        .font(.caption).foregroundStyle(item.runsCode ? .orange : .secondary)
                        if let origin = item.origin {
                            Text("\(Image(systemName: "shippingbox")) \(origin.short)").font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(origin.label)
                        }
                    }
                    .tag(item.id)
                }
                .frame(width: 230)
                .accessibilityLabel(L("Wartende Änderungen"))
                Divider()
                detail
            }
            Divider()
            HStack {
                if let message = list.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(2)
                } else if list.items.count > 1, !list.canAcceptAll {
                    Text(ApprovalTexts.acceptAllBlocked).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button(ApprovalTexts.acceptAll, action: acceptAll).disabled(!list.canAcceptAll || list.busy)
            }
            .padding(12)
        }
        .alert(ApprovalTexts.confirmDeleteTitle(list.confirmingDelete?.title ?? ""), isPresented: Binding(
            get: { list.confirmingDelete != nil }, set: { if !$0 { list.confirmingDelete = nil } })) {
            Button(ApprovalTexts.confirmDeleteButton, role: .destructive) {
                if let item = list.confirmingDelete { run(item.discard) }
                list.confirmingDelete = nil
            }
            Button(ApprovalTexts.cancel, role: .cancel) { list.confirmingDelete = nil }
        } message: {
            Text(ApprovalTexts.confirmDeleteText)
        }
    }

    @ViewBuilder private var detail: some View {
        if let item = list.selected {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(.headline)
                if let origin = item.origin {
                    Text("\(Image(systemName: "shippingbox")) \(origin.label)").font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Text(item.meanwhile).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // Vollständig, umbrochen und scrollbar: nichts Gekürztes oder seitlich Verstecktes wird bestätigt.
                ScrollView {
                    Text(item.detail)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                .accessibilityLabel(L("Änderungen"))
                HStack {
                    Spacer()
                    // Kein Standardknopf: Enter allein übernimmt nichts.
                    if item.canDiscard {
                        Button(item.discardTitle) {
                            if item.discardDeletes { list.confirmingDelete = item } else { run(item.discard) }
                        }
                        .disabled(list.busy)
                    }
                    Button(ApprovalTexts.accept) { run(item.accept) }.disabled(list.busy)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text(ApprovalTexts.nothingSelected).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func run(_ action: @escaping @MainActor () async -> String?) {
        list.busy = true
        list.message = nil
        Task {
            list.message = await action()
            list.busy = false
        }
    }

    private func acceptAll() {
        let actions = list.items.map(\.accept)
        list.busy = true
        list.message = nil
        Task {
            for action in actions {
                if let m = await action() { list.message = m }
            }
            list.busy = false
        }
    }
}
