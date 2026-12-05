import SwiftUI

/// Exact cent arithmetic shared with the web workspace (`earningRate` and `CostInTime` in work.tsx).
enum CostInTime {
    struct Rate: Equatable {
        let net: Int64
        let minutes: Int64
        let shifts: Int64

        /// Estimated take-home per hour worked, in cents, truncated as the web does.
        var hourly: Int64 { net * 60 / minutes }
    }

    static func cents(_ value: String) -> Int64? {
        guard let exact = Money.decimal(value) else { return nil }
        return NSDecimalNumber(decimal: exact * 100).int64Value
    }

    /// Net pay per worked minute across estimated paycheques with published rules.
    static func rate(_ events: [Forecast.Event]) -> Rate? {
        var net: Int64 = 0, minutes: Int64 = 0, shifts: Int64 = 0
        for check in events.compactMap(\.paycheck) where check.rules != "unsupported" {
            let worked = Int64(check.regularMinutes + check.overtimeMinutes)
            guard worked > 0, let amount = cents(check.net) else { continue }
            net += amount
            minutes += worked
            shifts += Int64(check.shiftCount)
        }
        return net > 0 && minutes > 0 ? Rate(net: net, minutes: minutes, shifts: shifts) : nil
    }

    enum Outcome: Equatable {
        case time(minutes: Int64, tenthsOfShift: Int64?)
        case costsExceedPay
    }

    /// Minutes of work that pay for `price`, rounded up, after per-shift work costs.
    static func cost(price: Int64, perShiftCosts: Int64, rate: Rate) -> Outcome {
        let net = rate.net - perShiftCosts * rate.shifts
        guard net > 0 else { return .costsExceedPay }
        let minutes = (price * rate.minutes + net - 1) / net
        let perShift = rate.shifts > 0 ? rate.minutes / rate.shifts : 0
        return .time(minutes: minutes, tenthsOfShift: perShift > 0 ? (minutes * 10 + perShift / 2) / perShift : nil)
    }

    static func hours(_ minutes: Int64) -> String {
        let rest = minutes % 60
        return rest > 0 ? "\(minutes / 60) h \(rest) min" : "\(minutes / 60) h"
    }

    /// Wire cents for a price with up to nine whole digits, or work costs with up to five.
    static func input(_ value: String, wholeDigits: Int, locale: Locale = .current) -> Int64? {
        guard let wire = Money.wire(value, locale: locale, allowNegative: false),
              wire.split(separator: ".").first.map({ $0.count <= wholeDigits }) == true else { return nil }
        return cents(wire)
    }
}

/// The next paycheque, bills due in the next 14 days and the lowest projected cash, from one server forecast.
struct TodayBrief: Equatable {
    let nextPaycheque: (date: String, amount: String)?
    let billsDue: Int
    let billsTotal: Int64
    let lowest: String
    let firstShortfall: String?
    let days: Int

    static func == (a: Self, b: Self) -> Bool {
        a.nextPaycheque?.date == b.nextPaycheque?.date && a.nextPaycheque?.amount == b.nextPaycheque?.amount
            && a.billsDue == b.billsDue && a.billsTotal == b.billsTotal && a.lowest == b.lowest && a.firstShortfall == b.firstShortfall
    }

    init(_ forecast: Forecast) {
        let next = forecast.events.first { $0.kind == "paycheck" }
        nextPaycheque = next.map { ($0.date, $0.amount) }
        // The fourteenth projected day, as the web brief counts it.
        let through = forecast.points.isEmpty ? forecast.anchorDate : forecast.points[min(13, forecast.points.count - 1)].date
        let bills = forecast.events.filter { $0.kind == "obligation" && $0.date <= through }
        billsDue = bills.count
        billsTotal = bills.reduce(0) { $0 - (CostInTime.cents($1.amount) ?? 0) }
        lowest = forecast.lowestBalance
        firstShortfall = forecast.firstShortfall
        days = forecast.points.count
    }
}

