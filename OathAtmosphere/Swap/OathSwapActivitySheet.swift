import OathDatabase
import SwiftUI

struct OathSwapActivitySheet: View {
    let session: OathWalletSession
    let selectedID: String?
    let openHistory: (NativeSwapOrder?) -> Void
    let review: ((String) -> Void)?
    @State private var path: [String]
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.dismiss) private var dismiss
    private var model: OathSwapActivityModel { session.swapActivity }

    init(session: OathWalletSession, selectedID: String?, openHistory: @escaping (NativeSwapOrder?) -> Void,
         review: ((String) -> Void)?) {
        self.session = session; self.selectedID = selectedID; self.openHistory = openHistory; self.review = review
        _path = State(initialValue: selectedID.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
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
                        .oathFont(.subheadline, weight: .medium).frame(maxWidth: .infinity, minHeight: 48).padding(.top, 12)
                }.padding(.horizontal, 20).padding(.bottom, 20)
            }
            .navigationTitle(strings.text(.swapActivityTitle)).navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { id in
                if let item = model.item(id) {
                    ScrollView {
                        details(item).padding(.top, 8)
                    }
                    .navigationTitle(strings.text(.assetTransaction)).navigationBarTitleDisplayMode(.inline)
                    .onAppear { model.acknowledge(id) }
                } else {
                    ContentUnavailableView(strings.text(.swapReceiptUnavailable), systemImage: "clock")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.text(.close), systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly).accessibilityIdentifier("swap.activity.close")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
        .accessibilityIdentifier("swap.activity.sheet")
    }

    @ViewBuilder private func section(_ title: OathStringKey, rows: [OathSwapActivityItem]) -> some View {
        if !rows.isEmpty {
            Text(strings.text(title)).oathFont(.caption, weight: .medium).foregroundStyle(.secondary)
                .padding(.top, 18).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
            ForEach(rows) { item in
                Button { path.append(item.id) } label: {
                    HStack(spacing: 8) {
                        OathSwapActivityLine(item: item, hidden: session.balancesHidden)
                        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                    }.padding(.vertical, 16).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("swap.activity.transfer")
                if item.id != rows.last?.id { OathHairline().padding(.leading, 62) }
            }
        }
    }

    @ViewBuilder private func details(_ item: OathSwapActivityItem) -> some View {
        if let routeID = item.routeID, !model.isLocal(item.id) {
            OathSwapRouteProgress(id: routeID, walletID: item.walletID, sourceNetwork: item.source?.network ?? "",
                session: session, openHistory: { openHistory($0) }, initialDetails: item.receipt.details)
        } else if let order = item.orders.first {
            OathSwapReceipt(order: order, session: session, openHistory: { openHistory(order) })
        } else {
            OathSwapActivityUnsubmittedDetail(item: item, session: session, review: review.map { action in { action(item.id) } })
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
