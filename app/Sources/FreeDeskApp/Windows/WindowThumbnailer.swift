import AppKit
import FreeDeskCore
import ScreenCaptureKit

/// Captures window thumbnails with ScreenCaptureKit
/// (`SCScreenshotManager.captureImage` with a
/// `SCContentFilter(desktopIndependentWindow:)`). `CGWindowListCreateImage`
/// is not available in the macOS 15 SDK and later.
///
/// One capture per window per preview opening; nothing captures
/// continuously. Needs Screen Recording: without it FreeDesk does not call
/// ScreenCaptureKit at all (the call would make macOS ask for the
/// permission each time the pointer rests on a Dock item).
enum WindowThumbnailer {
    struct Request {
        var windowId: UInt32
        var pixelSize: CGSize
    }

    enum Failure: Error {
        /// macOS refused the capture: Screen Recording is not granted.
        case permission
        case other(String)
    }

    /// Screen Recording granted. Test switches, for live checks without
    /// removing the real permission:
    /// - `FREEDESK_PREVIEW_TEST=no-screen-recording`: act as if it were off;
    /// - `FREEDESK_PREVIEW_TEST=toggle-file`: act as if it were off while the
    ///   file `test-no-screen-recording` exists in FreeDesk's support folder
    ///   (to check the change from on to off and back while FreeDesk runs).
    static var screenRecordingGranted: Bool {
        switch ProcessInfo.processInfo.environment["FREEDESK_PREVIEW_TEST"] {
        case "no-screen-recording":
            return false
        case "toggle-file":
            let file = FreeDeskPaths.standard.supportDirectory.appendingPathComponent("test-no-screen-recording")
            if FileManager.default.fileExists(atPath: file.path) { return false }
        default:
            break
        }
        return CGPreflightScreenCaptureAccess()
    }

    /// At most this many captures run at the same time.
    static let maxConcurrent = 4

    /// Captures the windows that are on screen; returns the images by
    /// window id. A window that is not in ScreenCaptureKit's list (closed
    /// meanwhile, on another Space) has no entry. Stops early when the
    /// calling task is cancelled (the panel closed or changed).
    static func capture(_ requests: [Request]) async -> Result<[UInt32: CGImage], Failure> {
        guard !requests.isEmpty, !Task.isCancelled else { return .success([:]) }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            return .failure(classify(error))
        }
        let byId = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        var images: [UInt32: CGImage] = [:]
        var lastError: Failure?
        let jobs = requests.compactMap { r in byId[r.windowId].map { (r, $0) } }
        await withTaskGroup(of: (UInt32, Result<CGImage, Failure>)?.self) { group in
            var next = 0
            func addNext() {
                guard next < jobs.count else { return }
                let (r, window) = jobs[next]
                next += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let filter = SCContentFilter(desktopIndependentWindow: window)
                    let config = SCStreamConfiguration()
                    config.width = Int(r.pixelSize.width)
                    config.height = Int(r.pixelSize.height)
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    config.scalesToFit = true
                    do {
                        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        return (r.windowId, .success(image))
                    } catch {
                        return (r.windowId, .failure(classify(error)))
                    }
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            for await item in group {
                if let (id, result) = item {
                    switch result {
                    case .success(let image): images[id] = image
                    case .failure(let f): lastError = f
                    }
                }
                if !Task.isCancelled { addNext() }
            }
        }
        if images.isEmpty, let lastError { return .failure(lastError) }
        return .success(images)
    }

    private static func classify(_ error: Error) -> Failure {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue { return .permission }
        return .other(error.localizedDescription)
    }
}