/// The lowest projected balance from today until the next estimated paycheque lands, in minor units.
/// The payday itself counts without its deposit, because bills due that day may clear before it.
struct AvailableBeforePayday: Equatable {
    let cents: Int64
    /// The day the low falls on; the forecast's anchor when today is lowest.
    let lowestOn: String
    /// The next estimated payday, or nil when none falls in the forecast.
    let payday: String?
    /// The last projected day considered.
    let horizon: String
    /// Bases of the events moving cash within the window, in confirmed, estimated, planned order.
    let bases: [Forecast.Basis]
    let plannedCount: Int
    /// The change since the reviewed forecast over the same window, when the server compared versions.
    let change: Int64?
    let reviewedVersion: Int?

    init?(_ forecast: Forecast) {
        guard let opening = CostInTime.cents(forecast.openingBalance) else { return nil }
        let paychecks = forecast.events.filter { $0.kind == "paycheck" && (CostInTime.cents($0.amount) ?? 0) > 0 }
        let payday = paychecks.map(\.date).min()
        let deposits = paychecks.filter { $0.date == payday }.reduce(Int64(0)) { $0 + (CostInTime.cents($1.amount) ?? 0) }
        let window = forecast.points.compactMap { point -> (String, Int64)? in
            guard payday.map({ point.date <= $0 }) ?? true, let balance = CostInTime.cents(point.balance) else { return nil }
            return (point.date, balance)
        }
        let current = Self.lowest(opening: opening, balances: window, anchor: forecast.anchorDate, payday: payday, deposits: deposits)
        cents = current.cents
        lowestOn = current.date
        self.payday = payday
        horizon = window.last?.0 ?? forecast.anchorDate
        let end = horizon
        let moving = forecast.events.filter { $0.date <= end && !($0.kind == "paycheck" && $0.date == payday) }
        bases = [Forecast.Basis.confirmed, .estimated, .planned].filter { basis in basis == .confirmed || moving.contains { $0.basis == basis } }
        plannedCount = moving.filter { $0.basis == .planned }.count

        guard let comparison = forecast.comparison, let openingChange = CostInTime.cents(comparison.openingChange) else {
            change = nil
            reviewedVersion = nil
            return
        }
        // A day's earlier balance is today's less the opening change and every event change dated on or before it.
        func delta(through day: String) -> Int64 {
            comparison.changes.filter { $0.date <= day }.reduce(openingChange) { $0 + (CostInTime.cents($1.change) ?? 0) }
        }
        let paydayChange = comparison.changes.filter { $0.kind == "paycheck" && $0.date == payday }
            .reduce(Int64(0)) { $0 + (CostInTime.cents($1.change) ?? 0) }
        let previous = Self.lowest(opening: opening - openingChange, balances: window.map { ($0.0, $0.1 - delta(through: $0.0)) },
                                   anchor: forecast.anchorDate, payday: payday, deposits: deposits - paydayChange)
        change = current.cents - previous.cents
        reviewedVersion = comparison.fromVersion
    }

    private static func lowest(opening: Int64, balances: [(String, Int64)], anchor: String, payday: String?, deposits: Int64) -> (date: String, cents: Int64) {
        var low = (date: anchor, cents: opening)
        for (date, balance) in balances {
            let value = date == payday ? balance - deposits : balance
            if value < low.cents { low = (date, value) }
        }
        return low
    }

    /// Plain words for the basis, such as "Posted cash, estimated pay and 2 planned bills".
    var basisLabel: String {
        var parts = ["Posted cash"]
        if bases.contains(.estimated) { parts.append("estimated pay") }
        if plannedCount > 0 { parts.append(plannedCount == 1 ? "1 planned bill" : "\(plannedCount) planned bills") }
        return parts.formatted(.list(type: .and))
    }
}

