import AppKit
import AuthenticationServices
import FreeDeskCore

@MainActor
final class SpotifyLibrarySource: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Action: Equatable {
        case connect, check, like

        var title: String {
            switch self {
            case .connect: return "Connect Spotify"
            case .check: return "Check status"
            case .like: return "Like"
            }
        }
    }

    struct Row {
        let text: String
        let action: Action?
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
        let token_type: String
    }

    private struct Session {
        let clientID: String
        let accessToken: String
        let refreshToken: String?
        let expiry: Date
    }

    private let clientIDKey = "spotifyLibraryClientID"
    private var session: Session?
    private var auth: ASWebAuthenticationSession?
    private var anchor: NSWindow?
    private var setupOpen = false
    private var work: Task<Void, Never>?
    private var saved: Bool?
    private var checkedUntil = Date.distantPast
    private var retryAt = Date.distantPast
    private var libraryError: String?
    private var connectionError: String?
    private var saving: SpotifyLibrarySelection?
    private var mockSaved: Set<String>?

    private(set) var selection: SpotifyLibrarySelection?
    var onChange: (() -> Void)?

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

    func update(track: SpotifyLibraryTrack?) {
        if selection?.track != track {
            selection = track.map(SpotifyLibrarySelection.init(track:))
            saved = nil
            libraryError = nil
            checkedUntil = .distantPast
        }
        checkIfDue()
    }

    var row: Row {
        guard let selection else { return Row(text: "Liked Songs unavailable for this item", action: nil) }
        if let mockSaved {
            return mockSaved.contains(selection.track.uri)
                ? Row(text: "In Liked Songs", action: nil)
                : Row(text: "Liked Songs", action: .like)
        }
        if setupOpen || auth != nil { return Row(text: "Connecting to Spotify…", action: nil) }
        if Date() < retryAt { return Row(text: "Spotify rate limit · wait to retry", action: nil) }
        guard session != nil else {
            return Row(text: connectionError ?? "Liked Songs", action: work == nil ? .connect : nil)
        }
        if saving == selection { return Row(text: "Adding to Liked Songs…", action: nil) }
        if work != nil { return Row(text: "Checking Liked Songs…", action: nil) }
        if let libraryError { return Row(text: libraryError, action: .check) }
        if saved == true { return Row(text: "In Liked Songs", action: nil) }
        if saved == false { return Row(text: "Liked Songs", action: .like) }
        return Row(text: "Checking Liked Songs…", action: nil)
    }

    func perform(_ action: Action, for drawnSelection: SpotifyLibrarySelection, window: NSWindow?,
                 editing: @escaping (Bool) -> Void,
                 verifyTrack: @escaping @MainActor () async -> SpotifyLibraryTrack?) {
        guard drawnSelection == selection, row.action == action else { return }
        switch action {
        case .connect:
            if let window { connect(in: window, editing: editing) }
        case .check:
            libraryError = nil
            checkedUntil = .distantPast
            checkIfDue()
        case .like:
            if mockSaved != nil {
                mockSaved?.insert(drawnSelection.track.uri)
                onChange?()
            } else {
                run(for: drawnSelection, savingWith: verifyTrack)
            }
        }
    }

    func checkIfDue() {
        guard let selection, mockSaved == nil, session != nil, work == nil,
              libraryError == nil, Date() >= max(checkedUntil, retryAt) else { return }
        run(for: selection)
    }

    private func run(for target: SpotifyLibrarySelection,
                     savingWith verifyTrack: (@MainActor () async -> SpotifyLibraryTrack?)? = nil) {
        if verifyTrack != nil { saving = target }
        work = Task { [weak self] in
            guard let self else { return }
            defer {
                saving = nil
                work = nil
                checkIfDue()
                onChange?()
            }
            do {
                let token = try await accessToken()
                if let verifyTrack {
                    guard target == selection else { return }
                    let verified = await verifyTrack()
                    guard target.maySave(current: selection, verified: verified) else {
                        if target == selection { libraryError = "Couldn’t verify current song" }
                        return
                    }
                    let save = SpotifyLibraryRequest.save.request(track: target.track, token: token)
                    let (_, response) = try await Self.network.data(for: save)
                    try SpotifyLibraryRequest.validate(response, expectedStatus: 200)
                }
                guard target == selection else { return }
                let check = SpotifyLibraryRequest.check.request(track: target.track, token: token)
                let (data, response) = try await Self.network.data(for: check)
                let isSaved = try SpotifyLibraryRequest.checkResponse(data, response)
                guard target == selection else { return }
                saved = isSaved
                checkedUntil = Date().addingTimeInterval(60)
                if verifyTrack != nil, !isSaved { libraryError = "Spotify hasn’t confirmed the save" }
            } catch {
                switch error as? SpotifyLibraryError {
                case .unauthorized, .forbidden:
                    session = nil
                    connectionError = "Library access denied"
                case .rateLimited(let delay):
                    retryAt = Date().addingTimeInterval(delay)
                default:
                    if target == selection {
                        libraryError = verifyTrack == nil ? "Couldn’t check Liked Songs" : "Couldn’t confirm the save"
                    }
                }
            }
        }
        onChange?()
    }

    private func connect(in window: NSWindow, editing: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Connect Spotify Liked Songs"
        alert.informativeText = """
        Register \(SpotifyLibraryAuthorization.redirectURI) as a redirect URI in your Spotify Developer Dashboard. Paste the App Client ID below and continue with the account you use in Spotify.
        """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 290, height: 24))
        field.placeholderString = "Spotify App Client ID"
        field.stringValue = UserDefaults.standard.string(forKey: clientIDKey) ?? ""
        field.setAccessibilityLabel("Spotify App Client ID")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        setupOpen = true
        editing(true)
        onChange?()
        alert.beginSheetModal(for: window) { [weak self, weak window] result in
            editing(false)
            guard let self else { return }
            self.setupOpen = false
            defer { self.onChange?() }
            guard result == .alertFirstButtonReturn, let window else { return }
            let clientID = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clientID.isEmpty, clientID.utf8.count <= 128,
                  clientID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                self.connectionError = "Enter a Spotify App Client ID"
                return
            }
            self.authorize(clientID: clientID, in: window)
        }
    }

    private func authorize(clientID: String, in window: NSWindow) {
        let authorization = SpotifyLibraryAuthorization(clientID: clientID, state: UUID().uuidString,
                                                         verifier: UUID().uuidString + UUID().uuidString)
        let auth = ASWebAuthenticationSession(url: authorization.url,
                                              callbackURLScheme: SpotifyLibraryAuthorization.callbackScheme) { [weak self] url, _ in
            Task { @MainActor in
                guard let self else { return }
                self.auth = nil
                self.anchor = nil
                defer {
                    self.checkIfDue()
                    self.onChange?()
                }
                guard let url else {
                    self.connectionError = "Spotify sign-in did not finish"
                    return
                }
                // Keep other Connect clicks disabled during the exchange.
                self.setupOpen = true
                defer { self.setupOpen = false }
                do {
                    let request = try authorization.exchangeRequest(callback: url)
                    self.session = try await self.exchange(request, clientID: clientID)
                    UserDefaults.standard.set(clientID, forKey: self.clientIDKey)
                    self.connectionError = nil
                    self.libraryError = nil
                    self.saved = nil
                    self.checkedUntil = .distantPast
                } catch SpotifyLibraryError.authorizationDenied, SpotifyLibraryError.forbidden {
                    self.connectionError = "Library access denied"
                } catch SpotifyLibraryError.rateLimited(let delay) {
                    self.retryAt = Date().addingTimeInterval(delay)
                } catch {
                    self.connectionError = "Spotify sign-in failed"
                }
            }
        }
        self.auth = auth
        anchor = window
        auth.presentationContextProvider = self
        auth.prefersEphemeralWebBrowserSession = true
        if !auth.start() {
            self.auth = nil
            anchor = nil
            connectionError = "Couldn’t open Spotify sign-in"
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    private func accessToken() async throws -> String {
        guard let session else { throw SpotifyLibraryError.unauthorized }
        if session.expiry.timeIntervalSinceNow > 30 { return session.accessToken }
        guard let refreshToken = session.refreshToken else { throw SpotifyLibraryError.unauthorized }
        let request = SpotifyLibraryAuthorization.refreshRequest(clientID: session.clientID, refreshToken: refreshToken)
        do {
            let refreshed = try await exchange(request, clientID: session.clientID, previousRefreshToken: refreshToken)
            self.session = refreshed
            return refreshed.accessToken
        } catch SpotifyLibraryError.http(400) {
            throw SpotifyLibraryError.unauthorized
        }
    }

    private func exchange(_ request: URLRequest, clientID: String, previousRefreshToken: String? = nil) async throws -> Session {
        let (data, response) = try await Self.network.data(for: request)
        try SpotifyLibraryRequest.validate(response, expectedStatus: 200)
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard !token.access_token.isEmpty, token.token_type.lowercased() == "bearer", token.expires_in > 0 else {
            throw SpotifyLibraryError.invalidResponse
        }
        if let scope = token.scope {
            let granted = Set(scope.split(separator: " ").map(String.init))
            guard granted.isSuperset(of: SpotifyLibraryAuthorization.scopes) else { throw SpotifyLibraryError.forbidden }
        } else if previousRefreshToken == nil {
            throw SpotifyLibraryError.invalidResponse
        }
        return Session(clientID: clientID, accessToken: token.access_token,
                       refreshToken: token.refresh_token ?? previousRefreshToken,
                       expiry: Date().addingTimeInterval(TimeInterval(token.expires_in)))
    }
}

private final class SpotifyLibraryNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
