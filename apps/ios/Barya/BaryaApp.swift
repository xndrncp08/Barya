import SwiftUI

@main
struct BaryaApp: App {
    @State private var store = WalletStore.shared
    @State private var live = LiveSessionController.shared
    @State private var emailLink: AuthLink?
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if store.session != nil {
                    WalletTabs(store: store)
                } else if store.locked {
                    // The shield window above this holds the lock screen.
                    ZStack { OrbitalField(); OrbitRings() }.ignoresSafeArea()
                        .task { Shield.shared.update(store: store, active: phase == .active) }
                } else {
                    SignInView(store: store)
                }
            }
            .tint(BaryaTokens.focus)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BaryaTokens.canvas.ignoresSafeArea())
            .alert("Barya", isPresented: Binding(get: { store.message != nil }, set: { show in
                if !show { store.message = nil }
            })) {
                Button("OK", role: .cancel) { store.message = nil }
            } message: {
                Text(store.message ?? "")
            }
            .onChange(of: phase) { _, value in
                if value == .background {
                    store.didEnterBackground()
                    CalendarSync.scheduleBackgroundRefresh(store: store)
                }
                if value == .active { store.didBecomeActive() }
                Shield.shared.update(store: store, active: value == .active)
                if value != .active { live.markSeen() }
            }
            .accessibilityHidden(store.locked || phase != .active)
            .onOpenURL { url in
                if let link = AuthLink.parse(url, domain: AuthLink.domain) { emailLink = link }
            }
            // Email links wait behind the device lock.
            .sheet(item: Binding(get: { store.locked ? nil : emailLink }, set: { emailLink = $0 })) { link in
                EmailLinkView(link: link, store: store)
            }
            .sheet(isPresented: Binding(get: { store.offerBiometrics && !store.locked && emailLink == nil },
                                        set: { if !$0 { store.offerBiometrics = false } })) {
                BiometricOffer(store: store).orbitalSheet()
            }
            .onChange(of: store.locked, initial: true) { _, _ in
                Shield.shared.update(store: store, active: phase == .active)
            }
            #if DEBUG
            .task {
                if let raw = ProcessInfo.processInfo.environment["BARYA_TEST_LINK"], let url = URL(string: raw) {
                    emailLink = AuthLink.parse(url, domain: AuthLink.domain)
                }
            }
            #endif
            .task(id: phase) {
                guard phase == .active else { return }
                var calendarChecked = false
                var widgetKey: WidgetKey?
                live.recover()
                while !Task.isCancelled {
                    live.tick()
                    if !store.locked {
                        await store.start()
                        await store.sync()
                        if store.connection == .current {
                            if live.session?.shiftId != nil { live.reschedule(with: store.local.effectiveShifts) }
                            let key = WidgetKey(version: store.wallet?.version, day: ledgerDay(.now), hidden: LiveStore.hideAmounts)
                            if key != widgetKey {
                                widgetKey = key
                                await store.refreshWidgets()
                            }
                        }
                        // A linked calendar is checked once each time Barya becomes active, after the wallet is current.
                        if !calendarChecked, store.connection == .current {
                            calendarChecked = true
                            CalendarSync.refresh(store: store)
                            if !store.local.queue.isEmpty { await store.sync() }
                        }
                    }
                    do { try await Task.sleep(for: .seconds(live.session == nil && store.local.queue.isEmpty ? 4 : 2)) }
                    catch { return }
                }
            }
        }
        .backgroundTask(.appRefresh(CalendarSync.refreshTaskID)) {
            await refreshInBackground()
        }
    }

    /// What the widget snapshot depends on besides the forecast itself.
    private struct WidgetKey: Equatable {
        let version: Int?
        let day: String
        let hidden: Bool
    }

    /// Opportunistic refresh; iOS decides whether and when it runs.
    private func refreshInBackground() async {
        defer { CalendarSync.scheduleBackgroundRefresh(store: store) }
        guard !store.biometricLock else { return }
        await store.start()
        await store.sync()
        if store.connection == .current {
            CalendarSync.refresh(store: store)
            if !store.local.queue.isEmpty { await store.sync() }
            await store.refreshWidgets()
        }
    }

}

struct OrbitLockup: View {
    var body: some View {
        Image("Wordmark")
            .resizable()
            .scaledToFit()
            .frame(width: 95, height: 31, alignment: .leading)
            .accessibilityHidden(true)
    }
}

struct AccountGate<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { outer in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // The Orbit as a living field above the title; the form rises over the hero's lower edge.
                    VStack(alignment: .leading, spacing: 14) {
                        OrbitLockup()
                        Spacer(minLength: 132)
                        Text(title).font(.largeTitle.weight(.semibold)).tracking(-1.2)
                            .accessibilityAddTraits(.isHeader)
                        if !detail.isEmpty {
                            Text(detail).foregroundStyle(BaryaTokens.muted)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 10 + outer.safeAreaInsets.top)
                    .padding(.bottom, 60)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(BaryaTokens.text)
                    .environment(\.colorScheme, .dark)
                    .environment(\.onEnamel, true)
                    .background(alignment: .top) {
                        ZStack { OrbitalField(); OrbitRings() }
                            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 36, bottomTrailingRadius: 36))
                            .ignoresSafeArea(edges: .top)
                    }
                    Pane { content }
                        .padding(.horizontal, 16)
                        .padding(.top, -40)
                }
                .padding(.bottom, 16)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(OrbitalCanvas())
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(BaryaTokens.text)
    }
}

/// The view's primary action: the one citron fill on screen.
struct PrimaryAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 14)
            .foregroundStyle(BaryaTokens.onAccent)
            .background(BaryaTokens.accent, in: .rect(cornerRadius: 12))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.48)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.04), value: configuration.isPressed)
    }
}

/// A secondary action: outlined on the surface, never filled.
struct SecondaryAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 14)
            .foregroundStyle(BaryaTokens.text)
            .background(configuration.isPressed ? BaryaTokens.surfaceRaised : BaryaTokens.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BaryaTokens.border))
            .opacity(enabled ? 1 : 0.48)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: configuration.isPressed)
    }
}
