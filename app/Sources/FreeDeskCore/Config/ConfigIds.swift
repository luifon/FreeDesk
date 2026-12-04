import Foundation

/// New ids for entries that other files refer to (a workspace id is the key
/// of its saved layout in `layouts.json`).
///
/// An id built from a counter (`workspace-3`) comes back after the entry with
/// that id is removed, and a new workspace would then take over the old one's
/// saved layout. These ids have a random part and are checked against every
/// id still in use, so a removed id is not given out again.
public enum ConfigIds {
    /// `<prefix>-<6 hexadecimal digits>`, not in `taken`.
    public static func unique(prefix: String, taken: Set<String>,
                              random: () -> UInt32 = { UInt32.random(in: 0...0xFFFFFF) }) -> String {
        while true {
            let id = "\(prefix)-" + String(format: "%06x", random() & 0xFFFFFF)
            if !taken.contains(id) { return id }
        }
    }

    /// A new workspace id that no workspace and no saved layout uses.
    public static func newWorkspaceId(config: FreeDeskConfig, layouts: SavedLayouts,
                                      random: () -> UInt32 = { UInt32.random(in: 0...0xFFFFFF) }) -> String {
        let taken = Set(config.workspaces.map(\.id)).union(layouts.workspaces.map(\.workspace))
        return unique(prefix: "workspace", taken: taken, random: random)
    }
}
