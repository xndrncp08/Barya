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
            case .instrument: 56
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
            case .instrument, .workspace: .semibold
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
            .tracking(scale.points >= 32 ? -0.035 * size : 0)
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
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(tone.opacity(0.7), lineWidth: 1))
            .foregroundStyle(tone)
    }
}

/// A continuous surface band closed by a 1px structural rule.
struct Pane<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BaryaTokens.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(BaryaTokens.border).frame(height: 1) }
    }
}

extension View {
    /// A workspace list: full-width grouped surfaces on the page canvas.
    func orbitalList() -> some View {
        listStyle(.grouped).scrollContentBackground(.hidden).background(BaryaTokens.canvas)
    }

    /// Rows of a workspace list section.
    func orbitalRows() -> some View {
        listRowBackground(BaryaTokens.surface).listRowSeparatorTint(BaryaTokens.border)
    }
}
