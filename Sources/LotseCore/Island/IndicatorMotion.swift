import Foundation

/// Bewegung des Insel-Indikators (Insel-Entwurf `docs/design/island/indicators.js`, `POSES` und `Indicator.frame`): reine
/// Rechnung ohne Zeichnen, damit sie sich ohne Oberfläche prüfen lässt. Gezeichnet wird in LotseMac (`IndicatorCanvas`).
public enum IndicatorPose: String, CaseIterable, Sendable {
    case listen, recognize, work, confirm, rest, error, watch

    /// Haltung je Zustand der Insel. Ruhe zeigt den Indikator gar nicht (Punkt), die Antwort ruht.
    public static func of(_ mode: IslandMode) -> IndicatorPose {
        switch mode {
        case .idle, .answer: .rest
        case .listening: .listen
        case .recognizing: .recognize
        case .working: .work
        case .confirm: .confirm
        case .error: .error
        case .watch, .notice: .watch
        }
    }

    /// Ziel der weichen Werte. amp: eigene Bewegung, gain: Reaktion auf die Stimme, speed: Phase in rad/s, ping: Takt beim
    /// Arbeiten alle 1,6 s, blink: Kennung der Rückfrage, scan: Lauflicht beim Erkennen, broken: Fehler, mark: Wache.
    public var target: IndicatorValues {
        switch self {
        case .listen: IndicatorValues(amp: 0.05, gain: 1, speed: 2.2)
        case .recognize: IndicatorValues(amp: 0.07, speed: 6.5, scan: 1)
        case .work: IndicatorValues(amp: 0.09, speed: 1.7, ping: 1)
        case .confirm: IndicatorValues(amp: 0.04, speed: 0.8, blink: 1)
        case .rest: IndicatorValues(amp: 0.035)
        case .error: IndicatorValues(broken: 1)
        case .watch: IndicatorValues(amp: 0.035, mark: 1)
        }
    }

    public var tone: IndicatorTone {
        switch self {
        case .confirm: .amber
        case .error: .red
        default: .accent
        }
    }

    /// Zeichnet je Bild neu (sonst steht das Bild nach dem Einschwingen). „Bewegung reduzieren": nur das Zuhören, dort zeigt
    /// allein die Helligkeit den Pegel.
    public func isMoving(reduceMotion: Bool) -> Bool {
        if reduceMotion { return self == .listen }
        switch self {
        case .listen, .recognize, .work, .confirm: return true
        case .rest, .error, .watch: return false
        }
    }

    /// Bilder je Sekunde, solange er sich bewegt: 60 beim Zuhören (die Stimme), 30 sonst (Rückfrage kann minutenlang offen sein).
    public var framesPerSecond: Double { self == .listen ? 60 : 30 }
}

/// Je Ton drei Farben (0…255): Gischt (vorn), Wasser, Tiefe.
public enum IndicatorTone: Sendable {
    case accent, amber, red

    public var rgb: [[Double]] {
        switch self {
        case .accent: [[166, 232, 208], [56, 189, 184], [72, 140, 240]]
        case .amber: [[255, 218, 150], [255, 181, 77], [255, 128, 56]]
        case .red: [[255, 150, 135], [240, 84, 74], [176, 42, 38]]
        }
    }
}

public struct IndicatorValues: Equatable, Sendable {
    public var amp = 0.0, gain = 0.0, speed = 0.0, ping = 0.0, blink = 0.0, scan = 0.0, broken = 0.0, mark = 0.0

    public init(amp: Double = 0, gain: Double = 0, speed: Double = 0, ping: Double = 0, blink: Double = 0, scan: Double = 0,
                broken: Double = 0, mark: Double = 0) {
        self.amp = amp; self.gain = gain; self.speed = speed; self.ping = ping
        self.blink = blink; self.scan = scan; self.broken = broken; self.mark = mark
    }

