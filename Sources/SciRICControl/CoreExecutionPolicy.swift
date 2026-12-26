import Foundation

enum CROExecutionEffort: String, CaseIterable, Codable, Comparable, Sendable {
    case low, medium, high, xhigh

    static func < (left: Self, right: Self) -> Bool {
        left.level < right.level
    }

    private var level: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        case .xhigh: 3
        }
    }

    var label: String {
        self == .xhigh ? "Extra High" : rawValue.capitalized
    }
}

struct CoreExecutionPolicy: Codable, Equatable, Sendable {
    enum Selection: String, CaseIterable, Codable, Sendable {
        case automatic, fixed
    }

    static let allowedModel = "gpt-6.2-sol"
    var selection: Selection = .automatic
    var effort: CROExecutionEffort = .medium

    enum Failure: LocalizedError {
        case host, conflict, stale

        var errorDescription: String? {
            switch self {
            case .host: "Codex chưa xác nhận model và mức suy luận được phép sử dụng."
            case .conflict: "Mức suy luận đã chọn xung đột với giới hạn CRO hoặc mức tối thiểu của tác vụ."
            case .stale: "Chính sách thực thi đã thay đổi. Đọc lại trước khi ghi."
            }
        }
    }

    func resolve(minimum: CROExecutionEffort, ceiling: CROExecutionEffort,
                 advertised: Set<CROExecutionEffort>) throws -> Decision {
        let requested = selection == .automatic ? max(effort, minimum) : effort
        guard requested >= minimum, requested <= ceiling else { throw Failure.conflict }
        guard advertised.contains(requested) else { throw Failure.host }
        return Decision(model: Self.allowedModel, effort: requested, selection: selection,
                        minimum: minimum, ceiling: ceiling)
    }

    struct Decision: Codable, Sendable {
        let model: String
        let effort: CROExecutionEffort
        let selection: Selection
        let minimum: CROExecutionEffort
        let ceiling: CROExecutionEffort
    }
}

struct CoreExecutionOptions: Sendable {
    let preference: CoreExecutionPolicy
    let ceiling: CROExecutionEffort
    let advertised: Set<CROExecutionEffort>

    var choices: [CROExecutionEffort] { CROExecutionEffort.allCases.filter { $0 <= ceiling && advertised.contains($0) } }
}
