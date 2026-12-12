import Foundation

struct SavedScenario: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var parentId: UUID?
    var baseVersion: Int
    var refresh = "live"
    var archived = false
    var changes: [Assumption] = []
    var goal: SavingsGoal?

    func duplicate() -> Self {
        var copy = self
        copy.id = UUID()
        copy.name = String(("Copy of " + name).unicodeScalars.prefix(80))
        copy.archived = false
        return copy
    }

    func fork(named name: String) -> Self {
        var child = self
        child.id = UUID()
        child.name = name
        child.parentId = id
        child.archived = false
        return child
    }

    struct Assumption: Codable, Equatable {
        var kind: Kind
        var description: String?
        var date: String?
        var until: String?
        var amount: String?
        var direction: String?
        var cadence: String?
        var employmentId: String?
        var obligationId: String?
        var employment: Employment?
        var replaces: String?
        var weekdays: [Int]?
        var start: String?
        var end: String?
        var breakMinutes: Int?
        var shifts: [Shift]?
        var downPayment: String?
        var annualRate: String?
        var termMonths: Int?

        enum Kind: String, Codable, CaseIterable {
            case purchase, income, recurring, job, endJob = "end_job", raise, extraShifts = "extra_shifts",
                 fewerShifts = "fewer_shifts", weeklyShifts = "weekly_shifts", loan, billChange = "bill_change"
            var title: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
        }
    }
}

struct MultiverseRequest: Encodable, Equatable {
    let currency: Currency
    let anchorDate: String
    let days: Int
    var scenarioIds: [UUID] = []
    /// An unsaved scenario evaluated alongside the saved ones, such as a Decision Lab job offer.
    var draft: SavedScenario?
}

struct MultiverseResult: Decodable {
    let walletVersion: Int
    let calculationVersion: String
    let currency: Currency
    let anchorDate: String
    let baseline: Branch
    let branches: [Branch]

    struct Branch: Decodable, Identifiable {
        let id: String
        let name: String
        let evaluatedAt: Int
        let metrics: Metrics
        let points: [ScenarioPreview.Point]
        let assumptions: [String]
        let goals: [GoalProjection]?
        let goalOverride: SavingsGoal?
        var gravity: [GravityNode]?
    }

    struct Metrics: Decodable {
        let endingBalance, lowestBalance, debt, netWorth: String
        let shortfallDays, runwayDays: Int
        let firstShortfall: String?
    }
}
