import LotseCore
import SwiftUI

/// „Wartet auf Bestätigung“ in einem Reiter (MCP-Server, Skills, Tools, Pakete, Stimme), mit Knopf, der zum Reiter „Änderungen“
/// wechselt. Ohne `review` nur der Hinweis.
public struct WaitingBadge: View {
    let text: String
    let review: (() -> Void)?
    /// Nur Symbol und Knopf (enge Zeilen), der Text steht im Tooltip.
    let compact: Bool

    public init(_ text: String, compact: Bool = false, review: (() -> Void)?) {
        self.text = text; self.compact = compact; self.review = review
    }

    public var body: some View {
        HStack(spacing: 4) {
            if compact {
                Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange).help(text).accessibilityLabel(text)
            } else {
                Text("\(Image(systemName: "clock.badge.exclamationmark")) \(text)").foregroundStyle(.orange)
            }
            if let review {
                Button(ApprovalTexts.review, action: review).buttonStyle(.link).help(SettingsTab.changes.title)
            }
        }
    }
}
