import Foundation
import Testing
@testable import FreeDeskCore

@Suite("Spotify Liked Songs")
struct SpotifyLibraryTests {
    private let song = "spotify:track:0000000000000000000001"
    private let otherSong = "spotify:track:0000000000000000000002"

    @Test("Only a current Spotify catalog song can be saved")
    func eligibleSong() {
        let track = SpotifyTrack(name: "A song", artist: "An artist", uri: song)
        let last = SpotifyLastTrack(track: track, position: 0, savedAt: Date())
        #expect(SpotifyLibraryTrack(.running(.init(playback: .playing, track: track)))?.uri == song)
        #expect(SpotifyLibraryTrack(.running(.init(playback: .paused, track: track)))?.uri == song)
        #expect(SpotifyLibraryTrack(.running(.init(playback: .stopped, track: track))) == nil)
        #expect(SpotifyLibraryTrack(.notRunning(last: last)) == nil)
        #expect(SpotifyLibraryTrack(.permissionDenied) == nil)
        #expect(SpotifyLibraryTrack(.noAnswer) == nil)
        for uri in ["spotify:local:abc", "spotify:episode:0000000000000000000001", "spotify:track:",
                    song + ",\(otherSong)", song + "?foo=bar", song + "\n"] {
            #expect(SpotifyLibraryTrack(uri: uri) == nil)
        }
    }

    @Test("Track switches and a panel reopen invalidate old clicks, even for the same URI")
    func staleSelection() throws {
        let track = try #require(SpotifyLibraryTrack(uri: song))
        let other = try #require(SpotifyLibraryTrack(uri: otherSong))
        let selected = SpotifyLibrarySelection(track: track)
        #expect(selected.maySave(current: selected, verified: track))
        #expect(!selected.maySave(current: selected, verified: other))
        #expect(!selected.maySave(current: selected, verified: nil))
        #expect(!selected.maySave(current: nil, verified: track))
        #expect(!selected.maySave(current: SpotifyLibrarySelection(track: other), verified: track))
        #expect(!selected.maySave(current: SpotifyLibrarySelection(track: track), verified: track))
    }

    @Test("Library requests use one explicit track and have no remove operation")
    func requests() throws {
        let track = try #require(SpotifyLibraryTrack(uri: song))
        for (action, method, path): (SpotifyLibraryRequest, String, String) in [
            (.check, "GET", "/v1/me/library/contains"), (.save, "PUT", "/v1/me/library"),
        ] {
            let request = action.request(track: track, token: "test-token")
            let url = try #require(request.url)
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            #expect(request.httpMethod == method)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            #expect(url.scheme == "https")
            #expect(url.host == "api.spotify.com")
            #expect(url.path == path)
            #expect(parts?.queryItems == [.init(name: "uris", value: song)])
        }
    }

    @Test("A saved status requires one matching boolean from Spotify")
    func savedStatus() throws {
        #expect(try SpotifyLibraryRequest.checkResponse(Data("[true]".utf8), response(200)))
        #expect(try !SpotifyLibraryRequest.checkResponse(Data("[false]".utf8), response(200)))
        for invalid in ["[]", "[true, false]", "[1]", "{}", ""] {
            #expect(throws: SpotifyLibraryError.invalidResponse) {
                try SpotifyLibraryRequest.checkResponse(Data(invalid.utf8), response(200))
            }
        }
        #expect(throws: SpotifyLibraryError.unauthorized) {
            try SpotifyLibraryRequest.checkResponse(Data("[true]".utf8), response(401))
        }
        #expect(throws: SpotifyLibraryError.forbidden) {
            try SpotifyLibraryRequest.validate(response(403), expectedStatus: 200)
        }
        #expect(throws: SpotifyLibraryError.rateLimited(74)) {
            try SpotifyLibraryRequest.validate(response(429, headers: ["Retry-After": "74"]), expectedStatus: 200)
        }
        #expect(throws: SpotifyLibraryError.http(500)) {
            try SpotifyLibraryRequest.validate(response(500), expectedStatus: 200)
        }
    }

    @Test("OAuth requests limited library scopes and validates the callback before code exchange")
    func authorization() throws {
        let authorization = SpotifyLibraryAuthorization(clientID: "test-client", state: "test-state",
                                                         verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let query = try #require(URLComponents(url: authorization.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(.init(name: "scope", value: "user-library-read user-library-modify")))
        #expect(query.contains(.init(name: "code_challenge_method", value: "S256")))
        #expect(query.contains(.init(name: "code_challenge", value: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")))
        let callback = URL(string: "\(SpotifyLibraryAuthorization.redirectURI)?state=test-state&code=a%2Bb")!
        let exchange = try authorization.exchangeRequest(callback: callback)
        #expect(exchange.httpMethod == "POST")
        let body = String(decoding: try #require(exchange.httpBody), as: UTF8.self)
        #expect(body.contains("code=a%2Bb"))
        #expect(body.contains("code_verifier="))
        #expect(!body.contains("client_secret"))

        for invalid in [
            "https://callback?state=test-state&code=a",
            "dev.freedesk.spotify://wrong?state=test-state&code=a",
            "dev.freedesk.spotify://callback?state=bad-state&code=a",
            "dev.freedesk.spotify://callback?state=test-state&state=bad-state&code=a",
            "dev.freedesk.spotify://callback?state=test-state&code=a&code=b",
        ] {
            #expect(throws: SpotifyLibraryError.invalidCallback) {
                try authorization.exchangeRequest(callback: URL(string: invalid)!)
            }
        }
        #expect(throws: SpotifyLibraryError.authorizationDenied) {
            try authorization.exchangeRequest(callback: URL(string: "\(SpotifyLibraryAuthorization.redirectURI)?state=test-state&error=access_denied")!)
        }
    }

    private func response(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://api.spotify.com/v1/me/library")!, statusCode: status,
                        httpVersion: nil, headerFields: headers)!
    }
}
