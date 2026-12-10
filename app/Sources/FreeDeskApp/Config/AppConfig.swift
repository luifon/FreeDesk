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

    /// Where FreeDesk's files are (Settings reads widget files from it).
    let paths: FreeDeskPaths

    init(paths: FreeDeskPaths = .standard) {
        self.paths = paths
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

    /// True when `config.json` did not exist at start: this start created it
    /// with the new-install defaults (Settings then opens on the gallery).
    private(set) var isNewInstall = false

    func start() {
        isNewInstall = !FileManager.default.fileExists(atPath: configURL.path)
        do { try configStore.start() } catch { freedeskLog("config: \(error)") }
        do { try layoutStore.start() } catch { freedeskLog("layouts: \(error)") }
    }

    func stop() {
        configStore.stop()
        layoutStore.stop()
    }

    typealias ConfigSave = DocumentStore<FreeDeskConfig>.UpdateResult
    typealias LayoutSave = DocumentStore<SavedLayouts>.UpdateResult

    /// Writes `config`, an edit that started from `base`. The store checks
    /// the file on disk first and merges or refuses (see
    /// `DocumentStore.update`); `force` replaces the file as given. A write
    /// error is returned as `.invalid` with one issue.
    @discardableResult
    func save(_ config: FreeDeskConfig, base: FreeDeskConfig, force: Bool = false) -> ConfigSave {
        do {
            let result = try configStore.update(config, base: base, force: force)
            log(result, file: "config.json")
            return result
        } catch {
            freedeskLog("config: write failed: \(error)")
            return .invalid([ConfigIssue(path: .root, message: "cannot write config.json: \(error)")])
        }
    }

    @discardableResult
    func saveLayouts(_ layouts: SavedLayouts, base: SavedLayouts) -> LayoutSave {
        do {
            let result = try layoutStore.update(layouts, base: base)
            log(result, file: "layouts.json")
            return result
        } catch {
            freedeskLog("layouts: write failed: \(error)")
            return .invalid([ConfigIssue(path: .root, message: "cannot write layouts.json: \(error)")])
        }
    }

    private func log<D>(_ result: DocumentStore<D>.UpdateResult, file: String) {
        switch result {
        case .merged: freedeskLog("config: \(file) had changed on disk; Settings changes merged with it")
        case .conflict(let paths): freedeskLog("config: \(file) changed on disk at the same settings: \(paths.map(\.description).joined(separator: ", ")); nothing written")
        case .fileHasProblems: freedeskLog("config: \(file) has problems; Settings did not write it")
        default: break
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
            if origin != .update, !state.warnings.isEmpty {
                freedeskLog("config: config.json has \(state.warnings.count) key(s) this version does not know; kept and not used")
                for warning in state.warnings.prefix(5) { freedeskLog("config:   \(warning)") }
            }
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
        } else if origin != .update, !state.warnings.isEmpty {
            freedeskLog("layouts: layouts.json has \(state.warnings.count) key(s) this version does not know; kept and not used")
        }
        layouts = state
    }
}
