import Foundation
import Testing
@testable import FreeDeskCore

private func qnDate(_ s: String) -> Date { QuickNoteQueue.parseDate(s)! }

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("quick-note-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func line(_ id: String, _ text: String, _ at: String) -> String {
    "{\"id\":\"\(id)\",\"text\":\"\(text)\",\"createdAt\":\"\(at)\"}\n"
}

@Suite struct QuickNoteQueueTests {
    // MARK: Line format

    @Test func lineIsOneJsonObjectWithTheThreeFields() throws {
        let note = QuickNote(id: "a1", text: "first line\nsecond \"quoted\" / line", createdAt: qnDate("2026-12-04T13:05:00.250Z"))
        let data = QuickNoteQueue.line(for: note)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasSuffix("}\n"))
        #expect(text.dropLast().contains("\n") == false)
        #expect(text == "{\"id\":\"a1\",\"text\":\"first line\\nsecond \\\"quoted\\\" / line\",\"createdAt\":\"2026-12-04T13:05:00.250Z\"}\n")
        #expect(QuickNoteQueue.parse(data).notes == [note])
    }

    @Test func parseReadsDatesWithAndWithoutFractionsAndOffsets() {
        let data = Data((line("a", "x", "2026-12-04T13:05:00Z") + line("b", "y", "2026-12-04T10:05:00.000-03:00")).utf8)
        let notes = QuickNoteQueue.parse(data).notes
        #expect(notes.map(\.id) == ["a", "b"])
        #expect(notes[0].createdAt == notes[1].createdAt)
    }

    @Test func malformedLinesAreSkippedAndListed() {
        let text = line("a", "one", "2026-12-04T13:00:00Z")
            + "not json\n"
            + "\n"
            + "{\"id\":\"\",\"text\":\"x\",\"createdAt\":\"2026-12-04T13:00:00Z\"}\n"
            + "{\"id\":\"c\",\"createdAt\":\"2026-12-04T13:00:00Z\"}\n"
            + "{\"id\":\"d\",\"text\":\"x\",\"createdAt\":\"yesterday\"}\n"
            + "[1,2]\n"
            + line("a", "again", "2026-12-04T14:00:00Z")
            + line("b", "two", "2026-12-04T13:30:00Z")
        let contents = QuickNoteQueue.parse(Data(text.utf8))
        #expect(contents.notes.map(\.id) == ["a", "b"])
        #expect(contents.notes[0].text == "one")
        #expect(contents.issues.map(\.line) == [2, 4, 5, 6, 7, 8])
        #expect(contents.issues.last?.message.contains("already") == true)
        #expect(contents.incompleteTail == nil)
    }

    @Test func lastLineWithoutNewlineIsAnIncompleteTailNotAnIssue() {
        let text = line("a", "one", "2026-12-04T13:00:00Z") + "{\"id\":\"b\",\"te"
        let contents = QuickNoteQueue.parse(Data(text.utf8))
        #expect(contents.notes.map(\.id) == ["a"])
        #expect(contents.issues.isEmpty)
        #expect(contents.incompleteTail == "{\"id\":\"b\",\"te")
    }

    @Test func emptyDataIsAnEmptyQueue() {
        #expect(QuickNoteQueue.parse(Data()) == QuickNoteQueue.Contents())
    }

    // MARK: Text

    @Test func textIsTrimmedAndChecked() {
        #expect(QuickNoteQueue.checkedText("  call the bank \n") == .success("call the bank"))
        #expect(QuickNoteQueue.checkedText(" \n\t ") == .failure(.empty))
        let long = String(repeating: "x", count: QuickNoteQueue.maxTextLength + 1)
        #expect(QuickNoteQueue.checkedText(long) == .failure(.tooLong(count: QuickNoteQueue.maxTextLength + 1)))
        #expect(QuickNoteQueue.checkedText(String(long.dropLast())) == .success(String(long.dropLast())))
    }

    // MARK: Done file

    @Test func doneFileIsRead() throws {
        let json = #"{"done": {"a": {"at": "2026-12-04T15:00:00Z", "result": "filed"}, "b": {}, "c": {"at": "soon", "extra": 1}}}"#
        let done = try QuickNoteQueue.parseDone(Data(json.utf8)).get()
        #expect(done["a"] == QuickNoteDone(at: qnDate("2026-12-04T15:00:00Z"), result: "filed"))
        #expect(done["b"] == QuickNoteDone(at: nil))
        #expect(done["c"] == QuickNoteDone(at: nil))
    }

    @Test func brokenDoneFileIsRefusedWhole() {
        #expect(QuickNoteQueue.parseDone(Data("{\"done\":".utf8)) == .failure(.notJSON))
        #expect(QuickNoteQueue.parseDone(Data("{\"finished\":{}}".utf8)) == .failure(.noDoneObject))
        #expect(QuickNoteQueue.parseDone(Data("{\"done\":{\"a\":{},\"b\":true}}".utf8)) == .failure(.badEntry(id: "b")))
        #expect(QuickNoteQueue.parseDone(Data("{\"done\":[]}".utf8)) == .failure(.noDoneObject))
    }

    // MARK: Pending

    @Test func doneIdsAreHiddenAndTheRestIsNewestFirst() {
        let notes = [
            QuickNote(id: "a", text: "1", createdAt: qnDate("2026-12-04T10:00:00Z")),
            QuickNote(id: "b", text: "2", createdAt: qnDate("2026-12-04T12:00:00Z")),
            QuickNote(id: "c", text: "3", createdAt: qnDate("2026-12-04T11:00:00Z")),
            QuickNote(id: "d", text: "4", createdAt: qnDate("2026-12-04T11:00:00Z")),
        ]
        let done = ["b": QuickNoteDone(at: qnDate("2026-12-04T13:00:00Z")), "zz": QuickNoteDone(at: nil)]
        // Equal times: the later line first.
        #expect(QuickNoteQueue.pending(notes, done: done).map(\.id) == ["d", "c", "a"])
        #expect(QuickNoteQueue.pending(notes, done: [:]).map(\.id) == ["b", "d", "c", "a"])
    }

    // MARK: Pruning

    @Test func doneNotesArePrunedThirtyDaysAfterTheirDoneTime() {
        let now = qnDate("2026-12-31T12:00:00Z")
        let text = line("old", "done long ago", "2026-11-01T10:00:00Z")
            + "garbage line\n"
            + line("edge", "done exactly 30 days ago", "2026-11-01T10:00:00Z")
            + line("recent", "done recently", "2026-11-01T10:00:00Z")
            + line("open", "not done", "2026-10-01T10:00:00Z")
            + line("noTime", "done without a time", "2026-10-01T10:00:00Z")
        let done = [
            "old": QuickNoteDone(at: qnDate("2026-11-30T11:59:59Z")),
            "edge": QuickNoteDone(at: qnDate("2026-12-01T12:00:00Z")),
            "recent": QuickNoteDone(at: qnDate("2026-12-20T12:00:00Z")),
            "noTime": QuickNoteDone(at: nil),
        ]
        let pruned = QuickNoteQueue.pruned(Data(text.utf8), done: done, now: now)
        let expected = "garbage line\n"
            + line("edge", "done exactly 30 days ago", "2026-11-01T10:00:00Z")
            + line("recent", "done recently", "2026-11-01T10:00:00Z")
            + line("open", "not done", "2026-10-01T10:00:00Z")
            + line("noTime", "done without a time", "2026-10-01T10:00:00Z")
        #expect(pruned.map { String(decoding: $0.data, as: UTF8.self) } == expected)
        #expect(pruned?.removed == 1)
    }

    @Test func nothingToPruneGivesNil() {
        let text = line("a", "x", "2026-11-01T10:00:00Z")
        #expect(QuickNoteQueue.pruned(Data(text.utf8), done: [:], now: qnDate("2027-06-01T00:00:00Z")) == nil)
        #expect(QuickNoteQueue.pruned(Data(text.utf8), done: ["a": QuickNoteDone(at: qnDate("2026-12-01T00:00:00Z"))],
                                      now: qnDate("2026-12-02T00:00:00Z")) == nil)
    }

    @Test func duplicateIdsAreNeverPruned() {
        let text = line("a", "first text", "2026-10-01T10:00:00Z")
            + line("a", "other text under the same id", "2026-10-02T10:00:00Z")
            + line("b", "single", "2026-10-01T10:00:00Z")
        let done = ["a": QuickNoteDone(at: qnDate("2026-10-05T10:00:00Z")), "b": QuickNoteDone(at: qnDate("2026-10-05T10:00:00Z"))]
        let pruned = QuickNoteQueue.pruned(Data(text.utf8), done: done, now: qnDate("2026-12-31T10:00:00Z"))
        #expect(pruned.map { String(decoding: $0.data, as: UTF8.self) }
                == line("a", "first text", "2026-10-01T10:00:00Z") + line("a", "other text under the same id", "2026-10-02T10:00:00Z"))
        #expect(pruned?.removed == 1)
    }

    // MARK: Remove

    @Test func removingDropsEveryLineOfTheIdAndKeepsTheRest() {
        let text = "garbage line\n"
            + line("a", "keep", "2026-10-01T10:00:00Z")
            + line("b", "remove", "2026-10-02T10:00:00Z")
            + line("b", "copy of the same id", "2026-10-03T10:00:00Z")
        let result = QuickNoteQueue.removing(Data(text.utf8), id: "b")
        #expect(result.map { String(decoding: $0.data, as: UTF8.self) }
                == "garbage line\n" + line("a", "keep", "2026-10-01T10:00:00Z"))
        #expect(result?.removed == 2)
        #expect(QuickNoteQueue.removing(Data(text.utf8), id: "missing") == nil)
    }

    @Test func storeRemoveRewritesTheQueueFile() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickNoteStore(folder: folder)
        let a = try store.append(text: "first", now: qnDate("2026-12-04T13:00:00Z"), id: "a")
        _ = try store.append(text: "second", now: qnDate("2026-12-04T13:01:00Z"), id: "b")
        #expect(try store.remove(id: "b") == 1)
        #expect(try store.readQueue().notes == [a])
        #expect(try store.remove(id: "b") == 0)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.queueURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }

    @Test func removeReportsAQueueThatCannotBeRead() throws {
        let folder = try tempFolder()
        defer {
            _ = chmod(folder.appendingPathComponent(QuickNoteQueue.queueFileName).path, 0o600)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = QuickNoteStore(folder: folder)
        #expect(try store.remove(id: "a") == 0)              // no queue file: no note
        _ = try store.append(text: "keep", now: qnDate("2026-12-04T13:00:00Z"), id: "a")
        #expect(chmod(store.queueURL.path, 0o000) == 0)
        #expect(throws: QuickNoteStore.StoreError.self) { try store.remove(id: "a") }
    }

    // MARK: Store

    @Test func appendCreatesTheFileAndAddsOneLinePerNote() throws {
        let folder = try tempFolder().appendingPathComponent("sub", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = QuickNoteStore(folder: folder)
        #expect(try store.readQueue() == QuickNoteQueue.Contents())
        let a = try store.append(text: " first ", now: qnDate("2026-12-04T13:00:00Z"), id: "a")
        let b = try store.append(text: "second\nline", now: qnDate("2026-12-04T13:01:00Z"), id: "b")
        #expect(a.text == "first")
        let contents = try store.readQueue()
        #expect(contents.notes == [a, b])
        #expect(contents.issues.isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.queueURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let raw = try String(contentsOf: store.queueURL, encoding: .utf8)
        #expect(raw.split(separator: "\n").count == 2)
        #expect(raw.hasSuffix("\n"))
    }

    @Test func appendRefusesEmptyText() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickNoteStore(folder: folder)
        #expect(throws: QuickNoteStore.StoreError.text(.empty)) { try store.append(text: "  ") }
        #expect(FileManager.default.fileExists(atPath: store.queueURL.path) == false)
    }

    @Test func appendAfterABrokenLastLineStartsANewLine() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickNoteStore(folder: folder)
        try Data((line("a", "one", "2026-12-04T13:00:00Z") + "{\"id\":\"half").utf8).write(to: store.queueURL)
        try store.append(text: "two", now: qnDate("2026-12-04T13:05:00Z"), id: "b")
        let contents = try store.readQueue()
        #expect(contents.notes.map(\.id) == ["a", "b"])
        #expect(contents.issues.map(\.line) == [2])
        #expect(contents.incompleteTail == nil)
    }

    @Test func readDoneStates() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickNoteStore(folder: folder)
        #expect(store.readDone() == .missing)
        try Data("{\"done\":{\"a\":{\"at\":\"2026-12-04T15:00:00Z\"}}}".utf8).write(to: store.doneURL)
        #expect(store.readDone() == .valid(["a": QuickNoteDone(at: qnDate("2026-12-04T15:00:00Z"))]))
        try Data("{".utf8).write(to: store.doneURL)
        if case .invalid = store.readDone() {} else { Issue.record("a broken done file must be invalid") }
    }

    @Test func pruneRewritesTheQueueAndKeepsTheRest() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickNoteStore(folder: folder)
        try store.append(text: "old", now: qnDate("2026-10-01T10:00:00Z"), id: "old")
        try store.append(text: "open", now: qnDate("2026-10-02T10:00:00Z"), id: "open")
        let done = ["old": QuickNoteDone(at: qnDate("2026-10-05T10:00:00Z"))]
        #expect(try store.prune(done: done, now: qnDate("2026-11-01T10:00:00Z")) == 0)
        #expect(try store.prune(done: done, now: qnDate("2026-11-05T10:00:01Z")) == 1)
        #expect(try store.readQueue().notes.map(\.id) == ["open"])
        let attributes = try FileManager.default.attributesOfItem(atPath: store.queueURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }

    // MARK: Failed writes

    private final class Calls: @unchecked Sendable {
        var fsyncFails = false
        var writeLimit: Int?
    }

    private func failingStore(_ folder: URL, _ calls: Calls) -> QuickNoteStore {
        var store = QuickNoteStore(folder: folder)
        store.operations = QuickNoteStore.Operations(
            write: { fd, buffer, count in Foundation.write(fd, buffer, min(count, calls.writeLimit ?? count)) },
            fsync: { fd in calls.fsyncFails ? -1 : Foundation.fsync(fd) })
        return store
    }

    @Test func failedSyncThenRetryWithTheSameIdAddsNoCopy() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Calls()
        calls.fsyncFails = true
        let store = failingStore(folder, calls)
        #expect {
            try store.append(text: "call the bank", now: qnDate("2026-12-04T13:00:00Z"), id: "n1")
        } throws: { error in
            if case QuickNoteStore.StoreError.notOnDisk(let note, _) = error { return note.id == "n1" }
            return false
        }
        // The whole line reached the file.
        #expect(try store.readQueue().notes.map(\.id) == ["n1"])
        calls.fsyncFails = false
        let again = try store.append(text: " call the bank ", now: qnDate("2026-12-04T13:05:00Z"), id: "n1")
        #expect(again.createdAt == qnDate("2026-12-04T13:00:00Z"))
        #expect(try store.readQueue().notes.map(\.id) == ["n1"])
        // The same id with another text is refused.
        #expect(throws: QuickNoteStore.StoreError.self) { try store.append(text: "something else", id: "n1") }
        #expect(try store.readQueue().notes.count == 1)
    }

    @Test func shortWriteLeavesATailThatIsCompletedAndSkipped() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Calls()
        let store = failingStore(folder, calls)
        try store.append(text: "first", now: qnDate("2026-12-04T13:00:00Z"), id: "a")
        calls.writeLimit = 10
        #expect(throws: QuickNoteStore.StoreError.self) { try store.append(text: "second", id: "b") }
        calls.writeLimit = nil
        let before = try store.readQueue()
        #expect(before.incompleteTail == "{\"id\":\"b\",")
        #expect(try store.repairTail() == "{\"id\":\"b\",")
        let after = try store.readQueue()
        #expect(after.incompleteTail == nil)
        #expect(after.notes.map(\.id) == ["a"])
        #expect(after.issues.map(\.line) == [2])
        // The retry with the same id writes the note once.
        try store.append(text: "second", now: qnDate("2026-12-04T13:01:00Z"), id: "b")
        #expect(try store.readQueue().notes.map(\.id) == ["a", "b"])
        #expect(try store.repairTail() == nil)
    }

    @Test func aCompleteNoteWithoutItsNewlineIsRecoveredByRepair() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = QuickNoteStore(folder: folder)
        let full = line("a", "one", "2026-12-04T13:00:00Z") + line("b", "two", "2026-12-04T13:01:00Z")
        try Data(full.dropLast().utf8).write(to: store.queueURL)
        #expect(try store.readQueue().notes.map(\.id) == ["a"])
        #expect(try store.repairTail() != nil)
        #expect(try store.readQueue().notes.map(\.id) == ["a", "b"])
        #expect(try String(contentsOf: store.queueURL, encoding: .utf8) == full)
    }

    @Test func failedPruneSyncLeavesTheQueueAsItWas() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = Calls()
        let store = failingStore(folder, calls)
        try store.append(text: "old", now: qnDate("2026-10-01T10:00:00Z"), id: "old")
        try store.append(text: "open", now: qnDate("2026-10-02T10:00:00Z"), id: "open")
        let original = try Data(contentsOf: store.queueURL)
        calls.fsyncFails = true
        #expect(throws: QuickNoteStore.StoreError.self) {
            try store.prune(done: ["old": QuickNoteDone(at: qnDate("2026-10-05T10:00:00Z"))], now: qnDate("2026-12-01T00:00:00Z"))
        }
        #expect(try Data(contentsOf: store.queueURL) == original)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }

    @Test func submissionKeepsItsIdForTheSameText() {
        let counter = Counter()
        var submission = QuickNoteSubmission(makeId: { counter.next() })
        #expect(submission.id(for: "note") == "id1")
        #expect(submission.id(for: " note \n") == "id1")
        #expect(submission.id(for: "note, edited") == "id2")
        submission.finished()
        #expect(submission.id(for: "note, edited") == "id3")
    }

    private final class Counter: @unchecked Sendable {
        var n = 0
        func next() -> String { n += 1; return "id\(n)" }
    }

    @Test func longNotesFoldToFourLinesAndOpenToAll() {
        #expect(QuickNoteText.shownLineCount(total: 3, expanded: false) == 3)
        #expect(QuickNoteText.shownLineCount(total: 9, expanded: false) == 4)
        #expect(QuickNoteText.shownLineCount(total: 9, expanded: true) == 9)
        #expect(QuickNoteText.shownLineCount(total: 900, expanded: true) == QuickNoteText.maxExpandedLines)
    }

    // MARK: Setting

    @Test func turnedOffQuickNoteHasNoDockTile() {
        var widgets = WidgetSettings()
        #expect(widgets.disabledWidgets.isEmpty)
        widgets.quickNote.enabled = false
        #expect(widgets.disabledWidgets == ["quick-note"])
        let ws = Workspace(id: "w", name: "W", shortcut: "cmd+opt+1", widgets: ["calendar", "quick-note", "clocks"])
        let c = DockModel.build(workspace: ws, settings: DockSettings(), processes: [], disabledWidgets: widgets.disabledWidgets)
        #expect(c.widgets == ["calendar", "clocks"])
        #expect(DockModel.build(workspace: ws, settings: DockSettings(), processes: []).widgets == ["calendar", "quick-note", "clocks"])
    }

    // MARK: Texts

    @Test func timeLabels() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let now = qnDate("2026-12-04T15:00:00-03:00")   // Friday
        #expect(QuickNoteText.time(qnDate("2026-12-04T00:10:00-03:00"), now: now, calendar: calendar) == "00:10")
        #expect(QuickNoteText.time(qnDate("2026-12-03T23:50:00-03:00"), now: now, calendar: calendar) == "Thu 23:50")
        #expect(QuickNoteText.time(qnDate("2026-11-28T09:00:00-03:00"), now: now, calendar: calendar) == "Sat 09:00")
        #expect(QuickNoteText.time(qnDate("2026-11-27T09:00:00-03:00"), now: now, calendar: calendar) == "27 Nov 09:00")
        #expect(QuickNoteText.time(qnDate("2025-12-30T09:00:00-03:00"), now: now, calendar: calendar) == "30 Dec 2025")
        #expect(QuickNoteText.tileLabel(pending: 0) == "note")
        #expect(QuickNoteText.tileLabel(pending: 3) == "3 queued")
        #expect(QuickNoteText.headerCount(pending: 1) == "1 note queued")
    }
}
