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
