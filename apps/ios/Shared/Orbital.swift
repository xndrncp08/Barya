import SwiftUI

/// Exact money text: an explicit sign, the currency and whole part, and the fraction set apart.
nonisolated enum FigureText {
    struct Parts: Equatable {
        let sign: String
        let whole: String
        let fraction: String
    }

    static func parts(_ cents: Int64, code: String, signed: Bool = false, locale: Locale = .current) -> Parts {
        let text = (Decimal(cents.magnitude) / 100).formatted(.currency(code: code).locale(locale))
        let sign = cents < 0 ? "−" : (signed && cents > 0 ? "+" : "")
        guard let separator = text.range(of: locale.decimalSeparator ?? ".", options: .backwards) else {
            return Parts(sign: sign, whole: text, fraction: "")
        }
        return Parts(sign: sign, whole: String(text[..<separator.lowerBound]), fraction: String(text[separator.lowerBound...]))
    }

    static func plain(_ cents: Int64, code: String, signed: Bool = false, locale: Locale = .current) -> String {
        let parts = parts(cents, code: code, signed: signed, locale: locale)
        return parts.sign + parts.whole + parts.fraction
    }

    /// What VoiceOver reads: the full amount with a spoken sign.
    static func spoken(_ cents: Int64, code: String, signed: Bool = false) -> String {
        let amount = (Decimal(cents.magnitude) / 100).formatted(.currency(code: code))
        if cents < 0 { return "minus " + amount }
        return signed && cents > 0 ? "plus " + amount : amount
    }
}

/// Money as an instrument reading: tabular figures, cents at 70% in the secondary colour.
struct Figure: View {
    enum Scale {
        case instrument, workspace, section, emphasis, body, caption

        var points: CGFloat {
            switch self {
            case .instrument: 64
            case .workspace: 32
            case .section: 22
            case .emphasis: 17
            case .body: 15
            case .caption: 12
            }
        }

        var style: Font.TextStyle {
            switch self {
            case .instrument: .largeTitle
            case .workspace: .title
            case .section: .title2
            case .emphasis: .headline
            case .body: .subheadline
            case .caption: .caption
            }
        }

        var weight: Font.Weight {
            switch self {
            case .instrument: .medium
            case .workspace: .semibold
            case .section, .emphasis: .semibold
            case .body, .caption: .medium
            }
        }
    }

    let cents: Int64
    let code: String
    let scale: Scale
    let signed: Bool
    let tone: Color
    @ScaledMetric private var size: CGFloat

    init(_ cents: Int64, code: String = "CAD", scale: Scale = .body, signed: Bool = false, tone: Color = BaryaTokens.text) {
        self.cents = cents
        self.code = code
        self.scale = scale
        self.signed = signed
        self.tone = tone
        _size = ScaledMetric(wrappedValue: scale.points, relativeTo: scale.style)
    }

    var body: some View {
        let parts = FigureText.parts(cents, code: code, signed: signed)
        let fraction = Text(parts.fraction).font(.system(size: size * 0.7, weight: .regular)).foregroundStyle(BaryaTokens.muted)
        Text("\(Text(parts.sign + parts.whole))\(fraction)")
            .font(.system(size: size, weight: scale.weight))
            .monospacedDigit()
            .tracking(scale.points >= 32 ? -0.05 * size : 0)
            .foregroundStyle(tone)
            // Large type shrinks a long figure to fit its line rather than truncating it.
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .accessibilityLabel(FigureText.spoken(cents, code: code, signed: signed))
    }
}

/// A sentence-case label in the instrument colour.
struct InstrumentLabel: View {
    let text: String
    @Environment(\.onEnamel) private var onEnamel
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(onEnamel ? BaryaTokens.enamelInstrument : BaryaTokens.instrument)
    }
}

extension EnvironmentValues {
    /// True on hero enamel, where the instrument grey is too dim; labels use a light sage there instead.
    @Entry var onEnamel = false
}

extension BaryaTokens {
    /// Instrument labels on forest, deep-space and copper enamel (about 9:1 on forest).
    static let enamelInstrument = Color(red: 0.8, green: 0.86, blue: 0.82)
}

