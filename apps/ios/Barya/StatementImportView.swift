import SwiftUI
import UniformTypeIdentifiers

/// Imports an earning statement: text is read on this device, parsed by the API, reviewed, then queued.
struct StatementImportView: View {
    let store: WalletStore
    var sharedFile: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var stage = Stage.choose
    @State private var draft = StatementDraft()
    @State private var employmentId: UUID?
    @State private var feedback = 0

    enum Stage: Equatable {
        case choose, reading, review, saved
        case failed(String)
    }

    private var employments: [Employment] { store.local.effectiveEmployments }

    var body: some View {
        Form {
            Section {
                Label("The document stays on this iPhone. Barya reads its text here and sends only that text to your Barya server to find the figures.",
                      systemImage: "lock.iphone")
                    .font(.subheadline)
                    .accessibilityIdentifier("statement-privacy")
            }
            switch stage {
            case .choose, .failed:
                Section {
                    Button("Choose PDF or image", systemImage: "doc.badge.plus") { picking = true }
                        .accessibilityIdentifier("choose-statement")
                    if case .failed(let message) = stage {
                        Text(message).foregroundStyle(BaryaTokens.negative)
                    }
                } footer: {
                    Text("Scanned pages and photos are read with on-device text recognition. You can also share a PDF to Barya from Files or Mail.")
                }
            case .reading:
                Section { Text("Reading the statement on this device").foregroundStyle(BaryaTokens.muted) }
            case .review:
                review
            case .saved:
                Section {
                    Label("Statement queued. It syncs with your wallet and appears in Review paycheques.", systemImage: "checkmark.circle")
                        .foregroundStyle(BaryaTokens.positive)
                    Button("Import another") { reset() }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(BaryaTokens.canvas)
        .navigationTitle("Import pay statement")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .sensoryFeedback(.success, trigger: feedback)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .image]) { result in
            if case .success(let url) = result { Task { await read(url) } }
        }
        .task {
            employmentId = employmentId ?? employments.first?.id
            if let sharedFile, stage == .choose { await read(sharedFile) }
        }
    }

    @ViewBuilder private var review: some View {
        Section {
            Picker("Employer", selection: $employmentId) {
                ForEach(employments) { Text($0.name).tag(Optional($0.id)) }
            }
            field("employer")
            if draft.duplicate(of: store.local.effectiveStatements, employmentId: employmentId) {
                Label("A statement with this text or pay date is already imported.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(BaryaTokens.pending)
            }
        } header: {
            Text("Statement")
        } footer: {
            Text("\(draft.source == .pdf ? "PDF" : "Image")\(draft.recognizedPages > 0 ? ", \(draft.recognizedPages) page\(draft.recognizedPages == 1 ? "" : "s") read with text recognition" : ""). Check every figure against your statement.")
        }
        Section("Dates") {
            ForEach(StatementDraft.dateFields, id: \.self) { field($0) }
        }
        Section("Amounts") {
            ForEach(StatementDraft.amountFields, id: \.self) { field($0) }
        }
        Section {
            Toggle("Include year-to-date figures", isOn: $draft.includeYTD)
            if draft.includeYTD {
                ForEach(StatementDraft.ytdFields, id: \.self) { name in
                    LabeledContent(StatementDraft.titles[name] ?? name) {
                        TextField("0.00", text: binding(name)).keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    }
                }
            }
        } header: {
            Text("Year to date")
        } footer: {
            Text("Year-to-date CPP and EI replace estimates for later cheques this year, so CPP and EI stop at their annual maximums.")
        }
        if !draft.checks.isEmpty {
            Section("Extraction checks") {
                ForEach(draft.checks, id: \.name) { check in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(check.name, systemImage: check.passed ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(check.passed ? BaryaTokens.positive : BaryaTokens.pending)
                        Text(check.detail).font(.caption).foregroundStyle(BaryaTokens.muted)
                    }
                }
            }
        }
        Section {
            let statement = employmentId.flatMap { draft.statement(employmentId: $0) }
            Button("Save statement", systemImage: "tray.and.arrow.down") { save(statement) }
                .disabled(statement == nil)
                .accessibilityIdentifier("save-statement")
            if case .failure(let problem) = draft.validate() {
                Text(problem.message).font(.caption).foregroundStyle(BaryaTokens.negative)
            }
            Button("Choose a different file", role: .cancel) { reset() }
        }
    }

    private func field(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(StatementDraft.titles[name] ?? name) {
                TextField(StatementDraft.dateFields.contains(name) ? "YYYY-MM-DD" : "Not on statement", text: binding(name))
                    .keyboardType(name == "employer" ? .default : StatementDraft.dateFields.contains(name) ? .numbersAndPunctuation : .decimalPad)
                    .multilineTextAlignment(.trailing).monospacedDigit()
                    .accessibilityIdentifier("statement-\(name)")
            }
            if name == "otherDeductions" {
                ForEach(draft.deductions, id: \.line) { item in
                    Text("Line \(item.line): \(item.source)").font(.caption).foregroundStyle(BaryaTokens.muted)
                }
            }
            if let found = draft.found[name] {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(found.confidence.capitalized)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(found.confidence == "high" ? BaryaTokens.positive.opacity(0.15) : BaryaTokens.pending.opacity(0.15)))
                    Text("Line \(found.line): \(found.source)").font(.caption).foregroundStyle(BaryaTokens.muted).lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(found.confidence) confidence, from line \(found.line): \(found.source)")
            }
        }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { draft.values[name, default: ""] }, set: { draft.values[name] = $0 })
    }

    private func read(_ url: URL) async {
        stage = .reading
        do {
            let extracted = try await StatementExtractor().extract(from: url)
            let parsed = try await store.parseStatement(text: extracted.text)
            draft = StatementDraft(parsed: parsed, extracted: extracted)
            stage = .review
        } catch {
            if !Task.isCancelled { stage = .failed(error.localizedDescription) }
        }
    }

    private func save(_ statement: PayStatement?) {
        guard let statement, store.enqueue(Mutation(kind: .statement, statement: statement)) else { return }
        feedback += 1
        if let sharedFile { SharedInbox.remove(sharedFile) }
        stage = .saved
        Task { await store.sync() }
    }

    private func reset() {
        if let sharedFile { SharedInbox.remove(sharedFile) }
        draft = StatementDraft()
        stage = .choose
    }
}