    /// Jeden Wert einen Schritt `k` zu `target` hin.
    mutating func approach(_ target: IndicatorValues, _ k: Double) {
        amp += (target.amp - amp) * k
        gain += (target.gain - gain) * k
        speed += (target.speed - speed) * k
        ping += (target.ping - ping) * k
        blink += (target.blink - blink) * k
        scan += (target.scan - scan) * k
        broken += (target.broken - broken) * k
        mark += (target.mark - mark) * k
    }
}

/// Pegel des Mikrofons, je Bild (1/60 s) geglättet: drei Folger (schnell hoch, langsam runter) und der Verlauf des schnellen
/// über die letzten 240 Bilder (die Stimme wandert damit um den Ring).
public struct IndicatorLevel: Sendable {
    public static let frame = 1.0 / 60
    static let capacity = 240
    /// Nach einem Hänger nur wenige Bilder nachholen.
    static let maxCatchUp = 4

    public private(set) var fast = 0.0, mid = 0.0, slow = 0.0
    private var history = [Double](repeating: 0, count: capacity)
    private var head = 0
    private var clock: Double?

    public init() {}

    /// RMS des Mikrofons → 0…1 (Sprache liegt meist unter 0,15 RMS).
    public static func normalized(_ rms: Float) -> Double { min(1, max(0, Double(rms) * 6)) }

    /// Geglätteter Pegel vor `framesAgo` Bildern; 0 = jetzt.
    public func at(_ framesAgo: Int) -> Double {
        history[((head - framesAgo) % Self.capacity + Self.capacity) % Self.capacity]
    }

    /// Schiebt bis `time` (Sekunden) weiter, ein Schritt je 1/60 s mit dem Rohwert `rms`.
    public mutating func advance(to time: Double, rms: Float) {
        var steps = 1
        if let clock {
            steps = Int((time - clock) / Self.frame + 1e-6)
            guard steps > 0 else { return }
            self.clock = steps > Self.maxCatchUp ? time : clock + Double(steps) * Self.frame
        } else {
            clock = time
        }
        let raw = Self.normalized(rms)
        for _ in 0..<min(steps, Self.maxCatchUp) { step(raw) }
    }

    mutating func step(_ raw: Double) {
        fast += (raw - fast) * (raw > fast ? 0.5 : 0.12)
        mid += (raw - mid) * (raw > mid ? 0.22 : 0.06)
        slow += (raw - slow) * (raw > slow ? 0.09 : 0.03)
        head = (head + 1) % Self.capacity
        history[head] = fast
    }
}

/// Zustand des Indikators über die Bilder hinweg: weiche Werte, Farben und Anteile je Haltung (daraus mischt sich das
/// Gesicht), Phase, Lidschlag. `step` je Bild, die Zeichnung liest nur.
public struct IndicatorMotion: Sendable {
    public private(set) var pose = IndicatorPose.rest
    /// Farbe statt der der Haltung (Bernstein, solange per Sprache auf eine Rückfrage geantwortet wird).
    public private(set) var toneOverride: IndicatorTone?
    public private(set) var values = IndicatorPose.rest.target
    public private(set) var rgb = IndicatorTone.accent.rgb
    /// Anteil je Haltung (0…1, geglättet), Summe 1 nach dem Einschwingen.
    public private(set) var weights: [IndicatorPose: Double] = [.rest: 1]
    public private(set) var phase = 1.3
    public private(set) var now = 0.0
    public private(set) var still = false
    public private(set) var pingPos = 0.0, scanPos = 0.0, pulse = 0.0, glow = 0.0, dim = 1.0, flash = 0.0
    private var flashAt = -10.0
    /// Bis hierhin wird nach einem Wechsel noch gezeichnet (Einschwingen).
    public private(set) var wake = 0.0

    /// Dauer des Lidschlags und Abstand (Insel-Entwurf: 160 ms alle 4,6 s).
    public static let blinkEvery = 4.6, blinkLength = 0.16

    public init() {}

