import OathDatabase
import SwiftUI

/// Keep the normal unlock cover and the existing, separately authenticated
/// disclosure flows. This view cannot navigate to Home, onboarding or signing.
struct OathRecoveryOnlyScreen: View {
    let session: OathWalletSession
    let reason: OathAgePolicy.Restriction
    let retry: () -> Void
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var phase
    private struct Selection: Identifiable {
        let id: String
    }
    @State private var selection: Selection?

    private var recoverable: [WalletRecord] {
        guard session.isUnlocked, !session.resetting, !session.changingWallet else { return [] }
        return session.wallets.filter { $0.deletedAt == nil && $0.kind != "watchOnly" }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(strings.text(reason == .underage ? .ageMinimum : .ageCheckUnavailable))
                    .oathFont(.title2, weight: .semibold)
                    .multilineTextAlignment(.center)
                if reason == .unavailable {
                    OathActionButton(title: strings.text(.tryAgain), appearance: .secondary, action: retry)
                }
                Link(strings.text(.termsOfService), destination: OathSupportLinks.terms)
                if !recoverable.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(strings.text(.walletBackup)).oathFont(.headline)
                        ForEach(recoverable, id: \.id) { wallet in
                            Button {
                                guard phase == .active, session.isUnlocked else { return }
                                selection = Selection(id: wallet.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: session.walletName(wallet, strings: strings))
                                        .oathFont(.body, weight: .medium)
                                    Text(strings.text(wallet.kind == "privateKey" ? .sidebarRevealKey :
                                        wallet.kind.hasSuffix("Multisig") ? .multisigRecovery : .sidebarRevealPhrase))
                                        .oathFont(.subheadline).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    .privacySensitive()
                }
            }
            .frame(maxWidth: 520)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $selection) { selected in
            if let wallet = recoverable.first(where: { $0.id == selected.id }) {
                OathRecoveryOnlySheet(wallet: wallet, session: session)
                    .oathLanguage(strings.language)
            }
        }
        .onChange(of: phase) { _, value in if value == .background { selection = nil } }
        .onChange(of: session.isUnlocked) { _, unlocked in if !unlocked { selection = nil } }
    }
}

private struct OathRecoveryOnlySheet: View {
    let session: OathWalletSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.oathLocalizer) private var strings
    @State private var disclosure: Disclosure
    private enum Disclosure {
        case phrase(OathRecoveryPhraseModel)
        case key(OathPrivateKeyModel)
    }

    init(wallet: WalletRecord, session: OathWalletSession) {
        self.session = session
        _disclosure = State(initialValue: wallet.kind == "privateKey"
            ? .key(OathPrivateKeyModel(walletID: wallet.id, reader: session.vault))
            : .phrase(OathRecoveryPhraseModel(walletID: wallet.id, reader: session.vault)))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch disclosure {
                case .key(let model):
                    OathDirectPrivateKeyPage(model: model, session: session)
                        .navigationTitle(strings.text(.viewPrivateKey))
                case .phrase(let model):
                    Group {
                        switch model.phase {
                        case .warning, .authenticating: OathRecoveryWarningPage(model: model, session: session)
                        case .passcode: OathRecoveryPasscodePage(model: model, session: session)
                        case .revealed: OathRecoveryWordsPage(model: model, session: session)
                        }
                    }
                    .navigationTitle(strings.text(.viewRecoveryPhrase))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.text(.close)) { dismiss() }
                }
            }
        }
        .privacySensitive()
        .onChange(of: phase) { _, value in if value == .background { clear() } }
        .onDisappear { clear() }
    }

    private func clear() {
        switch disclosure {
        case .phrase(let model): model.returnToWarning()
        case .key(let model): model.returnToChains()
        }
    }
}
