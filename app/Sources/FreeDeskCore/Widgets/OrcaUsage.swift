import Foundation

/// One aggregate percentage per provider. Account names and other account
/// metadata never enter the widget model or get written to disk.
public struct AIUsageProvider: Identifiable, Sendable {
    public enum Period: String, CaseIterable, Sendable {
        case weekly, monthly, session
    }

    public let id: String
    public let period: Period
    private let durationMinutes: Int
    private let snapshot: AIUsageSnapshot

    public var name: String {
        switch id {
        case "claude": "Claude Code"
        case "opencode-go": "OpenCode Go"
        case "minimax": "MiniMax"
        case "deepseek": "DeepSeek"
        default: id.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
    }

    public func reading(at date: Date) -> AIUsageReading { snapshot.reading(at: date, durationMinutes: durationMinutes) }

    public init(id: String, period: Period = .weekly, snapshot: AIUsageSnapshot, durationMinutes: Int = AIUsageSnapshot.weeklyMinutes) {
        self.durationMinutes = durationMinutes
        self.id = id
        self.period = period
        self.snapshot = snapshot
    }

    private struct Response: Decodable {
        let ok: Bool
        let result: Result
        struct Result: Decodable {
            let rateLimits: [String: Candidate]
        }
    }

    /// rateLimits also contains flags, inactive account arrays and targets.
    /// Decode each entry independently so one bad provider cannot hide others.
    private struct Candidate: Decodable {
        var value: AIUsageProvider?
        enum Key: String, CodingKey { case provider, status, updatedAt, weekly, monthly, session }
        struct Window: Decodable {
            let usedPercent: Double
            let resetsAt: Double?
            let windowMinutes: Int?
        }
        init(from decoder: Decoder) throws {
            guard let c = try? decoder.container(keyedBy: Key.self),
                  let status = try? c.decode(String.self, forKey: .status),
                  status == "ok" || status == "error",
                  let id = try? c.decode(String.self, forKey: .provider),
                  AIUsageProvider.validID(id),
                  let updated = try? c.decode(Double.self, forKey: .updatedAt), updated > 0 else { return }
            for period in Period.allCases {
                guard let key = Key(rawValue: period.rawValue),
                      let window = try? c.decode(Window.self, forKey: key),
                      (0...100).contains(window.usedPercent),
                      period != .weekly || window.windowMinutes == nil || window.windowMinutes == AIUsageSnapshot.weeklyMinutes
                else { continue }
                let duration = window.windowMinutes ?? (period == .weekly ? AIUsageSnapshot.weeklyMinutes : 0)
                let snapshot = AIUsageSnapshot(observedAt: updated / 1000, usedPercent: window.usedPercent,
                                               resetsAt: window.resetsAt.map { $0 / 1000 }, durationMinutes: duration)
                value = AIUsageProvider(id: id, period: period, snapshot: snapshot, durationMinutes: duration)
                break
            }
        }
    }

    public static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.first?.isLetter == true &&
            id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// nil indicates a failed query. An empty list is a successful query
    /// with no active percentage quotas. Never fill it from old files.
    public static func discover(_ data: Data, at now: Date) -> [Self]? {
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.ok else { return nil }
        var seen = Set<String>()
        return response.result.rateLimits.sorted { $0.key < $1.key }.compactMap { _, entry in
            guard let provider = entry.value, provider.reading(at: now) != .unavailable,
                  seen.insert(provider.id).inserted else { return nil }
            return provider
        }.sorted { $0.id < $1.id }
    }
}
