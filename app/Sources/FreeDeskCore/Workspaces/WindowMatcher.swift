import CoreGraphics
import Foundation

/// Why a new window was matched to a stored record.
public enum MatchReason: String, Codable, Equatable, Sendable {
    case document
    case title
    case normalizedTitle
    case frame
    case order
}

/// Matches windows that an app recreated (new window id) to the records of
/// the windows they replace.
///
/// macOS gives a window a new id when its app quits and starts again, or
/// closes and reopens it. No identity survives that, so FreeDesk compares
/// what it can see, in this order (the matching order of Spaceman's
/// `window-memory.json`, plus the frame step):
///
/// 1. same app key (bundle id, or instance rule) — always required;
/// 2. same `AXDocument` path;
/// 3. same title (exact), then same normalized title (`normalize`);
/// 4. frame and size within 8 points;
/// 5. same position in the app's window order (creation order).
///
/// Steps 4 and 5 are weak evidence: any two windows of an app can have them.
/// They are used only for records of a process that is no longer running
/// (the app quit and started again, or the Mac restarted). A window that its
/// own running process closed is matched only by document or title, and only
/// for `sameProcessMemory` seconds after it closed; otherwise a new window of
/// a running app could take the workspace of a window that was closed long
/// ago.
///
/// Two windows of one app with identical titles and no document are matched
/// by order only and can swap places.
public enum WindowMatcher {
    public static let frameTolerance: CGFloat = 8
    public static let sameProcessMemory: TimeInterval = 600

    public struct Match: Equatable, Sendable {
        /// Index into `new`.
        public var window: Int
        /// Index into `records`.
        public var record: Int
        public var reason: MatchReason
    }

    /// `new`: windows without a record. `records`: every record; only gone
    /// records take part. `runningApps` gives the app key of each running
    /// process (to tell whether a record's process still runs, also when
    /// its process id was given to another process).
    public static func match(new: [ObservedWindow], records: [WindowRecord], runningApps: [Int32: String],
                             now: Date) -> [Match] {
        var result: [Match] = []
        var usedWindows = Set<Int>()
        var usedRecords = Set<Int>()
        let newOrder = new.indices.sorted { new[$0].windowId < new[$1].windowId }
        let recordOrder = records.indices.filter { records[$0].goneSince != nil }
            .sorted { (records[$0].creationRank, records[$0].windowId) < (records[$1].creationRank, records[$1].windowId) }

        func processGone(_ r: WindowRecord) -> Bool { runningApps[r.pid] != r.app }

        func strongAllowed(_ r: WindowRecord, _ w: ObservedWindow) -> Bool {
            guard r.app == w.app else { return false }
            if processGone(r) || r.pid != w.pid { return true }
            guard let gone = r.goneSince else { return false }
            return now.timeIntervalSince(gone) <= sameProcessMemory
        }

        func weakAllowed(_ r: WindowRecord, _ w: ObservedWindow) -> Bool {
            r.app == w.app && r.pid != w.pid && processGone(r)
        }

        func pass(_ reason: MatchReason, allowed: (WindowRecord, ObservedWindow) -> Bool,
                  same: (WindowRecord, ObservedWindow) -> Bool) {
            for wi in newOrder where !usedWindows.contains(wi) {
                let w = new[wi]
                guard let ri = recordOrder.first(where: { !usedRecords.contains($0) && allowed(records[$0], w) && same(records[$0], w) })
                else { continue }
                usedWindows.insert(wi)
                usedRecords.insert(ri)
                result.append(Match(window: wi, record: ri, reason: reason))
            }
        }

        pass(.document, allowed: strongAllowed) { r, w in
            guard let a = nonEmpty(r.document), let b = nonEmpty(w.document) else { return false }
            return a == b
        }
        pass(.title, allowed: strongAllowed) { r, w in
            guard let a = nonEmpty(r.title), let b = nonEmpty(w.title) else { return false }
            return a == b
        }
        pass(.normalizedTitle, allowed: strongAllowed) { r, w in
            let a = normalize(r.title), b = normalize(w.title)
            return !a.isEmpty && a == b
        }
        pass(.frame, allowed: weakAllowed) { r, w in near(r.frame, w.frame) }
        pass(.order, allowed: weakAllowed) { _, _ in true }
        return result.sorted { $0.window < $1.window }
    }

    /// The title without what changes while a window stays the same: case,
    /// digits (unread counts, clocks), punctuation and repeated spaces.
    /// "Inbox (7 messages) — Mail" and "Inbox (12 messages) - Mail" give the
    /// same text.
    public static func normalize(_ title: String?) -> String {
        guard let title else { return "" }
        var out = ""
        var lastSpace = true
        for ch in title.lowercased() {
            if ch.isLetter {
                out.append(ch)
                lastSpace = false
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    public static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= frameTolerance && abs(a.minY - b.minY) <= frameTolerance
            && abs(a.width - b.width) <= frameTolerance && abs(a.height - b.height) <= frameTolerance
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }
}