/// A short monospaced unit or basis tag, such as EST or V42. Text, not colour, carries the meaning.
struct UnitTag: View {
    let text: String
    var tone: Color = BaryaTokens.instrument
    init(_ text: String, tone: Color = BaryaTokens.instrument) {
        self.text = text
        self.tone = tone
    }

    @Environment(\.onEnamel) private var onEnamel

    var body: some View {
        let tone = onEnamel && self.tone == BaryaTokens.instrument ? BaryaTokens.enamelInstrument : self.tone
        return Text(text.uppercased())
            .font(.caption2.monospaced().weight(.semibold))
            .tracking(0.6)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(tone.opacity(0.7), lineWidth: 1))
            .foregroundStyle(tone)
    }
}

/// The raised surface used for Today’s separate reading groups: a lit top edge and layered shadow lift it
/// off the workspace light; `illuminated` uses the hero enamel instead.
struct Pane<Content: View>: View {
    var spacing: CGFloat = 12
    var illuminated = false
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.onEnamel, illuminated)
            .background {
                if illuminated {
                    OrbitalField().clipShape(.rect(cornerRadius: 24))
                        .shadow(color: .black.opacity(0.22), radius: 22, y: 12)
                        .shadow(color: BaryaTokens.forest.opacity(0.35), radius: 4, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 20).fill(BaryaTokens.surface)
                        .overlay {
                            RoundedRectangle(cornerRadius: 20)
                                .fill(LinearGradient(colors: [.white.opacity(dark ? 0.05 : 0), .clear], startPoint: .top, endPoint: .center))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 20)
                                .strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.14 : 0.95), BaryaTokens.border.opacity(0.55)],
                                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(dark ? 0.3 : 0.04), radius: 1.5, y: 1)
                        .shadow(color: .black.opacity(dark ? 0.42 : 0.09), radius: 18, y: 12)
                }
            }
    }
}

/// Each workspace's ambient light: Home is first light over the forest, Money cool jade, Work copper, Future deep space.
struct OrbitalLight: Equatable {
    let primary: Color
    let secondary: Color

    static let home = OrbitalLight(primary: Color(red: 0.78, green: 0.94, blue: 0.35), secondary: Color(red: 0.12, green: 0.48, blue: 0.32))
    static let money = OrbitalLight(primary: Color(red: 0.37, green: 0.83, blue: 0.63), secondary: Color(red: 0.13, green: 0.5, blue: 0.54))
    static let work = OrbitalLight(primary: Color(red: 0.91, green: 0.66, blue: 0.4), secondary: Color(red: 0.71, green: 0.45, blue: 0.25))
    static let future = OrbitalLight(primary: Color(red: 0.56, green: 0.72, blue: 1.0), secondary: Color(red: 0.48, green: 0.36, blue: 1.0))
}

extension EnvironmentValues {
    @Entry var orbitalLight: OrbitalLight = .home
}

extension View {
    /// A workspace list: full-width grouped surfaces on the page canvas.
    func orbitalList() -> some View {
        listStyle(.insetGrouped).scrollContentBackground(.hidden).background(OrbitalCanvas())
    }

    /// Rows of a workspace list section.
    func orbitalRows() -> some View {
        listRowBackground(BaryaTokens.surface).listRowSeparatorTint(BaryaTokens.border)
    }
}


/// Let decorative motion settle, without stopping functional timers such as Replay.
private struct AmbientTimeline<Content: View>: View {
    let fps: Double
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var running = false
    @State private var visible = true

    var body: some View {
        let active = visible && phase == .active && !reduceMotion
        let frames = TimelineView(.animation(minimumInterval: 1 / fps, paused: !active || !running)) {
            content($0.date)
        }
        .task(id: active) {
            running = active
            guard active else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            running = false
        }
        .onDisappear { running = false }

        if #available(iOS 18.0, *) {
            frames.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        } else {
            frames
        }
    }
}

