// Host-only. Run from the repo root with:
// xcrun swiftc -swift-version 6 -parse-as-library OathAtmosphere/Security/OathAgePolicy.swift Tools/CheckAgeAssurance.swift -o /tmp/oath-age-test && /tmp/oath-age-test
import Foundation

@main @MainActor
enum CheckAgeAssurance {
    typealias Policy = OathAgePolicy
    static let adult = Policy.Declaration.shared(lower: 18, upper: nil)
    static let child = Policy.Declaration.shared(lower: 16, upper: 18)
    static let unavailable = Policy.State.restricted(.unavailable)
    static let underage = Policy.State.restricted(.underage)

    static func main() async {
        let suite = "org.oathwallet.tests.assurance.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func stored() -> [String: Any] { defaults.persistentDomain(forName: suite) ?? [:] }
        func fresh() -> Policy {
            let policy = Policy(defaults: defaults)
            policy.activationChanged(active: false, background: false)
            precondition(policy.requestID == nil)
            policy.activationChanged(active: true, background: false)
            return policy
        }
        var checks = 0
        func launch(_ eligible: Bool?, _ required: Bool?, _ answer: Policy.Declaration?, _ expected: Policy.State) async {
            let policy = fresh()
            let id = policy.requestID!
            var calls: [String] = []
            await policy.check(id, eligible: { calls.append("region"); return eligible },
                               required: { calls.append("features"); return required },
                               request: { calls.append("request"); return answer })
            var expectedCalls = ["region"]
            if eligible == true {
                expectedCalls.append("features")
                if required == true { expectedCalls.append("request") }
            }
            precondition(calls == expectedCalls && policy.state == expected)
            policy.activationChanged(active: false, background: true)
            policy.activationChanged(active: true, background: false)
            policy.timedOut(id)
            precondition(policy.state == expected)
            if expected != unavailable {
                policy.retry()
                precondition(policy.state == expected)
            }
            checks += 1
        }

        // No request for unrelated regulatory features or an unknown jurisdiction.
        await launch(false, true, child, .permitted)
        await launch(true, false, child, .permitted)
        await launch(nil, true, child, .permitted)
        await launch(true, nil, child, .permitted)
        precondition(stored().isEmpty)
        let answers: [(Policy.Declaration?, Policy.State)] = [
            // Apple's sandbox fixtures use inclusive ranges. Production can
            // also return the next gate (exclusive) as the upper threshold.
            (.shared(lower: nil, upper: 12), underage), (.shared(lower: 13, upper: 15), underage),
            (.shared(lower: 16, upper: 17), underage),
            (adult, .permitted), (.shared(lower: 21, upper: nil), .permitted),
            (.shared(lower: 18, upper: 21), .permitted), (child, underage),
            (.shared(lower: nil, upper: 13), underage), (.shared(lower: 13, upper: 16), underage),
            (.shared(lower: nil, upper: 18), underage), (.shared(lower: nil, upper: 17), underage),
            (.shared(lower: 16, upper: 21), unavailable), (.shared(lower: 16, upper: nil), unavailable),
            (.shared(lower: nil, upper: nil), unavailable), (.shared(lower: -1, upper: 13), unavailable),
            (.shared(lower: 18, upper: 18), unavailable), (.shared(lower: 20, upper: 18), unavailable),
            (.declined, unavailable), (nil, unavailable)
        ]
        for (answer, expected) in answers {
            await launch(true, true, answer, expected)
            // Exactly the same requirement marker for adults, minors, declines and outages.
            precondition(stored().count == 1 && stored()["oath.regulatory.declarationRequired"] as? Bool == true)
        }
        await launch(nil, nil, adult, unavailable)
        await launch(true, nil, adult, unavailable)
        await launch(true, false, nil, .permitted)
        precondition(stored().isEmpty)

        // The native sheet deactivating the scene must not start another request.
        let policy = fresh()
        let initial = policy.requestID!
        await policy.check(initial, eligible: { true }, required: { true }) {
            policy.activationChanged(active: false, background: false)
            policy.activationChanged(active: true, background: false)
            precondition(policy.requestID == initial)
            await policy.check(initial, eligible: { fatalError("duplicate") }, required: { false }, request: { nil })
            return .declined
        }
        precondition(policy.state == unavailable)
        policy.retry()
        let second = policy.requestID!
        precondition(initial != second)
        policy.timedOut(initial)
        await policy.check(second, eligible: { true }, required: { true }) {
            policy.timedOut(second)
            precondition(policy.state == unavailable)
            return adult
        }
        precondition(policy.state == unavailable)
        policy.retry()
        let third = policy.requestID!
        await policy.check(third, eligible: { true }, required: { true }) {
            policy.activationChanged(active: false, background: true)
            precondition(policy.state == .waiting)
            policy.activationChanged(active: true, background: false)
            return adult
        }
        let current = policy.requestID!
        precondition(current != third)
        await policy.check(current, eligible: { true }, required: { true }, request: { adult })
        precondition(policy.state == .permitted)

        let pending = fresh()
        await pending.check(pending.requestID!, eligible: { true }, required: {
            pending.activationChanged(active: false, background: false)
            return true
        }, request: { fatalError("presenting while inactive") })
        precondition(pending.state == .waiting)
        pending.activationChanged(active: true, background: false)
        let retry = pending.requestID!
        let task = Task { @MainActor in
            await pending.check(retry, eligible: {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }, required: { fatalError("cancelled") }, request: { nil })
        }
        await task.value
        precondition(pending.requestID == retry)
        pending.timedOut(retry)
        precondition(pending.state == unavailable)
        await launch(false, nil, nil, .permitted)
        precondition(stored().isEmpty)
        print("Passed \(checks) launch scenarios plus privacy, interruption, duplicate, timeout, retry and cancellation checks.")
    }
}
