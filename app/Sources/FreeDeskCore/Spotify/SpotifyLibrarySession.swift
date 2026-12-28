import Foundation

public struct SpotifyLibraryRememberedLogin: Codable, Equatable, Sendable {
    public let clientID: String
    public let refreshToken: String

    public init(clientID: String, refreshToken: String) {
        self.clientID = clientID
        self.refreshToken = refreshToken
    }
}

@MainActor
public protocol SpotifyLibraryLoginStore {
    var removalPending: Bool { get throws }
    func load() throws -> SpotifyLibraryRememberedLogin?
    func save(_ login: SpotifyLibraryRememberedLogin) throws
    /// Disable restoration and record pending cleanup independently of the marker file.
    func disableRestore()
    /// Write the additional removal marker when the support folder allows it.
    func beginRemoval() throws
    /// Clear the pending record only after the credential is gone.
    func remove() throws
}

public enum SpotifyLibraryLoginRemovalError: Error {
    case cleanupRecord
}

@MainActor
public final class SpotifyLibrarySession {
    public typealias Transport = @MainActor (URLRequest) async throws -> (Data, URLResponse)
    public typealias VerifyTrack = @MainActor () async -> SpotifyLibraryTrack?

    public enum Status: Equatable {
        case disconnected, checking, available, liked, saving, rateLimited
        case failed(String)
    }

