import AVFoundation
import ApplicationServices
import CoreGraphics
import Foundation
import LotseCore
import Speech

public enum Permission: String, CaseIterable, Sendable {
    case accessibility, screenRecording, microphone, speechRecognition
}

public enum PermissionStatus: Sendable {
    case granted, denied, notDetermined
}

public enum Permissions {
    public static func status(_ p: Permission) -> PermissionStatus {
        switch p {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        }
    }

    public static func request(_ p: Permission) async {
        switch p {
        case .accessibility:
            let key = "AXTrustedCheckOptionPrompt" // kAXTrustedCheckOptionPrompt, global var ist nicht concurrency-safe
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speechRecognition:
            _ = await requestSpeechAuthorization()
        }
    }

    // nonisolated: Der Handler läuft auf einer Hintergrund-Queue und darf keine MainActor-Isolation annehmen.
    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
    }

    public static func settingsURL(_ p: Permission) -> URL {
        let pane = switch p {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .microphone: "Privacy_Microphone"
        case .speechRecognition: "Privacy_SpeechRecognition"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    public static func title(_ p: Permission) -> String {
        switch p {
        case .accessibility: L("Bedienungshilfen")
        case .screenRecording: L("Bildschirmaufnahme")
        case .microphone: L("Mikrofon")
        case .speechRecognition: L("Spracherkennung")
        }
    }
}
