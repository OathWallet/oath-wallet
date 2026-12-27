import OathDatabase
import SwiftUI

struct OathSwapActivitySheet: View {
    let session: OathWalletSession
    let openHistory: (NativeSwapOrder?) -> Void
    let review: ((String, OathSwapReview?) -> Void)?
    @State private var selectedID: String?
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.dismiss) private var dismiss
    private var model: OathSwapActivityModel { session.swapActivity }

    init(session: OathWalletSession, selectedID: String?, openHistory: @escaping (NativeSwapOrder?) -> Void,
         review: ((String, OathSwapReview?) -> Void)?) {
        self.session = session; self.openHistory = openHistory; self.review = review
        _selectedID = State(initialValue: selectedID)
    }

    private var navigation: OathSheetNavigationConfiguration {
        var bar = OathSheetNavigationConfiguration(strings: strings,
            title: selectedID == nil ? .swapActivityTitle : .assetTransaction,
            backIdentifier: "swap.activity.back", onBack: selectedID == nil ? nil : { selectedID = nil },
            onClose: { dismiss() })
        bar.preservesNativeButtonBackground = true
        bar.closeIdentifier = "swap.activity.close"
        return bar
    }

    var body: some View {
        // One native sheet owns both the detent and overflow scrolling, including
        // when an in-flight transfer changes into its final receipt.
        let currentPage = page
        OathContentSizedSheet(contentID: selectedID ?? "activity", navigation: navigation,
                              opaqueBackground: true, tracksIntrinsicHeight: true) {
            currentPage.fixedSize(horizontal: false, vertical: true)
        }
        .presentationCompactAdaptation(.sheet)
        .accessibilityIdentifier("swap.activity.sheet")
    }

    @ViewBuilder private var page: some View {
        if let selectedID {
            if let item = model.item(selectedID) {
                OathSwapActivityDetail(item: item, session: session, openHistory: openHistory, review: review)
                    .padding(.top, 8)
            } else {
                ContentUnavailableView(strings.text(.swapReceiptUnavailable), systemImage: "clock")
                    .padding(.vertical, 30)
            }
        } else {
            activity
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.items.isEmpty {
                ContentUnavailableView(strings.text(.swapActivityEmpty), systemImage: "checkmark.circle")
                    .padding(.vertical, 30)
            } else {
                section(.swapActivityAttention, rows: model.items.filter(\.needsAttention))
                section(.swapActivityProgress, rows: model.items.filter { !$0.needsAttention && !$0.status.isTerminal })
                section(.swapActivityRecent, rows: model.items.filter { !$0.needsAttention && $0.status.isTerminal })
            }
            if model.observationUnavailable {
                Text(strings.text(.swapReceiptUnavailable)).oathFont(.footnote).foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            }
            Button(strings.text(.swapViewHistory)) { openHistory(nil) }
                .buttonStyle(.borderless)
                .oathFont(.subheadline, weight: .medium).frame(maxWidth: .infinity, minHeight: 48).padding(.top, 12)
        }.padding(.horizontal, 20).padding(.bottom, 20)
    }

    @ViewBuilder private func section(_ title: OathStringKey, rows: [OathSwapActivityItem]) -> some View {
        if !rows.isEmpty {
            Text(strings.text(title)).oathFont(.caption, weight: .medium).foregroundStyle(.secondary)
                .padding(.top, 18).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
            ForEach(rows) { item in
                Button { selectedID = item.id } label: {
                    HStack(spacing: 8) {
                        OathSwapActivityLine(item: item, hidden: session.balancesHidden)
                        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                    }.padding(.vertical, 16).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("swap.activity.transfer")
                if item.id != rows.last?.id { OathHairline().padding(.leading, 62) }
            }
        }
    }

}

/// Both a just-authorized review and a reopened receipt follow the same journal.
struct OathSwapActivityDetail: View {
    let item: OathSwapActivityItem
    let session: OathWalletSession
    var openHistory: ((NativeSwapOrder?) -> Void)? = nil
    let review: ((String, OathSwapReview?) -> Void)?
    private var model: OathSwapActivityModel { session.swapActivity }

    var body: some View {
        details.id(item.id)
            .onChange(of: item, initial: true) { _, current in model.acknowledge(current.id) }
    }

    @ViewBuilder private var details: some View {
        if let routeID = item.routeID, !model.isLocal(item.id) {
            OathSwapRouteProgress(id: routeID, walletID: item.walletID, sourceNetwork: item.source?.network ?? "",
                session: session, openHistory: openHistory.map { action in { action($0) } }, initialReceipt: item.receipt,
                reviewFresh: review.map { action in { action(item.id, $0) } })
        } else if let order = item.orders.first {
            OathSwapReceipt(order: order, session: session, openHistory: openHistory.map { action in { action(order) } })
        } else {
            OathSwapActivityUnsubmittedDetail(item: item, session: session, review: review.map { action in { action(item.id, nil) } })
        }
    }
}

private struct OathSwapActivityUnsubmittedDetail: View {
    let item: OathSwapActivityItem
    let session: OathWalletSession
    let review: (() -> Void)?
    @Environment(\.oathLocalizer) private var strings
    @State private var feeDeposit: OathWalletAddress?
    private var recovery: OathSwapActivityModel.Recovery? { session.swapActivity.recovery(for: item.id) }
    var body: some View {
        OathSwapReceiptSpotlight(receipt: item.receipt,
            source: item.source.flatMap { OathImportChain(rawValue: $0.network)?.name } ?? "",
            destination: item.destination.flatMap { OathImportChain(rawValue: $0.network)?.name } ?? "",
            paySymbol: item.source?.symbol ?? "", hidden: session.balancesHidden,
            message: recovery?.notice?.text(in: strings),
            checkStatus: { session.swapActivity.checkUncertain(item.id, session: session) },
            receiveFee: recovery?.feeAddress.map { address in { feeDeposit = address } },
            feeSymbol: recovery?.feeAddress?.ticker,
            review: item.status == .unavailable || recovery == nil ? nil : review)
        .sheet(item: $feeDeposit) { address in
            OathReceiveSheet(address: address, session: session, usesExactAddress: true).oathLanguage(strings.language)
        }
    }
}
