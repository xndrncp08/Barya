import Foundation
import Testing
@testable import Barya

struct TodayBriefTests {
    static func forecast(_ events: String, points: Int = 20, lowest: String = "-12.50", shortfall: String? = "2026-12-20") throws -> Forecast {
        let days = (0..<points).map { String(format: #"{"date":"2026-12-%02d","balance":"0.00","change":"0.00"}"#, 6 + $0) }
        return try JSONDecoder().decode(Forecast.self, from: Data("""
            {"walletVersion":1,"calculationVersion":"cash-forecast-v1","currency":"CAD","anchorDate":"2026-12-05",
            "openingBalance":"100.00","endingBalance":"90.00","lowestBalance":"\(lowest)",
            \(shortfall.map { #""firstShortfall":"\#($0)","# } ?? "")
            "points":[\(days.joined(separator: ","))],"events":[\(events)],"assumptions":[]}
            """.utf8))
    }

    static func paycheck(net: String, regular: Int, overtime: Int = 0, shifts: Int, rules: String = "ca-ab-2026-01", date: String = "2026-12-11") -> String {
        """
        {"date":"\(date)","kind":"paycheck","basis":"estimated","description":"Pay","amount":"\(net)",
        "sourceId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d","paycheck":{"employmentId":"0b9a2c4d-1e3f-4a5b-8c7d-6e5f4a3b2c1d",
        "periodStart":"2026-11-22","periodEnd":"2026-12-05","scheduledPayDate":"\(date)","payDate":"\(date)",
        "regularMinutes":\(regular),"overtimeMinutes":\(overtime),"holidayMinutes":0,"shiftCount":\(shifts),"wages":"0.00",
        "holidayPay":"0.00","vacationPay":"0.00","vacationAccrued":"0.00","bonus":"0.00","gross":"0.00","cpp":"0.00",
        "cpp2":"0.00","ei":"0.00","federalTax":"0.00","provincialTax":"0.00","deductions":[],"net":"\(net)",
        "rules":"\(rules)","holidays":[]}}
        """
    }

    static func bill(_ amount: String, _ date: String) -> String {
        #"{"date":"\#(date)","kind":"obligation","basis":"planned","description":"Bill","amount":"-\#(amount)","sourceId":"2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a"}"#
    }

    @Test func earningRateMatchesTheWebArithmetic() throws {
        let events = try Self.forecast([
            Self.paycheck(net: "938.62", regular: 2850, shifts: 6),
            Self.paycheck(net: "0.00", regular: 0, shifts: 0, date: "2026-12-25"),
            Self.paycheck(net: "500.00", regular: 600, shifts: 2, rules: "unsupported", date: "2027-01-08")
        ].joined(separator: ",")).events
        let rate = try #require(CostInTime.rate(events))
        #expect(rate == .init(net: 93862, minutes: 2850, shifts: 6))
        #expect(rate.hourly == 1976)
        // ceil(24999 × 2850 / 93862) = 760 minutes; 475 minutes per shift gives 1.6 shifts.
        #expect(CostInTime.cost(price: 24999, perShiftCosts: 0, rate: rate) == .time(minutes: 760, tenthsOfShift: 16))
        #expect(CostInTime.hours(760) == "12 h 40 min" && CostInTime.hours(120) == "2 h")
        // Work costs come off each shift's pay: 93862 − 6 × 1000 = 87862.
        #expect(CostInTime.cost(price: 24999, perShiftCosts: 1000, rate: rate) == .time(minutes: 811, tenthsOfShift: 17))
        #expect(CostInTime.cost(price: 100, perShiftCosts: 20000, rate: rate) == .costsExceedPay)
        #expect(CostInTime.rate([]) == nil)
    }

    @Test func pricesAreExactCents() {
        let locale = Locale(identifier: "en_CA")
        #expect(CostInTime.input("249.99", wholeDigits: 9, locale: locale) == 24999)
        #expect(CostInTime.input("0.1", wholeDigits: 9, locale: locale) == 10)
        #expect(CostInTime.input("1234567890", wholeDigits: 9, locale: locale) == nil)
        #expect(CostInTime.input("1.999", wholeDigits: 9, locale: locale) == nil)
        #expect(CostInTime.input("-3", wholeDigits: 9, locale: locale) == nil)
    }

    @Test func briefSummarisesTheNextFourteenProjectedDays() throws {
        let forecast = try Self.forecast([
            Self.bill("820.00", "2026-12-08"), Self.paycheck(net: "938.62", regular: 2850, shifts: 6),
            Self.bill("47.00", "2026-12-19"), Self.bill("55.00", "2026-12-20")
        ].joined(separator: ","))
        let brief = TodayBrief(forecast)
        #expect(brief.nextPaycheque?.amount == "938.62" && brief.nextPaycheque?.date == "2026-12-11")
        // The fourteenth projected day is 2026-12-19, so the bill on the 20th is outside.
        #expect(brief.billsDue == 2 && brief.billsTotal == 86700)
        #expect(brief.lowest == "-12.50" && brief.firstShortfall == "2026-12-20" && brief.days == 20)

        let quiet = TodayBrief(try Self.forecast("", points: 7, lowest: "100.00", shortfall: nil))
        #expect(quiet.nextPaycheque == nil && quiet.billsDue == 0 && quiet.billsTotal == 0 && quiet.firstShortfall == nil)
    }
}
