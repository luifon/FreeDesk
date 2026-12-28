import AppKit
import AuthenticationServices
import FreeDeskCore
import Security

@MainActor
final class SpotifyLibrarySource: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Action: Equatable {
        case connect, cancel, disconnect, retryRemoval, retryRead, dismissNotice, check, like

        var title: String {
            switch self {
            case .connect: return "Connect Spotify"
            case .cancel: return "Cancel"
            case .disconnect: return "Disconnect"
            case .retryRemoval: return "Retry cleanup"
            case .retryRead: return "Retry Keychain"
            case .dismissNotice: return "Dismiss"
            case .check: return "Check status"
            case .like: return "Add to Liked Songs"
            }
        }
    }

    struct Row {
        let text: String
        let action: Action?
        var enabled = true
        var isSaved = false
    }

    private let model = SpotifyLibrarySession(transport: { try await SpotifyLibrarySource.network.data(for: $0) },
                                               store: SpotifyLibraryKeychain())
    private let clientIDKey = "spotifyLibraryClientID"
    private var sheet: NSAlert?
    private var auth: ASWebAuthenticationSession?
    private var anchor: NSWindow?
    private var exchange: Task<Void, Never>?
    private var attempt: UUID?
    private var connectionEditing: ((Bool) -> Void)?
    private var connectionError: String?
    private var connectRetryAt: Date?
    private var trackUnknown = false
    private var mockSaved: Set<String>?

    var selection: SpotifyLibrarySelection? { model.selection }
    var isConnecting: Bool { attempt != nil }
    var hasLibraryNotice: Bool { model.canRetryLoginRead || model.previousSaveNotice != nil }
    var onChange: (() -> Void)? {
        didSet { model.onChange = onChange }
    }

    private static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: SpotifyLibraryNoRedirects(), delegateQueue: nil)
    }()

    func enableMock() { mockSaved = [] }

    func panelOpened() {
        if mockSaved == nil { model.restoreOnce() }
    }

    func panelClosed() {
        model.update(track: nil)
        cancelConnection()
    }

    func update(track: SpotifyLibraryTrack?, changingTrack: Bool = false) {
        trackUnknown = changingTrack
        model.update(track: track)
        checkIfDue()
    }

    func checkIfDue() {
        if let connectRetryAt, Date() >= connectRetryAt { self.connectRetryAt = nil }
        if mockSaved == nil { model.checkIfDue() }
    }

    var panelNotice: String? { model.storageNotice ?? connectionError ?? model.connectionNotice }

    var accountRow: Row? {
        guard model.canDisconnect else { return nil }
        if model.canRetryRemoval {
            return Row(text: model.storageNotice ?? "Keychain cleanup pending", action: .retryRemoval)
        }
        if model.canRetryLoginRead {
            return Row(text: "Forget saved Spotify login", action: .disconnect)
        }
        let label = model.isRemembered ? "Spotify login remembered" : "Spotify connected for this run"
        return Row(text: model.storageNotice ?? label, action: .disconnect)
    }

    var row: Row {
        if attempt != nil {
            return Row(text: "Connecting to Spotify…", action: .cancel)
        }
        if let notice = model.previousSaveNotice {
            return Row(text: notice, action: .dismissNotice)
        }
        if model.canRetryLoginRead {
            return Row(text: model.storageNotice ?? "Couldn’t restore saved Spotify login", action: .retryRead)
        }
        if model.canRetryRemoval {
            return Row(text: "Spotify disconnected", action: nil)
        }
        guard let selection else {
            return Row(text: trackUnknown ? "Waiting for Spotify track…" : "Liked Songs unavailable for this item", action: nil)
        }
        if let mockSaved {
            return mockSaved.contains(selection.track.uri)
                ? Row(text: "Liked Songs", action: nil, isSaved: true)
                : Row(text: "Liked Songs", action: .like)
        }
        if connectRetryAt != nil { return Row(text: "Spotify rate limit · wait to retry", action: nil) }
        switch model.status {
        case .disconnected:
            return Row(text: connectionError ?? model.connectionNotice ?? "Liked Songs", action: model.canDisconnect ? nil : .connect)
        case .checking: return Row(text: "Checking Liked Songs…", action: nil)
        case .available: return Row(text: "Liked Songs", action: .like, enabled: !model.isChecking)
        case .liked: return Row(text: "Liked Songs", action: nil, isSaved: true)
        case .saving: return Row(text: "Adding to Liked Songs…", action: nil)
        case .rateLimited: return Row(text: "Spotify rate limit · wait to retry", action: nil)
        case .failed(let message): return Row(text: message, action: .check)
        }
    }

    func perform(_ action: Action, for drawnSelection: SpotifyLibrarySelection?, window: NSWindow?,
                 editing: @escaping (Bool) -> Void, verifyTrack: @escaping SpotifyLibrarySession.VerifyTrack) {
        if (action == .disconnect || action == .retryRemoval), accountRow?.action == action {
            connectionError = nil
            model.disconnect()
            return
        }
        guard row.action == action, row.enabled else { return }
        switch action {
        case .cancel:
            cancelConnection()
            return
        case .retryRead:
            model.retryLoginRead()
            checkIfDue()
            return
        case .dismissNotice:
            model.dismissPreviousSaveNotice()
            return
        default: break
        }
        guard let drawnSelection, drawnSelection == selection else { return }
        switch action {
        case .connect:
            if let window { connect(in: window, editing: editing) }
        case .check:
            model.checkIfDue(retry: true)
        case .like:
            if mockSaved != nil {
                mockSaved?.insert(drawnSelection.track.uri)
                onChange?()
            } else {
                model.like(drawnSelection, verifyTrack: verifyTrack)
            }
        case .cancel, .disconnect, .retryRemoval, .retryRead, .dismissNotice: break
        }
    }

    private func connect(in window: NSWindow, editing: @escaping (Bool) -> Void) {
        let id = UUID()
        let alert = NSAlert()
        alert.messageText = "Connect Spotify Liked Songs"
        alert.informativeText = """
        Register \(SpotifyLibraryAuthorization.redirectURI) in your Spotify Developer Dashboard. Enter the public App Client ID and use the account you use in Spotify.
        """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 26, width: 290, height: 24))
        field.placeholderString = "Spotify App Client ID"
        field.stringValue = UserDefaults.standard.string(forKey: clientIDKey) ?? ""
        field.setAccessibilityLabel("Spotify App Client ID")
        let remember = NSButton(checkboxWithTitle: "Remember this Spotify login on this Mac", target: nil, action: nil)
        remember.state = .off
        remember.frame = NSRect(x: 0, y: 0, width: 290, height: 22)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 290, height: 50))
        accessory.addSubview(field)
        accessory.addSubview(remember)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = field
        sheet = alert
        attempt = id
        connectionError = nil
        // Keep outside browser clicks from dismissing the panel during sign-in.
        connectionEditing = editing
        editing(true)
        onChange?()
        alert.beginSheetModal(for: window) { [weak self, weak window] result in
            guard let self, self.attempt == id else { return }
            self.sheet = nil
            guard result == .alertFirstButtonReturn, let window else {
                self.finishConnection()
                return
            }
            let clientID = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clientID.isEmpty, clientID.utf8.count <= 128,
                  clientID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                self.connectionError = "Enter a Spotify App Client ID"
                self.finishConnection()
                return
            }
            self.authorize(id: id, clientID: clientID, remember: remember.state == .on, in: window)
        }
    }

    private func authorize(id: UUID, clientID: String, remember: Bool, in window: NSWindow) {
        let authorization = SpotifyLibraryAuthorization(clientID: clientID, state: UUID().uuidString,
                                                         verifier: UUID().uuidString + UUID().uuidString)
        let auth = ASWebAuthenticationSession(url: authorization.url,
                                              callbackURLScheme: SpotifyLibraryAuthorization.callbackScheme) { [weak self] url, _ in
            Task { @MainActor in
                self?.completeBrowser(id: id, clientID: clientID, remember: remember, authorization: authorization, url: url)
            }
        }
        self.auth = auth
        anchor = window
        auth.presentationContextProvider = self
        auth.prefersEphemeralWebBrowserSession = true
        if !auth.start() {
            connectionError = "Couldn’t open Spotify sign-in"
            finishConnection()
        }
    }

    private func completeBrowser(id: UUID, clientID: String, remember: Bool,
                                 authorization: SpotifyLibraryAuthorization, url: URL?) {
        guard attempt == id else { return }
        auth = nil
        anchor = nil
        guard let url else {
            connectionError = "Spotify sign-in did not finish"
            finishConnection()
            return
        }
        exchange = Task { [weak self] in
            guard let self, self.attempt == id, !Task.isCancelled else { return }
            do {
                let request = try authorization.exchangeRequest(callback: url)
                try await model.connect(request: request, clientID: clientID, remember: remember)
                try Task.checkCancellation()
                UserDefaults.standard.set(clientID, forKey: clientIDKey)
            } catch {
                guard attempt == id, !Task.isCancelled else { return }
                switch error as? SpotifyLibraryError {
                case .authorizationDenied, .forbidden: connectionError = "Spotify library permission was declined"
                case .invalidClient: connectionError = "Check the Spotify App Client ID"
                case .rateLimited(let delay): connectRetryAt = Date().addingTimeInterval(delay)
                default: connectionError = "Spotify sign-in failed"
                }
            }
            guard attempt == id else { return }
            finishConnection()
            checkIfDue()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    private func cancelConnection() {
        guard attempt != nil else { return }
        attempt = nil
        exchange?.cancel()
        auth?.cancel()
        if let window = sheet?.window, let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .cancel)
        }
        finishConnection()
    }

    private func finishConnection() {
        attempt = nil
        sheet = nil
        auth = nil
        anchor = nil
        exchange = nil
        connectionEditing?(false)
        connectionEditing = nil
        onChange?()
    }
}

