import Foundation

/// One application item of the macOS Dock, read through its accessibility
/// tree (`AXApplicationDockItem`).
public struct MacDockItem: Equatable, Sendable {
    public var title: String
    /// `AXURL`: the app bundle's file path (standardized, without a trailing
    /// slash).
    public var bundlePath: String?
    /// `AXStatusLabel`: the badge text, for example `7`; `nil` without a badge.
    public var statusLabel: String?
    /// `AXIsApplicationRunning`.
    public var isRunning: Bool

    public init(title: String, bundlePath: String?, statusLabel: String?, isRunning: Bool) {
        self.title = title
        self.bundlePath = bundlePath
        self.statusLabel = statusLabel
        self.isRunning = isRunning
    }
}

/// Matches the macOS Dock's items to FreeDesk's Dock entries, for badges and
/// for the app's own Dock menu (New Window).
///
/// The macOS Dock keeps one item per running process of an app that has a
/// Dock icon, all with the same bundle path. The items of one path are in
/// the macOS Dock's order: a pinned item first, then the items of processes
/// that started later. FreeDesk pairs the running items of one path with
/// that path's processes in start order. When the counts differ (a process
/// started or quit between the two reads), the pairing is ambiguous and
/// FreeDesk pairs none of that path's items: no badge until the next read,
/// and New Window uses the process-directed fallback.
public enum MacDockItemMatcher {
    /// The process id for each macOS Dock item index that FreeDesk can pair.
    public static func pair(items: [MacDockItem], processes: [RunningProcess]) -> [Int: Int32] {
        var processesByPath: [String: [RunningProcess]] = [:]
        for p in processes {
            guard let path = p.bundlePath.map(normalize) else { continue }
            processesByPath[path, default: []].append(p)
        }
        for key in processesByPath.keys { processesByPath[key]!.sort(by: RunningProcess.startOrder) }

        var itemsByPath: [String: [Int]] = [:]
        for (index, item) in items.enumerated() where item.isRunning {
            guard let path = item.bundlePath.map(normalize) else { continue }
            itemsByPath[path, default: []].append(index)
        }

        var result: [Int: Int32] = [:]
        for (path, indices) in itemsByPath {
            guard let procs = processesByPath[path], !procs.isEmpty else { continue }
            guard indices.count == procs.count else { continue }
            for (i, index) in indices.enumerated() { result[index] = procs[i].pid }
        }
        return result
    }

    /// Badge text per Dock entry id. An entry with several processes shows
    /// the badge of its first process that has one.
    public static func badges(items: [MacDockItem], processes: [RunningProcess],
                              content: DockContent) -> [String: String] {
        let pairs = pair(items: items, processes: processes)
        let entryByPid = content.entryByPid
        var result: [String: String] = [:]
        for (index, pid) in pairs.sorted(by: { $0.key < $1.key }) {
            guard let label = items[index].statusLabel?.trimmingCharacters(in: .whitespaces), !label.isEmpty,
                  let entry = entryByPid[pid], result[entry] == nil else { continue }
            result[entry] = label
        }
        return result
    }

    /// The macOS Dock item index for a process, if it can be paired.
    public static func itemIndex(for pid: Int32, items: [MacDockItem], processes: [RunningProcess]) -> Int? {
        pair(items: items, processes: processes).first { $0.value == pid }?.key
    }

    static func normalize(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
