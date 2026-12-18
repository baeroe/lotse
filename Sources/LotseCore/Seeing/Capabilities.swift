import CoreGraphics
import Foundation

public struct Screenshot: Sendable {
    public var jpeg: Data
    public var captureRect: CGRect
    /// Aufgenommenes Fenster; nil = ganzer Bildschirm.
    public var window: FrontWindow?
    /// Das Fenster gehört einer App, die nicht vorn ist (screenshot mit `app`).
    public var background: Bool
    /// Dasselbe Bild verlustfrei als PNG, erst auf Abruf erzeugt (nur `save_screenshot` braucht es); nil = nicht möglich.
    public var png: @Sendable () -> Data?
    /// Verkleinertes JPEG für die Vorschau in der Insel (höchstens `Screenshot.previewPixels`); nil = keine Vorschau.
    public var preview: Data?
    /// Längste Kante der Vorschau in Pixeln (200 pt bei 2x).
    public static let previewPixels = 400
    public init(jpeg: Data, captureRect: CGRect, window: FrontWindow? = nil, background: Bool = false,
                png: @escaping @Sendable () -> Data? = { nil }, preview: Data? = nil) {
        self.jpeg = jpeg; self.captureRect = captureRect; self.window = window; self.background = background; self.png = png
        self.preview = preview
    }
}

/// Ein Fenster: App (pid, Name), Rahmen in Bildschirmpunkten (oben links), Titel (ohne Titel der App-Name).
public struct FrontWindow: Equatable, Sendable {
    public var pid: Int32
    public var frame: CGRect
    public var title: String
    public var app: String
    public init(pid: Int32, frame: CGRect, title: String, app: String = "") { self.pid = pid; self.frame = frame; self.title = title; self.app = app }
}

/// Vordere App, Titel ihres Fensters, markierter Text (nie aus einem Passwortfeld) und bei Browsern die Adresse der Seite
/// (nur http/https).
public struct FrontContext: Equatable, Sendable {
    public var app: String
    public var window: String
    public var selectedText: String?
    public var url: String?
    public init(app: String, window: String, selectedText: String? = nil, url: String? = nil) {
        self.app = app; self.window = window; self.selectedText = selectedText; self.url = url
    }
}

public enum CapabilityError: Error, Equatable {
    case permissionMissing(String), failed(String)
    /// Die App läuft, hat aber kein Fenster.
    case noWindow(app: String)
    /// `app` nennt keine laufende App.
    case appNotRunning(String)

    /// Text, den das Modell als Tool-Fehler bekommt.
    public var modelText: String {
        switch self {
        case .permissionMissing(let p): "The permission \"\(p)\" is missing. The user has to grant it in the Lotse settings."
        case .failed(let m): m
        case .noWindow(let app): "\"\(ForeignText.line(app))\" has no open window."
        case .appNotRunning(let app): "No running app \"\(ForeignText.line(app))\". You can start it with open."
        }
    }
}

/// Nur lesend: Bildschirm und vordere App.
public protocol ScreenReading: Sendable {
    /// Vorderes Fenster (auf seinen Bildschirm begrenzt); ohne Fenster der Bildschirm.
    func screenshot() async throws -> Screenshot
    /// Bild des vordersten Fensters der App mit diesem Namen, auch im Hintergrund.
    func screenshot(app: String) async throws -> Screenshot
    func frontContext() async -> FrontContext
    /// Alle Bildschirme samt vorderem Fenster und Mauszeiger; leer = unbekannt (dann gibt es nur `screenshot()`).
    func displays() async -> DisplayList
    /// Ein ganzer Bildschirm (`DisplayInfo.id`), ohne Lotse.
    func screenshot(display id: UInt32) async throws -> Screenshot
}

public extension ScreenReading {
    func displays() async -> DisplayList { DisplayList([]) }
    func screenshot(display id: UInt32) async throws -> Screenshot { throw CapabilityError.failed("The display cannot be captured.") }
}

/// Öffnet Apps und Adressen (`open`).
public protocol Opening: Sendable {
    /// Holt eine laufende App nach vorn oder startet sie.
    func open(app: String) async throws
    /// Im Standardbrowser.
    func open(url: URL) async throws
    /// Gesprochenen Namen auf eine installierte oder laufende App abbilden (`AppNameMatch`).
    func resolve(app: String) async -> AppResolution
}
