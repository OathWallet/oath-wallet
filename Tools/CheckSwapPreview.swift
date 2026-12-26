import Foundation
import OathAnkr

/// Host checks for the same catalog client, draft and read-only route validation used by the Swap tab.
@main struct CheckSwapPreview {
    static let zero = "0x" + String(repeating: "0", count: 40)
    static let usdc = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
    static let usdt = "0xdac17f958d2ee523a2206206994597c13d831ec7"
    static let router = "0x" + String(repeating: "2", count: 40)
    static let sol: UInt64 = 1_151_111_081_099_710
    static let btc: UInt64 = 20_000_000_000_001
    static let sui: UInt64 = 9_270_000_000_000_000
    static let tron: UInt64 = 728_126_428
    static let stellar: UInt64 = 1_201_081_091_099_710
    static let posix = Locale(identifier: "en_US_POSIX")

    static func token(_ chain: UInt64, _ address: String, _ symbol: String, _ decimals: Int = 18) -> [String: Any] {
        ["chainId": chain, "address": address, "symbol": symbol, "name": symbol, "decimals": decimals]
    }
    static func chain(_ id: UInt64, _ family: String = "EVM", mainnet: Bool = true) -> [String: Any] {
        ["id": id, "chainType": family, "mainnet": mainnet, "diamondAddress": router, "nativeToken": token(id, family == "EVM" ? zero : "Native", id == 56 ? "BNB" : "ETH")]
    }
    static func route(_ to: UInt64, address: String, decimals: Int) -> [String: Any] {
        ["fromChainId": 1, "toChainId": to, "fromAmount": "10000000000000000",
         "fromToken": token(1, zero, "ETH"), "toToken": token(to, address, "USDC", decimals),
         "toAmount": "1000000", "toAmountMin": "990000", "gasCostUSD": "0.03",
         "steps": [["toolDetails": ["name": "Test"], "action": ["fromChainId": 1, "toChainId": to],
                    "estimate": ["executionDuration": 30]]]]
    }

    static func makeCatalog(session: URLSession, evm: [UInt64: OathImportChain], directory: URL? = nil,
                            starter: URL? = nil, now: @escaping @Sendable () -> Date = { .now }) -> OathLiFiCatalog {
        .init(session: session, evm: evm, directory: directory, starterURL: starter, now: now, canonical: { value, chain in
            // Substitute for the wallet's address codecs when compiling without the app's crypto packages.
            guard value != "invalid" else { return nil }
            return chain.isEVM ? value.lowercased() : value
        })
    }

    static func checkPayoutAmounts() {
        typealias Amount = OathSwapReviewAmount
        let examples: [(String, Int, Amount.Role, String, String)] = [
            ("9102048697025448", 18, .pay, "≈0.00910205", "0.009102048697025448"),
            ("4992356483684967424", 18, .estimatedReceive, "≈4.99236", "4.992356483684967424"),
            ("4967394701266542586", 18, .minimumPayout, "≈4.96739470", "4.967394701266542586"),
            ("4999999999", 9, .minimumPayout, "≈4.99999999", "4.999999999"),
            ("9999999999", 9, .estimatedReceive, "≈10.00000", "9.999999999"),
            ("1", 18, .estimatedReceive, "< 0.00001", "0.000000000000000001"),
            ("1", 9, .minimumPayout, "< 0.00000001", "0.000000001"),
            ("0001030", 6, .pay, "0.00103", "0.00103"),
            ("1000000", 6, .estimatedReceive, "1", "1"),
            ("42", 0, .pay, "42", "42"), ("0", 18, .minimumPayout, "0", "0")
        ]
        for (atomic, decimals, role, compact, exact) in examples {
            let amount = Amount(atomic, decimals: decimals, role: role)
            precondition(amount?.compact == compact && amount?.exact == exact)
            precondition(amount?.isAbbreviated == (compact != exact))
        }
        let largest = String(repeating: "9", count: 193)
        precondition(Amount(largest, decimals: 9, role: .pay)?.compact ==
                     "≈1" + String(repeating: "0", count: 184) + ".00000000")
        precondition(Amount("1", decimals: 255, role: .pay)?.exact == "0." + String(repeating: "0", count: 254) + "1")
        precondition(Amount("-1", decimals: 18, role: .pay) == nil && Amount("1", decimals: 256, role: .pay) == nil)
        let german = OathSendAmountFormat(locale: .init(identifier: "de_DE"), currency: "EUR")
        let arabic = OathSendAmountFormat(locale: .init(identifier: "ar-EG"), currency: "USD")
        let compact = Amount("4992356483684967424", decimals: 18, role: .estimatedReceive)!.compact
        precondition(german.number(compact) == "≈4,99236" && arabic.number(compact) == "≈٤٫٩٩٢٣٦")
        let feeLocale = Locale(identifier: "en_US")
        for (raw, expected) in [("0.004", "$0.004"), ("0", "$0.00"), ("0.00000037", "$0.00000037")] {
            precondition(OathSwapReview.networkFeeUSD(raw, locale: feeLocale) == expected)
        }
        for invalid in [nil, "", "free", "-0.01", "0.004unknown"] as [String?] {
            precondition(OathSwapReview.networkFeeUSD(invalid, locale: feeLocale) == nil)
        }
        for (raw, expected) in [("0.01049001", "$0.010491"), ("0.000000371", "$0.00000038"), ("0", "$0.00")] {
            precondition(OathSwapReview.formattedFee(Decimal(string: raw)!, currencyCode: "USD", locale: feeLocale, rounding: .up) == expected,
                         "A displayed maximum must never round below the authorized fee")
        }
        let euroMaximum = OathSwapReview.formattedFee(Decimal(string: "0.01049001")!, currencyCode: "EUR", locale: .init(identifier: "de_DE"), rounding: .up)
        precondition(euroMaximum.contains("0,010491") && euroMaximum.contains("€"), "Fee limits respect the selected currency and locale")
        print("Passed payout review precision, minimum rounding, tiny and large amounts, localized digits and fees.")
    }

