import SwiftUI

struct QueueView: View {
    let store: WalletStore
    @Environment(\.dismiss) private var dismiss
    @State private var review = false
    @State private var discard = false

    var body: some View {
        NavigationStack {
            List {
                Section("Connection") {
                    connection
                    Button("Check now") { Task { await store.sync() } }
                        .disabled(store.connection == .expired || store.syncing)
                }
                Section("Pending entries") {
                    if store.local.queue.isEmpty {
                        Text("No entries waiting to sync.").foregroundStyle(BaryaTokens.muted)
                    }
                    ForEach(store.local.queue) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(item.mutation.title, systemImage: item.mutation.kind.icon)
                            if let amount = item.mutation.amount, let currency = item.mutation.currency {
                                Text(Money.label(amount, currency: currency)).font(.subheadline.monospacedDigit())
                            }
                            if let problem = item.problem {
                                Text(problem.message).font(.subheadline).foregroundStyle(BaryaTokens.negative)
                            } else {
                                Text("Saved on this device").font(.caption).foregroundStyle(BaryaTokens.muted)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    if store.local.queue.first?.problem != nil {
                        if store.canReviewFirst {
                            Button("Review against current wallet") { review = true }
                        }
                        Button("Discard rejected entry", role: .destructive) { discard = true }
                            .disabled(store.syncing)
                    }
                }
            }
            .navigationTitle("Synchronization")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Reapply this entry?", isPresented: $review) {
                Button("Apply to current wallet") {
                    store.reviewFirst()
                    Task { await store.sync() }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                if let first = store.local.queue.first, let version = store.wallet?.version {
                    Text("\(first.mutation.title) was prepared against revision \(first.mutation.expectedVersion). Review your wallet after the change to revision \(version) before you apply it again.")
                }
            }
            .confirmationDialog("Discard rejected entry?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard entry", role: .destructive) { store.discardRejected() }
            } message: {
                Text("This removes the rejected draft from this device.")
            }
        }
    }

    @ViewBuilder private var connection: some View {
        switch store.connection {
        case .connecting: Label("Checking connection", systemImage: "arrow.clockwise")
        case .current: Label("Connected", systemImage: "checkmark.circle")
        case .offline: Label("Unable to sync. Your drafts stay on this device.", systemImage: "wifi.slash")
        case .waking: Label("The server is waking up. Your drafts stay on this device and sync when it answers.", systemImage: "hourglass")
        case .expired: Label("Sign in again from Settings to continue syncing.", systemImage: "lock")
        case .blocked(let problem): Label(problem.localizedDescription, systemImage: "exclamationmark.circle")
        }
    }
}