/// The editable statement figures. Every value is an exact decimal string; nothing is filled in from estimates.
struct StatementDraft: Equatable {
    static let dateFields = ["payDate", "periodStart", "periodEnd"]
    static let amountFields = ["hours", "overtimeHours", "vacationPay", "holidayPay", "gross", "cpp", "cpp2", "ei", "federalTax", "provincialTax", "incomeTax", "otherDeductions", "net"]
    static let ytdFields = ["ytdPensionable", "ytdCpp", "ytdCpp2", "ytdEi"]
    static let titles = [
        "employer": "Employer on statement", "overtimeHours": "Overtime hours", "vacationPay": "Vacation pay", "holidayPay": "Holiday pay",
        "payDate": "Pay date", "periodStart": "Period start", "periodEnd": "Period end", "hours": "Hours",
        "gross": "Gross pay", "cpp": "CPP", "cpp2": "CPP2", "ei": "EI", "federalTax": "Federal tax", "provincialTax": "Provincial tax",
        "incomeTax": "Combined tax", "otherDeductions": "Other deductions", "net": "Net pay",
        "ytdPensionable": "Pensionable", "ytdCpp": "CPP", "ytdCpp2": "CPP2", "ytdEi": "EI"
    ]

    struct Found: Equatable {
        let confidence: String
        let line: Int
        let source: String
    }

    var values: [String: String] = [:]
    var found: [String: Found] = [:]
    var checks: [ParsedStatement.Check] = []
    var deductions: [ParsedStatement.Field] = []
    var hash = ""
    var source = PayStatement.Source.pdf
    var recognizedPages = 0
    var includeYTD = false

    static func == (a: Self, b: Self) -> Bool { a.values == b.values && a.hash == b.hash && a.includeYTD == b.includeYTD }

    init() {}

    init(parsed: ParsedStatement, extracted: StatementExtractor.Result) {
        hash = extracted.hash
        source = extracted.source
        recognizedPages = extracted.recognizedPages
        checks = parsed.checks
        deductions = parsed.deductions ?? []
        for field in parsed.fields {
            values[field.name] = field.value
            found[field.name] = Found(confidence: field.confidence, line: field.line, source: field.source)
        }
        let ytd = Dictionary(parsed.fields.compactMap { field in field.ytd.map { (field.name, $0) } }, uniquingKeysWith: { first, _ in first })
        values["ytdCpp"] = ytd["cpp"]
        values["ytdCpp2"] = ytd["cpp2"]
        values["ytdEi"] = ytd["ei"]
    }