    static func checkQuoteValues() throws {
        let data = Data(#"""
        {"fromChainId":56,"toChainId":56,"fromToken":{"chainId":56,"address":"native","decimals":18},
        "toToken":{"chainId":56,"address":"usdt","decimals":7},"fromAmount":"2000000000000000000",
        "toAmount":"11045223981","toAmountMin":"11000000000","steps":[],"fromAmountUSD":"1107.33","toAmountUSD":"1104.54"}
        """#.utf8)
        let route = try JSONDecoder().decode(OathLiFiRoutes.Route.self, from: data)
        let us = Locale(identifier: "en_US")
        func values(currency: String = "USD", fx: Decimal? = nil, prepared: String? = nil) -> OathSwapQuoteValues {
            OathSwapQuoteValues(route: route, receiveAtomic: prepared, payPrice: nil, receivePrice: nil,
                                currency: currency, exchangeRate: fx)!
        }
        let usd = values()
        precondition(usd.receiveUnits == "1104.5223981" && usd.rateText(locale: us) == "552.2611")
        precondition(usd.fiatPerInput == Decimal(string: "552.27"))
        let estimate = usd.estimatedFiat(locale: us) { $0.formatted(.currency(code: "USD").locale(us)) }
        precondition(estimate == "≈$1,104.54 (-0.25%)", estimate ?? "missing valuation")
        let eur = values(currency: "EUR", fx: Decimal(string: "0.8"))
        precondition(eur.receiveFiat == Decimal(string: "883.632") && eur.valueChange == usd.valueChange)
        precondition(eur.rateText(locale: .init(identifier: "de_DE")) == "552,2611")
        let offline = values(currency: "EUR")
        precondition(offline.receiveFiat == nil && offline.valueChange == nil && offline.outputPerInput == usd.outputPerInput)
        let prepared = values(prepared: "22090447962")
        precondition(prepared.receiveFiat == usd.receiveFiat! * 2 && prepared.outputPerInput == usd.outputPerInput! * 2)
        precondition(prepared.estimatedFiat(locale: us, money: { _ in "local" })?.contains("(+99.50%)") == true)
        var unpriced = route
        unpriced.fromAmountUSD = nil
        unpriced.toAmountUSD = nil
        let onePrice = OathSwapQuoteValues(route: unpriced, receiveAtomic: "1", payPrice: nil, receivePrice: 2,
                                           currency: "EUR", exchangeRate: nil)!
        precondition(onePrice.valueChange == nil && onePrice.rateText(locale: us) == "0.00000005")
        precondition(onePrice.estimatedFiat(locale: us, money: { _ in "< €0.01" }) == "< €0.01")
        let tokenPrices = try JSONDecoder().decode(OathLiFiRoutes.Route.self, from: Data(
            String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""address":"usdt""#, with: #""address":"usdt","priceUSD":"1""#).utf8))
        let local = OathSwapQuoteValues(route: tokenPrices, receiveAtomic: "40000000", payPrice: 4, receivePrice: nil,
                                       currency: "EUR", exchangeRate: 2)!
        precondition(local.receiveFiat == 8 && local.fiatPerInput == 4 && local.payFiat == 8)
        precondition(local.estimatedFiat(locale: us, money: { _ in "local" }) == "≈local (0.00%)")
    }

    static func checkNativeConfirmation(source: OathSwapAsset, destination: OathSwapAsset) throws {
        let owner = "0x" + String(repeating: "4", count: 40)
        let recipient = "0x" + String(repeating: "5", count: 40)
        let intent = OathLiFiIntent(source: source, destination: destination, sender: owner, recipient: recipient, amount: "10000", minimum: "200")
        let action: [String: Any] = ["fromChainId": 1, "toChainId": 56, "fromAddress": owner, "toAddress": recipient, "fromAmount": "10000",
                                      "fromToken": token(1, zero, "ETH"), "toToken": token(56, zero, "BNB")]
        let estimate = ["fromAmount": "10000", "toAmount": "205", "toAmountMin": "200"]
        let tx: [String: Any] = ["from": owner, "to": router, "chainId": 1, "value": "0x2710", "data": "0x12345678"]
        func parse(_ action: [String: Any], _ estimate: [String: String], _ transaction: [String: Any], _ kind: String = "transaction") throws {
            let data = try JSONSerialization.data(withJSONObject: ["action": action, "estimate": estimate, "transactionRequest": transaction, "tool": "test", "executionType": kind])
            try JSONDecoder().decode(OathLiFiQuote.self, from: data).validate(intent)
        }
        precondition(intent.query.contains(.init(name: "order", value: "CHEAPEST")))
        try parse(action, estimate, tx)
        for (field, value) in ["fromAddress": recipient, "toAddress": owner, "fromAmount": "9999"] {
            do { try parse(action.merging([field: value]) { $1 }, estimate, tx); fatalError("Accepted changed " + field) } catch OathSwapFailure.changed {}
        }
        for change: [String: Any] in [["toChainId": 1], ["toToken": token(56, zero, "BNB", 6)], ["fromToken": token(1, usdc, "USDC", 6)]] {
            do { try parse(action.merging(change) { $1 }, estimate, tx); fatalError("Accepted changed asset or network") } catch OathSwapFailure.changed {}
        }
        for change: [String: Any] in [["chainId": 56], ["to": recipient], ["from": recipient]] {
            do { try parse(action, estimate, tx.merging(change) { $1 }); fatalError("Accepted changed EVM request") } catch OathSwapFailure.changed {}
        }
        do { try parse(action, estimate.merging(["toAmountMin": "199"]) { $1 }, tx); fatalError("Accepted worse signed minimum") } catch OathSwapFailure.changed {}
        do { try parse(action, estimate, tx, "message"); fatalError("Accepted unsupported signing method") } catch OathSwapFailure.unsupported {}

        func status(_ state: String, _ substatus: String?, receivedOn: UInt64?, sourceHash: String = "0xabc") throws -> OathLiFiTransferStatus.Outcome {
            var body: [String: Any] = ["status": state, "sending": ["chainId": 1, "txHash": sourceHash]]
            if let substatus { body["substatus"] = substatus }
            if let receivedOn { body["receiving"] = ["chainId": receivedOn, "txHash": "0xdef"] }
            let data = try JSONSerialization.data(withJSONObject: body)
            return try JSONDecoder().decode(OathLiFiTransferStatus.self, from: data).outcome(hash: "0xABC", source: 1, destination: 56, caseInsensitive: true)
        }
        let outcomes = try [status("NOT_FOUND", nil, receivedOn: nil), status("DONE", "COMPLETED", receivedOn: nil),
                            status("DONE", "COMPLETED", receivedOn: 1), status("DONE", "COMPLETED", receivedOn: 56),
                            status("DONE", "REFUNDED", receivedOn: 1), status("DONE", "PARTIAL", receivedOn: 56), status("FAILED", nil, receivedOn: nil)]
        precondition(outcomes == [.pending, .pending, .pending, .complete, .refunded, .partial, .failed])
        let refunds = try [status("PENDING", "REFUND_IN_PROGRESS", receivedOn: nil),
            status("FAILED", "NOT_PROCESSABLE_REFUND_NEEDED", receivedOn: nil),
            status("FAILED", "REFUNDED", receivedOn: 1), status("DONE", "REFUNDED", receivedOn: nil),
            status("DONE", "PARTIAL", receivedOn: 1)]
        precondition(refunds == [.pending, .pending, .refunded, .pending, .pending])
        do { _ = try status("DONE", "COMPLETED", receivedOn: 56, sourceHash: "0xdef"); fatalError("Accepted unrelated receipt") } catch OathSwapFailure.changed {}
    }

    static func checkKeypad(source: OathSwapAsset, destination: OathSwapAsset) throws {
        let locale = Locale(identifier: "de_DE")
        var draft = OathSwapDraft()
        draft.select(source, for: .pay)
        draft.select(destination, for: .receive)
        for key in [OathSendKeypadInput.Key.decimal, .digit(1), .digit(0)] {
            precondition(draft.enter(key, price: 4, locale: locale))
        }
        precondition(draft.input == "0.10" && draft.review(locale: locale)?.atomic == "100000000000000000")
        precondition(!draft.enter(.decimal, price: 4, locale: locale))

        // One atomic unit beyond the displayed cent must survive a round trip and a no-op key.
        draft.input = "0.100000000000000001"
        let limit = "100000000000000000"
        precondition(draft.paymentError(available: limit, locale: locale) == .insufficient)
        precondition(draft.paymentError(available: nil, locale: locale) == .balanceUnknown)
        precondition(draft.paymentError(available: "0", locale: locale) == .insufficient)
        let exact = draft.review(locale: locale)?.id
        draft.switchUnits(price: 4, currency: "EUR", locale: locale)
        precondition(draft.fiatInput == "0.4" && draft.review(locale: locale)?.id == exact)
        precondition(draft.paymentError(available: limit, locale: locale) == .insufficient)
        precondition(draft.paymentError(available: "100000000000000001", locale: locale) == nil)
        precondition(draft.paymentError(available: "100000000000000002", locale: locale) == nil)
        precondition(!draft.enter(.decimal, price: 4, locale: locale) && draft.review(locale: locale)?.id == exact)
        draft.switchUnits(price: 4, currency: "EUR", locale: locale)
        precondition(draft.fiatInput == nil && draft.review(locale: locale)?.id == exact)
        draft.switchUnits(price: nil, currency: "EUR", locale: locale)
        precondition(draft.fiatInput == nil)
        draft.switchUnits(price: 4, currency: "EUR", locale: locale)
        precondition(draft.enter(.digit(8), price: 4, locale: locale))
        precondition(draft.fiatInput == "0.48" && draft.input == "0.12")
        precondition(!draft.enter(.digit(4), price: 4, locale: locale))
        precondition(draft.enter(.delete, price: 4, locale: locale) && draft.input == "0.1")
        precondition(draft.enter(.clear, price: 4, locale: locale) && draft.review(locale: locale) == nil)
        precondition(draft.paymentError(available: nil, locale: locale) == nil)
        draft.reverse()
        precondition(draft.input.isEmpty && draft.fiatInput == nil)

        for fiat in [false, true] {
            draft.select(source, for: .pay)
            draft.select(destination, for: .receive)
            draft.input = "0.100000000000000001"
            if fiat { draft.switchUnits(price: 4, currency: "EUR", locale: locale) }
            let submitted = draft.review(locale: locale)!
            draft.resetAmount()
            precondition(draft.input.isEmpty && draft.fiatInput == nil && draft.review(locale: locale) == nil,
                         "Starting a transfer clears both token and local-currency input")
            precondition(draft.source?.id == submitted.source.id && draft.destination?.id == submitted.destination.id,
                         "Clearing the submitted amount retains the selected assets")
            precondition(submitted.atomic == "100000000000000001",
                         "Clearing the editor must not change the submitted terms")
        }

        for (price, expected): (Any, Decimal?) in [("2.5", 2.5), (2.5, 2.5), ("2x", nil), ("0", nil), (NSNull(), nil)] {
            let priced = token(1, zero, "ETH").merging(["priceUSD": price]) { _, new in new }
            let data = try JSONSerialization.data(withJSONObject: priced)
            let decoded = try JSONDecoder().decode(OathLiFiToken.self, from: data)
            precondition(decoded.usable && decoded.priceUSD?.value == expected)
        }
    }

    @MainActor static func checkFeedback(catalog: OathLiFiCatalog, networks: [OathSwapNetwork],
                                         swap: OathSwapReview, bridge: OathSwapReview) async throws {
        let model = OathSwapQuoteModel()
        let older = Task { await model.load(swap, networks: networks, catalog: catalog, immediate: false) }
        await Task.yield()
        await model.load(bridge, networks: networks, catalog: catalog, immediate: true)
        await older.value
        guard case .available(let current) = model.phase(for: bridge), current.toChainId == bridge.destination.network.id else {
            fatalError("A late quote replaced the current receiving amount")
        }
        precondition(!model.allowsAuthorization(of: bridge, funded: false))
        precondition(model.allowsAuthorization(of: bridge, funded: true))
        precondition(!model.allowsAuthorization(of: swap, funded: true))
        final class Clock { var instant = ContinuousClock.now }
        let clock = Clock()
        let timed = OathSwapQuoteModel(now: { clock.instant })
        await timed.load(swap, networks: networks, catalog: catalog, immediate: true)
        precondition(timed.allowsAuthorization(of: swap, funded: true))
        clock.instant = clock.instant.advanced(by: .seconds(30))
        precondition(!timed.allowsAuthorization(of: swap, funded: true))
        precondition(timed.availableID == swap.id)
        let received = clock.instant
        timed.receivedExecutable(for: bridge.id, generation: timed.generation, at: received)
        timed.receivedExecutable(for: swap.id, generation: UUID(), at: received)
        precondition(!timed.allowsAuthorization(of: swap, funded: true))
        clock.instant = clock.instant.advanced(by: .seconds(8))
        timed.receivedExecutable(for: swap.id, generation: timed.generation, at: received)
        precondition(timed.remaining == .seconds(22) && timed.allowsAuthorization(of: swap, funded: true))
        clock.instant = clock.instant.advanced(by: .seconds(22))
        timed.receivedExecutable(for: swap.id, generation: timed.generation, at: received)
        precondition(!timed.allowsAuthorization(of: swap, funded: true))
        timed.reset()
        precondition(timed.availableID == nil)

        ProviderFixture.state.mode("payoutOrdering")
        let best = try await catalog.route(for: bridge, networks: networks, refresh: true)
        precondition(best?.toAmount == "9999999999999999999999999999999999")
        let reasons: [(String, OathSwapRouteIssue)] = [
            ("INSUFFICIENT_LIQUIDITY", .liquidity), ("AMOUNT_TOO_LOW", .tooLow), ("AMOUNT_TOO_HIGH", .tooHigh),
            ("FEES_HIGHER_THAN_AMOUNT", .tooLow), ("DIFFERENT_RECIPIENT_NOT_SUPPORTED", .unsupportedRecipient),
            ("TOOL_TIMEOUT", .timedOut), ("RATE_LIMIT_EXCEEDED", .rateLimited), ("PRICE_IMPACT_TOO_HIGH", .priceImpactTooHigh),
            ("CANNOT_GUARANTEE_MIN_AMOUNT", .priceChanged),
            ("slippageMismatch", .priceChanged), ("providerMinimum", .minimumAmountUSD("100")),
            ("UNKNOWN_ERROR", .unavailable), ("NEW_PROVIDER_CODE", .unavailable), ("RPC_ERROR", .unavailable)
        ]
        for envelope in ["success", "rejection"] {
            for (code, issue) in reasons {
                ProviderFixture.state.mode(envelope + ":" + code)
                model.reset()
                await model.load(bridge, networks: networks, catalog: catalog, immediate: true, forceRefresh: true)
                guard case .failed(let reported) = model.phase(for: bridge), reported == issue else {
                    fatalError("Missing actionable quote error for " + code)
                }
                precondition(!model.allowsAuthorization(of: bridge, funded: true))
            }
        }
        ProviderFixture.state.mode("normal")
        precondition(OathSwapRouteIssue.transport(URLError(.notConnectedToInternet)) == .offline)
        precondition(OathSwapRouteIssue.transport(URLError(.timedOut)) == .timedOut)
        print("Passed account funding gates, quote expiry and superseded responses, and actionable LI.FI error envelopes.")
    }

    private static func checkProviderMinimum() throws {
        func check(_ condition: Bool, _ message: String = "Incorrect provider minimum") { precondition(condition, message) }
        let prefix = "Temporary swap limits: minimum swap amount is $"
        func issue(_ tools: [[String: Any]], chain: UInt64 = tron) throws -> OathSwapRouteIssue? {
            // Sanitized shape observed for 65.941084 TRX -> BNB. Unsupported
            // alternatives are not evidence of a second executable route.
            let raw: [String: Any] = [
                "failed": [["subpaths": ["hop": tools.map { tool in
                    var tool = tool
                    tool["action"] = ["fromChainId": chain, "fromAmount": "65941084"]
                    return tool
                }]]],
                "filteredOut": [["reason": "Implicit source swaps are currently not supported for non-EVM chains"]]
            ]
            return try JSONDecoder().decode(OathSwapRouteIssue.Reasons.self,
                from: JSONSerialization.data(withJSONObject: raw)).issue
        }
        let minimum = ["code": "TOOL_SPECIFIC_ERROR", "message": prefix + "100"]
        for chain: UInt64 in [1, 56, tron, sol, btc, sui, stellar] {
            check(try issue([minimum, minimum, ["code": "NO_POSSIBLE_ROUTE"]], chain: chain) == .minimumAmountUSD("100"))
        }
        check(try issue([["code": "TOOL_SPECIFIC_ERROR", "message": prefix + "00100.00"]]) == .minimumAmountUSD("100"))
        for value in ["", "0", "-1", "1e2", "NaN", "100 wallet=private", "100\n", "100\u{202E}", String(repeating: "9", count: 25)] {
            check(try issue([["code": "TOOL_SPECIFIC_ERROR", "message": prefix + value]]) == .tooLow,
                         "Untrusted provider prose escaped into the displayed minimum")
        }
        check(try issue([minimum, ["code": "TOOL_SPECIFIC_ERROR", "message": prefix + "200"]]) == .tooLow)
        check(try issue([minimum, ["code": "AMOUNT_TOO_LOW"]]) == .tooLow)
        check(try issue([minimum, ["code": "FEES_HIGHER_THAN_AMOUNT"]]) == .tooLow)
        for code in ["UNKNOWN_ERROR", "TOOL_TIMEOUT", "RPC_ERROR", "TOOL_SPECIFIC_ERROR", "NEW_PROVIDER_CODE"] {
            check(try issue([minimum, ["code": code, "message": "unclassified"]]) == (code == "TOOL_TIMEOUT" ? .timedOut : .unavailable),
                         "One provider minimum hid a different route failure")
        }
        check(try issue(Array(repeating: minimum, count: 33)) == .unavailable,
                     "Truncated evidence was presented as a complete amount limit")
        let diagnostics = try JSONDecoder().decode(OathSwapRouteIssue.Reasons.self, from: JSONSerialization.data(withJSONObject: [
            "failed": [["subpaths": ["private-wallet-path": [
                ["code": "RPC_ERROR", "message": "private-wallet-response"],
                ["code": "TOOL_TIMEOUT"], ["code": "wallet=private"], ["code": String(repeating: "A", count: 65)]
            ]]]]
        ]))
        check(diagnostics.diagnosticCodes == ["RPC_ERROR", "TOOL_TIMEOUT"], "Provider diagnostics leaked unbounded or private fields")
        print("Passed TRON minimum fixture across seven networks, safe numeric parsing, mixed provider failures and bounded evidence.")
    }

    private static func checkReadCancellation() async throws {
        actor Probe {
            var starts = 0
            var stops = 0
            func read() async throws -> Int {
                starts += 1
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { stops += 1; throw error }
                return starts
            }
        }
        let shared = OathSwapReadFlights<String, Int>()
        let probe = Probe()
        let first = Task { try await shared.read("pair") { try await probe.read() } }
        while await probe.starts == 0 { await Task.yield() }
        let departing = Task { try await shared.read("pair") { try await probe.read() } }
        async let remaining = shared.read("pair") { try await probe.read() }
        try await Task.sleep(for: .milliseconds(10))
        departing.cancel()
        do { _ = try await departing.value; preconditionFailure("Cancelled observer received a result") }
        catch is CancellationError {}
        let results = try await (first.value, remaining)
        let stops = await probe.stops
        precondition(results.0 == 1 && results.1 == 1 && stops == 0)

        let last = Task { try await shared.read("other") { try await probe.read() } }
        while await probe.starts < 2 { await Task.yield() }
        last.cancel()
        do { _ = try await last.value; preconditionFailure("Obsolete read completed") }
        catch is CancellationError {}
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while await probe.stops == 0 && ContinuousClock.now < deadline { await Task.yield() }
        let stopped = await probe.stops
        let fresh = try await shared.read("other") { 99 }
        precondition(stopped == 1 && fresh == 99)

        actor Updates {
            var values: [Int] = []
            var starts = 0
            var cancelled = false
            func receive(_ value: Int) { values.append(value) }
            func run(_ publish: @Sendable (Int) async -> Void) async throws -> Int {
                starts += 1
                await publish(1)
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { cancelled = true; throw error }
                await publish(2)
                return 2
            }
        }
        let updates = Updates(), late = Updates()
        let preview = Task { try await shared.observe("progressive", onUpdate: { await updates.receive($0) }) {
            try await updates.run($0)
        } }
        while await updates.values.isEmpty { await Task.yield() }
        let quick = try await shared.observe("progressive", firstValue: true) { _ in fatalError("First-value join duplicated discovery") }
        precondition(quick == 1)
        let joined = Task { try await shared.observe("progressive", onUpdate: { await late.receive($0) }) { _ in
            fatalError("Late preview duplicated discovery")
        } }
        let completed = try await (preview.value, joined.value)
        let received = await updates.values, replayed = await late.values, starts = await updates.starts
        precondition(completed.0 == 2 && completed.1 == 2 && received == [1, 2] && replayed == [1, 2] && starts == 1)
        let alone = Updates()
        let early = try await shared.observe("only-first", firstValue: true) { try await alone.run($0) }
        precondition(early == 1)
        let stopDeadline = ContinuousClock.now.advanced(by: .seconds(1))
        while await !alone.cancelled && ContinuousClock.now < stopDeadline { await Task.yield() }
        let didCancel = await alone.cancelled
        precondition(didCancel, "Unobserved alternatives kept running after the first-value consumer left")
    }

    static func checkCeloAllowance() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CeloApprovalFixture.self]
        let catalog = makeCatalog(session: URLSession(configuration: config), evm: [42220: .celo, 56: .bnb])
        let networks = try await catalog.networks()
        let celo = networks.first { $0.id == 42220 }!, bnb = networks.first { $0.id == 56 }!
        let token = try JSONDecoder().decode(OathLiFiToken.self, from: JSONSerialization.data(withJSONObject: Self.token(56, usdt, "USDT")))
        let source = OathSwapAsset(network: celo, token: celo.nativeToken, walletReference: "native")
        let intent = OathLiFiIntent(source: source, destination: .init(network: bnb, token: token, walletReference: usdt),
                                    sender: CeloApprovalFixture.owner, recipient: CeloApprovalFixture.owner, amount: "1000", minimum: "1")
        for mode in ["valid", "underlyingAllowance", "stepBuilt", "stepWrongOwner", "stepLowerMinimum", "stepSlippage",
                     "wrongOwner", "wrongAmount", "wrongSpender", "extraStep", "unrelatedSimulation"] {
            CeloApprovalFixture.state.mode(mode)
            do {
                let q = try await catalog.quoteForPreparation(intent)
                if mode == "stepBuilt" {
                    try q.validate(intent)
                    precondition(q.transactionRequest != nil)
                    continue
                }
                precondition((mode == "valid" || mode == "underlyingAllowance") && q.transactionRequest == nil)
                try q.validateCeloApproval(intent)
                let calls = try OathLiFiEVMTransaction.approvals(quote: q, intent: intent)
                precondition(calls.approve.value == "0" && calls.approve.recipient.lowercased() == celo.nativeToken.address.lowercased())
                precondition(calls.approve.call.bytes.suffix(2) == Data([3, 232]) && calls.reset.call.bytes.suffix(32) == Data(repeating: 0, count: 32))
                do { _ = try OathLiFiEVMTransaction(quote: q, intent: intent); fatalError("Approval became a signable swap") }
                catch OathSwapFailure.unsupported { }
            } catch let issue as OathSwapRouteIssue where mode == "stepSlippage" { precondition(issue == .priceChanged) }
            catch { precondition(!["valid", "underlyingAllowance", "stepBuilt", "stepSlippage"].contains(mode)) }
        }
        precondition(CeloApprovalFixture.state.count("steps") == 10 && CeloApprovalFixture.state.count("build") == 5)
        print("Passed native CELO approval-only routing, exact spender, amount and owner, multi-leg rejection and simulation failure controls.")
    }

    @MainActor static func checkProviderSupport() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderFixture.self]
        let registry: [UInt64: OathImportChain] = [1: .ethereum, 56: .bnb, 100: .gnosis]
        func catalog(uniswap: Bool = false) -> OathLiFiCatalog {
            .init(session: URLSession(configuration: configuration), evm: registry,
                  additionalNetworks: uniswap ? OathUniswapDeployments.networks(evm: registry) : [],
                  uniswapQuote: uniswap ? { @Sendable _, _ in throw OathSwapFailure.noRoute } : nil,
                  canonical: { value, _ in value.lowercased() })
        }
        defer { ProviderFixture.state.mode("normal") }
        ProviderFixture.state.mode("normal")
        let live = catalog(), networks = try await live.networks()
        func asset(_ id: UInt64) -> OathSwapAsset {
            let network = networks.first { $0.id == id }!
            return .init(network: network, token: network.nativeToken, walletReference: "native")
        }
        let bnb = asset(56), suiAsset = asset(sui)
        let suiReview = OathSwapReview(source: suiAsset, destination: bnb, atomic: "5000000000")
        // Supported Sui + no route must stay no-route, never unsupported.
        ProviderFixture.state.mode("suiNoRoute")
        let noRoute = try await live.route(for: suiReview, networks: networks)
        precondition(noRoute == nil)
        for scenario in ["supportOnlyBnb", "supportPartial", "catalogOutage"] {
            ProviderFixture.state.mode(scenario)
            let service = catalog(uniswap: true)
            _ = try await service.networks()
            let before = ProviderFixture.state.count("routes")
            for review in [suiReview, OathSwapReview(source: bnb, destination: suiAsset, atomic: "1000")] {
                do {
                    _ = try await service.route(for: review, networks: networks)
                    fatalError("Unsupported or unknown coverage became no-route: " + scenario)
                } catch let issue as OathSwapRouteIssue {
                    if scenario == "supportOnlyBnb" {
                        precondition(issue == .unsupportedProviderNetwork(network: suiAsset.network.chain.name, provider: "LI.FI / Uniswap"))
                    } else { precondition(issue == .unavailable) }
                }
            }
            precondition(ProviderFixture.state.count("routes") == before, "Requested a route with unverified chain support")
        }
        ProviderFixture.state.mode("supportOnlyBnb")
        let independent = catalog(uniswap: true)
        let union = try await independent.networks()
        let gnosis = union.first { $0.id == 100 }!
        let gnosisAsset = OathSwapAsset(network: gnosis, token: gnosis.nativeToken, walletReference: "native")
        let bridge = OathSwapReview(source: gnosisAsset, destination: bnb, atomic: "1000")
        do { _ = try await independent.route(for: bridge, networks: union); fatalError("Union catalog treated as LI.FI support") }
        catch OathSwapRouteIssue.unsupportedBridge(provider: "LI.FI / Uniswap") {}
        // Apply the same distinction to every chain in the catalog, in either direction.
        for network in networks {
            let missing = OathSwapProviderChoice.unsupported(source: network, destination: bnb.network, liFi: [], uniswap: false)
            precondition(missing == .unsupportedProviderNetwork(network: network.chain.name, provider: "LI.FI / Uniswap"))
            precondition(!OathSwapProviderChoice.supportsUniswap(source: network.id, destination: network.id + 1))
        }
        for failure: any Error in [OathSwapFailure.noRoute, OathSwapRouteIssue.noRoute] {
            for pair in [(failure, URLError(.timedOut) as any Error), (URLError(.timedOut) as any Error, failure)] {
                let result = OathSwapProviderChoice.preferredFailure(pair.0, pair.1)
                precondition(OathSwapRouteIssue.transport(result) == .timedOut)
            }
            let unsupported = OathSwapRouteIssue.unsupportedProviderNetwork(network: "Sui", provider: "Uniswap")
            precondition(OathSwapRouteIssue.transport(OathSwapProviderChoice.preferredFailure(unsupported, failure)) == .noRoute)
        }
        print("Passed supported Sui no-route, unsupported source/destination, independent-only bridge, partial/outage catalogs, and provider error precedence.")
    }

    @MainActor static func main() async throws {
        try checkProviderMinimum()
        try await checkCeloAllowance()
        try await checkReadCancellation()
        checkPayoutAmounts()
        try checkQuoteValues()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProviderFixture.self]
        let catalog = makeCatalog(session: URLSession(configuration: config), evm: [1: .ethereum, 56: .bnb, 25: .cronos])
        ProviderFixture.state.mode("emptyChains")
        let empty = try await catalog.networks()
        precondition(empty.isEmpty)
        ProviderFixture.state.mode("normal")
        let networks = try await catalog.networks()
        precondition(Set(networks.map(\.id)) == [1, 56, sol, sui, btc, tron, stellar])
        let cached = try await catalog.networks()
        precondition(cached == networks && ProviderFixture.state.count("chains") == 2)
        func network(_ id: UInt64) -> OathSwapNetwork { networks.first { $0.id == id }! }
        let assets = try await catalog.tokens(on: network(1))
        let bnbAssets = try await catalog.tokens(on: network(56))
        let bnb = bnbAssets[0]
        try checkKeypad(source: assets[0], destination: bnb)
        try checkNativeConfirmation(source: assets[0], destination: bnb)
        let usdcETH = assets.first { $0.token.address == usdc }!
        let resolvedContract = await catalog.routeAsset(usdcETH.token, on: network(1))
        let wrongChain = await catalog.routeAsset(usdcETH.token, on: network(56))
        precondition(resolvedContract?.walletKey == usdcETH.walletKey && wrongChain == nil)
        precondition(assets.count == 3 && assets[0].isNative)
        precondition(assets[1].id != assets[2].id && assets[1].symbol == assets[2].symbol)
        let exact = await catalog.search(assets, query: usdc.uppercased(), excludedID: nil, held: [])
        precondition(exact.map(\.id) == [usdcETH.id])
        let sameTicker = await catalog.search(assets, query: "UsDc", excludedID: usdcETH.id, held: [])
        precondition(sameTicker.count == 1)
        let walletKeys = [assets[2].walletKey, usdcETH.walletKey]
        let ranked = await catalog.search(assets, query: "", excludedID: nil, held: walletKeys)
        precondition(ranked.map(\.walletKey) == walletKeys + [assets[0].walletKey])
        let alias = await catalog.search(assets, query: "wallet name", excludedID: nil, held: walletKeys, walletMatches: [usdcETH.walletKey])
        precondition(alias.map(\.id) == [usdcETH.id])
        let snapshot = await catalog.walletTokenSnapshot(on: network(1), keys: [usdcETH.walletKey])
        precondition(snapshot.fresh && snapshot.assets.map(\.id) == [usdcETH.id])
        let wrongScale = OathSwapAsset.WalletKey(networkID: 1, reference: usdcETH.walletReference, decimals: 18)
        let matched = try await catalog.walletTokens(on: network(1), keys: [assets[2].walletKey, wrongScale])
        precondition(matched.map(\.id) == [assets[2].id])
        let again = try await catalog.tokens(on: network(1))
        precondition(again.count == 3 && ProviderFixture.state.count("tokens-1") == 1)
        let solana = try await catalog.tokens(on: network(sol))
        precondition(solana.count == 3 && solana[1].id != solana[2].id)
        let nativeOnly = try await catalog.tokens(on: network(btc))
        precondition(nativeOnly.count == 1 && nativeOnly[0].isNative)
        var stablecoins = OathSwapDraft()
        stablecoins.select(usdcETH, for: .pay)
        stablecoins.select(bnbAssets.first { $0.token.address == usdc }!, for: .receive)
        stablecoins.input = "1"
        precondition(stablecoins.review(locale: posix)?.isBridge == true)
        var draft = OathSwapDraft()
        draft.select(assets[0], for: .pay)
        draft.select(assets[0], for: .receive)
        precondition(draft.destination == nil)
        draft.select(usdcETH, for: .receive)
        precondition(draft.review(locale: posix) == nil)
        draft.input = "0.0000000000000000001"
        precondition(draft.review(locale: posix) == nil)
        draft.input = "0,01"
        let same = draft.review(locale: .init(identifier: "de_DE"))!
        precondition(!same.isBridge && same.title == .wcReviewSwap && same.atomic == "10000000000000000")
        let swap = try await catalog.route(for: same, networks: networks)
        precondition(swap?.toAmount == "1000000")
        draft.select(bnb, for: .receive)
        let cross = draft.review(locale: .init(identifier: "de_DE"))!
        precondition(cross.isBridge && cross.title == .swapReviewBridge && cross.source.isNative && cross.destination.isNative)
        let bridge = try await catalog.route(for: cross, networks: networks)
        precondition(bridge?.toChainId == 56)
        let routeCount = ProviderFixture.state.count("routes")
        let repeated = try await catalog.route(for: cross, networks: networks)
        precondition(repeated?.toChainId == 56 && ProviderFixture.state.count("routes") == routeCount)
        var accountDraft = cross
        let a = "0x" + String(repeating: "a", count: 40), b = "0x" + String(repeating: "b", count: 40)
        for accounts in [OathSwapReview.Accounts(sender: a, recipient: a), .init(sender: a, recipient: b), .init(sender: b, recipient: a)] {
            accountDraft.accounts = accounts
            let bound = try await catalog.route(for: accountDraft, networks: networks)
            precondition(bound?.fromAddress == accounts.sender && bound?.toAddress == accounts.recipient)
        }
        precondition(ProviderFixture.state.count("routes") == routeCount + 3)
        ProviderFixture.state.mode("wrongRecipient")
        do { _ = try await catalog.route(for: accountDraft, networks: networks, refresh: true); fatalError("Accepted another account's route") }
        catch { }
        ProviderFixture.state.mode("normal")
        draft.reverse()
        precondition(draft.input.isEmpty && draft.source?.id == bnb.id && draft.destination?.network.id == 1)
        draft.select(assets[0], for: .pay)
        precondition(draft.destination?.id == bnb.id)
        for mode in ["empty", "noQuote"] {
            ProviderFixture.state.mode(mode)
            let unavailable = try await catalog.route(for: cross, networks: networks, refresh: true)
            precondition(unavailable == nil)
        }
        for mode in ["auth401", "auth403"] {
            ProviderFixture.state.mode(mode)
            let before = ProviderFixture.state.count("routes")
            do {
                _ = try await catalog.route(for: cross, networks: networks, refresh: true)
                fatalError("Authentication failure became an absent route")
            } catch OathSwapRouteIssue.unavailable {}
            precondition(ProviderFixture.state.count("routes") == before + 1, "Authentication failure retried anonymously")
        }
        for mode in ["twoSignatures", "filteredSignature", "filteredSignature404"] {
            ProviderFixture.state.mode(mode)
            let model = OathSwapQuoteModel()
            await model.load(cross, networks: networks, catalog: catalog, immediate: true)
            guard case .multipleSteps(let route) = model.phase(for: cross) else { fatalError("Lost the two-step payout") }
            let canSign = model.allowsAuthorization(of: cross, funded: true)
            precondition(route.toAmount == "1000000" && !canSign)
        }
        ProviderFixture.state.mode("filteredSignatureChanged")
        do {
            _ = try await catalog.route(for: cross, networks: networks, refresh: true)
            fatalError("The broader route search lost its failure")
        } catch OathSwapRouteIssue.timedOut {}
        ProviderFixture.state.mode("outside")
        do { _ = try await catalog.route(for: cross, networks: networks, refresh: true); fatalError("Accepted unsupported chain") }
        catch OathSwapRouteIssue.unsupportedNetwork { }
        for mode in ["outage", "wrongToken", "wrongDecimals", "wrongAmount", "wrongNetwork", "wrongMinimum"] {
            ProviderFixture.state.mode(mode)
            do { _ = try await catalog.route(for: cross, networks: networks, refresh: true); fatalError("Accepted invalid response: " + mode) }
            catch { /* Expected provider outage or mismatched quote. */ }
        }
        ProviderFixture.state.mode("normal")
        let afterRetry = try await catalog.route(for: cross, networks: networks)
        precondition(afterRetry?.toChainId == 56)
        try await checkFeedback(catalog: catalog, networks: networks, swap: same, bridge: cross)
        print("Passed catalog intersection, partial metadata, native and contract identity, cache, search, amount precision, automatic swap/bridge, quote integrity, no-route and retry checks.")
        try await checkOpeningCatalog(session: URLSession(configuration: config))
        try await checkProviderSupport()
        if CommandLine.arguments.count == 4, ["--availability", "--availability-local"].contains(CommandLine.arguments[1]) {
            let origin = CommandLine.arguments[1] == "--availability-local" ? URL(string: "http://127.0.0.1:18974")! : OathSwapService.api
            try await checkLiveAvailability(reportPath: CommandLine.arguments[2], accountPath: CommandLine.arguments[3], origin: origin)
        }
        // Optional live validation takes an exported chain-ID-to-Oath-registry JSON map.
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--live" {
            let file = URL(fileURLWithPath: CommandLine.arguments[2])
            let raw = try JSONDecoder().decode([String: OathImportChain].self, from: Data(contentsOf: file))
            let evm = Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in UInt64(key).map { ($0, value) } })
            try await live(evm: evm)
        }
    }

    /// Reads public accounts supplied locally. Prints only chain IDs and outcomes.
    static func checkLiveAvailability(reportPath: String, accountPath: String, origin: URL) async throws {
        struct Report: Decodable {
            struct Case: Decodable {
                let chain, toChain: UInt64
                let kind, fromToken, toToken, inputAtomic: String
            }
            let observations: [Case]
        }
        struct Assets: Decodable { let tokens: [String: [OathLiFiToken]] }
        let decoder = JSONDecoder()
        let report = try decoder.decode(Report.self, from: Data(contentsOf: URL(fileURLWithPath: reportPath)))
        let owners = try decoder.decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: accountPath)))
        let bundle = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OathApp/Resources/LiFiSwapDefaults.json")
        let assets = try decoder.decode(Assets.self, from: Data(contentsOf: bundle))
        let service = OathLiFiCatalog(session: URLSession(configuration: .ephemeral), origin: origin,
                                      evm: [1329: .sei, 5031: .somnia, 16661: .zerog, 42220: .celo, 56: .bnb],
                                      canonical: { address, _ in address })
        let networks = try await service.networks()
        func asset(_ id: UInt64, _ address: String) throws -> OathSwapAsset {
            guard let network = networks.first(where: { $0.id == id }),
                  let token = ([network.nativeToken] + (assets.tokens[String(id)] ?? [])).first(where: {
                      network.addressKey($0.address) == network.addressKey(address)
                  }) else { throw OathSwapFailure.changed }
            return .init(network: network, token: token, walletReference: network.isNative(address) ? "native" : address)
        }
        for item in report.observations {
            let source = try asset(item.chain, item.fromToken), destination = try asset(item.toChain, item.toToken)
            guard let sender = owners[String(item.chain)], let other = owners[String(item.toChain)] else { throw OathSwapFailure.changed }
            let recipient = source.network.family == "EVM" && destination.network.family == "EVM" ? sender : other
            let intent = OathLiFiIntent(source: source, destination: destination, sender: sender, recipient: recipient, amount: item.inputAtomic, minimum: "1")
            let review = OathSwapReview(source: source, destination: destination, atomic: item.inputAtomic, accounts: .init(sender: sender, recipient: recipient))
            var estimate = "none"
            do { if let route = try await service.route(for: review, networks: networks) { estimate = route.steps.count == 1 ? "single" : "multipleSteps" } }
            catch let issue as OathSwapRouteIssue { estimate = String(describing: issue) }
            catch { estimate = "providerError" }
            let availability: String
            do {
                let quote = try await service.quoteForPreparation(intent)
                if quote.transactionRequest == nil {
                    try quote.validateCeloApproval(intent)
                    let calls = try OathLiFiEVMTransaction.approvals(quote: quote, intent: intent)
                    let chain = try EVMSendClient(network: .celo, endpoints: [URL(string: "https://forno.celo.org")!])
                    guard let token = try await chain.walletConnectApprovalToken(calls.approve),
                          token.contract.lowercased() == source.token.address.lowercased(), token.decimals == source.token.decimals,
                          EVMSendAmount.less(token.allowance, intent.amount), !EVMSendAmount.less(token.balance, intent.amount)
                    else { throw OathSwapFailure.changed }
                    let call = token.allowance == "0" ? calls.approve : calls.reset
                    let approval = try await chain.quote(sender: sender, recipient: call.recipient, reference: "native",
                                                         decimals: 18, amount: call.value, request: call)
                    try await chain.preflight(approval)
                    availability = "approvalOnly"
                } else {
                    try quote.validate(intent)
                    if source.network.family == "EVM" { _ = try OathLiFiEVMTransaction(quote: quote, intent: intent) }
                    if source.network.family == "STL", let data = quote.transactionRequest?.data {
                        _ = try WalletConnectStellarRequest(method: "stellar_signAndSubmitXDR", chain: StellarSendNetwork.mainnet.walletConnectChain,
                                                           account: sender, params: JSONEncoder().encode(["xdr": data]))
                    }
                    if source.network.family == "MVM", let data = quote.transactionRequest?.data, !data.hasPrefix("{") {
                        let request = try WalletConnectSuiRequest(method: "sui_signAndExecuteTransaction", chain: SuiSendNetwork.mainnet.walletConnectChain,
                                                                  account: sender, params: JSONEncoder().encode(["address": sender, "transaction": data]))
                        guard let bytes = request.transaction else { throw OathSwapFailure.changed }
                        _ = try WalletConnectSuiTransaction(bytes, network: request.network, account: sender, executing: true)
                    }
                    if source.network.family == "TVM", let data = quote.transactionRequest?.data, let router = source.network.diamondAddress {
                        let request = try WalletConnectTronRequest.swap(rawHex: data, owner: sender, router: router)
                        guard request.reference == router else { throw OathSwapFailure.changed }
                    }
                    availability = "unsignedQuote"
                }
            } catch let issue as OathSwapRouteIssue { availability = String(describing: issue) }
            catch let failure as OathSwapFailure { availability = String(describing: failure) }
            catch { availability = "unavailable_" + String(describing: type(of: error)) }
            print("availability", item.chain, item.kind, estimate, availability)
            try await Task.sleep(for: .seconds(3))
        }
    }

    static func checkOpeningCatalog(session: URLSession) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "swap-catalog-check." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suite)
            ProviderFixture.state.mode("normal")
        }
        let starter = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OathApp/Resources/LiFiSwapDefaults.json")
        let epoch = Date()
        func instance(_ seconds: TimeInterval) -> OathLiFiCatalog {
            makeCatalog(session: session, evm: [1: .ethereum, 56: .bnb], directory: directory,
                        starter: starter, now: { epoch.addingTimeInterval(seconds) })
        }
        let first = instance(0), initialCount = ProviderFixture.state.count("chains")
        let bundled = await first.options(for: first.cachedNetworks())
        var draft = OathSwapDraft()
        bundled.apply(to: &draft, saved: nil, walletNetworks: ["ethereum"])
        precondition(draft.source?.symbol == "ETH" && draft.destination?.walletReference == usdt && draft.destination?.network.id == 1)
        var awaitingToken = OathSwapDraft()
        awaitingToken.source = draft.source
        awaitingToken.input = "0.10"
        bundled.apply(to: &awaitingToken, saved: nil, walletNetworks: ["ethereum"])
        precondition(awaitingToken.input == "0.10" && awaitingToken.destination?.id == draft.destination?.id)
        precondition(ProviderFixture.state.count("chains") == initialCount)
        var restricted = OathSwapDraft()
        bundled.apply(to: &restricted, saved: nil, walletNetworks: ["solana"])
        precondition(restricted.source?.network.id == sol && restricted.destination?.network.id == sol && restricted.destination?.symbol == "USDT")
        var bitcoin = OathSwapDraft()
        bundled.apply(to: &bitcoin, saved: nil, walletNetworks: ["bitcoin"])
        precondition(bitcoin.source?.network.id == btc && bitcoin.destination != nil && bitcoin.destination?.network.id != btc)

        ProviderFixture.state.mode("cachePair")
        async let chainA = first.networks()
        async let chainB = first.networks()
        let (networks, duplicate) = try await (chainA, chainB)
        precondition(networks == duplicate && ProviderFixture.state.count("chains") == initialCount + 1)
        let eth = networks.first { $0.id == 1 }!, bsc = networks.first { $0.id == 56 }!
        let tokenCount = ProviderFixture.state.count("tokens-1")
        async let tokenA = first.tokens(on: eth)
        async let tokenB = first.tokens(on: eth)
        let (ethRows, twinRows) = try await (tokenA, tokenB)
        precondition(ethRows.count == twinRows.count && ProviderFixture.state.count("tokens-1") == tokenCount + 1)
        let beta = try await first.tokens(on: bsc)
        let sameTicker = beta.first { $0.walletReference == "0x" + String(repeating: "1", count: 40) }!
        let choices = await first.options(for: networks)
        choices.apply(to: &draft, saved: nil, walletNetworks: ["ethereum", "bnb"])
        precondition(draft.destination?.walletReference == usdt && draft.destination?.token.priceUSD?.value == 1)
        draft.select(sameTicker, for: .receive)
        draft.input = "7"
        OathSwapPair(draft)!.save(for: "first", defaults: preferences)
        precondition(OathSwapPair.saved(for: "other", defaults: preferences) == nil)
        let saved = OathSwapPair.saved(for: "first", defaults: preferences)!
        // A new client and fresh defaults object model a full relaunch. All reads must succeed offline.
        ProviderFixture.state.mode("catalogOutage")
        let warm = instance(60), beforeWarmChains = ProviderFixture.state.count("chains"), beforeWarmTokens = ProviderFixture.state.count("tokens-1")
        let warmNetworks = try await warm.networks()
        let diskTokens = try await warm.tokens(on: eth)
        precondition(diskTokens.contains { $0.walletReference == usdt && $0.token.priceUSD?.value == 1 })
        let reopening = await warm.options(for: warmNetworks)
        var restored = OathSwapDraft()
        reopening.apply(to: &restored, saved: saved, walletNetworks: ["ethereum", "bnb"])
        precondition(restored.destination?.id == sameTicker.id && restored.source?.network.id == 1 && restored.input.isEmpty && !restored.automaticReceive)
        precondition(ProviderFixture.state.count("chains") == beforeWarmChains && ProviderFixture.state.count("tokens-1") == beforeWarmTokens)
        restored.reverse()
        OathSwapPair(restored)!.save(for: "first", defaults: preferences)
        let reversed = OathSwapPair.saved(for: "first", defaults: preferences)!
        precondition(reversed.pay.address == sameTicker.token.address && reversed.pay.chainId == 56 && reversed.receive.chainId == 1)
        let stale = instance(7200)
        let old = await stale.cachedNetworks()
        let snapshot = await stale.tokenSnapshot(on: eth)
        precondition(!old.isEmpty && !snapshot.fresh && snapshot.assets.contains { $0.walletReference == usdt })
        do { _ = try await stale.tokens(on: eth); fatalError("Expected offline refresh failure") } catch is URLError {}
        let offline = await stale.cachedTokens(on: eth)
        precondition(offline.map(\.id) == snapshot.assets.map(\.id))
        ProviderFixture.state.mode("malformedCatalog")
        do { _ = try await stale.networks(); fatalError("Accepted unreadable chain list") } catch {}
        do { _ = try await stale.tokens(on: eth); fatalError("Accepted unreadable token list") } catch {}
        let afterMalformed = instance(7201)
        let remainingChains = await afterMalformed.cachedNetworks()
        let remainingTokens = await afterMalformed.cachedTokens(on: eth)
        precondition(remainingChains.map(\.id) == old.map(\.id) && remainingTokens.map(\.id) == snapshot.assets.map(\.id))
        ProviderFixture.state.mode("delisted")
        _ = try await stale.tokens(on: bsc)
        let updated = await stale.options(for: old)
        updated.apply(to: &restored, saved: nil, walletNetworks: ["ethereum", "bnb"])
        precondition(restored.source?.id != sameTicker.id && restored.source?.id != restored.destination?.id)
        print("Passed offline first-use pairs, exact per-wallet selections and reversal, cold and warm catalog reads, shared requests, expiry, refresh failure and delisting.")
    }

    static func live(evm: [UInt64: OathImportChain]) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = makeCatalog(session: URLSession(configuration: .ephemeral), evm: evm, directory: directory)
        let networks = try await provider.networks()
        let eth = try await provider.tokens(on: networks.first { $0.id == 1 }!)
        let bnb = try await provider.tokens(on: networks.first { $0.id == 56 }!)
        let offline = URLSessionConfiguration.ephemeral
        offline.protocolClasses = [ProviderFixture.self]
        ProviderFixture.state.mode("catalogOutage")
        defer { ProviderFixture.state.mode("normal") }
        let reopened = makeCatalog(session: URLSession(configuration: offline), evm: evm, directory: directory)
        let restoredChains = try await reopened.networks()
        let restoredETH = try await reopened.tokens(on: restoredChains.first { $0.id == 1 }!)
        let restoredBNB = try await reopened.tokens(on: restoredChains.first { $0.id == 56 }!)
        precondition(restoredChains.map(\.id) == networks.map(\.id) && restoredETH.map(\.id) == eth.map(\.id) &&
                     restoredBNB.map(\.id) == bnb.map(\.id))
        print("Reopened the live chain, Ethereum and BNB catalogs from disk with the provider offline.")
        var draft = OathSwapDraft()
        draft.select(eth[0], for: .pay)
        draft.input = "0.01"
        for asset in [eth.first { $0.token.address.lowercased() == usdc }!, bnb[0]] {
            draft.select(asset, for: .receive)
            let review = draft.review(locale: posix)!
            let quote = try await provider.route(for: review, networks: networks)
            precondition(quote?.matches(review) == true)
            print("Live read-only route: ETH on Ethereum → \(asset.symbol) on \(asset.network.chain.name), \(review.isBridge ? "bridge" : "swap").")
        }
        for id in [sol, btc, sui, stellar, tron] {
            guard let network = networks.first(where: { $0.id == id }) else { continue }
            let rows = try await provider.tokens(on: network)
            precondition(rows.first?.isNative == true && rows.allSatisfy { $0.token.chainId == id })
            if !network.chain.supportsTokens { precondition(rows.count == 1) }
            print("Live catalog: \(network.chain.name) (\(network.family)), native \(rows[0].symbol).")
        }
        print("Live mainnet intersection: \(networks.count). Ethereum catalog: \(eth.count). BNB Smart Chain catalog: \(bnb.count).")
    }
}

final class ProviderFixture: URLProtocol {
    typealias Suite = CheckSwapPreview
    static let baseAUSD = "0x00000000efe302beaa2b3e6e1b18d08d69a9012a"
    static let baseUSDC = "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913"
    static let owner = "0x" + String(repeating: "1", count: 40)
    static var impactReasons: [String: Any] {
        ["filteredOut": [["reason": "Price impact of 61.12558% (in 12.2443 USD, out 4.7599 USD) is higher than the max allowed 10%"]],
         "failed": [["subpaths": ["hop": [["code": "NO_POSSIBLE_ROUTE"], ["code": "TOOL_SPECIFIC_ERROR"],
                                           ["code": "INSUFFICIENT_LIQUIDITY"], ["code": "TOOL_NOT_ALLOWED"]]]]]]
    }
    static func baseStep(built: Bool) -> [String: Any] {
        let action: [String: Any] = ["fromChainId": 8453, "toChainId": 8453, "fromAmount": "12281529",
            "fromAddress": owner, "toAddress": owner, "fromToken": Suite.token(8453, baseAUSD, "AUSD", 6),
            "toToken": Suite.token(8453, baseUSDC, "USDC", 6)]
        var step: [String: Any] = ["tool": "alternate", "action": action,
            "estimate": ["fromAmount": "12281529", "toAmount": "12200000", "toAmountMin": "12139000"]]
        if built { step["transactionRequest"] = ["chainId": 8453, "from": owner, "to": Suite.router, "data": "0x12345678", "value": "0x0"] }
        return step
    }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        private var scenario = "normal"
        func count(_ key: String) -> Int { lock.withLock { counts[key, default: 0] } }
        func mode(_ value: String) { lock.withLock { scenario = value } }
        func record(_ key: String) -> String { lock.withLock { counts[key, default: 0] += 1; return scenario } }
    }
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(url.scheme == "https" && url.host == OathSwapService.api.host)
        precondition(request.value(forHTTPHeaderField: "x-oath-signature") != nil)
        precondition(request.value(forHTTPHeaderField: "x-lifi-api-key") == nil)
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value!) })
        var status = 200
        let response: [String: Any]
        switch url.path {
        case "/v1/chains":
            precondition(request.httpMethod == "GET" && query == ["chainTypes":"EVM,SVM,UTXO,MVM,TVM,STL"])
            let scenario = Self.state.record("chains")
            var chains = [Suite.chain(1), Suite.chain(56), Suite.chain(25), Suite.chain(1), Suite.chain(333),
                                   Suite.chain(1, "SVM"), Suite.chain(1, mainnet: false), Suite.chain(Suite.sol, "SVM"),
                                   Suite.chain(Suite.sui, "MVM"), Suite.chain(Suite.btc, "UTXO"),
                                   Suite.chain(Suite.tron, "TVM"), Suite.chain(Suite.stellar, "STL"),
                                   ["id": "future"]]
            if scenario == "emptyChains" { chains = [] }
            if scenario.hasPrefix("baseImpact") { chains = [Suite.chain(8453)] }
            if scenario == "supportOnlyBnb" { chains = [Suite.chain(56)] }
            if scenario == "supportPartial" { chains = [Suite.chain(56), ["id": "future"]] }
            if scenario == "malformedCatalog" { chains = [["id": "future"]] }
            response = ["chains": chains]
            if scenario == "catalogOutage" { status = 503 }
        case "/v1/tokens":
            let chain = UInt64(query["chains"]!)!
            precondition(request.httpMethod == "GET" && query.count == 3 && query["minPriceUSD"] == "0" && query["chainTypes"] != nil)
            let scenario = Self.state.record("tokens-" + String(chain))
            var tokens = [Suite.token(chain, Suite.usdc, "USDC", 6), Suite.token(chain, Suite.usdc.uppercased(), "USDC", 6),
                          Suite.token(chain, "0x" + String(repeating: "1", count: 40), "USDC", 6), Suite.token(333, Suite.zero, "Wrong"),
                          Suite.token(chain, "invalid", "Ignore"), Suite.token(chain, "x", "", -1), ["decimals": 17]]
            if chain == Suite.sol { tokens = [Suite.token(chain, "MintCase", "AAA"), Suite.token(chain, "mintCase", "AAA")] }
            if scenario == "cachePair" && chain == 1 {
                var tether = Suite.token(chain, Suite.usdt, "USDT", 6)
                tether["verificationStatus"] = "verified"
                tether["priceUSD"] = "1.00"
                tokens.append(tether)
            }
            if scenario == "delisted" { tokens = [Suite.token(chain, Suite.usdc, "USDC", 6)] }
            if scenario == "malformedCatalog" { tokens = [["decimals": 17]] }
            if scenario == "catalogOutage" { status = 503 }
            response = ["tokens": [String(chain): tokens]]
        case "/v1/quote":
            precondition(Self.state.record("quote").hasPrefix("baseImpact"))
            precondition(query["fromChain"] == "8453" && query["toChain"] == "8453")
            precondition(query["fromToken"] == Self.baseAUSD && query["toToken"] == Self.baseUSDC)
            precondition(query["fromAmount"] == "12281529" && query["slippage"] == "0.005" && query["maxPriceImpact"] == nil)
            status = 404
            response = ["code": 1002, "message": "No available quotes", "errors": Self.impactReasons]
        case "/v1/advanced/stepTransaction":
            precondition(Self.state.record("step") == "baseImpactAlternate")
            response = Self.baseStep(built: true)
        case "/v1/advanced/routes":
            precondition(request.httpMethod == "POST" && query.isEmpty)
            var body = request.httpBody
            if body == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                body = try! Data(reading: stream)
            }
            let fields = try! JSONSerialization.jsonObject(with: body!) as! [String: Any]
            var keys: Set<String> = ["fromChainId","toChainId","fromTokenAddress","toTokenAddress","fromAmount","options"]
            if fields["fromAddress"] != nil { keys.formUnion(["fromAddress", "toAddress"]) }
            precondition(Set(fields.keys) == keys)
            let options = fields["options"] as? [String: Any]
            let secondSignature = options?["allowSwitchChain"] as? Bool == true
            precondition(options?["integrator"] as? String == "oath" && options?["gasless"] as? Bool == false)
            let mode = Self.state.record("routes")
            if mode.hasPrefix("baseImpact") {
                precondition(fields["fromAmount"] as? String == "12281529" && options?["maxPriceImpact"] == nil)
                precondition(fields["fromTokenAddress"] as? String == Self.baseAUSD && fields["toTokenAddress"] as? String == Self.baseUSDC)
                let routes = mode == "baseImpactAlternate" ? [["steps": [Self.baseStep(built: false)]]] : []
                response = ["routes": routes, "unavailableRoutes": Self.impactReasons]
                break
            }
            if mode == "suiNoRoute" {
                precondition((fields["fromChainId"] as? NSNumber)?.uint64Value == Suite.sui && fields["fromAmount"] as? String == "5000000000")
            } else {
                precondition(fields["fromTokenAddress"] as? String == Suite.zero && fields["fromAmount"] as? String == "10000000000000000")
            }
            let to = (fields["toChainId"] as! NSNumber).uint64Value
            let address = fields["toTokenAddress"] as! String
            if fields["fromAddress"] != nil {
                precondition(secondSignature == (to != 1))
            } else {
                precondition(!secondSignature || mode.hasPrefix("filteredSignature"))
            }
            var route = Suite.route(to, address: address, decimals: to == 1 ? 6 : 18)
            route["fromAddress"] = fields["fromAddress"]
            route["toAddress"] = fields["toAddress"]
            switch mode {
            case "wrongRecipient": route["toAddress"] = Suite.router
            case "wrongToken": route["toToken"] = Suite.token(to, Suite.usdc, "BNB", 18)
            case "wrongDecimals": route["toToken"] = Suite.token(to, address, "BNB", 6)
            case "wrongAmount": route["fromAmount"] = "999"
            case "wrongNetwork": route["toChainId"] = 1
            case "wrongMinimum": route["toAmountMin"] = "2000000"
            case "outside", "twoSignatures", "filteredSignature", "filteredSignature404":
                let tool = ["name": "tool"]
                let middle: UInt64 = mode == "outside" ? 333 : to
                route["steps"] = [["toolDetails": tool, "action": ["fromChainId": 1, "toChainId": middle], "estimate": [:]],
                                  ["toolDetails": tool, "action": ["fromChainId": middle, "toChainId": to], "estimate": [:]]]
            default: break
            }
            if mode.hasPrefix("filteredSignature"), !secondSignature {
                var reasons: [String: Any] = ["filteredOut": [["reason": "Bridge sample requires a signature on the destination chain"]]]
                if mode == "filteredSignatureChanged" {
                    reasons["failed"] = [["subpaths": ["hop": [["code": "AMOUNT_TOO_LOW"]]]]]
                }
                if mode == "filteredSignature404" {
                    status = 404
                    response = ["code": 1002, "message": "No available quotes", "errors": reasons]
                } else {
                    response = ["routes": [], "unavailableRoutes": reasons]
                }
            } else if mode == "filteredSignatureChanged" {
                response = ["routes": [], "unavailableRoutes": ["failed": [["subpaths": ["hop": [["code": "TOOL_TIMEOUT"]]]]]]]
            } else if mode == "payoutOrdering" {
                precondition(options?["order"] as? String == "CHEAPEST")
                var better = route, invalid = route
                better["toAmount"] = "9999999999999999999999999999999999"
                invalid["toAmount"] = "10000000000000000000000000000000000"
                invalid["steps"] = []
                response = ["routes": [route, invalid, better]]
            } else if mode.hasPrefix("success:") || mode.hasPrefix("rejection:") {
                let code = String(mode.split(separator: ":")[1])
                let reason: [String: String]
                switch code {
                case "slippageMismatch":
                    reason = ["code": "TOOL_SPECIFIC_ERROR", "message": "Tool (openocean) slippage (0.01) does not match expected slippage 0.005 (+100%)."]
                case "providerMinimum":
                    reason = ["code": "TOOL_SPECIFIC_ERROR", "message": "Temporary swap limits: minimum swap amount is $100"]
                default: reason = ["code": code, "message": "opaque provider detail"]
                }
                let reasons = ["failed": [["subpaths": ["hop": [reason]]]]]
                if mode.hasPrefix("rejection:") {
                    status = 404; response = ["code": 1002, "errors": reasons]
                } else { response = ["routes": [], "unavailableRoutes": reasons] }
            } else if mode == "suiNoRoute" {
                response = ["routes": [], "unavailableRoutes": [
                    "filteredOut": [["reason": "Implicit source swaps are currently not supported for non-EVM chains"]],
                    "failed": [["subpaths": ["hop": [["code": "NO_POSSIBLE_ROUTE", "message": "route not found"]]]]]
                ]]
            } else if mode.hasPrefix("auth") {
                status = mode == "auth401" ? 401 : 403
                response = ["code": 1010, "message": "LI.FI authentication failed"]
            } else if mode == "noQuote" { status = 404; response = ["code": 1002, "message": "No route"] }
            else if mode == "outage" { status = 503; response = ["code": 1006, "message": "Unavailable"] }
            else { response = ["routes": mode == "empty" ? [] : [route]] }
        default: fatalError("Unexpected endpoint")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: response))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private extension Data {
    init(reading stream: InputStream) throws {
        self.init()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return }
            guard count > 0 else { throw stream.streamError ?? URLError(.cannotDecodeContentData) }
            append(contentsOf: buffer.prefix(count))
        }
    }
}

private final class CeloApprovalFixture: URLProtocol {
    typealias Suite = CheckSwapPreview
    static let state = ProviderFixture.State()
    static let owner = "0x" + String(repeating: "3", count: 40)
    static let token = "0x471ece3750da237f93b8e339c536989b8978a438"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let native = Suite.token(42220, Self.token, "CELO")
        let result: [String: Any]
        var status = 200
        func terms(_ mode: String) -> [String: Any] {
            let action: [String: Any] = ["fromChainId": 42220, "toChainId": 56, "fromToken": native, "toToken": Suite.token(56, Suite.usdt, "USDT"),
                                         "fromAmount": mode == "wrongAmount" ? "999" : "1000", "fromAddress": mode == "wrongOwner" ? Suite.router : Self.owner, "toAddress": Self.owner]
            let estimate: [String: Any] = ["fromAmount": "1000", "toAmount": "500", "toAmountMin": "480",
                                           "approvalAddress": mode == "wrongSpender" ? Self.owner : Suite.router,
                                           "gasCosts": [["type": "SEND", "amount": "20000000", "limit": "613000", "token": native]]]
            return ["tool": "provider", "action": action, "estimate": estimate, "id": "opaque-step"]
        }
        switch url.path {
        case "/v1/chains":
            var celo = Suite.chain(42220)
            celo["nativeToken"] = native
            result = ["chains": [celo, Suite.chain(56)]]
        case "/v1/quote":
            let mode = Self.state.record("quote")
            status = 422
            let generic = mode == "underlyingAllowance" || mode.hasPrefix("step")
            result = ["code": 1001, "message": generic ? "None of the available routes could successfully generate a tx" :
                        mode == "unrelatedSimulation" ? "Other simulation failure" : "Step simulation failed: TransferFromFailed()"]
        case "/v1/advanced/routes":
            let mode = Self.state.record("steps")
            var body = request.httpBody
            if body == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                body = try! Data(reading: stream)
            }
            let fields = try! JSONSerialization.jsonObject(with: body!) as! [String: Any]
            precondition(fields["fromAddress"] as? String == Self.owner && fields["toAddress"] as? String == Self.owner)
            let step = terms(mode)
            result = ["routes": [["steps": mode == "extraStep" ? [step, step] : [step]]]]
        case "/v1/advanced/stepTransaction":
            let mode = Self.state.record("build")
            if mode == "stepSlippage" {
                status = 409; result = ["message": "Slippage too large"]
            } else if mode == "underlyingAllowance" {
                status = 422; result = ["code": 1004, "message": "Step simulation failed: TransferFromFailed()"]
            } else {
                var step = terms(mode == "stepWrongOwner" ? "wrongOwner" : mode)
                if mode == "stepLowerMinimum", var estimate = step["estimate"] as? [String: Any] {
                    estimate["toAmountMin"] = "470"; step["estimate"] = estimate
                }
                step["transactionRequest"] = ["from": Self.owner, "to": Suite.router, "chainId": 42220, "value": "0x0", "data": "0x12345678"]
                result = step
            }
        default: fatalError("Unexpected approval request")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: result))
        client?.urlProtocolDidFinishLoading(self)
    }
}
