import Foundation
import Testing
@testable import LotseMac

@Suite struct PermissionsTests {
    @Test func settingsURLs() {
        let base = "x-apple.systempreferences:com.apple.preference.security?"
        #expect(Permissions.settingsURL(.accessibility).absoluteString == base + "Privacy_Accessibility")
        #expect(Permissions.settingsURL(.screenRecording).absoluteString == base + "Privacy_ScreenCapture")
        #expect(Permissions.settingsURL(.microphone).absoluteString == base + "Privacy_Microphone")
        #expect(Permissions.settingsURL(.speechRecognition).absoluteString == base + "Privacy_SpeechRecognition")
    }

    @Test func titlesAreGerman() {
        #expect(Permission.allCases.map(Permissions.title) == ["Bedienungshilfen", "Bildschirmaufnahme", "Mikrofon", "Spracherkennung"])
    }
}
