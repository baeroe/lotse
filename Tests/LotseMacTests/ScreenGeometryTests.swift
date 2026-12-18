import CoreGraphics
import Testing
@testable import LotseMac

@Suite struct ScreenGeometryTests {
    @Test func notchOnBuiltInDisplay() {
        let r = ScreenGeometry.notchRect(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                         leftAuxWidth: 760, rightAuxWidth: 760, safeTop: 38)
        #expect(r == CGRect(x: 760, y: 1079, width: 208, height: 38))
    }

    @Test func noNotch() {
        #expect(ScreenGeometry.notchRect(screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                         leftAuxWidth: 0, rightAuxWidth: 0, safeTop: 0) == nil)
    }

    @Test func bestDisplayByOverlap() {
        let frames = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        #expect(ScreenGeometry.bestDisplay(frames, overlapping: CGRect(x: 900, y: 10, width: 400, height: 100)) == 1)
        #expect(ScreenGeometry.bestDisplay(frames, overlapping: CGRect(x: 5000, y: 0, width: 10, height: 10)) == 0)
        #expect(ScreenGeometry.bestDisplay(frames, overlapping: nil) == 0)
    }

    /// Haupt-Bildschirm und ein externer Ultrawide links oberhalb (negativer Ursprung).
    static let displays = [CGRect(x: 0, y: 0, width: 1728, height: 1117), CGRect(x: -3440, y: -1440, width: 3440, height: 1440)]

    @Test func captureAreaIsWindowOnItsDisplay() {
        let w = CGRect(x: -2000, y: -1000, width: 480, height: 420)
        #expect(ScreenGeometry.captureArea(Self.displays, rect: w) == (1, w))
    }

    @Test func captureAreaIsClampedToDisplay() {
        // Ragt links und oben über den externen Bildschirm hinaus.
        let w = CGRect(x: -3500, y: -1500, width: 600, height: 500)
        #expect(ScreenGeometry.captureArea(Self.displays, rect: w) == (1, CGRect(x: -3440, y: -1440, width: 540, height: 440)))
    }

    @Test func captureAreaFallsBackToWholeDisplay() {
        #expect(ScreenGeometry.captureArea(Self.displays, rect: nil) == (0, Self.displays[0]))
        #expect(ScreenGeometry.captureArea(Self.displays, rect: CGRect(x: 9000, y: 0, width: 10, height: 10)) == (0, Self.displays[0]))
    }

    /// AppKit → Quartz: externer über dem Hauptbildschirm (1512 × 982) und einer rechts daneben, tiefer gesetzt.
    @Test func quartzCoordinates() {
        #expect(ScreenGeometry.quartz(CGRect(x: 0, y: 0, width: 1512, height: 982), primaryHeight: 982) == CGRect(x: 0, y: 0, width: 1512, height: 982))
        #expect(ScreenGeometry.quartz(CGRect(x: -500, y: 982, width: 2560, height: 1440), primaryHeight: 982)
            == CGRect(x: -500, y: -1440, width: 2560, height: 1440))
        #expect(ScreenGeometry.quartz(CGRect(x: 1512, y: -300, width: 1920, height: 1080), primaryHeight: 982)
            == CGRect(x: 1512, y: 202, width: 1920, height: 1080))
        #expect(ScreenGeometry.quartz(CGPoint(x: 100, y: 2000), primaryHeight: 982) == CGPoint(x: 100, y: -1018))
    }
}
