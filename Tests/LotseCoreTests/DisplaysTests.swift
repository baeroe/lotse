import CoreGraphics
import Testing
@testable import LotseCore

@Suite struct DisplaysTests {
    private func d(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ name: String = "", notch: Bool = false) -> DisplayInfo {
        DisplayInfo(id: id, name: name.isEmpty ? "D\(id)" : name, frame: CGRect(x: x, y: y, width: w, height: h), notch: notch)
    }

    @Test func singleDisplay() {
        let list = DisplayList([d(1, 0, 0, 1512, 982)], window: CGRect(x: 10, y: 10, width: 100, height: 100), pointer: CGPoint(x: 5, y: 5))
        #expect(list.active == 0 && list.pointer == 0)
        #expect(Displays.positions(list.displays.map(\.frame)) == [nil])
        #expect(Displays.describe(list) == "")
        #expect(Displays.choose("left", in: list) == .front)
        #expect(Displays.choose("all", in: list) == .all)
    }

    /// Notch-Display links (Hauptbildschirm), externer rechts etwas höher.
    @Test func sideBySideNotchLeft() {
        let list = DisplayList([d(2, 1512, -200, 2560, 1440, "Studio Display"), d(1, 0, 0, 1512, 982, "Built-in", notch: true)],
                               window: CGRect(x: 1400, y: 100, width: 600, height: 400), pointer: CGPoint(x: 100, y: 100))
        #expect(list.displays.map(\.id) == [1, 2])
        #expect(Displays.positions(list.displays.map(\.frame)) == ["left", "right"])
        #expect(list.active == 1 && list.pointer == 0)  // Fenster über beide: größter Anteil rechts
        #expect(Displays.describe(list) == "Displays: 1 \"Built-in\" (left, mouse pointer); 2 \"Studio Display\" (right, front window).")
        #expect(Displays.choose("Right", in: list) == .one(1))
        #expect(Displays.choose("links", in: list) == .one(0))
        #expect(Displays.choose("#2", in: list) == .one(1))
        #expect(Displays.choose("built-in", in: list) == .one(0))
        #expect(Displays.choose("pointer", in: list) == .one(0))
        #expect(Displays.choose("top", in: list) == nil)
        #expect(Displays.choose("0", in: list) == nil)
        #expect(Displays.choose("i", in: list) == nil)  // passt auf beide Namen
        #expect(Displays.choose(nil, in: list) == .front && Displays.choose(" ", in: list) == .front)
    }

    /// Notch-Display rechts, externer links mit negativem Ursprung.
    @Test func sideBySideNotchRight() {
        let list = DisplayList([d(1, 0, 0, 1728, 1117, "Built-in", notch: true), d(2, -3440, -323, 3440, 1440, "Ultrawide")])
        #expect(list.displays.map(\.name) == ["Ultrawide", "Built-in"])
        #expect(Displays.positions(list.displays.map(\.frame)) == ["left", "right"])
        #expect(list.active == nil && list.pointer == nil)
    }

    /// Externer oben, MacBook darunter (Breiten überlappen sich): oben zuerst, auch wenn er weiter links beginnt.
    @Test func stacked() {
        let list = DisplayList([d(1, 0, 0, 1512, 982, "Built-in"), d(2, -500, -1440, 2560, 1440, "Above")])
        #expect(list.displays.map(\.name) == ["Above", "Built-in"])
        #expect(Displays.positions(list.displays.map(\.frame)) == ["top", "bottom"])
        #expect(Displays.choose("oben", in: list) == .one(0))
        #expect(Displays.choose("bottom", in: list) == .one(1))
        // Darunter statt darüber: trotzdem oben zuerst.
        let below = DisplayList([d(1, 0, 0, 1512, 982, "Built-in"), d(2, -500, 982, 2560, 1440, "Below")])
        #expect(below.displays.map(\.name) == ["Built-in", "Below"])
    }

    @Test func threeInARowAndCorner() {
        let row = DisplayList([d(3, 3000, 0, 1500, 900), d(1, 0, 0, 1500, 900), d(2, 1500, 0, 1500, 900)])
        #expect(row.displays.map(\.id) == [1, 2, 3])
        #expect(Displays.positions(row.displays.map(\.frame)) == ["left", "middle", "right"])
        #expect(Displays.choose("middle", in: row) == .one(1))
        // Schräg versetzt: „bottom left“ und „top right“; einer über dem rechten Ende eines breiten „top right“, der breite nur „bottom“.
        #expect(Displays.positions([CGRect(x: 0, y: 0, width: 1000, height: 1000), CGRect(x: 1000, y: -1000, width: 1000, height: 1000)])
            == ["bottom left", "top right"])
        #expect(Displays.positions([CGRect(x: 0, y: 0, width: 3000, height: 1000), CGRect(x: 2000, y: -800, width: 1000, height: 800)])
            == ["bottom", "top right"])
    }

    @Test func namesAreMasked() {
        let list = DisplayList([d(1, 0, 0, 100, 100, "A\n\"B\""), d(2, 100, 0, 100, 100)])
        #expect(Displays.describe(list) == "Displays: 1 \"A \\\"B\\\"\" (left); 2 \"D2\" (right).")
    }

    /// Insel: Fenster (größter Anteil), sonst Mauszeiger, sonst Hauptbildschirm.
    @Test func workingDisplay() {
        let frames = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: -200, width: 2560, height: 1440)]
        #expect(Displays.working(frames, window: CGRect(x: 1400, y: 0, width: 500, height: 300), pointer: CGPoint(x: 10, y: 10)) == 1)
        #expect(Displays.working(frames, window: nil, pointer: CGPoint(x: 2000, y: 0)) == 1)
        #expect(Displays.working(frames, window: CGRect(x: 9000, y: 0, width: 10, height: 10), pointer: CGPoint(x: 10, y: 10)) == 0)
        #expect(Displays.working(frames, window: nil, pointer: nil, fallback: 1) == 1)
        #expect(Displays.working(frames, window: nil, pointer: CGPoint(x: -50, y: -50), fallback: 7) == 0)
        #expect(Displays.working([], window: nil, pointer: nil) == nil)
        // Übereinander, Notch-Display unten.
        let stacked = [CGRect(x: -500, y: -1440, width: 2560, height: 1440), CGRect(x: 0, y: 0, width: 1512, height: 982)]
        #expect(Displays.working(stacked, window: CGRect(x: 0, y: -100, width: 400, height: 400), pointer: nil) == 1)
    }
}
