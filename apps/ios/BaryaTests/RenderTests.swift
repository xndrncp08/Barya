import SwiftUI
import Testing
import WidgetKit
@testable import Barya

/// Renders the Live Activity and widget views the extension uses, in both appearances and with privacy on
/// and off. These are SwiftUI renderings of the same views, not system captures of the Lock Screen or Home Screen.
@MainActor
struct RenderTests {
    static let directory = FileManager.default.temporaryDirectory.appending(path: "barya-renders", directoryHint: .isDirectory)

    static func session(paused: Bool) -> WorkSession {
        let now = Date.now
        var session = WorkSession(employmentId: UUID(), employer: "Riverside Grocery", rateCents: 2150,
                                  started: now.addingTimeInterval(-(3 * 3600 + 25 * 60)), plannedEnd: now.addingTimeInterval(5 * 3600 + 5 * 60))
        session.pauses = [.init(start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800))]
        if paused { session.pause(at: now.addingTimeInterval(-300)) }
        return session
    }

    func render(_ view: some View, _ name: String, width: CGFloat, height: CGFloat, dark: Bool, background: Color = .clear) throws {
        let renderer = ImageRenderer(content: view
            .frame(width: width, height: height)
            .background(background)
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 3
        let image = try #require(renderer.uiImage)
        let data = try #require(image.pngData())
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try data.write(to: Self.directory.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        #expect(image.size.width == width && image.size.height == height)
    }

    @Test func liveActivityPresentationsRender() throws {
        for dark in [false, true] {
            for (name, session, hide, stale) in [("lock", Self.session(paused: false), false, false),
                                                 ("lock-private", Self.session(paused: false), true, false),
                                                 ("lock-break", Self.session(paused: true), false, false),
                                                 ("lock-stale", Self.session(paused: false), false, true)] {
                let state = WorkSessionAttributes.ContentState(session, at: .now, hideAmounts: hide)
                try render(SessionLockScreenView(employer: session.employer, currency: "CAD", state: state, isStale: stale),
                           "activity-\(name)", width: 370, height: 170, dark: dark, background: BaryaTokens.surface)
            }
        }
        // The Dynamic Island draws on black, so its regions are composed here on black as the system would.
        let state = WorkSessionAttributes.ContentState(Self.session(paused: false), at: .now, hideAmounts: false)
        let expanded = VStack(spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Riverside Grocery").font(.caption.weight(.semibold))
                    SessionStatus(state: state).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                SessionAmounts(state: state, currency: "CAD")
            }
            HStack(alignment: .lastTextBaseline) {
                SessionClock(state: state).font(.title2.weight(.semibold))
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Remaining").font(.caption2).foregroundStyle(.secondary)
                    SessionRemaining(state: state).font(.caption.weight(.medium))
                }
            }
            SessionProgress(state: state).tint(BaryaTokens.focus)
        }
        .padding(20)
        .foregroundStyle(.white)
        .background(.black, in: RoundedRectangle(cornerRadius: 44))
        try render(expanded, "island-expanded", width: 370, height: 170, dark: true)
        let compact = HStack {
            Image(systemName: "clock.fill").foregroundStyle(BaryaTokens.accent)
            Spacer()
            SessionClock(state: state).font(.caption.weight(.semibold)).multilineTextAlignment(.trailing).frame(width: 56)
        }
        .padding(.horizontal, 14)
        .foregroundStyle(.white)
        .background(.black, in: Capsule())
        try render(compact, "island-compact", width: 250, height: 37, dark: true)
    }

    @Test func widgetFamiliesRenderWithAndWithoutAmounts() throws {
        let families: [(WidgetFamily, CGFloat, CGFloat, String)] = [
            (.systemSmall, 170, 170, "small"), (.systemMedium, 364, 170, "medium"),
            (.accessoryRectangular, 172, 76, "rect"), (.accessoryCircular, 76, 76, "circle"), (.accessoryInline, 250, 22, "inline")
        ]
        for dark in [false, true] {
            for hide in [false, true] {
                let snapshot = WidgetSnapshot.preview.applyingPrivacy(hide)
                for kind in BaryaWidgetKind.allCases {
                    for (family, width, height, label) in families {
                        let accessory = label == "rect" || label == "circle" || label == "inline"
                        if accessory && (kind == .paycheque || kind == .available) { continue }
                        if !accessory && hide == true && kind == .shifts { continue }
                        // Lock Screen accessories render white on the wallpaper; a dark backdrop stands in for it.
                        let view = BaryaWidgetView(kind: kind, snapshot: snapshot, family: family, date: .now)
                            .padding(accessory ? 4 : 16)
                            .foregroundStyle(accessory ? Color.white : BaryaTokens.text)
                        try render(view, "widget-\(kind.rawValue)-\(label)\(hide ? "-private" : "")", width: width, height: height, dark: dark,
                                   background: accessory ? Color(white: 0.15) : BaryaTokens.surface)
                    }
                }
            }
        }
    }
}