    private struct Token: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
        let token_type: String
    }

    private struct Account {
        let clientID: String
        var accessToken: String?
        var expiry = Date.distantPast
        var refreshToken: String?
    }

    private let send: Transport
    private let store: any SpotifyLibraryLoginStore
    private let now: () -> Date
    private var account: Account?
    private var work: Task<Void, Never>?
    private var restoreAttempted = false
    private var saved: Bool?
    private var checkedUntil = Date.distantPast
    private var retryAt: Date?
    private var saving: SpotifyLibrarySelection?
    private var trackError: String?
    private var accountError: String?
    private var needsKeychainCleanup = false

    public private(set) var selection: SpotifyLibrarySelection?
    public private(set) var connectionNotice: String?
    public private(set) var storageNotice: String?
    public private(set) var previousSaveNotice: String?
    public private(set) var isRemembered = false
    public private(set) var canRetryLoginRead = false
    public var canRetryRemoval: Bool { needsKeychainCleanup }
    public var isConnected: Bool { account != nil }
    public var isChecking: Bool { work != nil }
    public var canDisconnect: Bool { isConnected || needsKeychainCleanup || canRetryLoginRead }
    public var isRateLimited: Bool { retryAt != nil }
    public var onChange: (() -> Void)?

    public init(transport: @escaping Transport, store: any SpotifyLibraryLoginStore, now: @escaping () -> Date = Date.init) {
        self.send = transport
        self.store = store
        self.now = now
    }

    public func restoreOnce() {
        guard !restoreAttempted else { return }
        restoreAttempted = true
        restoreLogin()
    }

    public func retryLoginRead() {
        guard canRetryLoginRead else { return }
        restoreLogin()
    }

    private func restoreLogin() {
        canRetryLoginRead = false
        storageNotice = nil
        defer { onChange?() }
        do {
            if try store.removalPending {
                needsKeychainCleanup = true
                storageNotice = "Spotify disconnected. Keychain cleanup pending."
                return
            }
            guard let login = try store.load() else { return }
            account = Account(clientID: login.clientID, refreshToken: login.refreshToken)
            isRemembered = true
        } catch {
            canRetryLoginRead = true
            storageNotice = "Couldn’t restore saved Spotify login"
        }
    }

    public func connect(request: URLRequest, clientID: String, remember: Bool) async throws {
        let account = try await exchange(request, clientID: clientID)
        try Task.checkCancellation()
        self.account = account
        connectionNotice = nil
        accountError = nil
        resetTrackStatus()
        if remember {
            if let refreshToken = account.refreshToken {
                persist(.init(clientID: clientID, refreshToken: refreshToken))
            } else {
                storageNotice = "Spotify didn’t provide a login to remember"
            }
        }
        onChange?()
    }

    public func disconnect() {
        clearAccount()
        connectionNotice = nil
        previousSaveNotice = nil
        onChange?()
    }

    public func dismissPreviousSaveNotice() {
        previousSaveNotice = nil
        onChange?()
    }

    private func clearAccount() {
        work?.cancel()
        work = nil
        saving = nil
        account = nil
        accountError = nil
        resetTrackStatus()
        storageNotice = nil
        guard isRemembered || needsKeychainCleanup || canRetryLoginRead else { return }
        isRemembered = false
        canRetryLoginRead = false
        needsKeychainCleanup = true
        store.disableRestore()
        // The preference already prevents restoration if the marker cannot be written.
        try? store.beginRemoval()
        do {
            try store.remove()
            needsKeychainCleanup = false
        } catch SpotifyLibraryLoginRemovalError.cleanupRecord {
            storageNotice = "Spotify login removed. Cleanup record remains."
        } catch {
            storageNotice = "Couldn’t remove Spotify login from Keychain"
        }
    }

    public func update(track: SpotifyLibraryTrack?) {
        guard selection?.track != track else { return }
        selection = track.map(SpotifyLibrarySelection.init(track:))
        resetTrackStatus()
    }

    private func resetTrackStatus() {
        checkedUntil = .distantPast
        saved = nil
        trackError = nil
    }

    public var status: Status {
        if isRateLimited { return .rateLimited }
        guard isConnected else { return .disconnected }
        if let error = accountError { return .failed(error) }
        if saving != nil, saving == selection { return .saving }
        if let error = trackError { return .failed(error) }
        if let saved { return saved ? .liked : .available }
        return .checking
    }

    @discardableResult
    public func checkIfDue(retry: Bool = false) -> Task<Void, Never>? {
        if let retryAt, now() < retryAt { return nil }
        // Only the normal check path may leave the cooldown. An add must not
        // use old readback in the interval between expiry and the next poll.
        let cooldownEnded = retryAt != nil
        retryAt = nil
        defer {
            if cooldownEnded, work == nil { onChange?() }
        }
        guard let selection, isConnected, work == nil else { return nil }
        if retry {
            trackError = nil
            accountError = nil
            checkedUntil = .distantPast
        }
        guard trackError == nil, accountError == nil, now() >= checkedUntil else { return nil }
        return run(for: selection)
    }

    @discardableResult
    public func like(_ target: SpotifyLibrarySelection, verifyTrack: @escaping VerifyTrack) -> Task<Void, Never>? {
        guard target == selection, status == .available, work == nil else { return nil }
        previousSaveNotice = nil
        return run(for: target, verifyTrack: verifyTrack)
    }

    private func run(for target: SpotifyLibrarySelection, verifyTrack: VerifyTrack? = nil) -> Task<Void, Never> {
        if verifyTrack != nil { saving = target }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    work = nil
                    saving = nil
                    onChange?()
                }
            }
            do {
                // Share the recovery budget between the PUT and its confirmation.
                var refreshedAfter401 = false
                var token = try await accessToken()
                if let verifyTrack {
                    do {
                        try await write(target, token: token, verifyTrack: verifyTrack)
                    } catch SpotifyLibraryError.unauthorized {
                        try requireCurrent(target)
                        refreshedAfter401 = true
                        token = try await accessToken(forceRefresh: true)
                        try await write(target, token: token, verifyTrack: verifyTrack)
                    }
                }
                do {
                    try await check(target, token: token, afterSave: verifyTrack != nil)
                } catch SpotifyLibraryError.unauthorized where !refreshedAfter401 {
                    try requireCurrent(target)
                    token = try await accessToken(forceRefresh: true)
                    try await check(target, token: token, afterSave: verifyTrack != nil)
                }
            } catch {
                if !Task.isCancelled { handle(error, for: target, wasSaving: verifyTrack != nil) }
            }
        }
        work = task
        onChange?()
        return task
    }

    private func requireCurrent(_ target: SpotifyLibrarySelection) throws {
        try Task.checkCancellation()
        guard target == selection else { throw CancellationError() }
    }

    private func write(_ target: SpotifyLibrarySelection, token: String, verifyTrack: VerifyTrack) async throws {
        try requireCurrent(target)
        let verified = await verifyTrack()
        try requireCurrent(target)
        guard target.maySave(current: selection, verified: verified) else {
            trackError = "Couldn’t verify current song"
            if verified != nil { previousSaveNotice = "Previous Like wasn’t confirmed" }
            throw CancellationError()
        }
        let (_, response) = try await send(SpotifyLibraryRequest.save.request(track: target.track, token: token))
        try SpotifyLibraryRequest.validate(response, expectedStatus: 200)
    }

    private func check(_ target: SpotifyLibrarySelection, token: String, afterSave: Bool) async throws {
        try requireCurrent(target)
        let (data, response) = try await send(SpotifyLibraryRequest.check.request(track: target.track, token: token))
        let isSaved = try SpotifyLibraryRequest.checkResponse(data, response)
        try requireCurrent(target)
        saved = isSaved
        checkedUntil = now().addingTimeInterval(60)
        if afterSave, !isSaved { trackError = "Spotify hasn’t confirmed the save" }
    }

    private func handle(_ error: Error, for target: SpotifyLibrarySelection, wasSaving: Bool) {
        if wasSaving, target != selection { previousSaveNotice = "Previous Like wasn’t confirmed" }
        switch error {
        case is CancellationError:
            break
        case SpotifyLibraryError.unauthorized, SpotifyLibraryError.invalidGrant:
            clearAccount()
            connectionNotice = "Connect Spotify again"
            onChange?()
        case SpotifyLibraryError.forbidden:
            accountError = "Check Spotify User Management"
        case SpotifyLibraryError.invalidClient:
            accountError = "Check the Spotify App Client ID"
        case SpotifyLibraryError.rateLimited(let delay):
            retryAt = now().addingTimeInterval(delay)
            if wasSaving, target == selection { resetTrackStatus() }
        default:
            if target == selection {
                trackError = wasSaving ? "Couldn’t confirm the save" : "Couldn’t check Liked Songs"
            }
        }
    }

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        try Task.checkCancellation()
        guard let account else { throw SpotifyLibraryError.unauthorized }
        if !forceRefresh, let token = account.accessToken, account.expiry.timeIntervalSince(now()) > 30 { return token }
        guard let refreshToken = account.refreshToken else { throw SpotifyLibraryError.unauthorized }
        // A failed refresh after a 401 must not leave the rejected access token reusable.
        self.account?.accessToken = nil
        let request = SpotifyLibraryAuthorization.refreshRequest(clientID: account.clientID, refreshToken: refreshToken)
        let refreshed = try await exchange(request, clientID: account.clientID, previousRefreshToken: refreshToken)
        try Task.checkCancellation()
        self.account = refreshed
        if isRemembered, let replacement = refreshed.refreshToken,
           replacement != refreshToken || storageNotice != nil {
            persist(.init(clientID: account.clientID, refreshToken: replacement))
        }
        guard let token = refreshed.accessToken else { throw SpotifyLibraryError.invalidResponse }
        return token
    }

    private func exchange(_ request: URLRequest, clientID: String, previousRefreshToken: String? = nil) async throws -> Account {
        struct OAuthError: Decodable { let error: String }
        let (data, response) = try await send(request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 400 || status == 401 {
            switch (try? JSONDecoder().decode(OAuthError.self, from: data))?.error {
            case "invalid_grant": throw SpotifyLibraryError.invalidGrant
            case "invalid_client": throw SpotifyLibraryError.invalidClient
            default: throw SpotifyLibraryError.http(status)
            }
        }
        try SpotifyLibraryRequest.validate(response, expectedStatus: 200)
        let token = try JSONDecoder().decode(Token.self, from: data)
        guard !token.access_token.isEmpty, token.token_type.lowercased() == "bearer", token.expires_in > 0 else {
            throw SpotifyLibraryError.invalidResponse
        }
        if let scope = token.scope {
            let granted = Set(scope.split(separator: " ").map(String.init))
            guard granted.isSuperset(of: SpotifyLibraryAuthorization.scopes) else { throw SpotifyLibraryError.forbidden }
        } else if previousRefreshToken == nil {
            throw SpotifyLibraryError.invalidResponse
        }
        let replacement = token.refresh_token.flatMap { $0.isEmpty ? nil : $0 }
        return Account(clientID: clientID, accessToken: token.access_token,
                       expiry: now().addingTimeInterval(TimeInterval(token.expires_in)),
                       refreshToken: replacement ?? previousRefreshToken)
    }

    private func persist(_ login: SpotifyLibraryRememberedLogin) {
        do {
            try store.save(login)
            isRemembered = true
            storageNotice = nil
        } catch {
            storageNotice = "Couldn’t save Spotify login to Keychain"
        }
    }
}
