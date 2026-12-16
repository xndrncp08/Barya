import SwiftUI

struct GravityNode: Codable, Equatable, Identifiable {
    let id, value, detail: String
    let inputs: [String]

    func label(_ currency: Currency) -> String {
        id == "Shifts" ? value : Money.label(value, currency: currency)
    }

    func change(from baseline: [Self], currency: Currency) -> String? {
        guard let previous = baseline.first(where: { $0.id == id }),
              let before = Money.decimal(previous.value), let after = Money.decimal(value), before != after else { return nil }
        let delta = after - before
        return (delta > 0 ? "+" : "") + (id == "Shifts" ? "\(delta)" : Money.label(delta, currency: currency))
    }

    static func path(_ focus: String, nodes: [Self]) -> Set<String> {
        var path: Set<String> = [focus]
        func walk(_ id: String, upstream: Bool) {
            for node in nodes where !path.contains(node.id) {
                let input = nodes.first { $0.id == id }?.inputs.contains(node.id) == true
                if upstream ? input : node.inputs.contains(id) {
                    path.insert(node.id)
                    walk(node.id, upstream: upstream)
                }
            }
        }
        walk(focus, upstream: true)
        walk(focus, upstream: false)
        return path
    }
}

struct GravityView: View {
    let store: WalletStore
    var initial = "Forecast"
    @State private var currency = Currency.CAD
    @State private var days = 90
    @State private var choice = ""
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var amount = ""
    @State private var draft: SavedScenario?
    @State private var result: MultiverseResult?
    @State private var error: String?
    @State private var retry = 0
    @FocusState private var typing: Bool

    private struct Query: Equatable {
        let request: MultiverseRequest
        let version: Int
        let ready: Bool
        let retry: Int
    }

