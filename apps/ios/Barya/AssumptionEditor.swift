import SwiftUI

struct AssumptionEditor: View {
    typealias Assumption = SavedScenario.Assumption
    @State var change: Assumption
    let wallet: Wallet
    var offers: [Employment] = []
    let save: (Assumption) -> Void
    @State private var shiftJob: Employment?
    @State private var editingJob = false
    @Environment(\.dismiss) private var dismiss

    private var jobs: [Employment] {
        wallet.plans.employments + offers.filter { job in !wallet.plans.employments.contains { $0.id == job.id } }
    }
    private var needsJob: Bool { [.raise, .endJob, .weeklyShifts, .fewerShifts, .extraShifts].contains(change.kind) }
    private var repeats: Bool { [.weeklyShifts, .fewerShifts, .recurring].contains(change.kind) }
    private var hasAmount: Bool { [.purchase, .income, .recurring, .raise, .loan, .billChange].contains(change.kind) }

    private func string(_ key: WritableKeyPath<Assumption, String?>) -> Binding<String> {
        Binding(get: { change[keyPath: key] ?? "" }, set: { change[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func decimalText(_ key: WritableKeyPath<Assumption, String?>) -> Binding<String> {
        let separator = Locale.current.decimalSeparator ?? "."
        return Binding(get: { (change[keyPath: key] ?? "").replacingOccurrences(of: ".", with: separator) }, set: { text in
            change[keyPath: key] = text.isEmpty ? nil : text.replacingOccurrences(of: separator, with: ".")
        })
    }

    private func day(_ label: String, _ key: WritableKeyPath<Assumption, String?>) -> some View {
        DatePicker(label, selection: Binding(get: { change[keyPath: key].flatMap(parsedDay) ?? .now },
                                             set: { change[keyPath: key] = ledgerDay($0) }), displayedComponents: .date)
    }

    var body: some View {
        Form {
            Picker("Change", selection: Binding(get: { change.kind }, set: { kind in
                change = Assumption(kind: kind, description: change.description, date: kind == .extraShifts ? nil : ledgerDay(.now))
                if kind == .recurring { change.direction = "expense"; change.cadence = "monthly" }
                if kind == .loan { change.termMonths = 60 }
                if kind == .weeklyShifts { change.start = "09:00"; change.end = "17:00" }
            })) {
                ForEach(Assumption.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Description", text: string(\.description))
            if change.kind != .extraShifts { day("Effective date", \.date) }
            if repeats {
                Toggle("Set end date", isOn: Binding(get: { change.until != nil }, set: { change.until = $0 ? change.date : nil }))
                if change.until != nil { day("Until", \.until) }
            }
            if hasAmount {
                TextField(change.kind == .billChange ? "New amount (blank removes bill)" : "Amount", text: decimalText(\.amount))
                    .keyboardType(.decimalPad)
            }
            if change.kind == .recurring {
                Picker("Direction", selection: string(\.direction)) {
                    Text("Expense").tag("expense"); Text("Income").tag("income")
                }
                Picker("Repeats", selection: string(\.cadence)) {
                    ForEach(["weekly", "biweekly", "monthly"], id: \.self) { Text($0.capitalized).tag($0) }
                }
            }
            if needsJob || change.kind == .job {
                Picker(needsJob ? "Employment" : "Replaces", selection: string(needsJob ? \.employmentId : \.replaces)) {
                    Text(needsJob ? "Choose employer" : "Keep current jobs").tag("")
                    ForEach(jobs) { job in Text(job.name).tag(job.id.uuidString.lowercased()) }
                }
            }
            if change.kind == .job {
                Button(change.employment?.name ?? "Set employment terms") { editingJob = true }
            }
            if change.kind == .billChange {
                Picker("Bill", selection: string(\.obligationId)) {
                    Text("Choose bill").tag("")
                    ForEach(wallet.plans.obligations) { Text($0.name).tag($0.id.uuidString.lowercased()) }
                }
            }
            if [.weeklyShifts, .fewerShifts].contains(change.kind) {
                Section("Workdays") {
                    ForEach(0..<7) { n in
                        Toggle(Calendar.current.weekdaySymbols[n], isOn: Binding(get: { change.weekdays?.contains(n) == true }, set: { on in
                            var days = Set(change.weekdays ?? [])
                            if on { days.insert(n) } else { days.remove(n) }
                            change.weekdays = days.sorted()
                        }))
                    }
                }
            }
            if change.kind == .weeklyShifts {
                TextField("Start (HH:mm)", text: string(\.start))
                TextField("End (HH:mm)", text: string(\.end))
                Stepper("Unpaid break: \(change.breakMinutes ?? 0) min", value: Binding(get: { change.breakMinutes ?? 0 }, set: { change.breakMinutes = $0 }), in: 0...720)
            }
            if change.kind == .extraShifts { shifts }
            if change.kind == .loan {
                TextField("Down payment", text: decimalText(\.downPayment)).keyboardType(.decimalPad)
                TextField("Annual rate (%)", text: decimalText(\.annualRate)).keyboardType(.decimalPad)
                Stepper("Term: \(change.termMonths ?? 60) months", value: Binding(get: { change.termMonths ?? 60 }, set: { change.termMonths = $0 }), in: 1...120)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(BaryaTokens.muted) }
            Button("Apply change") { save(change); dismiss() }.disabled(problem != nil)
        }
        .navigationTitle("Hypothetical change")
        .sheet(item: $shiftJob) { job in
            ShiftForm(employment: job) { mutation in
                guard let additions = mutation.shifts else { return false }
                change.shifts = (change.shifts ?? []) + additions
                return true
            }
        }
        .sheet(isPresented: $editingJob) {
            EmploymentForm(wallet: wallet, existing: change.employment) { mutation in
                change.employment = mutation.employment
                return change.employment != nil
            }
        }
    }

    @ViewBuilder private var shifts: some View {
        Section("Extra shifts") {
            ForEach(change.shifts ?? []) { shift in
                VStack(alignment: .leading) {
                    Text("\(shift.date) · \(shift.start)–\(shift.end)")
                    Text("\(shift.breakMinutes) min unpaid").font(.caption)
                }
            }.onDelete { change.shifts?.remove(atOffsets: $0) }
            if let job = jobs.first(where: { $0.id.uuidString.lowercased() == change.employmentId }) {
                Button("Add shift", systemImage: "plus") { shiftJob = job }
                    .disabled((change.shifts?.count ?? 0) >= 100)
            }
        }
    }

    private var problem: String? {
        if let label = change.description, !isSafeLabel(label, limit: 80) { return "Use up to 80 characters for the description." }
        if let until = change.until, until < (change.date ?? "") { return "Choose an end date on or after the effective date." }
        if hasAmount && !(change.kind == .billChange && change.amount == nil) {
            guard let amount = change.amount.flatMap(Money.decimal), amount > 0, amount < 100_000_000_000 else { return "Enter a positive amount with up to two decimal places." }
        }
        if needsJob && change.employmentId == nil { return "Choose an employer." }
        if change.kind == .job && change.employment == nil { return "Set the hypothetical employment terms." }
        if change.kind == .billChange && change.obligationId == nil { return "Choose a bill." }
        if [.weeklyShifts, .fewerShifts].contains(change.kind), change.weekdays?.isEmpty != false { return "Choose at least one weekday." }
        if change.kind == .weeklyShifts {
            let clock = /(?:[01][0-9]|2[0-3]):[0-5][0-9]/
            if change.start?.wholeMatch(of: clock) == nil || change.end?.wholeMatch(of: clock) == nil || change.start == change.end { return "Enter distinct start and end times in 24-hour format." }
        }
        if change.kind == .extraShifts && change.shifts?.isEmpty != false { return "Add at least one shift." }
        if change.kind == .loan {
            guard let down = Money.decimal(change.downPayment ?? "0"), down >= 0, down < (change.amount.flatMap(Money.decimal) ?? 0),
                  let rate = Money.decimal(change.annualRate ?? "0"), (0...60).contains(rate) else {
                return "Enter a down payment below the price and an annual rate from 0 to 60%."
            }
        }
        return nil
    }
}
