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

struct TodayBriefCard: View {
    let brief: TodayBrief
    let currency: Currency

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Coming up").font(.system(.title2, design: .serif)).accessibilityAddTraits(.isHeader)
            row("Next paycheque", icon: "banknote") {
                if let next = brief.nextPaycheque {
                    Text(Money.label(next.amount, currency: currency)).foregroundStyle(BaryaTokens.positive)
                    Text("\(displayDay(next.date)) · estimate")
                } else {
                    Text("Add shifts in Work").foregroundStyle(BaryaTokens.muted)
                }
            }
            row("Bills in 14 days", icon: "calendar.badge.clock") {
                Text(Money.label(Decimal(brief.billsTotal) / 100, currency: currency))
                Text("\(brief.billsDue) due")
            }
            row("Lowest projected cash", icon: "chart.line.downtrend.xyaxis") {
                Text(Money.label(brief.lowest, currency: currency))
                    .foregroundStyle(brief.lowest.hasPrefix("-") ? BaryaTokens.negative : BaryaTokens.text)
                Text(brief.firstShortfall.map { "short on \(displayDay($0))" } ?? "next \(brief.days) days")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BaryaTokens.surface, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(BaryaTokens.border))
    }

    private func row<Content: View>(_ title: String, icon: String, @ViewBuilder value: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(BaryaTokens.primary).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).foregroundStyle(BaryaTokens.muted)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { value() }
                    VStack(alignment: .leading, spacing: 2) { value() }
                }
                .font(.headline.monospacedDigit())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct CostInTimeCard: View {
    let rate: CostInTime.Rate?
    @State private var price = ""
    @State private var commute = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cost in time").font(.system(.title2, design: .serif)).accessibilityAddTraits(.isHeader)
            if let rate {
                Text("Your estimated take-home is \(Money.label(Decimal(rate.hourly) / 100, currency: .CAD)) per hour worked, after CPP, EI and income tax.")
                    .font(.subheadline).foregroundStyle(BaryaTokens.muted)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { fields }
                    VStack(spacing: 10) { fields }
                }
                result(rate)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.updatesFrequently)
            } else {
                Text("Add shifts in an upcoming pay period to measure purchases in working time.")
                    .font(.subheadline).foregroundStyle(BaryaTokens.muted)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BaryaTokens.surface, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(BaryaTokens.border))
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
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(CostInTime.hours(minutes)).font(.title2.weight(.semibold).monospacedDigit())
                    Text("of work" + (tenths.map { ", about \($0 / 10).\($0 % 10) shifts" } ?? ""))
                        .foregroundStyle(BaryaTokens.muted)
                }
                .accessibilityIdentifier("cost-result")
            }
        } else {
            Text("Enter amounts with up to two decimal places.").font(.subheadline).foregroundStyle(BaryaTokens.negative)
        }
    }
}