    /// Sofort in der Haltung, ohne Einschwingen (Bilder, Vorschau).
    public init(settled pose: IndicatorPose, tone: IndicatorTone? = nil, at now: Double = 1.0, level: IndicatorLevel = IndicatorLevel(),
                reduceMotion: Bool = false) {
        self.pose = pose
        toneOverride = tone
        values = pose.target
        if reduceMotion { values.gain = 0; values.speed = 0; values.ping = 0; values.scan = 0 }
        rgb = (tone ?? pose.tone).rgb
        weights = [pose: 1]
        self.now = now
        still = reduceMotion
        derive(level: level, reduceMotion: reduceMotion)
    }

    public func weight(_ p: IndicatorPose) -> Double { weights[p] ?? 0 }

    public mutating func set(_ next: IndicatorPose, tone: IndicatorTone? = nil, at time: Double) {
        guard next != pose || tone != toneOverride else { return }
        if next == .watch, pose != .watch { flashAt = time }
        pose = next
        toneOverride = tone
        wake = time + 1.4
    }

    /// Muss noch gezeichnet werden (bewegt sich, schwingt ein, blinzelt)? Sonst kann die Zeitleiste ruhen.
    public func needsFrames(at time: Double, reduceMotion: Bool, face: Bool) -> Bool {
        pose.isMoving(reduceMotion: reduceMotion) || time < wake || (face && !reduceMotion && Self.isBlinking(at: time))
    }

    /// In einem Lidschlag (mit etwas Rand, damit Anfang und Ende gezeichnet werden).
    public static func isBlinking(at time: Double) -> Bool { time.truncatingRemainder(dividingBy: blinkEvery) < 2 * blinkLength }

    /// Lid 1 offen … 0,12 zu.
    public static func lid(at time: Double, still: Bool) -> Double {
        let t = time.truncatingRemainder(dividingBy: blinkEvery)
        return still || t > blinkLength ? 1 : 1 - 0.88 * sin(t / blinkLength * .pi)
    }

    /// Ein Bild weiter. `dt`: Sekunden seit dem letzten.
    public mutating func step(at time: Double, dt: Double, level: IndicatorLevel, reduceMotion: Bool) {
        let k = reduceMotion ? 1 : 1 - exp(-max(0, dt) * 9)
        var target = pose.target
        if reduceMotion { target.gain = 0; target.speed = 0; target.ping = 0; target.scan = 0 }
        values.approach(target, k)
        let tones = (toneOverride ?? pose.tone).rgb
        for i in 0..<3 { for j in 0..<3 { rgb[i][j] += (tones[i][j] - rgb[i][j]) * k } }
        for p in IndicatorPose.allCases {
            let w = weight(p) + ((p == pose ? 1 : 0) - weight(p)) * k
            weights[p] = w < 1e-4 ? nil : w
        }
        now = time
        still = reduceMotion
        phase += values.speed * dt
        derive(level: level, reduceMotion: reduceMotion)
        if time - flashAt < 1.4 { wake = max(wake, flashAt + 1.5) }
    }

    private mutating func derive(level: IndicatorLevel, reduceMotion: Bool) {
        pingPos = now.truncatingRemainder(dividingBy: 1.6) / 1.6
        scanPos = now.truncatingRemainder(dividingBy: 0.6) / 0.6
        pulse = reduceMotion ? 1 : pow(max(0, sin(now * 4.5)), 4)  // kurzer Puls etwa alle 1,4 s
        glow = pose == .listen ? level.fast : 0
        dim = (1 - values.blink * (1 - pulse) * 0.5) * (1 - 0.3 * values.broken)
        // Wache: zwei kurze Blitze beim Erscheinen, danach Ruhe
        let since = now - flashAt
        flash = !reduceMotion && since < 1.3 && since >= 0
            ? pow(max(0, sin(since / 1.3 * 2 * .pi * 2 - 0.4)), 2) * (1 - since / 1.3) : 0
    }
}
