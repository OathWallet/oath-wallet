import OathDiagnostics
import SwiftUI

enum OathSwapAgreementStage { case loading, required, saving, accepted, readFailed, saveFailed }

/// Resolve device-wide consent as soon as the editor opens, so its first sheet
/// can present directly at the terms or review height. Only Continue requests a write.
struct OathSwapAgreementAccess: ViewModifier {
    @Binding var stage: OathSwapAgreementStage
    let store: OathSwapAgreementStore
    let active: Bool
    let network: String?

    func body(content: Content) -> some View {
        content.task(id: active ? stage : nil) {
            let saving = stage == .saving
            guard active, !Task.isCancelled, saving || stage == .loading else { return }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.$chain.withValue(network) {
                    do {
                        let accepted: Bool
                        if saving {
                            try await store.accept()
                            accepted = true
                        } else {
                            accepted = try await store.hasAccepted()
                        }
                        if !Task.isCancelled { stage = accepted ? .accepted : .required }
                    } catch {
                        OathDiagnostics.record(error, component: "swap", operation: saving ? "save_agreement" : "read_agreement")
                        if !Task.isCancelled { stage = saving ? .saveFailed : .readFailed }
                    }
                }
            }
        }
    }
}

struct OathSwapAgreementGate: View {
    @Binding var state: OathSwapAgreementStage
    let onClose: () -> Void
    @State private var checked = false
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        Group {
            if state == .loading || state == .accepted {
                ProgressView().frame(maxWidth: .infinity).padding(24)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    Text(strings.text(.termsOfService))
                        .oathFont(.title2, weight: .semibold)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    if state == .readFailed {
                        OathBottomAction(title: strings.text(.tryAgain), identifier: "swap.agreement.retry") {
                            state = .loading
                        }
                    } else {
                        ForEach([OathStringKey.swapAgreementLocality, .swapAgreementLaw, .swapAgreementRisk], id: \.self) { key in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: "•").accessibilityHidden(true)
                                Text(strings.text(key))
                            }
                            .oathFont(.body).foregroundStyle(.secondary)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 20) { policyLinks }
                            VStack(alignment: .leading, spacing: 10) { policyLinks }
                        }
                        Button { checked.toggle() } label: {
                            Label(strings.text(.swapAgreementAccept), systemImage: checked ? "checkmark.square.fill" : "square")
                                .oathFont(.body).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityRepresentation { Toggle(strings.text(.swapAgreementAccept), isOn: $checked) }
                        .accessibilityIdentifier("swap.agreement.checkbox")
                        if state == .saveFailed {
                            Text(strings.text(.preferencesSaveFailed)).oathFont(.footnote).foregroundStyle(.red)
                        }
                        OathBottomAction(title: strings.text(.continueAction), identifier: "swap.agreement.continue",
                                         isEnabled: checked, isWorking: state == .saving) {
                            guard checked, state == .required || state == .saveFailed else { return }
                            state = .saving
                        }
                    }
                    OathBottomAction(title: strings.text(.close), identifier: "swap.agreement.close", appearance: .text) { onClose() }
                }
                .disabled(state == .saving)
                .padding(24).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var policyLinks: some View {
        Link(strings.text(.termsOfService), destination: OathSupportLinks.terms)
        Link(strings.text(.privacyPolicy), destination: OathSupportLinks.privacy)
    }
}
