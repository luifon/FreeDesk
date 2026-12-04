import AppKit
import FreeDeskCore

/// Runs the Spotify scripts (`SpotifyScript`) off the main thread.
///
/// Every script runs on one serial queue: `NSAppleScript` is not safe to use
/// from several threads at once, and a Spotify that does not answer then
/// blocks only this queue, never the main thread. Each script has an
/// AppleScript timeout (`SpotifyScript.timeoutSeconds`), so a blocked call
/// ends with error -1712.
final class SpotifyScriptRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.freedesk.spotify.scripts", qos: .userInitiated)
    /// Compiled scripts by source text. Used only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    /// Runs `source` and gives its text result (empty for a script without
    /// a result) on the main thread.
    func run(_ source: String, cache: Bool = true,
             completion: @escaping @MainActor (Result<String, SpotifyScriptFailure>) -> Void) {
        queue.async { [self] in
            let result = execute(source, cache: cache)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    private func execute(_ source: String, cache: Bool) -> Result<String, SpotifyScriptFailure> {
        let script: NSAppleScript
        if let s = compiled[source] {
            script = s
        } else {
            guard let s = NSAppleScript(source: source) else {
                return .failure(.other(code: 0, message: "the script cannot be created"))
            }
            var error: NSDictionary?
            if !s.compileAndReturnError(&error) {
                return .failure(Self.failure(error))
            }
            if cache { compiled[source] = s }
            script = s
        }
        var error: NSDictionary?
        let output = script.executeAndReturnError(&error)
        if let error { return .failure(Self.failure(error)) }
        return .success(output.stringValue ?? "")
    }

    private static func failure(_ error: NSDictionary?) -> SpotifyScriptFailure {
        let code = (error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
        let message = (error?[NSAppleScript.errorMessage] as? String) ?? "unknown error"
        return SpotifyScriptFailure.classify(code: code, message: message)
    }
}