/// Ambient lighting behind scrolling content, in the workspace's own light. On iOS 18 it is a mesh gradient whose
/// control points drift slowly; Reduce Motion holds it still. `tint` overrides the workspace light.
struct OrbitalCanvas: View {
    var tint: Color? = nil
    @Environment(\.orbitalLight) private var light
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let primary = tint ?? light.primary, secondary = light.secondary
        // Lighter in light mode, where muted text and section headers sit directly on the canvas.
        let strength = scheme == .dark ? 1.0 : 0.55
        ZStack {
            BaryaTokens.canvas
            if #available(iOS 18.0, *) {
                // The drift runs on 40–60 second periods, so 15 frames a second is indistinguishable and cheaper.
                AmbientTimeline(fps: 15) { date in
                    let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                    MeshGradient(width: 3, height: 3, points: Self.points(at: t), colors: [
                        .clear, primary.opacity(0.16 * strength), primary.opacity(0.32 * strength),
                        .clear, .clear, secondary.opacity(0.1 * strength),
                        secondary.opacity(0.22 * strength), .clear, .clear,
                    ])
                }
            } else {
                RadialGradient(colors: [primary.opacity(0.24 * strength), .clear], center: .topTrailing, startRadius: 0, endRadius: 420)
                RadialGradient(colors: [secondary.opacity(0.18 * strength), .clear], center: .bottomLeading, startRadius: 0, endRadius: 460)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Corners stay fixed; the edge midpoints and centre wander on slow, unrelated periods.
    static func points(at t: Double) -> [SIMD2<Float>] {
        func wave(_ period: Double, _ amount: Double) -> Float { Float(sin(t * 2 * .pi / period) * amount) }
        return [
            [0, 0], [0.5 + wave(47, 0.12), 0], [1, 0],
            [0, 0.5 + wave(53, 0.1)], [0.5 + wave(61, 0.1), 0.5 + wave(43, 0.08)], [1, 0.5 + wave(57, 0.1)],
            [0, 1], [0.5 + wave(51, 0.12), 1], [1, 1],
        ]
    }
}

/// The same forest enamel and etched curves used on the web's balance and account gate, with the planet's lit
/// horizon below the figures and a satellite tracing an orbit (still under Reduce Motion).
struct OrbitalField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let limb = Color(red: 0.9, green: 1, blue: 0.67)

    var body: some View {
        ZStack {
            LinearGradient(colors: [BaryaTokens.forest, BaryaTokens.obsidian], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.32, green: 0.53, blue: 0.39).opacity(0.47), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 310)
            Canvas { context, size in
                for offset in 0..<6 {
                    let distance = Double(offset) * 28
                    let oval = CGRect(x: size.width * 0.31 - distance, y: -size.height * 0.88 - distance,
                                      width: size.width * 1.36 + distance * 2, height: size.height * 1.2 + distance * 1.25)
                    context.stroke(Path(ellipseIn: oval), with: .color(.white.opacity(0.12)), lineWidth: 1)
                }
            }
            .mask { LinearGradient(colors: [.white, .clear], startPoint: .topTrailing, endPoint: .bottomLeading) }
            GeometryReader { proxy in
                let size = proxy.size
                let horizon = CGRect(x: size.width * 0.38 - size.width * 0.95, y: size.height * 0.92, width: size.width * 1.9, height: size.height * 1.1)
                Ellipse().fill(RadialGradient(colors: [BaryaTokens.accent.opacity(0.18), .clear], center: .top, startRadius: 0, endRadius: size.height * 0.6))
                    .frame(width: horizon.width, height: horizon.height).position(x: horizon.midX, y: horizon.midY)
                Ellipse().stroke(LinearGradient(colors: [.clear, limb.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing), lineWidth: 1.2)
                    .frame(width: horizon.width, height: horizon.height).position(x: horizon.midX, y: horizon.midY)
                    .shadow(color: BaryaTokens.accent.opacity(0.7), radius: 8)
            }
            AmbientTimeline(fps: 24) { date in
                Canvas { context, size in
                    let orbit = CGRect(x: size.width * 0.28, y: size.height * 0.06, width: size.width * 0.86, height: size.height * 0.5)
                    context.stroke(Path(ellipseIn: orbit), with: .color(.white.opacity(0.2)), lineWidth: 1)
                    guard !reduceMotion else { return }
                    let angle = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 28) / 28 * 2 * .pi
                    let point = CGPoint(x: orbit.midX + cos(angle) * orbit.width / 2, y: orbit.midY + sin(angle) * orbit.height / 2)
                    // The satellite fades out over the left side, where the hero's text sits.
                    let clear = min(1, max(0, (point.x / size.width - 0.58) / 0.14))
                    guard clear > 0 else { return }
                    context.opacity = clear
                    context.addFilter(.shadow(color: BaryaTokens.accent, radius: 7))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(limb))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Composition

/// The enamel behind a hero: the forest of Today and sign-in, the deep space of Future, the copper of Work.
enum EnamelStyle { case forest, space, copper }

struct Enamel: View {
    let style: EnamelStyle

    var body: some View {
        switch style {
        case .forest: OrbitalField()
        case .space: DeepSpaceField()
        case .copper: CopperField()
        }
    }
}

/// A full-bleed hero: enamel that runs under the status bar and rounds off at the bottom, with its content kept
/// in the safe area and set in the dark appearance so it reads on the enamel in light and dark mode alike.
struct HeroStage<Content: View>: View {
    var style: EnamelStyle = .forest
    /// The status bar height when the hosting scroll view runs under it, so the enamel reaches the top edge.
    var topInset: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) { content }
            .padding(.horizontal, 20)
            .padding(.top, 6 + topInset)
            .padding(.bottom, 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(BaryaTokens.text)
            .environment(\.colorScheme, .dark)
            .environment(\.onEnamel, true)
            .tint(BaryaTokens.citron)
            .background(alignment: .top) {
                Enamel(style: style)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 34, bottomTrailingRadius: 34))
                    .shadow(color: .black.opacity(0.24), radius: 26, y: 14)
                    .ignoresSafeArea(edges: .top)
            }
    }
}

