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
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(BaryaTokens.instrument)
    }
}

/// A short monospaced unit or basis tag, such as EST or V42. Text, not colour, carries the meaning.
struct UnitTag: View {
    let text: String
    var tone: Color = BaryaTokens.instrument
    init(_ text: String, tone: Color = BaryaTokens.instrument) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text.uppercased())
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


/// Ambient lighting behind scrolling content, in the workspace's own light. On iOS 18 it is a mesh gradient whose
/// control points drift slowly; Reduce Motion holds it still. `tint` overrides the workspace light.
struct OrbitalCanvas: View {
    var tint: Color? = nil
    @Environment(\.orbitalLight) private var light
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let primary = tint ?? light.primary, secondary = light.secondary
        let strength = scheme == .dark ? 1.0 : 0.75
        ZStack {
            BaryaTokens.canvas
            if #available(iOS 18.0, *) {
                TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { timeline in
                    let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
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
                let horizon = CGRect(x: size.width * 0.38 - size.width * 0.95, y: size.height * 0.86, width: size.width * 1.9, height: size.height * 1.1)
                Ellipse().fill(RadialGradient(colors: [BaryaTokens.accent.opacity(0.3), .clear], center: .top, startRadius: 0, endRadius: size.height * 0.7))
                    .frame(width: horizon.width, height: horizon.height).position(x: horizon.midX, y: horizon.midY)
                Ellipse().stroke(LinearGradient(colors: [.clear, limb.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing), lineWidth: 1.2)
                    .frame(width: horizon.width, height: horizon.height).position(x: horizon.midX, y: horizon.midY)
                    .shadow(color: BaryaTokens.accent.opacity(0.7), radius: 8)
            }
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                Canvas { context, size in
                    let orbit = CGRect(x: size.width * 0.28, y: size.height * 0.06, width: size.width * 0.86, height: size.height * 0.5)
                    context.stroke(Path(ellipseIn: orbit), with: .color(.white.opacity(0.2)), lineWidth: 1)
                    guard !reduceMotion else { return }
                    let angle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 28) / 28 * 2 * .pi
                    let point = CGPoint(x: orbit.midX + cos(angle) * orbit.width / 2, y: orbit.midY + sin(angle) * orbit.height / 2)
                    context.addFilter(.shadow(color: BaryaTokens.accent, radius: 7))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(limb))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