@MainActor
private struct SpotifyLibraryKeychain: SpotifyLibraryLoginStore {
    private let rememberedKey = "spotifyLibraryRememberedOnThisMac"
    private let cleanupPending = "cleanupPending"
    // This marker belongs to the per-user login, like the Keychain item.
    private let pendingURL = FreeDeskPaths(home: FileManager.default.homeDirectoryForCurrentUser)
        .supportDirectory.appendingPathComponent("spotify-login-removal-pending")
    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.freedesk.spotify.liked-songs",
            kSecAttrAccount as String: "spotify-library-login",
        ]
    }

    var removalPending: Bool {
        get throws {
            if UserDefaults.standard.string(forKey: rememberedKey) == cleanupPending { return true }
            do {
                _ = try FileManager.default.attributesOfItem(atPath: pendingURL.path)
                return true
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return false
            }
        }
    }

    func load() throws -> SpotifyLibraryRememberedLogin? {
        guard UserDefaults.standard.object(forKey: rememberedKey) as? Bool == true else { return nil }
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            UserDefaults.standard.removeObject(forKey: rememberedKey)
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError() }
        return try JSONDecoder().decode(SpotifyLibraryRememberedLogin.self, from: data)
    }

    func save(_ login: SpotifyLibraryRememberedLogin) throws {
        guard try !removalPending else { throw StorageError() }
        let attributes = [kSecValueData as String: try JSONEncoder().encode(login)]
        let updated = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        let status = updated == errSecItemNotFound
            ? SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil)
            : updated
        guard status == errSecSuccess else { throw StorageError() }
        UserDefaults.standard.set(true, forKey: rememberedKey)
    }

    func disableRestore() {
        UserDefaults.standard.set(cleanupPending, forKey: rememberedKey)
    }

    func beginRemoval() throws {
        try FileManager.default.createDirectory(at: pendingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: pendingURL, options: .atomic)
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError() }
        do {
            try FileManager.default.removeItem(at: pendingURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // There may be no marker if writing it failed.
        } catch {
            throw SpotifyLibraryLoginRemovalError.cleanupRecord
        }
        UserDefaults.standard.removeObject(forKey: rememberedKey)
    }

    private struct StorageError: Error {}
}

private final class SpotifyLibraryNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