/// A raised instrument in enamel: the deep-space chart on Future, the copper pay period on Work.
struct EnamelPane<Content: View>: View {
    var style: EnamelStyle = .forest
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(BaryaTokens.text)
            .environment(\.colorScheme, .dark)
            .environment(\.onEnamel, true)
            .tint(BaryaTokens.citron)
            .background {
                Enamel(style: style).clipShape(.rect(cornerRadius: 28))
                    .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.1)) }
                    .shadow(color: .black.opacity(0.26), radius: 22, y: 12)
            }
    }
}

/// An unboxed reading section: a headline with a citron tick over a hairline, content set on the workspace light.
struct EditorialSection<Content: View, Trailing: View>: View {
    let title: String
    let trailing: Trailing
    let content: Content

    init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { heading; Spacer(minLength: 8); trailing }
                VStack(alignment: .leading, spacing: 6) { heading; trailing }
            }
            Rectangle().fill(BaryaTokens.border.opacity(0.7)).frame(height: 1).accessibilityHidden(true)
            content
        }
        .padding(.vertical, 4)
        .scrollReveal()
    }

    private var heading: some View {
        HStack(spacing: 9) {
            Capsule().fill(BaryaTokens.citron).frame(width: 14, height: 3)
                .shadow(color: BaryaTokens.citron.opacity(0.6), radius: 4).accessibilityHidden(true)
            // A headline keeps its width, so ViewThatFits stacks the trailing view below instead of clipping it.
            Text(title).font(.title3.weight(.semibold)).tracking(-0.4).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
        }
    }
}

extension View {
    /// Content settles into place as it scrolls in, by scale and offset only (never transparency, so text keeps its
    /// contrast). Reduce Motion presents it at rest.
    func scrollReveal() -> some View { modifier(ScrollReveal()) }

    /// Sheets share one presentation: a visible grabber and the larger Orbital corner radius.
    func orbitalSheet() -> some View {
        presentationDragIndicator(.visible).presentationCornerRadius(30)
    }

    /// A floating surface: Liquid Glass on iOS 26, a regular material before it.
    @ViewBuilder func glassSurface(cornerRadius: CGFloat = 22) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
        }
    }

    /// The source and destination of a zoom navigation transition (iOS 18), for cards that open into their detail.
    @ViewBuilder func zoomSource(_ id: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) { matchedTransitionSource(id: id, in: namespace) } else { self }
    }

    @ViewBuilder func zoomDestination(_ id: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }
}

private struct ScrollReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.scrollTransition(.animated(.spring(duration: 0.5, bounce: 0))) { [reduceMotion] view, phase in
            view.scaleEffect(reduceMotion || phase.isIdentity ? 1 : 0.975, anchor: .top)
                .offset(y: reduceMotion || phase.value <= 0 ? 0 : 16)
        }
    }
}

