import Foundation
import Observation

/// One check per scene launch. No birthdate, range, identity, or approval is persisted.
@MainActor @Observable
final class OathAgePolicy {
    static let minimumAge = 18
    enum Declaration {
        case shared(lower: Int?, upper: Int?)
        case declined
    }
    enum Restriction: Equatable { case underage, unavailable }
    enum State: Equatable {
        case waiting, checking(UUID), permitted, restricted(Restriction)
    }
    private(set) var state: State = .waiting
    var requestID: UUID? {
        if case .checking(let id) = state { return id }
        return nil
    }

    // This marker describes the system requirement only. An outage on a later
    // launch must not silently drop a previously established requirement.
    private static let requiredKey = "oath.regulatory.declarationRequired"
    private let defaults: UserDefaults
    private var active = false
    @ObservationIgnored private var checkingID: UUID?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func activationChanged(active: Bool, background: Bool) {
        self.active = active
        if background, requestID != nil { state = .waiting }
        // System presentations can transiently deactivate a scene. Never launch
        // a second age sheet while the first request is still in flight.
        if active, state == .waiting { state = .checking(UUID()) }
    }

    func retry() {
        guard active, state == .restricted(.unavailable) else { return }
        state = .checking(UUID())
    }

    func timedOut(_ id: UUID) {
        guard id == requestID else { return }
        requirementUnavailable()
    }

    private func requirementUnavailable() {
        state = defaults.bool(forKey: Self.requiredKey) ? .restricted(.unavailable) : .permitted
    }

    // An unavailable eligibility check is different from an unavailable
    // declaration after the OS has positively established the obligation.
    func check(_ id: UUID, eligible: @MainActor () async -> Bool?, required: @MainActor () async -> Bool?,
               request: @MainActor () async -> Declaration?) async {
        guard id == requestID, checkingID != id, !Task.isCancelled else { return }
        checkingID = id
        defer { if checkingID == id { checkingID = nil } }
        let applicable = await eligible()
        guard id == requestID, !Task.isCancelled else { return }
        guard let applicable else { requirementUnavailable(); return }
        let needsDeclaration = applicable ? await required() : false
        guard id == requestID, !Task.isCancelled else { return }
        guard let needsDeclaration else { requirementUnavailable(); return }
        guard needsDeclaration else {
            defaults.removeObject(forKey: Self.requiredKey)
            state = .permitted
            return
        }
        defaults.set(true, forKey: Self.requiredKey)
        guard active else { state = .waiting; return }
        let result = await request()
        guard id == requestID, !Task.isCancelled else { return }
        state = Self.decision(for: result)
    }

    private static func decision(for declaration: Declaration?) -> State {
        guard case .shared(let lower, let upper) = declaration else { return .restricted(.unavailable) }
        // Apple's upper threshold is exclusive. A regulated region can return
        // its own narrower range regardless of the single age gate requested.
        guard lower != nil || upper != nil, (lower ?? 0) >= 0,
              upper.map({ $0 > (lower ?? 0) }) ?? true else { return .restricted(.unavailable) }
        if let lower, lower >= minimumAge { return .permitted }
        if let upper, upper <= minimumAge { return .restricted(.underage) }
        return .restricted(.unavailable)
    }
}
