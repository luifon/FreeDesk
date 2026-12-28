import Foundation
import Testing
@testable import FreeDeskCore

@MainActor
@Suite("Spotify library session")
struct SpotifyLibrarySessionTests {
    @Test("401 during confirmation refreshes once and does not repeat the successful add")
    func confirmationUnauthorized() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.replies = [.init(200), .init(401), .token("new"), .init(200, "[true]")]
        await fixture.like()
        #expect(fixture.methods == ["PUT", "GET", "POST", "GET"])
        #expect(fixture.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer new")
        #expect(fixture.session.status == .liked)
        #expect(fixture.stored == nil)
        #expect(fixture.saveCount == 0)
        #expect(!fixture.store.optedIn)
        fixture.session.disconnect()
        #expect(fixture.store.removalAttempts == 0)
    }

    @Test("Two 401s stop retrying and clear remembered login")
    func repeatedUnauthorized() async throws {
        let fixture = Fixture()
        try await fixture.connect(remember: true)
        fixture.replies = [.init(401), .token("updated", refresh: "rotated"), .init(401)]
        await fixture.session.checkIfDue()?.value
        #expect(fixture.methods == ["GET", "POST", "GET"])
        #expect(fixture.session.status == .disconnected)
        #expect(fixture.session.connectionNotice == "Connect Spotify again")
        #expect(fixture.saveCount == 2)
        #expect(fixture.stored == nil)
    }

    @Test("A rejected add revalidates playback before the only allowed retry")
    func retryAfterTrackChange() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.replies = [.init(401), .token("new")]
        var verified = 0
        let selection = try #require(fixture.session.selection)
        await fixture.session.like(selection) {
            verified += 1
            return verified == 1 ? fixture.track : nil
        }?.value
        #expect(verified == 2)
        #expect(fixture.methods == ["PUT", "POST"])
        #expect(fixture.session.status == .failed("Couldn’t verify current song"))
    }

    @Test("Closure and reopen invalidate an in-flight selection, including the same song")
    func reopen() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        fixture.replies = [.init(200, "[true]")]
        let first = fixture.session.selection
        fixture.beforeReply = { [unowned fixture] _ in
            fixture.session.update(track: nil)
            fixture.session.update(track: fixture.track)
        }
        await fixture.session.checkIfDue()?.value
        #expect(fixture.session.selection != first)
        #expect(fixture.session.status == .checking)
        fixture.beforeReply = nil
        await fixture.check()
        fixture.replies = []
        let selection = try #require(fixture.session.selection)
        await fixture.session.like(selection) {
            fixture.session.update(track: nil)
            fixture.session.update(track: fixture.track)
            return fixture.track
        }?.value
        #expect(fixture.requests.isEmpty)
        #expect(fixture.session.previousSaveNotice == "Previous Like wasn’t confirmed")
    }

    @Test("Periodic reads preserve confirmed status, then honor Retry-After")
    func delayedCheck() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check(saved: true)
        fixture.clock.addTimeInterval(60)
        fixture.replies = [.init(429, retryAfter: "45")]
        fixture.beforeReply = { [unowned fixture] _ in #expect(fixture.session.status == .liked) }
        await fixture.session.checkIfDue()?.value
        #expect(fixture.session.status == .rateLimited)
        fixture.clock.addTimeInterval(44)
        #expect(fixture.session.checkIfDue() == nil)
        fixture.clock.addTimeInterval(1)
        fixture.beforeReply = nil
        await fixture.check(saved: true)
        #expect(fixture.session.status == .liked)
    }

    @Test("Reopened and changed tracks show saved only after their own readback")
    func savedStatusOnOpenAndTrackChange() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        fixture.session.update(track: nil)
        fixture.session.update(track: fixture.track)
        #expect(fixture.session.status == .checking)
        await fixture.check(saved: true)
        #expect(fixture.session.status == .liked)

        let nextTrack = try #require(SpotifyLibraryTrack(uri: "spotify:track:0000000000000000000002"))
        fixture.session.update(track: nextTrack)
        #expect(fixture.session.status == .checking)
        await fixture.check(saved: true)
        #expect(fixture.session.status == .liked)

        let selection = try #require(fixture.session.selection)
        #expect(fixture.session.like(selection) { nextTrack } == nil)
        #expect(fixture.methods == ["GET"])
    }

    @Test("A successful PUT with a negative verification stays unconfirmed")
    func unconfirmedSave() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.replies = [.init(200), .init(200, "[false]")]
        await fixture.like()
        #expect(fixture.session.status == .failed("Spotify hasn’t confirmed the save"))
        fixture.replies = [.init(200, "[true]")]
        await fixture.session.checkIfDue(retry: true)?.value
        #expect(fixture.methods == ["GET"])
        #expect(fixture.session.status == .liked)
    }

    @Test("Expired Retry-After keeps add blocked until polling confirms the track")
    func rateLimitExpiryBeforePoll() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.clock.addTimeInterval(60)
        fixture.replies = [.init(429, retryAfter: "45"), .init(200, "[false]")]
        await fixture.session.checkIfDue()?.value
        fixture.clock.addTimeInterval(45)
        let selection = try #require(fixture.session.selection)
        #expect(fixture.session.status == .rateLimited)
        #expect(fixture.session.like(selection) { fixture.track } == nil)
        #expect(fixture.methods == ["GET"])

        let poll = fixture.session.checkIfDue()
        #expect(fixture.session.isChecking)
        #expect(fixture.session.like(selection) { fixture.track } == nil)
        await poll?.value
        #expect(fixture.session.status == .available)
        #expect(fixture.methods == ["GET", "GET"])
    }

    @Test("Invalid client and library 403 retain stored login; invalid grant clears it")
    func authorizationFailures() async throws {
        let fixture = Fixture()
        try await fixture.connect(remember: true)
        fixture.replies = [.init(401), .init(401, #"{"error":"invalid_client"}"#)]
        await fixture.session.checkIfDue()?.value
        #expect(fixture.session.status == .failed("Check the Spotify App Client ID"))
        #expect(fixture.stored?.refreshToken == "refresh")
        fixture.replies = [.token("new"), .init(403)]
        await fixture.session.checkIfDue(retry: true)?.value
        #expect(fixture.session.status == .failed("Check Spotify User Management"))
        #expect(fixture.stored?.refreshToken == "refresh")
        fixture.replies = [.init(401), .init(400, #"{"error":"invalid_grant"}"#)]
        await fixture.session.checkIfDue(retry: true)?.value
        #expect(fixture.session.status == .disconnected)
        #expect(fixture.stored == nil)
    }

    @Test("Disconnect drops late refresh replies and prevents credential recreation")
    func disconnect() async throws {
        let fixture = Fixture()
        try await fixture.connect(remember: true)
        fixture.replies = [.init(401), .token("new", refresh: "rotated")]
        fixture.beforeReply = { [unowned fixture] request in
            if request.httpMethod == "POST" { fixture.session.disconnect() }
        }
        await fixture.session.checkIfDue()?.value
        #expect(fixture.methods == ["GET", "POST"])
        #expect(fixture.stored == nil)
        #expect(fixture.saveCount == 1)
        #expect(fixture.session.status == .disconnected)
    }

    @Test("Remembered login restores with a refresh and disconnect retries a failed removal")
    func restoreAndRemove() async {
        let fixture = Fixture()
        fixture.store.login = .init(clientID: "test-client", refreshToken: "remembered")
        fixture.store.optedIn = true
        fixture.session.restoreOnce()
        fixture.session.update(track: fixture.track)
        fixture.replies = [.token("new"), .init(200, "[false]")]
        await fixture.session.checkIfDue()?.value
        #expect(fixture.methods == ["POST", "GET"])
        #expect(fixture.session.isRemembered)
        #expect(fixture.session.status == .available)
        fixture.store.failRemoval = true
        fixture.session.disconnect()
        #expect(fixture.session.status == .disconnected)
        #expect(fixture.session.canDisconnect)
        #expect(fixture.session.storageNotice != nil)
        #expect(fixture.stored != nil)

        let restarted = Fixture(store: fixture.store)
        restarted.session.restoreOnce()
        restarted.session.update(track: restarted.track)
        #expect(restarted.session.status == .disconnected)
        #expect(restarted.session.canRetryRemoval)
        #expect(restarted.session.storageNotice != nil)
        #expect(restarted.session.checkIfDue() == nil)
        #expect(restarted.requests.isEmpty)
        #expect(fixture.store.loadCount == 1)

        fixture.store.failRemoval = false
        restarted.session.disconnect()
        #expect(!restarted.session.canDisconnect)
        #expect(restarted.session.storageNotice == nil)
        #expect(restarted.stored == nil)
        #expect(!fixture.store.markerExists)
        #expect(!fixture.store.removalRequested)
        let afterCleanup = Fixture(store: fixture.store)
        afterCleanup.session.restoreOnce()
        #expect(afterCleanup.session.status == .disconnected)
        #expect(!afterCleanup.session.canRetryRemoval)
    }

    @Test("Invalid grant also records cleanup before a failed removal")
    func invalidGrantWithFailedRemoval() async {
        let fixture = Fixture()
        fixture.store.login = .init(clientID: "test-client", refreshToken: "remembered")
        fixture.store.optedIn = true
        fixture.store.failRemoval = true
        fixture.session.restoreOnce()
        fixture.session.update(track: fixture.track)
        fixture.replies = [.init(400, #"{"error":"invalid_grant"}"#)]
        await fixture.session.checkIfDue()?.value
        #expect(fixture.store.markerExists)
        #expect(fixture.stored != nil)
        let restarted = Fixture(store: fixture.store)
        restarted.session.restoreOnce()
        #expect(restarted.session.canRetryRemoval)
        #expect(!restarted.session.isConnected)
        #expect(fixture.store.loadCount == 1)
    }

    @Test("Keychain read can be retried without removing the remembered login")
    func retryRead() {
        let fixture = Fixture()
        fixture.store.login = .init(clientID: "test-client", refreshToken: "remembered")
        fixture.store.optedIn = true
        fixture.store.failRead = true
        fixture.session.restoreOnce()
        #expect(fixture.session.canRetryLoginRead)
        #expect(!fixture.session.canRetryRemoval)
        #expect(fixture.stored != nil)
        fixture.store.failRead = false
        fixture.session.retryLoginRead()
        #expect(!fixture.session.canRetryLoginRead)
        #expect(fixture.session.isConnected)
        #expect(fixture.session.storageNotice == nil)
    }

    @Test("Marker write failure disables restore and still attempts Keychain deletion", arguments: [false, true])
    func markerWriteFailure(failRemoval: Bool) async throws {
        let fixture = Fixture()
        try await fixture.connect(remember: true)
        #expect(fixture.store.optedIn)
        fixture.store.failMarkerWrite = true
        fixture.store.failRemoval = failRemoval
        fixture.session.disconnect()
        #expect(!fixture.store.optedIn)
        #expect(!fixture.store.markerExists)
        #expect(fixture.store.removalAttempts == 1)
        #expect(fixture.session.canRetryRemoval == failRemoval)
        #expect((fixture.stored != nil) == failRemoval)
        #expect(fixture.session.storageNotice == (failRemoval ? "Couldn’t remove Spotify login from Keychain" : nil))

        let restarted = Fixture(store: fixture.store)
        restarted.session.restoreOnce()
        restarted.session.update(track: restarted.track)
        #expect(restarted.session.status == .disconnected)
        #expect(restarted.session.canRetryRemoval == failRemoval)
        #expect(fixture.store.loadCount == 0)
        #expect(restarted.session.checkIfDue() == nil)
        if failRemoval {
            fixture.store.failRemoval = false
            restarted.session.disconnect()
            #expect(!restarted.session.canRetryRemoval)
            #expect(fixture.stored == nil)
        }
    }

    @Test("A marker cleanup failure reports that the Keychain login is already gone")
    func markerCleanupFailure() async throws {
        let fixture = Fixture()
        try await fixture.connect(remember: true)
        fixture.store.failMarkerCleanup = true
        fixture.session.disconnect()
        #expect(fixture.stored == nil)
        #expect(fixture.session.canRetryRemoval)
        #expect(fixture.session.storageNotice == "Spotify login removed. Cleanup record remains.")
        fixture.store.failMarkerCleanup = false
        fixture.session.disconnect()
        #expect(!fixture.session.canRetryRemoval)
        #expect(fixture.session.storageNotice == nil)
    }

    @Test("Marker read failure blocks restoration until retry")
    func markerReadFailure() {
        let fixture = Fixture()
        fixture.store.login = .init(clientID: "test-client", refreshToken: "remembered")
        fixture.store.optedIn = true
        fixture.store.failMarkerRead = true
        fixture.session.restoreOnce()
        #expect(fixture.session.status == .disconnected)
        #expect(fixture.session.canRetryLoginRead)
        #expect(fixture.store.loadCount == 0)
        fixture.store.failMarkerRead = false
        fixture.session.retryLoginRead()
        #expect(fixture.session.isConnected)
        #expect(fixture.store.loadCount == 1)
    }

    @Test("Forget removes a remembered credential even after reading it failed")
    func forgetAfterReadFailure() {
        let fixture = Fixture()
        fixture.store.login = .init(clientID: "test-client", refreshToken: "remembered")
        fixture.store.optedIn = true
        fixture.store.failRead = true
        fixture.session.restoreOnce()
        #expect(fixture.session.canRetryLoginRead)
        fixture.session.disconnect()
        #expect(!fixture.store.optedIn)
        #expect(!fixture.session.canRetryLoginRead)
        #expect(fixture.store.removalAttempts == 1)
        #expect(fixture.stored == nil)
    }

    @Test("A playback read of a new track keeps the unconfirmed notice through the panel update")
    func changedBeforePanelUpdate() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.replies = []
        let selection = try #require(fixture.session.selection)
        let next = try #require(SpotifyLibraryTrack(uri: "spotify:track:0000000000000000000002"))
        await fixture.session.like(selection) { next }?.value
        #expect(fixture.requests.isEmpty)
        fixture.session.update(track: next)
        #expect(fixture.session.status == .checking)
        #expect(fixture.session.previousSaveNotice == "Previous Like wasn’t confirmed")
    }

    @Test("Failed Keychain save leaves an in-memory login with a visible warning")
    func failedSave() async throws {
        let fixture = Fixture()
        fixture.store.failSave = true
        try await fixture.connect(remember: true)
        #expect(fixture.session.isConnected)
        #expect(!fixture.session.isRemembered)
        #expect(!fixture.store.optedIn)
        #expect(fixture.session.storageNotice != nil)
        #expect(fixture.stored == nil)
    }

    @Test("A rejected PUT refreshes and retries that URI once, then checks it")
    func rejectedPutThenSuccess() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.replies = [.init(401), .token("new"), .init(200), .init(200, "[true]")]
        await fixture.like()
        #expect(fixture.methods == ["PUT", "POST", "PUT", "GET"])
        #expect(fixture.requests.first?.url == fixture.requests.dropFirst(2).first?.url)
        #expect(fixture.session.status == .liked)
    }

    @Test("PUT failures never show a saved song or replay the add", arguments: [429, 503])
    func putFailure(_ status: Int) async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        fixture.replies = [.init(status, retryAfter: "45")]
        await fixture.like()
        let expected: SpotifyLibrarySession.Status = status == 429 ? .rateLimited : .failed("Couldn’t confirm the save")
        #expect(fixture.session.status == expected)
        #expect(fixture.methods == ["PUT"])
        if status == 429 {
            fixture.clock.addTimeInterval(44)
            #expect(fixture.session.checkIfDue() == nil)
            fixture.clock.addTimeInterval(1)
        }
        fixture.replies = [.init(200, "[true]")]
        await fixture.session.checkIfDue(retry: true)?.value
        #expect(fixture.methods == ["GET"])
        #expect(fixture.session.status == .liked)
    }

    @Test("Refresh failures keep the remembered login available for retry", arguments: [429, 503])
    func refreshFailure(_ status: Int) async throws {
        let fixture = Fixture()
        try await fixture.connect(remember: true)
        fixture.replies = [.init(401), .init(status, retryAfter: "15")]
        await fixture.session.checkIfDue()?.value
        #expect(fixture.methods == ["GET", "POST"])
        #expect(fixture.stored?.refreshToken == "refresh")
        #expect(fixture.session.isConnected)
        if status == 429 {
            #expect(fixture.session.status == .rateLimited)
            #expect(fixture.session.checkIfDue(retry: true) == nil)
            fixture.clock.addTimeInterval(15)
        } else {
            #expect(fixture.session.status == .failed("Couldn’t check Liked Songs"))
        }
        fixture.replies = [.token("new"), .init(200, "[false]")]
        await fixture.session.checkIfDue(retry: true)?.value
        #expect(fixture.methods == ["POST", "GET"])
        #expect(fixture.session.status == .available)
    }

    @Test("Canceled authorization exchange never connects or saves a login")
    func canceledExchange() async {
        let fixture = Fixture()
        fixture.beforeReply = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let exchange = Task { try await fixture.connect(remember: true) }
        await #expect(throws: CancellationError.self) { try await exchange.value }
        #expect(fixture.methods == ["POST"])
        #expect(fixture.session.status == .disconnected)
        #expect(fixture.saveCount == 0)
    }

    @Test("An add interrupted by a track change leaves a notice for the old song")
    func changedDuringPut() async throws {
        let fixture = Fixture()
        try await fixture.connect()
        await fixture.check()
        let next = try #require(SpotifyLibraryTrack(uri: "spotify:track:0000000000000000000002"))
        fixture.replies = [.init(200)]
        fixture.beforeReply = { [unowned fixture] _ in fixture.session.update(track: next) }
        await fixture.like()
        #expect(fixture.methods == ["PUT"])
        #expect(fixture.session.selection?.track == next)
        #expect(fixture.session.previousSaveNotice == "Previous Like wasn’t confirmed")
        #expect(fixture.session.status == .checking)
        fixture.session.dismissPreviousSaveNotice()
        #expect(fixture.session.previousSaveNotice == nil)
    }

    private struct Reply {
        let status: Int
        let data: Data
        let headers: [String: String]

        init(_ status: Int, _ body: String = "", retryAfter: String? = nil) {
            self.status = status
            data = Data(body.utf8)
            headers = retryAfter.map { ["Retry-After": $0] } ?? [:]
        }

        static func token(_ access: String, refresh: String? = nil) -> Self {
            let replacement = refresh.map { ",\"refresh_token\":\"\($0)\"" } ?? ""
            return .init(200, """
                {"access_token":"\(access)","token_type":"Bearer","expires_in":3600,"scope":"user-library-read user-library-modify"\(replacement)}
                """)
        }
    }

    @MainActor
    private final class Fixture {
        let track = SpotifyLibraryTrack(uri: "spotify:track:0000000000000000000001")!
        var clock = Date(timeIntervalSince1970: 1000)
        var requests: [URLRequest] = []
        var replies: [Reply] = [] { didSet { requests = [] } }
        var beforeReply: ((URLRequest) -> Void)?
        let store: MemoryStore
        var stored: SpotifyLibraryRememberedLogin? { store.login }
        var saveCount: Int { store.saveCount }
        lazy var session = SpotifyLibrarySession(transport: { [unowned self] request in
            let index = requests.count
            requests.append(request)
            guard replies.indices.contains(index), let url = request.url else {
                Issue.record("Unexpected Spotify request")
                throw SpotifyLibraryError.invalidResponse
            }
            let reply = replies[index]
            beforeReply?(request)
            return (reply.data, HTTPURLResponse(url: url, statusCode: reply.status,
                                                httpVersion: nil, headerFields: reply.headers)!)
        }, store: store, now: { [unowned self] in clock })

        var methods: [String] { requests.compactMap(\.httpMethod) }

        init(store: MemoryStore? = nil) { self.store = store ?? MemoryStore() }

        func connect(remember: Bool = false) async throws {
            replies = [.token("initial", refresh: "refresh")]
            let request = SpotifyLibraryAuthorization.refreshRequest(clientID: "test-client", refreshToken: "refresh")
            try await session.connect(request: request, clientID: "test-client", remember: remember)
            session.update(track: track)
        }

        func check(saved: Bool = false) async {
            replies = [.init(200, saved ? "[true]" : "[false]")]
            await session.checkIfDue()?.value
        }

        func like() async {
            guard let selection = session.selection else {
                Issue.record("Missing selection")
                return
            }
            await session.like(selection) { self.track }?.value
        }

    }

    @MainActor
    private final class MemoryStore: SpotifyLibraryLoginStore {
        var login: SpotifyLibraryRememberedLogin?
        var saveCount = 0
        var loadCount = 0
        var optedIn = false
        var markerExists = false
        var removalRequested = false
        var removalAttempts = 0
        var failRemoval = false
        var failRead = false
        var failSave = false
        var failMarkerRead = false
        var failMarkerWrite = false
        var failMarkerCleanup = false

        var removalPending: Bool {
            get throws {
                if removalRequested { return true }
                if failMarkerRead { throw CocoaError(.fileReadNoPermission) }
                return markerExists
            }
        }

        func load() throws -> SpotifyLibraryRememberedLogin? {
            guard optedIn else { return nil }
            loadCount += 1
            if failRead { throw CocoaError(.fileReadNoPermission) }
            return login
        }
        func save(_ login: SpotifyLibraryRememberedLogin) throws {
            if failSave { throw CocoaError(.fileWriteNoPermission) }
            self.login = login
            optedIn = true
            saveCount += 1
        }
        func disableRestore() {
            optedIn = false
            removalRequested = true
        }
        func beginRemoval() throws {
            #expect(!optedIn)
            if failMarkerWrite { throw CocoaError(.fileWriteNoPermission) }
            markerExists = true
        }
        func remove() throws {
            #expect(!optedIn)
            #expect(removalRequested)
            removalAttempts += 1
            if failRemoval { throw CocoaError(.fileWriteNoPermission) }
            login = nil
            if failMarkerCleanup { throw SpotifyLibraryLoginRemovalError.cleanupRecord }
            markerExists = false
            removalRequested = false
        }
    }
}
