import Foundation
import Testing
@testable import FreeDeskCore

private func json(_ text: String) -> JSONValue { try! JSONParser.parse(text).0 }

@Suite("Three-way merge")
struct JSONMergeTests {
    @Test("Changes to different keys are both kept")
    func differentKeys() {
        let r = JSONMerge.threeWay(base: json(#"{"a": 1, "b": 1}"#), ours: json(#"{"a": 2, "b": 1}"#),
                                   theirs: json(#"{"a": 1, "b": 3, "c": 4}"#))
        #expect(r.conflicts.isEmpty)
        #expect(r.value == json(#"{"a": 2, "b": 3, "c": 4}"#))
    }

    @Test("The same key changed to different values is a conflict; theirs is kept")
    func conflict() {
        let r = JSONMerge.threeWay(base: json(#"{"a": {"x": 1}}"#), ours: json(#"{"a": {"x": 2}}"#),
                                   theirs: json(#"{"a": {"x": 3}}"#))
        #expect(r.conflicts == [JSONPath("a.x")])
        #expect(r.value == json(#"{"a": {"x": 3}}"#))
    }

    @Test("The same change on both sides is not a conflict")
    func sameChange() {
        let r = JSONMerge.threeWay(base: json(#"{"a": 1}"#), ours: json(#"{"a": 2}"#), theirs: json(#"{"a": 2}"#))
        #expect(r.conflicts.isEmpty)
        #expect(r.value == json(#"{"a": 2}"#))
    }

    @Test("Lists of items with ids merge item by item")
    func byId() {
        let base = json(#"[{"id": "w", "name": "Work"}, {"id": "p", "name": "Personal"}]"#)
        let ours = json(#"[{"id": "w", "name": "Deep work"}, {"id": "p", "name": "Personal"}]"#)
        let theirs = json(#"[{"id": "w", "name": "Work"}, {"id": "p", "name": "Home"}, {"id": "x", "name": "Extra"}]"#)
        let r = JSONMerge.threeWay(base: base, ours: ours, theirs: theirs)
        #expect(r.conflicts.isEmpty)
        #expect(r.value == json(#"[{"id": "w", "name": "Deep work"}, {"id": "p", "name": "Home"}, {"id": "x", "name": "Extra"}]"#))
    }

    @Test("An item removed on one side and unchanged on the other is removed")
    func removal() {
        let base = json(#"[{"id": "a"}, {"id": "b"}]"#)
        let r = JSONMerge.threeWay(base: base, ours: json(#"[{"id": "a"}]"#), theirs: base)
        #expect(r.value == json(#"[{"id": "a"}]"#))
        #expect(r.conflicts.isEmpty)
    }

    @Test("Removed on one side, changed on the other: conflict")
    func removalConflict() {
        let base = json(#"[{"id": "a", "v": 1}]"#)
        let r = JSONMerge.threeWay(base: base, ours: json("[]"), theirs: json(#"[{"id": "a", "v": 2}]"#))
        #expect(!r.conflicts.isEmpty)
        #expect(r.value == json(#"[{"id": "a", "v": 2}]"#))
    }

    @Test("A reorder on one side is kept")
    func reorder() {
        let base = json(#"[{"id": "a"}, {"id": "b"}]"#)
        let r = JSONMerge.threeWay(base: base, ours: json(#"[{"id": "b"}, {"id": "a"}]"#), theirs: base)
        #expect(r.value == json(#"[{"id": "b"}, {"id": "a"}]"#))
    }

    @Test("Plain lists of different lengths are one value")
    func plainLists() {
        let r = JSONMerge.threeWay(base: json(#"{"l": [1]}"#), ours: json(#"{"l": [1, 2]}"#), theirs: json(#"{"l": [1, 3]}"#))
        #expect(r.conflicts == [JSONPath("l")])
    }
}
