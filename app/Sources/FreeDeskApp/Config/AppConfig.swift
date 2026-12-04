import AppKit
import Combine
import FreeDeskCore

/// Writes one line to FreeDesk's log (standard error, which the launchd job
/// sends to `~/Library/Logs/FreeDesk/freedesk.log`).
func freedeskLog(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

/// The app's single owner of `config.json` and `layouts.json`.
///
/// It runs the two `DocumentStore`s on the main queue and publishes their
/// state to the Settings window and to the parts of the app that use the
/// configuration. Settings writes through `save(_:)`; edits in the file reach
/// every subscriber through the file watcher.
@MainActor
final class AppConfig: ObservableObject {
    typealias ConfigState = DocumentStore<FreeDeskConfig>.State
    typealias LayoutState = DocumentStore<SavedLayouts>.State
    typealias Origin = DocumentStore<FreeDeskConfig>.Origin

    @Published private(set) var config: ConfigState
    @Published private(set) var layouts: LayoutState
    /// Every change of `config` with where it came from. Settings replaces its
    /// edited values only for changes that came from the file.
    let configChanges = PassthroughSubject<(ConfigState, Origin), Never>()

    /// The configuration in use (the last valid one).
    var active: FreeDeskConfig { config.active }

    private let configStore: DocumentStore<FreeDeskConfig>
    private let layoutStore: DocumentStore<SavedLayouts>

    init(paths: FreeDeskPaths = .standard) {
        configStore = DocumentStore(directory: paths.supportDirectory)
        layoutStore = DocumentStore(directory: paths.supportDirectory)
        config = configStore.state
        layouts = layoutStore.state
        configStore.onChange = { [weak self] state, origin in
            MainActor.assumeIsolated { self?.configDidChange(state, origin) }
        }
        layoutStore.onChange = { [weak self] state, origin in
            MainActor.assumeIsolated { self?.layoutsDidChange(state, origin) }
        }
    }

    func start() {
        do { try configStore.start() } catch { freedeskLog("config: \(error)") }
        do { try layoutStore.start() } catch { freedeskLog("layouts: \(error)") }
    }

    func stop() {
        configStore.stop()
        layoutStore.stop()
    }

    /// Checks `config` and writes it when it is valid. Returns the problems;
    /// nothing is written when there are any.
    @discardableResult
    func save(_ config: FreeDeskConfig) -> [ConfigIssue] {
        do {
            return try configStore.update(config)
        } catch {
            freedeskLog("config: write failed: \(error)")
            return [ConfigIssue(path: .root, message: "cannot write config.json: \(error)")]
        }
    }

    @discardableResult
    func saveLayouts(_ layouts: SavedLayouts) -> [ConfigIssue] {
        do {
            return try layoutStore.update(layouts)
        } catch {
            freedeskLog("layouts: write failed: \(error)")
            return [ConfigIssue(path: .root, message: "cannot write layouts.json: \(error)")]
        }
    }

    var configURL: URL { configStore.url }
    var layoutsURL: URL { layoutStore.url }

    private func configDidChange(_ state: ConfigState, _ origin: Origin) {
        if state.fileIssues.isEmpty {
            if let from = state.migratedFrom, origin == .start {
                freedeskLog("config: migrated config.json from schema version \(from); old text kept as config.json.v\(from).bak")
            }
            if origin == .file { freedeskLog("config: config.json changed on disk; applied") }
        } else {
            freedeskLog("config: config.json has \(state.fileIssues.count) problem(s); the last valid settings stay active")
            for issue in state.fileIssues.prefix(5) { freedeskLog("config:   \(issue)") }
        }
        config = state
        configChanges.send((state, origin))
    }

    private func layoutsDidChange(_ state: LayoutState, _ origin: DocumentStore<SavedLayouts>.Origin) {
        if !state.fileIssues.isEmpty {
            freedeskLog("layouts: layouts.json has \(state.fileIssues.count) problem(s); the last valid layouts stay active")
        }
        layouts = state
    }
}