    var body: some View {
        let today = ledgerDay(.now)
        let saved = (store.wallet?.plans.scenarios ?? []).filter { !$0.archived }
        let ids = saved.filter { $0.id.uuidString == choice }.map(\.id)
        let query = Query(request: MultiverseRequest(currency: currency, anchorDate: today, days: days, scenarioIds: ids, draft: draft),
                          version: store.wallet?.version ?? 0, ready: store.connection == .current && store.local.queue.isEmpty, retry: retry)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
                    Picker("Compare with current plan", selection: $choice) {
                        Text("Current plan").tag("")
                        Text("Purchase tomorrow").tag("purchase")
                        Text("Extra income tomorrow").tag("income")
                        ForEach(saved) { Text($0.name).tag($0.id.uuidString) }
                    }
                    .accessibilityIdentifier("Gravity comparison")
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Picker("Currency", selection: $currency) {
                        ForEach(Currency.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                if choice == "purchase" || choice == "income" {
                    HStack {
                        TextField("Amount (\(currency.rawValue))", text: $amount)
                            .keyboardType(.decimalPad).focused($typing).textFieldStyle(.roundedBorder)
                        Button("Compare") {
                            guard let value = Money.wire(amount, allowNegative: false) else { return }
                            typing = false
                            draft = SavedScenario(name: choice == "purchase" ? "Purchase tomorrow" : "Extra income tomorrow",
                                                  baseVersion: query.version, changes: [
                                                    .init(kind: choice == "purchase" ? .purchase : .income,
                                                          date: addingDays(today, 1), amount: value)
                                                  ])
                        }
                        .buttonStyle(.bordered).disabled(Money.wire(amount, allowNegative: false) == nil)
                    }
                }
                Picker("Horizon", selection: $days) {
                    Text("30D").tag(30)
                    Text("90D").tag(90)
                    Text("1Y").tag(365)
                }.pickerStyle(.segmented)
                if !query.ready {
                    Text("Reconnect and sync changes to trace your plan.")
                } else if let error {
                    Text(error).foregroundStyle(BaryaTokens.negative)
                    Button("Retry") { retry += 1 }
                } else if let result {
                    GravityMap(baseline: result.baseline, branch: result.branches.first ?? result.baseline, currency: result.currency, focus: initial)
                } else {
                    ProgressView("Tracing cash flows").frame(maxWidth: .infinity, minHeight: 420)
                }
                Text("Trace a shift, loan or purchase in Decision Lab or compare saved Multiverse plans. Comparisons never change the ledger.")
                    .font(.footnote).foregroundStyle(BaryaTokens.muted)
            }.padding(.horizontal).padding(.bottom)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: choice) { draft = nil }
        .onChange(of: amount) { draft = nil }
        .refreshable { await store.sync(); retry += 1 }
        .task(id: query) {
            result = nil
            error = nil
            guard query.ready else { return }
            do {
                let value = try await store.compare(query.request)
                if !Task.isCancelled { result = value }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct GravityLink: View {
    let baseline, branch: MultiverseResult.Branch
    let currency: Currency
    var body: some View {
        NavigationLink {
            ScrollView {
                GravityMap(baseline: baseline, branch: branch, currency: currency).padding()
            }.navigationTitle("Gravity")
        } label: {
            Label("Trace in Gravity · \(branch.name)", systemImage: "circle.hexagongrid")
        }
    }
}

private struct GravityMap: View {
    let baseline, branch: MultiverseResult.Branch
    let currency: Currency
    @State var focus = "Forecast"
    @State private var list = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private var nodes: [GravityNode] { branch.gravity ?? [] }
    private var comparing: Bool { branch.id != baseline.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(branch.name).font(.title3.bold())
            Text("\(comparing ? "Hypothetical" : "Estimated") · through \(displayDay(branch.points.last?.date ?? ""))")
                .font(.caption).foregroundStyle(BaryaTokens.muted)
                .accessibilityLabel("\(comparing ? "Hypothetical" : "Estimated"), \(currency.rawValue), ledger version \(branch.evaluatedAt), through \(displayDay(branch.points.last?.date ?? ""))")
            if baseline.evaluatedAt != branch.evaluatedAt {
                Text("Pinned scenario. Differences from v\(baseline.evaluatedAt) include wallet changes.").font(.footnote)
            }
            if let selected = nodes.first(where: { $0.id == focus }), let base = baseline.gravity {
                Picker("Gravity view", selection: $list) {
                    Text("Map").tag(false)
                    Text("List").tag(true)
                }.pickerStyle(.segmented)
                if list {
                    ForEach(nodes) { node in
                        row(node, title: node.id, value: node.label(currency),
                            note: node.inputs.isEmpty ? "No incoming paths" : "From " + node.inputs.joined(separator: ", "))
                    }
                } else {
                    GravityOrbit(nodes: nodes, focus: $focus)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(focus).font(.headline)
                    Text(selected.label(currency)).font(.largeTitle.weight(.medium)).monospacedDigit().minimumScaleFactor(0.65)
                    if comparing {
                        Text((selected.change(from: base, currency: currency) ?? "Unchanged") + " vs current plan").font(.subheadline)
                    }
                    Text(selected.detail).font(.subheadline).foregroundStyle(BaryaTokens.muted)
                    if focus == "Goals" {
                        ForEach(branch.goals ?? []) { goal in LabeledContent(goal.name, value: goal.outcome).font(.footnote) }
                    }
                }.accessibilityElement(children: .combine)
                let linked = nodes.filter { selected.inputs.contains($0.id) || $0.inputs.contains(focus) }
                if linked.isEmpty { Text("No active paths in this period.").font(.footnote) }
                ForEach(linked) { node in
                    row(node, title: (node.inputs.contains(focus) ? "Feeds " : "From ") + node.id, value: node.label(currency))
                }
                if comparing {
                    Text("Changes vs current plan").font(.headline)
                    let changed = nodes.filter { $0.change(from: base, currency: currency) != nil }
                    if changed.isEmpty { Text("No change to these totals.") }
                    ForEach(changed) { node in
                        row(node, title: node.id, value: node.change(from: base, currency: currency) ?? "")
                    }
                }
            } else {
                Text("Gravity requires an updated projection service.")
            }
        }
        .onAppear { if typeSize.isAccessibilitySize { list = true } }
        .sensoryFeedback(.selection, trigger: focus)
        .animation(reduceMotion ? nil : .snappy, value: focus)
    }

    private func row(_ node: GravityNode, title: String, value: String, note: String? = nil) -> some View {
        Button { focus = node.id } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title)
                    if let note { Text(note).font(.caption).foregroundStyle(BaryaTokens.muted) }
                }
                Spacer()
                Text(value).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(node.id == focus ? .isSelected : [])
    }
}

private struct GravityOrbit: View {
    let nodes: [GravityNode]
    @Binding var focus: String
    @State private var zoom: CGFloat = 1
    @State private var signal: CGFloat = 0
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let layout: [String: (CGFloat, CGFloat, String)] = [
        "Shifts": (21, 17, "briefcase"), "Accounts": (50, 10, "wallet.bifold"), "Autopilot": (79, 17, "point.3.connected.trianglepath.dotted"),
        "Income": (14, 41, "arrow.up.right"), "Forecast": (50, 47, "circle.hexagongrid"), "Goals": (86, 41, "target"),
        "Expenses": (15, 65, "receipt"), "Loans": (85, 65, "building.columns"),
        "Credit": (32, 84, "creditcard"), "Net worth": (66, 84, "chart.line.uptrend.xyaxis")
    ]

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView([.horizontal, .vertical], showsIndicators: false) {
                        system(size: CGSize(width: geo.size.width * zoom, height: geo.size.height * zoom))
                    }
                    .scrollDisabled(zoom == 1)
                    .onChange(of: zoom) { proxy.scrollTo(focus, anchor: .center) }
                }
            }.frame(height: 392)
            HStack {
                Button("Zoom out", systemImage: "minus") { zoom -= 0.5 }.disabled(zoom == 1).labelStyle(.iconOnly)
                Button("\(Int(zoom * 100))%") { zoom = 1 }.font(.footnote).accessibilityLabel("Reset zoom \(Int(zoom * 100))%")
                Button("Zoom in", systemImage: "plus") { zoom += 0.5 }.disabled(zoom == 2).labelStyle(.iconOnly)
            }.buttonStyle(.bordered).tint(.white).padding(.bottom, 8)
        }
        .background(RadialGradient(colors: [Color(red: 0.19, green: 0.26, blue: 0.21), Color(red: 0.07, green: 0.11, blue: 0.15), .black],
                                   center: .center, startRadius: 0, endRadius: 350))
        .clipShape(RoundedRectangle(cornerRadius: 23))
        .foregroundStyle(.white)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(duration: 0.35)) { arrived = true } }
        .onChange(of: focus, initial: true) {
            signal = 0
            if !reduceMotion { withAnimation(.easeOut(duration: 0.65)) { signal = 1 } }
        }
    }

    private func system(size: CGSize) -> some View {
        let lit = GravityNode.path(focus, nodes: nodes)
        func point(_ id: String) -> CGPoint {
            let coords = Self.layout[id] ?? (50, 47, "")
            return CGPoint(x: coords.0 * size.width / 100, y: coords.1 * size.height / 100)
        }
        return ZStack {
            ForEach([38, 60, 78, 92], id: \.self) { diameter in
                Ellipse().stroke(.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: diameter == 78 ? [1, 4] : []))
                    .frame(width: size.width * CGFloat(diameter) / 100, height: size.height * CGFloat(diameter) / 104)
                    .position(point("Forecast"))
            }
            ForEach(nodes) { node in
                ForEach(node.inputs, id: \.self) { source in
                    let line = connection(from: point(source), to: point(node.id))
                    let active = lit.contains(source) && lit.contains(node.id)
                    line.stroke(active ? BaryaTokens.citron.opacity(0.65) : Color.white.opacity(0.3), lineWidth: 1.3)
                    if active && !reduceMotion {
                        line.trim(from: signal * 0.94, to: 0.06 + signal * 0.94).stroke(.white, lineWidth: 3)
                    }
                }
            }
            ForEach(nodes) { node in
                orb(node, lit: lit.contains(node.id)).id(node.id).position(point(node.id))
            }
        }
        .frame(width: size.width, height: size.height)
        .rotationEffect(.degrees(arrived || reduceMotion ? 0 : -3))
        .opacity(arrived || reduceMotion ? 1 : 0)
    }

    private func connection(from a: CGPoint, to b: CGPoint) -> Path {
        let bend: CGFloat = 0.19
        let x: CGFloat = (a.x + b.x) / 2 + (b.y - a.y) * bend
        let y: CGFloat = (a.y + b.y) / 2 - (b.x - a.x) * bend
        var line = Path()
        line.move(to: a)
        line.addQuadCurve(to: b, control: CGPoint(x: x, y: y))
        return line
    }

    private func orb(_ node: GravityNode, lit: Bool) -> some View {
        let selected = focus == node.id
        let size: CGFloat = node.id == "Forecast" ? 60 : 44
        let colors = selected ? [Color.white, BaryaTokens.citron, BaryaTokens.forest] : [Color.gray, BaryaTokens.graphite, Color.black]
        return Button { focus = node.id } label: {
            Image(systemName: Self.layout[node.id]?.2 ?? "circle")
                .font(.system(size: size * 0.43))
                .foregroundStyle(selected ? .black : lit ? BaryaTokens.citron : .white)
                .frame(width: size, height: size)
                .background(RadialGradient(colors: colors, center: .topLeading, startRadius: 0, endRadius: size * 1.2), in: Circle())
                .overlay(Circle().stroke(lit ? BaryaTokens.citron : .white.opacity(0.45)))
                .shadow(color: selected ? BaryaTokens.citron.opacity(0.5) : .black, radius: selected ? 14 : 5)
                .scaleEffect(selected ? 1.1 : 1)
                .overlay(alignment: .bottom) {
                    Text(node.id).font(.system(size: 12, weight: .medium)).fixedSize()
                        .padding(.horizontal, 4).background(.black.opacity(0.7), in: Capsule()).offset(y: 23)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(node.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