    func duplicate(of statements: [PayStatement], employmentId: UUID?) -> Bool {
        statements.contains { $0.documentHash == hash || ($0.employmentId == employmentId && $0.payDate == values["payDate"]) }
    }

    private func amount(_ name: String) -> String?? {
        let raw = values[name, default: ""].trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return .some(nil) }
        guard let wire = Money.wire(raw, allowNegative: true), let value = Money.decimal(wire), value >= 0, value <= 1_000_000_000 else { return nil }
        return .some(wire)
    }

    private func day(_ name: String) -> String? {
        let raw = values[name, default: ""].trimmingCharacters(in: .whitespaces)
        guard raw.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil, parsedDay(raw) != nil else { return nil }
        return raw
    }

    /// Checks the API's rules before the draft leaves the device.
    func validate() -> Result<Void, DraftProblem> {
        guard day("payDate") != nil, day("periodEnd") != nil else { return .failure(DraftProblem(message: "Enter the pay date and period end as YYYY-MM-DD.")) }
        if !values["periodStart", default: ""].isEmpty && day("periodStart") == nil {
            return .failure(DraftProblem(message: "Enter the period start as YYYY-MM-DD, or leave it empty."))
        }
        for name in Self.amountFields + (includeYTD ? Self.ytdFields : []) where amount(name) == nil {
            return .failure(DraftProblem(message: "\(Self.titles[name] ?? name) must be zero or positive with up to two decimal places."))
        }
        for name in ["gross", "net"] + (includeYTD ? Self.ytdFields : []) where amount(name) == .some(nil) {
            return .failure(DraftProblem(message: "Enter \(Self.titles[name] ?? name)."))
        }
        if let gross = amount("gross").flatMap({ $0 }).flatMap(Money.decimal), let net = amount("net").flatMap({ $0 }).flatMap(Money.decimal), net > gross {
            return .failure(DraftProblem(message: "Net pay cannot exceed gross pay."))
        }
        let employer = values["employer", default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        if !employer.isEmpty && !isSafeLabel(employer, limit: 120) {
            return .failure(DraftProblem(message: "Enter an employer name of up to 120 characters."))
        }
        func number(_ name: String) -> Decimal? { amount(name).flatMap { $0 }.flatMap(Money.decimal) }
        if number("incomeTax") != nil && (number("federalTax") != nil || number("provincialTax") != nil) {
            return .failure(DraftProblem(message: "Keep either combined tax or the separate tax lines."))
        }
        let deductions = ["cpp", "cpp2", "ei", "incomeTax", "federalTax", "provincialTax", "otherDeductions"].compactMap(number).reduce(0, +)
        if let gross = number("gross"), let net = number("net"), gross - deductions != net {
            return .failure(DraftProblem(message: "Gross minus deductions must equal net pay. Check each amount, including other deductions."))
        }
        return .success(())
    }

    func statement(employmentId: UUID) -> PayStatement? {
        guard case .success = validate(), let payDate = day("payDate"), let periodEnd = day("periodEnd"),
              let gross = amount("gross") ?? nil, let net = amount("net") ?? nil else { return nil }
        let optional = { (name: String) in amount(name) ?? nil }
        var ytd: YearToDate?
        if includeYTD, let pensionable = optional("ytdPensionable"), let cpp = optional("ytdCpp"), let cpp2 = optional("ytdCpp2"), let ei = optional("ytdEi") {
            ytd = YearToDate(asOf: payDate, pensionable: pensionable, cpp: cpp, cpp2: cpp2, ei: ei)
        }
        return PayStatement(employmentId: employmentId, documentHash: hash.isEmpty ? nil : hash, source: hash.isEmpty ? .manual : source,
                            periodStart: day("periodStart"), periodEnd: periodEnd, payDate: payDate,
                            employer: values["employer"].flatMap { $0.isEmpty ? nil : $0 }, overtimeHours: optional("overtimeHours"),
                            vacationPay: optional("vacationPay"), holidayPay: optional("holidayPay"), hours: optional("hours"),
                            gross: gross, net: net, cpp: optional("cpp"), cpp2: optional("cpp2"), ei: optional("ei"),
                            federalTax: optional("federalTax"), provincialTax: optional("provincialTax"), incomeTax: optional("incomeTax"),
                            otherDeductions: optional("otherDeductions"), ytd: ytd)
    }
}
