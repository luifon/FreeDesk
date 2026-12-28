import CryptoKit
import Foundation

public struct SpotifyLibraryTrack: Equatable, Sendable {
    public let uri: String

    public init?(_ status: SpotifyStatus) {
        guard case .running(let snapshot) = status, snapshot.playback != .stopped,
              let uri = snapshot.track?.uri else { return nil }
        self.init(uri: uri)
    }

    public init?(uri: String) {
        let prefix = "spotify:track:"
        let id = uri.dropFirst(prefix.count)
        guard uri.hasPrefix(prefix), id.utf8.count == 22,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        self.uri = uri
    }
}

/// A new selection is created on track changes and panel reopen, even when
/// Spotify returns to a previously displayed URI.
public struct SpotifyLibrarySelection: Equatable, Sendable {
    public let track: SpotifyLibraryTrack
    private let id = UUID()

    public init(track: SpotifyLibraryTrack) { self.track = track }

    public func maySave(current: Self?, verified: SpotifyLibraryTrack?) -> Bool {
        self == current && track == verified
    }
}

public enum SpotifyLibraryError: Error, Equatable {
    case authorizationDenied
    case invalidCallback
    case invalidResponse
    case invalidGrant
    case invalidClient
    case unauthorized
    case forbidden
    case rateLimited(TimeInterval)
    case http(Int)
}

public enum SpotifyLibraryRequest {
    case check, save

    public func request(track: SpotifyLibraryTrack, token: String) -> URLRequest {
        let path = self == .check ? "/v1/me/library/contains" : "/v1/me/library"
        let url = URL(string: "https://api.spotify.com" + path)!
            .appending(queryItems: [URLQueryItem(name: "uris", value: track.uri)])
        var request = URLRequest(url: url)
        request.httpMethod = self == .check ? "GET" : "PUT"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    public static func checkResponse(_ data: Data, _ response: URLResponse) throws -> Bool {
        try validate(response, expectedStatus: 200)
        guard let saved = try? JSONDecoder().decode([Bool].self, from: data), saved.count == 1 else {
            throw SpotifyLibraryError.invalidResponse
        }
        return saved[0]
    }

    public static func validate(_ response: URLResponse, expectedStatus: Int) throws {
        guard let http = response as? HTTPURLResponse else { throw SpotifyLibraryError.invalidResponse }
        switch http.statusCode {
        case expectedStatus: return
        case 401: throw SpotifyLibraryError.unauthorized
        case 403: throw SpotifyLibraryError.forbidden
        case 429:
            let seconds = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 30
            throw SpotifyLibraryError.rateLimited(TimeInterval(max(1, seconds)))
        default: throw SpotifyLibraryError.http(http.statusCode)
        }
    }
}

/// OAuth details shared by the widget's system browser session and token requests.
public struct SpotifyLibraryAuthorization {
    public static let callbackScheme = "dev.freedesk.spotify"
    public static let redirectURI = "\(callbackScheme)://callback"
    public static let scopes = ["user-library-read", "user-library-modify"]
    private let clientID: String
    private let state: String
    private let verifier: String

    public init(clientID: String, state: String, verifier: String) {
        self.clientID = clientID
        self.state = state
        self.verifier = verifier
    }

    public var url: URL {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "https://accounts.spotify.com/authorize")!.appending(queryItems: [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "state", value: state),
            .init(name: "scope", value: Self.scopes.joined(separator: " ")),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "show_dialog", value: "true"),
        ])
    }

    public func exchangeRequest(callback: URL) throws -> URLRequest {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == Self.callbackScheme, parts.host == "callback", parts.path.isEmpty,
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              let items = parts.queryItems, items.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw SpotifyLibraryError.invalidCallback
        }
        if items.contains(where: { $0.name == "error" }) { throw SpotifyLibraryError.authorizationDenied }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { throw SpotifyLibraryError.invalidCallback }
        return Self.tokenRequest(clientID: clientID, fields: [
            .init(name: "grant_type", value: "authorization_code"),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "code_verifier", value: verifier),
            .init(name: "code", value: code),
        ])
    }

    public static func refreshRequest(clientID: String, refreshToken: String) -> URLRequest {
        tokenRequest(clientID: clientID, fields: [
            .init(name: "grant_type", value: "refresh_token"),
            .init(name: "refresh_token", value: refreshToken),
        ])
    }

    private static func tokenRequest(clientID: String, fields: [URLQueryItem]) -> URLRequest {
        var form = URLComponents()
        form.queryItems = fields + [.init(name: "client_id", value: clientID)]
        let body = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.map { Data($0.utf8) }
        return request
    }
}
