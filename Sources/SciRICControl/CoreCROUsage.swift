import Foundation

struct CoreCROUsage: Decodable, Sendable {
    struct Metric: Decodable, Sendable {
        let known: Int64?
        let measured: Int
    }

    struct Response: Decodable, Identifiable, Sendable {
        let identity: String
        let at: String
        let project: String?
        let session: String?
        let model: String?
        let outcome: String?
        let uncached_input_tokens: Int64?
        let cached_input_tokens: Int64?
        let output_tokens: Int64?

        var id: String { identity }
    }

    let response_count: Int
    let snapshot_count: Int
    let last_observed: String?
    let metrics: [String: Metric]
    let recent: [Response]
}

struct CoreCodexAccountUsage: Decodable, Sendable {
    struct Reading: Decodable, Sendable {
        struct Window: Decodable, Sendable {
            let resetsAt: Int64?
            let usedPercent: Double
            let windowDurationMins: Int?
        }

        struct Credits: Decodable, Sendable {
            enum State: Equatable, Sendable {
                case unlimited
                case balance(String, available: Bool)
                case available, unavailable
            }

            let balance: String?
            let hasCredits: Bool
            let unlimited: Bool

            var state: State {
                if unlimited { return .unlimited }
                if let balance, !balance.isEmpty { return .balance(balance, available: hasCredits) }
                return hasCredits ? .available : .unavailable
            }
        }

        let credits: Credits?
        let primary: Window?
        let secondary: Window?
    }

    let rateLimits: Reading
}
