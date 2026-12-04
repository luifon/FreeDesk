import CoreGraphics
import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Display labels")
struct DisplayLabelsTests {
    /// The arrangement on the operator's desk: built-in main display, two
    /// 1920×1080 monitors of the same model, and an ultrawide.
    static let desk: [DisplayDescription] = [
        DisplayDescription(value: "uuid:00000000-0000-0000-0000-000000000001", name: "Built-in Retina Display", serial: 0,
                           frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, isBuiltIn: true),
        DisplayDescription(value: "uuid:00000000-0000-0000-0000-000000000002", name: "2460G5", serial: 1111,
                           frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), isMain: false, isBuiltIn: false),
        DisplayDescription(value: "uuid:00000000-0000-0000-0000-000000000003", name: "2460G5", serial: 2222,
                           frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), isMain: false, isBuiltIn: false),
        DisplayDescription(value: "uuid:00000000-0000-0000-0000-000000000004", name: "LG ULTRAWIDE", serial: 0,
                           frame: CGRect(x: -400, y: 1080, width: 2560, height: 1080), isMain: false, isBuiltIn: false),
    ]

    @Test("Same-model displays get different labels: side and serial")
    func displayLabels() {
        let l = DisplayLabels.labels(Self.desk)
        #expect(l["uuid:00000000-0000-0000-0000-000000000001"] == "Built-in Retina Display · main · 1512×982")
        #expect(l["uuid:00000000-0000-0000-0000-000000000002"] == "2460G5 · left of main · 1920×1080 · serial 1111")
        #expect(l["uuid:00000000-0000-0000-0000-000000000003"] == "2460G5 · right of main · 1920×1080 · serial 2222")
        #expect(l["uuid:00000000-0000-0000-0000-000000000004"] == "LG ULTRAWIDE · above main · 2560×1080")
        #expect(Set(l.values).count == Self.desk.count)
    }

    @Test("macOS's numbered names of one model still get the serial")
    func numberedNames() {
        var desk = Self.desk
        desk[1].name = "2460G5 (2)"
        desk[2].name = "2460G5 (1)"
        let l = DisplayLabels.labels(desk)
        #expect(l[desk[1].value] == "2460G5 (2) · left of main · 1920×1080 · serial 1111")
        #expect(l[desk[2].value] == "2460G5 (1) · right of main · 1920×1080 · serial 2222")
        #expect(DisplayLabels.model("LG ULTRAWIDE") == "LG ULTRAWIDE")
    }

    @Test("Two displays on one side: the farther one is marked; no serials: a short id")
    func sameSide() {
        var desk = Self.desk
        desk[3].frame = CGRect(x: -1920 - 2560, y: 0, width: 2560, height: 1080)
        desk[2].frame = CGRect(x: -1920 * 2, y: 0, width: 1920, height: 1080)
        desk[1].serial = 0; desk[2].serial = 0
        let l = DisplayLabels.labels(desk)
        #expect(l[desk[1].value] == "2460G5 · left of main · 1920×1080 · id 00000000")
        #expect(l[desk[2].value] == "2460G5 · left of main, farther · 1920×1080 · id 00000000")
        #expect(l[desk[3].value] == "LG ULTRAWIDE · left of main, farther 2 · 2560×1080")
    }
}