struct TodayBriefCard: View {
    let brief: TodayBrief
    let currency: Currency

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentLabel("Coming up").accessibilityAddTraits(.isHeader)
            row("Next paycheque", icon: "banknote", tag: brief.nextPaycheque == nil ? nil : "Est") {
                if let next = brief.nextPaycheque, let cents = CostInTime.cents(next.amount) {
                    Figure(cents, code: currency.rawValue, scale: .emphasis, tone: BaryaTokens.positive)
                    Text("\(displayDay(next.date)) · estimate").font(.caption).foregroundStyle(BaryaTokens.muted)
                } else {
                    Text("Add shifts in Work").foregroundStyle(BaryaTokens.muted)
                }
            }
            Divider().overlay(BaryaTokens.border)
            row("Bills in 14 days", icon: "calendar.badge.clock", tag: "Plan") {
                Figure(brief.billsTotal, code: currency.rawValue, scale: .emphasis)
                Text("\(brief.billsDue) due").font(.caption).foregroundStyle(BaryaTokens.muted)
            }
            Divider().overlay(BaryaTokens.border)
            row("Lowest projected cash", icon: "chart.line.downtrend.xyaxis", tag: "Est") {
                Figure(CostInTime.cents(brief.lowest) ?? 0, code: currency.rawValue, scale: .emphasis,
                       tone: brief.lowest.hasPrefix("-") ? BaryaTokens.negative : BaryaTokens.text)
                Text(brief.firstShortfall.map { "short on \(displayDay($0))" } ?? "next \(brief.days) days")
                    .font(.caption).foregroundStyle(brief.firstShortfall == nil ? BaryaTokens.muted : BaryaTokens.negative)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Content: View>(_ title: String, icon: String, tag: String?, @ViewBuilder value: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(BaryaTokens.instrument).frame(width: 22).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    label(title, tag: tag)
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 2) { value() }
                }
                VStack(alignment: .leading, spacing: 4) {
                    label(title, tag: tag)
                    value()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func label(_ title: String, tag: String?) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(BaryaTokens.text)
            if let tag { UnitTag(tag) }
        }
    }
}

/// What a price costs in working time, from estimated net pay per worked minute.
struct CostInTimeCard: View {
    let rate: CostInTime.Rate?
    var prominent = false
    @State private var price = ""
    @State private var commute = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Cost in time").accessibilityAddTraits(.isHeader)
                Spacer()
                if let rate {
                    HStack(spacing: 4) {
                        Figure(rate.hourly, scale: .caption)
                        Text("/ h net").font(.caption.monospaced()).foregroundStyle(BaryaTokens.instrument)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let rate {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { fields }
                    VStack(spacing: 10) { fields }
                }
                result(rate)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.updatesFrequently)
                Text("Estimated take-home after CPP, EI and income tax, from upcoming paycheques.")
                    .font(.caption).foregroundStyle(BaryaTokens.muted)
            } else {
                Text("Add shifts in an upcoming pay period to measure purchases in working time.")
                    .font(.subheadline).foregroundStyle(BaryaTokens.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var fields: some View {
        TextField("Price (CAD)", text: $price).keyboardType(.decimalPad).monospacedDigit()
            .textFieldStyle(.roundedBorder).accessibilityIdentifier("cost-price")
        TextField("Costs per shift", text: $commute).keyboardType(.decimalPad).monospacedDigit()
            .textFieldStyle(.roundedBorder).accessibilityHint("Transit, parking or fuel for each shift")
    }

    @ViewBuilder private func result(_ rate: CostInTime.Rate) -> some View {
        let cost = CostInTime.input(price, wholeDigits: 9)
        let work = commute.isEmpty ? 0 : CostInTime.input(commute, wholeDigits: 5)
        if price.isEmpty {
            Text("Enter a price to see what it costs in working time.").font(.subheadline).foregroundStyle(BaryaTokens.muted)
        } else if let cost, let work {
            switch CostInTime.cost(price: cost, perShiftCosts: work, rate: rate) {
            case .costsExceedPay:
                Text("Work costs exceed estimated net pay for these shifts.").foregroundStyle(BaryaTokens.negative)
            case .time(let minutes, let tenths):
                VStack(alignment: .leading, spacing: 2) {
                    Text(CostInTime.hours(minutes))
                        .font(.system(prominent ? .largeTitle : .title, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(BaryaTokens.text)
                    Text("of work" + (tenths.map { ", about \($0 / 10).\($0 % 10) shifts" } ?? ""))
                        .font(.subheadline).foregroundStyle(BaryaTokens.muted)
                }
                .accessibilityIdentifier("cost-result")
            }
        } else {
            Text("Enter amounts with up to two decimal places.").font(.subheadline).foregroundStyle(BaryaTokens.negative)
        }
    }
}
