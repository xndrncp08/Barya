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
        let payDate: String
        let regularMinutes: Int
        let overtimeMinutes: Int
        let shiftCount: Int
        let gross: String
        let vacationPay: String
        let cpp: String
        let cpp2: String
        let ei: String
        let federalTax: String
        let provincialTax: String
        let net: String
        let rules: String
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
