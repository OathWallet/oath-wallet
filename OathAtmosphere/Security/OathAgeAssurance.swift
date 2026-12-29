import DeclaredAgeRange
import OathDiagnostics
import SwiftUI

/// Both restored UIKit windows and SwiftUI windows use this root. On older
/// releases there is no per-feature requirement signal, so never solicit age.
@available(iOS 26.4, *)
struct OathAgeAssurance: View {
    let session: OathWalletSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.requestAgeRange) private var requestAgeRange
    @State private var policy = OathAgePolicy()

    var body: some View {
        let id = policy.requestID
        ZStack {
            switch policy.state {
            case .waiting, .checking:
                ProgressView()
            case .permitted:
                OathWalletRoot(session: session)
            case .restricted(let reason):
                OathWalletRoot(session: session, restriction: reason, retry: policy.retry)
            }
        }
        .onChange(of: phase, initial: true) { _, phase in
            policy.activationChanged(active: phase == .active, background: phase == .background)
        }
        .task(id: id) {
            guard let id else { return }
            await OathDiagnostics.$operationID.withValue(id) {
                await policy.check(id, eligible: {
                    await service { try await AgeRangeService.shared.isEligibleForAgeFeatures }
                }, required: {
                    await service {
                        try await AgeRangeService.shared.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired)
                    }
                }, request: {
                    await service { () async throws -> OathAgePolicy.Declaration in
                        switch try await requestAgeRange(ageGates: OathAgePolicy.minimumAge) {
                        case .sharing(let range):
                            return .shared(lower: range.lowerBound, upper: range.upperBound)
                        case .declinedSharing: return .declined
                        @unknown default: return .declined
                        }
                    }
                })
            }
        }
        .task(id: id) {
            guard let id else { return }
            await OathDiagnostics.$operationID.withValue(id) {
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError { return }
                catch {
                    OathDiagnostics.record(error, component: "system_service", operation: "check_availability")
                    return
                }
                guard policy.requestID == id, !Task.isCancelled else { return }
                OathDiagnostics.record(ServiceFailure.timeout, component: "system_service", operation: "check_availability")
                policy.timedOut(id)
            }
        }
    }

    // Never send an Apple response, age, region, account detail, or raw NSError
    // to diagnostics. Refusal and cancellation are normal control flow.
    private enum ServiceFailure: Error { case timeout, invalidRequest, unavailable }

    private func service<T>(_ action: @MainActor () async throws -> T) async -> T? {
        do { return try await action() }
        catch is CancellationError { return nil }
        catch {
            guard !Task.isCancelled else { return nil }
            if #available(iOS 27.0, *), let reason = error as? AgeRangeService.Error,
               reason == .declinedOnboarding { return nil }
            let failure: ServiceFailure = (error as? AgeRangeService.Error) == .invalidRequest ? .invalidRequest : .unavailable
            OathDiagnostics.record(failure, component: "system_service", operation: "check_availability")
            return nil
        }
    }
}
