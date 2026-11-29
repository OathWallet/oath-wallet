import Foundation

@main @MainActor struct LifecycleBenchmark {
  static func ms(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant = .now) -> Double
  {
    let p = start.duration(to: end).components
    return Double(p.seconds) * 1000 + Double(p.attoseconds) / 1e15
  }
  static func main() async throws {
    var rows: [[String: Any]] = []
    var maxRows: [[String: Any]] = []
    let iterations = Int(CommandLine.arguments[1])!
    for i in 0..<iterations {
      // Readiness is independent of the network response. Exercise each adapter for both order kinds.
      for family in Family.allCases {
        for bridge in [false, true] {
          let vault = Vault(family)
          let shell = CheckoutShell(vault, bridge: bridge)
          let start = ContinuousClock.now
          #if OPTIMIZED
            let prefetch = Task {
              try await shell.balanceReads.budget(
                shell.balanceKey!, order: shell.checkout, vault: vault)
            }
          #endif
          // Same illustrative provider delay for the indicative route in both builds.
          try await Task.sleep(for: .milliseconds(45))
          await shell.assessFunding(shell.fundingTask!)
          #if OPTIMIZED
            _ = try await prefetch.value
            shell.preparation = shell.fundingResult?.preparation
            shell.checkout = shell.preparation!.checkout
          #endif
          precondition(shell.fundingResult != nil && shell.fundingResult?.issue == nil)
          let review = ContinuousClock.now
          #if SINGLE_REVIEW
            let signReady = ContinuousClock.now
            // Start a second presenter while the first owns the signer and is checking its balance.
            let competing = CheckoutShell(vault, bridge: bridge)
            vault.onFinalBalance = { competing.confirmPrepared(shell.preparation!) }
            shell.confirmPrepared(shell.preparation!)
            shell.confirmPrepared(shell.preparation!)
          #else
            await shell.prepare()
            precondition(shell.prepared != nil)
            let signReady = ContinuousClock.now
            shell.sign(nil)
          #endif
          while vault.saved == nil { try await Task.sleep(for: .milliseconds(1)) }
          let recovered = vault.reopen()
          #if OPTIMIZED
            let claim = OathSwapBroadcastGate.shared.claim(shell.checkout.id.uuidString)
            precondition(!claim && shell.presented != nil && vault.responded == nil)
          #else
            precondition(shell.presented == nil)
          #endif
          while shell.signing { try await Task.sleep(for: .milliseconds(1)) }
          #if SINGLE_REVIEW
            while competing.signing { try await Task.sleep(for: .milliseconds(1)) }
            precondition(competing.notice != nil && competing.submitted == nil)
          #endif
          precondition(
            recovered && shell.submitted != nil && vault.counts["save"] == 1
              && vault.counts["submit"] == 1)
          rows.append([
            "family": family.rawValue, "kind": bridge ? "bridge" : "swap", "iteration": i + 1,
            "routeStartToReview": ms(start, review), "reviewToSigningReady": ms(review, signReady),
            "authorizeToSave": ms(signReady, vault.saved!),
            "savedToReceiptState": ms(vault.saved!, shell.presented!),
            "savedToAcknowledgement": ms(vault.saved!, vault.responded!), "counts": vault.counts,
          ])
          let reopened = CheckoutShell(vault, bridge: bridge)
          reopened.checkout = shell.checkout
          #if SINGLE_REVIEW
            reopened.confirmPrepared(shell.preparation!)
          #else
            await reopened.prepare()
            reopened.sign(nil)
          #endif
          while reopened.signing { try await Task.sleep(for: .milliseconds(1)) }
          precondition(
            reopened.submitted != nil && vault.counts["submit"] == 1 && vault.counts["save"] == 1)
          try vault.close()
        }
      }
      for bridge in [false, true] {
        for source in ["native", "token"] {
          let vault = Vault(.evm)
          let shell = CheckoutShell(vault, bridge: bridge)
          shell.quoteDraft?.reference = source
          let order = OathSwapCheckout(
            review: shell.quoteDraft!, minimum: "0", sender: Account(), recipient: Account(),
            session: shell.session)!
          let lastQuote = try await vault.quote(order)
          #if OPTIMIZED
            shell.maximumCandidate = .init(order: order, quote: lastQuote, received: .now)
          #else
            _ = lastQuote
          #endif
          let start = ContinuousClock.now
          await shell.assessFunding(shell.fundingTask!)
          precondition(shell.fundingResult != nil && shell.fundingResult?.issue == nil)
          maxRows.append([
            "kind": bridge ? "bridge" : "swap", "asset": source, "iteration": i + 1,
            "candidateToReview": ms(start),
            "additionalExecutableQuotes": vault.counts["executable"]! - 1,
            "preflight": vault.counts["preflight"]!,
          ])
          try vault.close()
        }
      }
    }
    for family in Family.allCases {
      for failingSave in [false, true] {
        let vault = Vault(family)
        vault.failCommit = failingSave
        vault.failFunding = !failingSave
        let shell = CheckoutShell(vault, bridge: true)
        #if SINGLE_REVIEW
          await shell.assessFunding(shell.fundingTask!)
          shell.confirmPrepared(shell.fundingResult!.preparation!)
        #else
          await shell.prepare()
          shell.sign(nil)
        #endif
        while shell.signing { try await Task.sleep(for: .milliseconds(1)) }
        precondition(
          shell.notice != nil && shell.presented == nil && vault.counts["submit"] == nil
            && !vault.reopen())
        try vault.close()
      }
    }
    #if OPTIMIZED
      // A matching candidate is reusable. Older data and edits require another account-bound quote.
      for change in ["age", "amount", "network", "account", "token"] {
        let vault = Vault(.evm)
        let shell = CheckoutShell(vault, bridge: true)
        let original = shell.checkout
        shell.maximumCandidate = .init(
          order: original, quote: try await vault.quote(original),
          received: change == "age" ? .now.advanced(by: .seconds(-16)) : .now)
        if change == "amount" { shell.quoteDraft?.amount = "99" }
        if change == "network" { shell.quoteDraft?.destination = .init(id: 1) }
        if change == "account" { shell.sender = Account(id: "second", walletID: "second") }
        if change == "token" { shell.quoteDraft?.reference = "token" }
        await shell.assessFunding(shell.fundingTask!)
        precondition(vault.counts["executable"] == 2)
        let preparation = shell.fundingResult!.preparation!
        let stale = OathSwapPreparation(
          checkout: preparation.checkout, plan: preparation.plan,
          received: .now.advanced(by: .seconds(-16)))
        precondition(!stale.matches(preparation.checkout))
        shell.preparation = stale
        shell.checkout = preparation.checkout
        #if SINGLE_REVIEW
          shell.maximumCandidate = nil
          await shell.assessFunding(shell.fundingTask!)
          precondition(vault.counts["executable"] == 3 && shell.fundingResult?.preparation != nil)
        #else
          await shell.prepare()
          precondition(vault.counts["executable"] == 3 && shell.prepared != nil)
        #endif
        try vault.close()
      }
    #endif
    print(
      String(
        decoding: try JSONSerialization.data(withJSONObject: ["checkouts": rows, "max": maxRows]),
        as: UTF8.self))
  }
}
