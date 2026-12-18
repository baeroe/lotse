import CoreGraphics
import Foundation
import LotseCore

/// Ein einziger globaler Tasten-Abgriff für Sprechtaste, Esc und Sprechtaste+↩ (Design 5.8). Läuft auf dem Haupt-Runloop.
public final class EventTap {
    public var pttKey: PushToTalkKey {
        get { classifier.pttKey }
        set { classifier.pttKey = newValue }
    }

    public var listKey: PushToTalkKey? {
        get { classifier.listKey }
        set { classifier.listKey = newValue }
    }

    private var classifier: KeyClassifier
    /// Während die Sprechtaste in den Einstellungen aufgenommen wird: nichts melden, nichts verschlucken.
    public var paused = false {
        didSet { // was während der Pause losgelassen wurde, kam nie an
            let list = classifier.listKey
            classifier = KeyClassifier(pttKey: pttKey)
            classifier.listKey = list
            swallowedKeyCodes = []
        }
    }

    private let shouldSwallow: (KeySignal) -> Bool
    /// Zweiter Wert: das Ereignis wurde verschluckt (nur ein verschlucktes Sprechtaste+↩ ist eine Antwort).
    private let onSignal: (KeySignal, Bool) -> Void
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    /// Tasten, deren keyDown verschluckt wurde; ihr keyUp und ihr Repeat dürfen die App im Vordergrund auch nicht erreichen.
    private var swallowedKeyCodes: Set<Int> = []

    public init(
        pttKey: PushToTalkKey,
        shouldSwallow: @escaping (KeySignal) -> Bool,
        onSignal: @escaping (KeySignal, Bool) -> Void
    ) {
        classifier = KeyClassifier(pttKey: pttKey)
        self.shouldSwallow = shouldSwallow
        self.onSignal = onSignal
    }

    isolated deinit { stop() }

    /// `false`, wenn der Abgriff nicht angelegt werden kann (Recht „Bedienungshilfen“ fehlt).
    public func start() -> Bool {
        if port != nil { return true }
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        return true
    }

    /// Versucht sofort und dann alle `interval` erneut, bis `attempt` gelingt (true) oder der Task abgebrochen wird (false).
    public static func keepTrying(every interval: Duration, _ attempt: () -> Bool) async -> Bool {
        while !Task.isCancelled {
            if attempt() { return true }
            try? await Task.sleep(for: interval)
        }
        return false
    }

    public func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        self.port = nil
        self.source = nil
    }

    /// `true` heißt: Ereignis verschlucken.
    func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        if paused { return false }
        let kind: RawInputEvent.Kind
        switch type {
        case .flagsChanged: kind = .flagsChanged
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        default: return false
        }
        let raw = RawInputEvent(kind: kind, keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags.rawValue)
        let autorepeat = kind == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // Ein frisches keyDown heißt: ein altes keyUp dieser Taste ging verloren (Pause, Abgriff aus).
        if kind == .keyDown, !autorepeat { swallowedKeyCodes.remove(raw.keyCode) }
        // Repeats nie einordnen: sonst würde gehaltene Leertaste + später ⌃ zur Sprechtaste, ein Repeat von ↩ zum Ja.
        if autorepeat { return swallowedKeyCodes.contains(raw.keyCode) }
        // keyUp wird trotzdem eingeordnet: er beendet eine Kombination als Sprechtaste.
        let upSwallowed = kind == .keyUp && swallowedKeyCodes.remove(raw.keyCode) != nil
        guard let signal = classifier.classify(raw) else { return upSwallowed }
        // Die Haupttaste einer Kombination tippt sonst in die vordere App (⌃Leertaste, ⌥⌘P).
        // Das Kürzel für das Panel tippt sonst auch („⌃⌥A“).
        let comboDown = (signal == .pttDown || signal == .listKey) && kind == .keyDown
        let swallow = upSwallowed || comboDown || (signal == .escape || signal == .confirmYes) && shouldSwallow(signal)
        if swallow, kind == .keyDown { swallowedKeyCodes.insert(raw.keyCode) }
        let onSignal = onSignal
        DispatchQueue.main.async { onSignal(signal, swallow) }
        return swallow
    }
}

/// C-Callback des Abgriffs. Er läuft auf dem Haupt-Runloop, an dem die Quelle hängt.
private nonisolated func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    // Beides verlässt den Hauptthread nicht: assumeIsolated läuft synchron auf ihm.
    nonisolated(unsafe) let mainEvent = event
    nonisolated(unsafe) let info = userInfo
    let swallow = MainActor.assumeIsolated {
        Unmanaged<EventTap>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: mainEvent)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
