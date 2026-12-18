import Foundation
import Testing
@testable import LotseCore

@Suite struct AppNameMatchTests {
    private let apps: [AppCandidate] = [
        AppCandidate(name: "Safari"), AppCandidate(name: "Google Chrome"), AppCandidate(name: "Google Drive"),
        AppCandidate(name: "Visual Studio Code"), AppCandidate(name: "Xcode"), AppCandidate(name: "Mail"),
        AppCandidate(name: "Notes", aliases: ["Notizen"]), AppCandidate(name: "System Settings", aliases: ["Systemeinstellungen"]),
        AppCandidate(name: "Microsoft Word"), AppCandidate(name: "Microsoft Teams"), AppCandidate(name: "Spotify"),
    ]

    private func resolve(_ spoken: String) -> AppResolution { AppNameMatch.resolve(spoken, among: apps) }

    @Test func exactAndCaseInsensitive() {
        #expect(resolve("Safari") == .found("Safari"))
        #expect(resolve("safari") == .found("Safari"))
        #expect(resolve("SAFARI.") == .found("Safari"))
        #expect(resolve("visual studio code") == .found("Visual Studio Code"))
    }

    @Test func localizedNameOpensTheBundle() {
        #expect(resolve("Notizen") == .found("Notes"))
        #expect(resolve("systemeinstellungen") == .found("System Settings"))
    }

    @Test func shortForms() {
        #expect(resolve("chrome") == .found("Google Chrome"))
        #expect(resolve("Word") == .found("Microsoft Word"))
        #expect(resolve("vs code") == .found("Visual Studio Code"))
        #expect(resolve("VSCode") == .found("Visual Studio Code"))
        #expect(resolve("studio code") == .found("Visual Studio Code"))
    }

    @Test func editDistance() {
        #expect(resolve("Safary") == .found("Safari"))
        #expect(resolve("Spotifi") == .found("Spotify"))
        #expect(resolve("chrom") == .found("Google Chrome"))  // Kurzform mit einem Fehler
        // Kurze Namen nur exakt: „Mai“ ist nicht „Mail“.
        #expect(resolve("Mai") != .found("Mail"))
    }

    @Test func ambiguousOnTheSameStage() {
        #expect(resolve("Google") == .notFound(suggestions: ["Google Chrome", "Google Drive"]))
        let two = [AppCandidate(name: "Foo Bar"), AppCandidate(name: "Baz Bar")]
        #expect(AppNameMatch.resolve("bar", among: two) == .ambiguous(["Baz Bar", "Foo Bar"]))
    }

    @Test func notFoundSuggestsSimilarNames() {
        #expect(resolve("Tracker") == .notFound(suggestions: []))
        #expect(resolve("Teamz und so") == .notFound(suggestions: []))
        guard case .notFound(let s) = resolve("Spotifyyyy") else { Issue.record("erwartet notFound"); return }
        #expect(s == ["Spotify"])
    }

    @Test func emptyOrOnlyPunctuation() {
        #expect(resolve("") == .notFound(suggestions: []))
        #expect(resolve(" … ") == .notFound(suggestions: []))
    }

    @Test func distance() {
        #expect(AppNameMatch.distance("kitten", "sitting") == 3)
        #expect(AppNameMatch.distance("", "abc") == 3)
        #expect(AppNameMatch.distance("abc", "abc") == 0)
    }
}
