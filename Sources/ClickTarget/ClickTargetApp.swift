import AppKit
import SwiftUI

/// Testfenster für den Selbsttest (screenshot, Kontext): meldet `ready` in die Datei hinter `--log`, sobald das Fenster steht.
enum Log {
    static let url: URL? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--log"), i + 1 < a.count else { return nil }
        return URL(fileURLWithPath: a[i + 1])
    }()

    static func write(_ line: String) {
        guard let url, let data = (line + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ClickTarget").font(.title)
            Text("Testfenster für den Selbsttest von Lotse.")
            Rectangle().fill(.red).frame(width: 100, height: 100).accessibilityHidden(true)
        }
        .padding()
        .frame(width: 480, height: 320, alignment: .topLeading)
        .task {
            try? await Task.sleep(for: .milliseconds(300)) // Fenster ist dann platziert
            Log.write("ready")
        }
    }
}

@main
struct ClickTargetApp: App {
    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in NSApp.activate() }
    }

    var body: some Scene {
        WindowGroup("ClickTarget") { ContentView() }
            .windowResizability(.contentSize)
    }
}
