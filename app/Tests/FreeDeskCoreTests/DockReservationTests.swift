import CoreGraphics
import Testing
@testable import FreeDeskCore

@Suite("macOS Dock reservation")
struct DockReservationTests {
    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test("A reserved bottom of 88 points is found; the hidden Dock's strip and the menu bar are not")
    func reserved() {
        #expect(DockReservation.reserved(frame: display, visibleFrame: CGRect(x: 0, y: 88, width: 1512, height: 861)) == 88)
        #expect(DockReservation.reserved(frame: display, visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949)) == 0)
        #expect(DockReservation.reserved(frame: display, visibleFrame: CGRect(x: 0, y: 4, width: 1512, height: 945)) == 0)
        // A Dock on the left side.
        #expect(DockReservation.reserved(frame: display, visibleFrame: CGRect(x: 80, y: 0, width: 1432, height: 949)) == 80)
    }

    @Test("A toggle that does not help is not repeated until the Dock process or the displays change")
    func noLoop() {
        var r = DockReservation.Releaser()
        #expect(r.action(reserved: false, situation: "a") == .none)
        #expect(r.action(reserved: true, situation: "a") == .toggle)
        r.toggled(stillReserved: true, situation: "a")
        #expect(r.action(reserved: true, situation: "a") == .waitForChange)
        // The Dock restarted (new process): try once more.
        #expect(r.action(reserved: true, situation: "b") == .toggle)
        r.toggled(stillReserved: false, situation: "b")
        #expect(r.failedSituation == nil)
        // A reservation that went away clears the failure.
        r.toggled(stillReserved: true, situation: "c")
        #expect(r.action(reserved: false, situation: "c") == .none)
        #expect(r.action(reserved: true, situation: "c") == .toggle)
    }
}
