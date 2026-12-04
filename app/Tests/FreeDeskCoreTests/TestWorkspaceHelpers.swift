@testable import FreeDeskCore

// Read helpers for tests: the parts of a workspace's `items` list.
extension Workspace {
    /// The written values of the list's apps (not of group members).
    var appValues: [String] { items.compactMap { $0.appRef?.value } }
    var folderEntries: [FolderEntry] { items.compactMap { if case .folder(let f) = $0 { f } else { nil } } }
    var linkEntries: [LinkEntry] { items.compactMap { if case .link(let l) = $0 { l } else { nil } } }
}