/// Deep space: a navy field with a violet glow and a fixed scatter of stars.
struct DeepSpaceField: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.1, blue: 0.25), Color(red: 0.02, green: 0.035, blue: 0.1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.48, green: 0.36, blue: 1).opacity(0.34), .clear], center: .topTrailing, startRadius: 0, endRadius: 320)
            RadialGradient(colors: [Color(red: 0.56, green: 0.72, blue: 1).opacity(0.26), .clear], center: .bottomLeading, startRadius: 0, endRadius: 320)
            Canvas { context, size in
                var stars = Scatter(seed: 7)
                for _ in 0..<80 {
                    let radius = stars.next(0.4...1.25)
                    let point = CGPoint(x: stars.next(0...size.width), y: stars.next(0...size.height))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                                 with: .color(.white.opacity(stars.next(0.3...0.9))))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Copper telemetry: a warm enamel lit from the top trailing corner.
struct CopperField: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.24, green: 0.15, blue: 0.09), Color(red: 0.07, green: 0.045, blue: 0.03)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.91, green: 0.66, blue: 0.4).opacity(0.3), .clear], center: .topTrailing, startRadius: 0, endRadius: 300)
            RadialGradient(colors: [Color(red: 0.95, green: 0.76, blue: 0.31).opacity(0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: 300)
        }
        .accessibilityHidden(true)
    }
}

/// A deterministic scatter, so decorative points sit in the same place on every render.
struct Scatter {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

    mutating func next(_ range: ClosedRange<Double>) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        mixed ^= mixed >> 31
        return range.lowerBound + Double(mixed % 1_000_000) / 1_000_000 * (range.upperBound - range.lowerBound)
    }
}

/// The Orbit as a living field for onboarding: points on three tilted ellipses around a soft core, turning at
/// different speeds, brighter on the near side. Reduce Motion holds a single frame.
struct OrbitRings: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AmbientTimeline(fps: 24) { date in
            let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.72, y: size.height * 0.4)
                context.blendMode = .plusLighter
                let glow = Color(red: 0.9, green: 1, blue: 0.67)
                context.fill(Path(ellipseIn: CGRect(x: center.x - 80, y: center.y - 80, width: 160, height: 160)),
                             with: .radialGradient(Gradient(colors: [glow.opacity(0.75), glow.opacity(0.12), .clear]),
                                                   center: center, startRadius: 0, endRadius: 80))
                let rings: [(rx: Double, ry: Double, tilt: Double, period: Double, count: Int, color: Color)] = [
                    (92, 30, -0.34, 40, 110, glow),
                    (165, 56, -0.25, 70, 170, Color(red: 0.37, green: 0.83, blue: 0.63)),
                    (260, 90, -0.17, 120, 230, Color(red: 0.97, green: 0.95, blue: 0.87)),
                ]
                for (index, ring) in rings.enumerated() {
                    var scatter = Scatter(seed: UInt64(index + 3))
                    let turn = time.truncatingRemainder(dividingBy: ring.period) / ring.period * 2 * .pi
                    for i in 0..<ring.count {
                        let angle = Double(i) / Double(ring.count) * 2 * .pi + turn + scatter.next(-0.03...0.03)
                        let spread = scatter.next(-7...7)
                        let x = cos(angle) * (ring.rx + spread), y = sin(angle) * (ring.ry + spread * 0.35)
                        let point = CGPoint(x: center.x + x * cos(ring.tilt) - y * sin(ring.tilt),
                                            y: center.y + x * sin(ring.tilt) + y * cos(ring.tilt))
                        let near = (sin(angle) + 1) / 2
                        let radius = 0.7 + near * 1.3
                        context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                                     with: .color(ring.color.opacity(0.2 + near * 0.65)))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A settings row title with a tinted icon tile, as in the system Settings app. The tile scales with Dynamic Type
/// and is hidden from VoiceOver, which reads the title alone.
struct SettingsLabel: View {
    let title: String
    let symbol: String
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var tile: CGFloat = 29

    init(_ title: String, symbol: String, tint: Color) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: tile, height: tile)
                .background(tint.gradient, in: .rect(cornerRadius: tile * 0.24))
                .accessibilityHidden(true)
        }
    }
}
