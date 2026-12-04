import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Workspace ids")
struct WorkspaceIdTests {
    @Test("A new workspace id is not one in use and not one of a saved layout")
    func workspaceIds() {
        var values: [UInt32] = [0x000001, 0x000002, 0x000003]
        let config = FreeDeskConfig.defaults
        var layouts = SavedLayouts()
        // A removed workspace's layout is still in layouts.json.
        layouts.set(WorkspaceLayout(workspace: "workspace-000001", savedAt: "2026-12-04T09:00:00Z", windows: []))
        var configWithId = config
        configWithId.workspaces.append(Workspace(id: "workspace-000002", name: "Third", shortcut: ""))
        let id = ConfigIds.newWorkspaceId(config: configWithId, layouts: layouts) { values.removeFirst() }
        #expect(id == "workspace-000003")
        #expect(ConfigValidator.isValidId(id))
    }
}
