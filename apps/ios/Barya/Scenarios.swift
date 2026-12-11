import Foundation

struct ScenarioRequest: Encodable {
    let currency: Currency
    let anchorDate: String
    let days: Int
    let branches: [Branch]

    struct Branch: Encodable {
        let id: String
        let name: String
        let events: [Event]
    }

    struct Event: Encodable, Equatable {
        let date: String
        let description: String
        let direction: Direction
        let amount: String
    }

    enum Direction: String, Encodable, CaseIterable, Identifiable {
        case expense, income
        var id: Self { self }
        var title: String { self == .expense ? "Purchase" : "Income" }
    }
}

struct ScenarioPreview: Decodable {
    let walletVersion: Int
    let calculationVersion: String
    let currency: Currency
    let anchorDate: String
    let openingBalance: String
    let branches: [Branch]

    struct Branch: Decodable, Identifiable {
        let id: String
        let name: String
        let endingBalance: String
        let lowestBalance: String
        let firstShortfall: String?
        let points: [Point]
    }

    struct Point: Decodable, Identifiable {
        var id: String { date }
        let date: String
        let balance: String
        let change: String
    }
}

struct ForecastRequest: Encodable, Equatable {
    let currency: Currency
    let anchorDate: String
    let days: Int
    var compareVersion: Int?
}

struct Forecast: Decodable {
    let walletVersion: Int
    let calculationVersion: String
    let currency: Currency
    let anchorDate: String
    let openingBalance: String
    let endingBalance: String
    let lowestBalance: String
    let firstShortfall: String?
    let points: [ScenarioPreview.Point]
    let events: [Event]
    let assumptions: [String]
    let comparison: Comparison?

    struct Event: Decodable {
        let date: String
        let kind: String
        let basis: Basis
        let description: String
        let amount: String
        let sourceId: UUID
        let paycheck: Paycheck?
    }

    enum Basis: String, Decodable {
        case confirmed, estimated, planned
        var title: String { rawValue.capitalized }
        var icon: String {
            switch self {
            case .confirmed: "checkmark.seal"
            case .estimated: "function"
            case .planned: "calendar"
            }
        }
    }

    struct Paycheck: Decodable, Hashable, Identifiable {
        var id: String { employmentId.uuidString + payDate }
        let employmentId: UUID
        let periodStart: String
        let periodEnd: String
        let scheduledPayDate: String
        let payDate: String
        let regularMinutes: Int
        let overtimeMinutes: Int
        let holidayMinutes: Int
        let shiftCount: Int
        let wages: String
        let holidayPay: String
        let vacationPay: String
        let vacationAccrued: String
        let bonus: String
        let gross: String
        let cpp: String
        let cpp2: String
        let ei: String
        let federalTax: String
        let provincialTax: String
        let deductions: [Line]
        let net: String
        let rules: String
        let holidays: [String]

        struct Line: Decodable, Hashable {
            let name: String
            let amount: String
            let timing: Employment.Deduction.Timing
        }
    }

    struct Comparison: Decodable {
        let fromVersion: Int
        let endingBalance: String
        let endingChange: String
        let openingChange: String
        let changes: [Change]
        let causes: [Cause]

        struct Change: Decodable {
            let date: String
            let kind: String
            let description: String
            let before: String
            let after: String
            let change: String
        }

        struct Cause: Decodable {
            let version: Int
            let kind: String
            let summary: String
        }
    }
}

struct ReviewRequest: Encodable {
    let anchorDate: String
}

/// Estimated paycheques with their reconciliation status. Candidates are suggestions; only the user decides.
struct PaychequeReview: Decodable {
    let walletVersion: Int
    let anchorDate: String
    let paycheques: [Item]

    struct Item: Codable, Equatable, Identifiable {
        var id: String { employmentId.uuidString + periodEnd }
        let employmentId: UUID
        let employer: String
        let periodStart: String
        let periodEnd: String
        let payDate: String
        let expectedNet: String
        let status: Status
        let link: Link?
        let statement: Comparison?
        let candidates: [Candidate]

        private enum CodingKeys: String, CodingKey {
            case employmentId, employer, periodStart, periodEnd, payDate, expectedNet, status, link, statement, candidates
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            employmentId = try c.decode(UUID.self, forKey: .employmentId)
            employer = try c.decode(String.self, forKey: .employer)
            periodStart = try c.decode(String.self, forKey: .periodStart)
            periodEnd = try c.decode(String.self, forKey: .periodEnd)
            payDate = try c.decode(String.self, forKey: .payDate)
            expectedNet = try c.decode(String.self, forKey: .expectedNet)
            status = try c.decode(Status.self, forKey: .status)
            link = try c.decodeIfPresent(Link.self, forKey: .link)
            statement = try c.decodeIfPresent(Comparison.self, forKey: .statement)
            // The API sends null rather than an empty list when no deposit is near the pay date.
            candidates = try c.decodeIfPresent([Candidate].self, forKey: .candidates) ?? []
        }
    }

    enum Status: String, Codable {
        case reconciled, candidates, upcoming, awaiting, missing
        var title: String {
            switch self {
            case .reconciled: "Reconciled"
            case .candidates: "Possible deposits"
            case .upcoming: "Upcoming"
            case .awaiting: "Awaiting deposit"
            case .missing: "No deposit found"
            }
        }
        var icon: String {
            switch self {
            case .reconciled: "checkmark.seal"
            case .candidates: "questionmark.circle"
            case .upcoming: "calendar"
            case .awaiting: "hourglass"
            case .missing: "exclamationmark.triangle"
            }
        }
    }

    struct Link: Codable, Equatable {
        let id: UUID
        let entryIds: [UUID]
        let actual: String
        let difference: String
    }

    struct Comparison: Codable, Equatable {
        let statementId: UUID
        let lines: [Line]

        struct Line: Codable, Equatable {
            let name: String
            let expected: String
            let statement: String
            let flagged: Bool
        }
    }

    struct Candidate: Codable, Equatable {
        let entryIds: [UUID]
        let actual: String
        let difference: String
        let dayOffset: Int
        let score: Int
        let confidence: Confidence
        let reasons: [String]

        enum Confidence: String, Codable {
            case strong, possible
            var title: String { self == .strong ? "Strong match" : "Possible match" }
        }
    }
}

struct StatementText: Encodable {
    let text: String
}

/// Candidate fields the API read from statement text, each with its source line.
struct ParsedStatement: Decodable {
    let parser: String
    let fields: [Field]
    let checks: [Check]
    var deductions: [Field]?

    struct Field: Decodable {
        let name: String
        let value: String
        let ytd: String?
        let confidence: String
        let line: Int
        let source: String
    }

    struct Check: Decodable {
        let name: String
        let passed: Bool
        let detail: String
    }
}
