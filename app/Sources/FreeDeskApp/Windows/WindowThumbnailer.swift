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

    /// Screen Recording granted. `FREEDESK_PREVIEW_TEST=no-screen-recording`
    /// makes FreeDesk act as if it were not, for the live check of that state
    /// without removing his real permission.
    static var screenRecordingGranted: Bool {
        if ProcessInfo.processInfo.environment["FREEDESK_PREVIEW_TEST"] == "no-screen-recording" { return false }
        return CGPreflightScreenCaptureAccess()
    }

    /// Captures the windows that are on screen; returns the images by
    /// window id. A window that is not in ScreenCaptureKit's list (closed
    /// meanwhile, on another Space) has no entry.
    static func capture(_ requests: [Request]) async -> Result<[UInt32: CGImage], Failure> {
        guard !requests.isEmpty else { return .success([:]) }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            return .failure(classify(error))
        }
        let byId = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        var images: [UInt32: CGImage] = [:]
        var lastError: Failure?
        await withTaskGroup(of: (UInt32, Result<CGImage, Failure>).self) { group in
            for r in requests {
                guard let window = byId[r.windowId] else { continue }
                group.addTask {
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
            for await (id, result) in group {
                switch result {
                case .success(let image): images[id] = image
                case .failure(let f): lastError = f
                }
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
