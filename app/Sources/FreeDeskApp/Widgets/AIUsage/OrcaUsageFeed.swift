import Combine
import Foundation
import FreeDeskCore

/// The gallery, picker and Dock share a single in-memory snapshot. No polling
/// runs without a visible client. Never log or persist the account response.
@MainActor
final class OrcaUsageFeed {
    static let shared = OrcaUsageFeed()
    struct State: Sendable {
        var providers: [AIUsageProvider] = []
        var message = "Checking Orca…"
    }

    let state = CurrentValueSubject<State, Never>(State())
    private var loading = false
    private var lastCheck = Date.distantPast

    func refresh() {
        let elapsed = Date().timeIntervalSince(lastCheck)
        guard !loading, elapsed < 0 || elapsed >= 55 else { return }
        loading = true
        lastCheck = Date()
        Task {
            let next = await Task.detached(priority: .utility) { Self.read() }.value
            loading = false
            // A failed call has no new observation. A successful empty
            // response, on the other hand, must clear removed providers.
            if let next {
                state.send(next)
            } else if state.value.providers.isEmpty {
                state.send(State(message: "Open Orca for usage"))
            }
        }
    }

    nonisolated static func read() -> State? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["/Applications/Orca.app/Contents/Resources/bin/orca",
                     home + "/Applications/Orca.app/Contents/Resources/bin/orca",
                     "/usr/local/bin/orca", "/opt/homebrew/bin/orca", home + "/.local/bin/orca"]
        guard let program = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            // Preserve standalone setups only where the Orca CLI isn't installed.
            return legacyFiles()
        }
        let environment = ["HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                           "TMPDIR": NSTemporaryDirectory(), "USER": NSUserName()]
        let result = CommandRunner.runSync(program: program, arguments: ["account", "list", "--json"],
                                           environment: environment, timeout: 20,
                                           options: .init(captureLimit: 1024 * 1024, overflow: .fail))
        guard case .success(let json) = result,
              let providers = AIUsageProvider.discover(Data(json.utf8), at: Date()) else {
            return nil
        }
        return State(providers: providers, message: "No quotas in Orca")
    }

    nonisolated private static func legacyFiles() -> State {
        let root = FreeDeskPaths.standard.aiUsageDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
        let providers = files.sorted { $0.path < $1.path }.compactMap { url -> AIUsageProvider? in
            let id = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", AIUsageProvider.validID(id),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false,
                  let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount: 16384), data.count < 16384,
                  let snapshot = try? JSONDecoder().decode(AIUsageSnapshot.self, from: data),
                  snapshot.reading(at: Date()) != .unavailable else { return nil }
            return AIUsageProvider(id: id, snapshot: snapshot)
        }
        return State(providers: providers, message: "Install Orca for usage")
    }
}
