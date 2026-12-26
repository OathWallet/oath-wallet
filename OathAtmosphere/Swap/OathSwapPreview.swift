import Foundation
import OathAnkr

enum OathSwapService {
    // The provider credential stays on the gateway. Never fall back to keyless LI.FI.
    static let api = LiFiGateway.origin
    static let integrator = LiFiGateway.integrator
    static var localBackend: URL? {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["OATH_SWAP_LOOPBACK_ORIGIN"],
           let parts = URLComponents(string: raw), ["https", "http"].contains(parts.scheme),
           ["localhost", "127.0.0.1"].contains(parts.host), parts.user == nil, parts.password == nil,
           ["", "/"].contains(parts.path), parts.query == nil, parts.fragment == nil, let url = parts.url { return url }
        #endif
        return nil
    }
}

/// LI.FI chain IDs are integers. In particular, Sui's ID exceeds the safe integer range of Double.
struct OathSwapNetwork: Identifiable, Hashable, Codable, Sendable {
    let id: UInt64
    let chain: OathImportChain
    let family: String
    let nativeToken: OathLiFiToken

    var diamondAddress: String? = nil

    func addressKey(_ address: String) -> String {
        if chain.isEVM { return address.lowercased() }
        // Base58 TRON addresses are already case-sensitive canonical strings.
        // Only hex aliases need conversion here. Identity comparison is not an
        // address-validation boundary; catalog/signing codecs still validate it.
        if chain == .tron, !address.hasPrefix("T") { return (try? TronIdentity.address(address)) ?? address }
        return address
    }
    func isNative(_ address: String) -> Bool { addressKey(address) == addressKey(nativeToken.address) }
}

struct OathLiFiToken: Codable, Hashable, Sendable {
    let chainId: UInt64
    let address: String
    let symbol: String
    let name: String
    let decimals: Int
    let logoURI: String?
    let verificationStatus: String?
    var priceUSD: Price? = nil
    var coinKey: String? = nil

    var displayLogo: String? {
        guard let logoURI, let url = URL(string: logoURI), url.scheme == "https",
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return logoURI
    }

    /// A missing or malformed display price must leave the token selectable.
    struct Price: Codable, Hashable, Sendable {
        let value: Decimal?

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            var price: Decimal?
            if let text = try? container.decode(String.self), text.utf8.count <= 100 {
                let scanner = Scanner(string: text)
                scanner.locale = Locale(identifier: "en_US_POSIX")
                scanner.charactersToBeSkipped = nil
                if let number = scanner.scanDecimal(), scanner.isAtEnd { price = number }
            } else {
                price = try? container.decode(Decimal.self)
            }
            value = price.flatMap { !$0.isNaN && $0 > 0 ? $0 : nil }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }

    var usable: Bool {
        (0...255).contains(decimals) && Self.usableText(address) && Self.usableText(symbol) && Self.usableText(name)
    }

    static func usableText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 512 &&
            !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) ||
                (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }
    }
}

struct OathSwapAsset: Identifiable, Equatable, Codable, Sendable {
    struct WalletKey: Hashable, Codable, Sendable {
        let networkID: UInt64
        let reference: String
        let decimals: Int
    }
    let network: OathSwapNetwork
    let token: OathLiFiToken
    let walletReference: String
    // Optional so saved routes from earlier versions still decode.
    var walletDiscovered: Bool? = nil

    var id: String { String(network.id) + ":" + network.addressKey(isNative ? token.address : walletReference) }
    var symbol: String { token.symbol }
    var isNative: Bool { network.isNative(token.address) }
    var walletKey: WalletKey { .init(networkID: network.id, reference: network.addressKey(walletReference), decimals: token.decimals) }
    func fromWallet() -> Self {
        var asset = self
        asset.walletDiscovered = true
        return asset
    }
    var shortAddress: String {
        token.address.count > 18 ? String(token.address.prefix(8)) + "…" + String(token.address.suffix(6)) : token.address
    }

    /// A Stellar provider can cap native XLM at the input its route can fund.
    /// Treat the returned amount only as a ceiling for a new exact quote.
    func stellarInputLimit(_ returned: String, requested: String) -> String? {
        guard network.chain == .stellar, isNative, let value = UInt64(returned),
              value > 0, value <= Int64.max, String(value) == returned,
              let request = UInt64(requested), value < request else { return nil }
        return returned
    }

    func matches(query: String) -> Bool {
        query.isEmpty || symbol.localizedCaseInsensitiveContains(query) || token.name.localizedCaseInsensitiveContains(query) ||
            network.addressKey(token.address).contains(network.addressKey(query)) || walletKey.reference.contains(network.addressKey(query))
    }

    /// LI.FI may expand the package address in a Sui coin type. The wallet codec
    /// preserves Move identifiers, base58 case and the chain's native/token distinction.
    func matchesToken(chainID: UInt64, address: String, decimals: Int) -> Bool {
        guard chainID == network.id, decimals == token.decimals else { return false }
        if network.addressKey(address) == network.addressKey(token.address) { return true }
        guard !isNative, !network.isNative(address), walletReference != "native" else { return false }
        guard let actual = try? TokenDiscoveryNetworks.canonical(address, network: network.chain.id),
              actual == walletKey.reference else { return false }
        return (try? TokenDiscoveryNetworks.canonical(token.address, network: network.chain.id)) == actual
    }
}

/// Preserve the other catalog entries if LI.FI adds an unfamiliar or incomplete row.
struct OathLiFiRows<Row: Decodable & Sendable>: Decodable, Sendable {
    let values: [Row]
    let hasMalformedRows: Bool

    init(values: [Row]) {
        self.values = values
        hasMalformedRows = false
    }

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Row] = []
        values.reserveCapacity(min(container.count ?? 0, 16_384))
        var malformed = false
        while !container.isAtEnd {
            let row = try container.superDecoder()
            if let value = try? Row(from: row) { values.append(value) } else { malformed = true }
        }
        self.values = values
        hasMalformedRows = malformed
    }
}

struct OathLiFiChains: Decodable, Sendable {
    struct Chain: Codable, Sendable {
        let id: UInt64
        let diamondAddress: String?
        let chainType: String
        let mainnet: Bool
        let nativeToken: OathLiFiToken
    }
    let chains: OathLiFiRows<Chain>

    func supported(evm: [UInt64: OathImportChain]) -> [OathSwapNetwork] {
        var seen = Set<UInt64>()
        let result: [OathSwapNetwork] = chains.values.compactMap { row in
            let chain: OathImportChain? = switch (row.chainType, row.id) {
            case ("EVM", _): evm[row.id]
            case ("SVM", 1_151_111_081_099_710): .solana
            case ("UTXO", 20_000_000_000_001): .bitcoin
            case ("MVM", 9_270_000_000_000_000): .sui
            case ("STL", 1_201_081_091_099_710): .stellar
            case ("TVM", 728_126_428): .tron
            default: nil
            }
            guard let chain, chain.isEnabled, chain.isEVM == (row.chainType == "EVM"), row.mainnet,
                  row.nativeToken.chainId == row.id, row.nativeToken.usable, seen.insert(row.id).inserted else { return nil }
            return OathSwapNetwork(id: row.id, chain: chain, family: row.chainType, nativeToken: row.nativeToken, diamondAddress: row.diamondAddress)
        }
        return result.sorted { $0.chain.name < $1.chain.name }
    }
}

struct OathLiFiTokens: Decodable, Sendable {
    let tokens: [String: OathLiFiRows<OathLiFiToken>]

    func assets(on network: OathSwapNetwork, canonical: (String, OathImportChain) -> String?) -> [OathSwapAsset]? {
        guard let rows = tokens[String(network.id)]?.values else { return nil }
        let native = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
        var result = [native]
        guard network.chain.supportsTokens else { return result }
        var seen: Set<String> = [native.walletReference]
        for row in rows where row.chainId == network.id && row.usable {
            // A provider may include assets that Oath cannot represent on this network.
            guard !network.isNative(row.address), let reference = canonical(row.address, network.chain),
                  seen.insert(reference).inserted else { continue }
            result.append(OathSwapAsset(network: network, token: row, walletReference: reference))
        }
        return result
    }
}

struct OathSwapDraft {
    enum Side: Hashable { case pay, receive }
    var source: OathSwapAsset?
    var destination: OathSwapAsset?
    var automaticReceive = true
    var input = ""
    private(set) var fiatInput: String?

    mutating func resetAmount() {
        input = ""
        fiatInput = nil
    }

    mutating func useTokenUnits() {
        fiatInput = nil
    }

    /// Switching display units preserves the exact token amount used for the quote, including Max.
    mutating func switchUnits(price: Decimal?, currency: String, locale: Locale) {
        if fiatInput != nil {
            useTokenUnits()
            return
        }
        guard let decimals = source?.token.decimals, OathSendUnitPreference.allowsFiat(price: price, decimals: decimals) else { return }
        switch amount(locale: locale) {
        case nil, .failure(.zero):
            fiatInput = ""
        case .success(let atomic):
            fiatInput = OathSendMaximumAmount(balance: atomic, decimals: decimals)?.input(fiat: true, price: price, currency: currency)
        case .failure:
            break
        }
    }

    mutating func enter(_ key: OathSendKeypadInput.Key, price: Decimal?, locale: Locale) -> Bool {
        guard let decimals = source?.token.decimals else { return false }
        let before = fiatInput ?? input
        let next = OathSendKeypadInput.applying(key, to: before, fiat: fiatInput != nil, decimals: decimals, locale: locale)
        guard next != before else { return false }
        if fiatInput != nil {
            guard let units = OathSendAmount.displayUnits(next, fiat: true, price: price, decimals: decimals, locale: locale) else { return false }
            fiatInput = next
            input = next.isEmpty ? "" : units
        } else {
            input = next
        }
        return true
    }

    mutating func select(_ asset: OathSwapAsset, for side: Side) {
        switch side {
        case .pay:
            if source?.id != asset.id || source?.token.decimals != asset.token.decimals { resetAmount() }
            if destination?.id == asset.id { destination = source?.id == asset.id ? nil : source }
            source = asset
        case .receive:
            guard source?.id != asset.id else { return }
            destination = asset
            automaticReceive = false
        }
    }

    mutating func reverse() {
        guard let source, let destination else { return }
        self.source = destination
        self.destination = source
        automaticReceive = false
        resetAmount()
    }

    var isBridge: Bool {
        guard let source, let destination else { return false }
        return source.network.id != destination.network.id
    }

    var title: OathStringKey { isBridge ? .historyBridge : .historySwap }
    var reviewTitle: OathStringKey { isBridge ? .swapReviewBridge : .wcReviewSwap }

    func amount(locale: Locale) -> Result<String, OathSendAmount.Failure>? {
        guard let source, !input.isEmpty else { return nil }
        // Expected form errors are presented inline as the amount is edited.
        return Result { try OathSendAmount.atomic(input, decimals: source.token.decimals, locale: locale) }
            .mapError { $0 as? OathSendAmount.Failure ?? .invalid }
    }

    func review(locale: Locale, accounts: OathSwapReview.Accounts? = nil) -> OathSwapReview? {
        guard let source, let destination, source.id != destination.id,
              case .success(let amount) = amount(locale: locale) else { return nil }
        return OathSwapReview(source: source, destination: destination, atomic: amount, accounts: accounts)
    }

    func paymentError(available: String?, locale: Locale) -> OathSendAmount.Failure? {
        switch amount(locale: locale) {
        case nil, .failure(.zero): nil
        case .failure(let error): error
        case .success(let atomic): OathSendAmount.validate(atomic, balance: available)
        }
    }
}

struct OathSwapReview: Identifiable, Sendable {
    struct Accounts: Hashable, Sendable {
        let sender, recipient: String
    }
    struct ID: Hashable, Sendable {
        let source, destination, atomic: String
        let sourceDecimals, destinationDecimals: Int
        let accounts: Accounts?
    }
    var id: ID { .init(source: source.id, destination: destination.id, atomic: atomic,
                       sourceDecimals: source.token.decimals, destinationDecimals: destination.token.decimals, accounts: accounts) }
    let source: OathSwapAsset
    let destination: OathSwapAsset
    let atomic: String
    var accounts: Accounts? = nil
    var isBridge: Bool { source.network.id != destination.network.id }
    var title: OathStringKey { isBridge ? .swapReviewBridge : .wcReviewSwap }

    /// Max starts at a provisional ceiling. Only the exact, fully funded amount
    /// on screen may enter authentication, including after a quote refresh.
    func allowsCheckout(usesMaximum: Bool, preparedAmount: String?) -> Bool {
        guard let preparedAmount else { return !usesMaximum }
        return preparedAmount == atomic
    }

    /// A fee adjustment may update the amount on an open Max review for the same accounts and assets.
    func adjustingMaximum(to current: Self?) -> Self {
        guard let current, let accounts, current.accounts == accounts,
              current.source.id == source.id, current.destination.id == destination.id,
              current.source.token.decimals == source.token.decimals,
              current.destination.token.decimals == destination.token.decimals else { return self }
        return current
    }

    static func units(_ atomic: String, asset: OathSwapAsset, locale: Locale) -> String? {
        OathSendAmount.units(atomic, decimals: asset.token.decimals)?
            .replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    static func networkFeeUSD(_ raw: String?, locale: Locale) -> String? {
        guard let raw, raw.utf8.count <= 100 else { return nil }
        let scanner = Scanner(string: raw)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        scanner.charactersToBeSkipped = nil
        guard let fee = scanner.scanDecimal(), scanner.isAtEnd, !fee.isNaN, fee >= 0 else { return nil }
        return formattedFee(fee, currencyCode: "USD", locale: locale)
    }

    static func formattedFee(_ fee: Decimal, currencyCode: String, locale: Locale,
                             rounding: FloatingPointRoundingRule = .toNearestOrEven) -> String {
        let currency = Decimal.FormatStyle.Currency(code: currencyCode, locale: locale).rounded(rule: rounding)
        let microdollar = Decimal(sign: .plus, exponent: -6, significand: 1)
        if fee > 0, fee < microdollar {
            return fee.formatted(currency.precision(.significantDigits(1...2)))
        }
        return fee.formatted(currency.precision(.fractionLength(2...6)))
    }
}

/// Values for one displayed quote. Keep the token amount even when a price or
/// exchange rate is missing, or the units exceed Decimal's display range.
struct OathSwapQuoteValues {
    let receiveUnits: String
    let payFiat, receiveFiat, outputPerInput, fiatPerInput, valueChange: Decimal?

    init?(route: OathLiFiRoutes.Route, receiveAtomic: String?, payPrice: Decimal?, receivePrice: Decimal?,
          currency: String, exchangeRate: Decimal?) {
        guard let payUnits = OathSendAmount.units(route.fromAmount, decimals: route.fromToken.decimals),
              let quotedUnits = OathSendAmount.units(route.toAmount, decimals: route.toToken.decimals),
              let units = OathSendAmount.units(receiveAtomic ?? route.toAmount, decimals: route.toToken.decimals) else { return nil }
        receiveUnits = units
        let posix = Locale(identifier: "en_US_POSIX")
        let pay = Decimal(string: payUnits, locale: posix)
        let receive = Decimal(string: units, locale: posix)
        let fx = currency == "USD" ? 1 : exchangeRate

        func localValue(_ amount: Decimal?, price: Decimal?, token: OathLiFiRoutes.Token,
                        quotedUSD: OathLiFiToken.Price?, quotedUnits: String) -> Decimal? {
            guard let amount, amount > 0 else { return nil }
            if let price, price > 0 { return Self.positive(amount * price) }
            guard let fx, fx > 0 else { return nil }
            if let usd = token.priceUSD?.value { return Self.positive(amount * usd * fx) }
            guard let total = quotedUSD?.value, let quoted = Decimal(string: quotedUnits, locale: posix),
                  quoted > 0 else { return nil }
            // A prepared payout can replace the preview. Scale the quoted
            // valuation to the amount actually displayed.
            let usd = amount == quoted ? total : (amount / quoted) * total
            return Self.positive(usd * fx)
        }

        payFiat = localValue(pay, price: payPrice, token: route.fromToken, quotedUSD: route.fromAmountUSD, quotedUnits: payUnits)
        receiveFiat = localValue(receive, price: receivePrice, token: route.toToken, quotedUSD: route.toAmountUSD, quotedUnits: quotedUnits)
        outputPerInput = Self.ratio(receive, pay)
        fiatPerInput = Self.ratio(receiveFiat, pay)
        valueChange = Self.ratio(receiveFiat, payFiat).map { $0 - 1 }
    }

    private static func positive(_ value: Decimal) -> Decimal? {
        !value.isNaN && value > 0 ? value : nil
    }

    private static func ratio(_ numerator: Decimal?, _ denominator: Decimal?) -> Decimal? {
        guard let numerator, let denominator, denominator > 0, numerator > 0 else { return nil }
        return positive(numerator / denominator)
    }

    func rateText(locale: Locale) -> String? {
        outputPerInput.map {
            $0.formatted(.number.locale(locale).precision(.significantDigits(1...7)).rounded(rule: .towardZero))
        }
    }

    func estimatedFiat(locale: Locale, money: (Decimal) -> String) -> String? {
        guard let receiveFiat else { return nil }
        // The wallet's currency formatter already displays a bound below one cent.
        let estimate = (receiveFiat < 0.01 ? "" : "≈") + money(receiveFiat)
        guard var change = valueChange else { return estimate }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &change, 4, .plain)
        let style = Decimal.FormatStyle.Percent(locale: locale).precision(.fractionLength(2))
        let percent = rounded.formatted(rounded > 0 ? style.sign(strategy: .always()) : style)
        return "\(estimate) (\(percent))"
    }
}

/// Display strings only. Checkout always receives the original atomic quote.
struct OathSwapReviewAmount: Equatable {
    enum Role { case pay, estimatedReceive, minimumPayout }

    let exact: String
    let compact: String
    var isAbbreviated: Bool { compact != exact }

    init?(_ atomic: String, decimals: Int, role: Role) {
        guard let units = OathSendAmount.units(atomic, decimals: decimals) else { return nil }
        exact = units
        let places = role == .estimatedReceive ? 5 : 8
        let parts = units.split(separator: ".")
        guard parts.count == 2, parts[1].count > places else {
            compact = units
            return
        }
        let fraction = parts[1]
        let kept = fraction.prefix(places)
        if parts[0] == "0", kept.allSatisfy({ $0 == "0" }) {
            compact = "< 0." + String(repeating: "0", count: places - 1) + "1"
            return
        }
        // A carry can cross every digit of the integer. The spare leading zero
        // also covers values beyond Decimal's precision without losing digits.
        var digits = Array(("0" + parts[0] + kept).utf8)
        if role != .minimumPayout, fraction[kept.endIndex] >= "5" {
            for index in digits.indices.reversed() {
                if digits[index] < UInt8(ascii: "9") {
                    digits[index] += 1
                    break
                }
                digits[index] = UInt8(ascii: "0")
            }
        }
        let start = digits[0] == UInt8(ascii: "0") ? 1 : 0
        let point = digits.count - places
        compact = "≈" + String(decoding: digits[start..<point], as: UTF8.self) + "." +
            String(decoding: digits[point...], as: UTF8.self)
    }
}

/// Only documented reason codes leave the transport boundary. Tool messages can contain
/// wallet addresses, amounts or arbitrary third-party text.
enum OathSwapRouteIssue: Error, Hashable {
    case noRoute, unsupportedNetwork, multipleSteps, seiAccountUnlinked, stellarSenderUnfunded, liquidity, tooLow, tooHigh, unsupportedRecipient, priceChanged, simulationFailed, timedOut, rateLimited, offline, unavailable
    case priceImpactTooHigh
    case minimumAmountUSD(String)
    case unsupportedProviderNetwork(network: String, provider: String)
    case unsupportedBridge(provider: String)

    var retriesAutomatically: Bool {
        switch self {
        case .unavailable, .offline, .timedOut, .rateLimited, .priceChanged: true
        default: false
        }
    }

    var isUnsupportedProvider: Bool {
        switch self {
        case .unsupportedProviderNetwork, .unsupportedBridge: true
        default: false
        }
    }

    static func transport(_ error: any Error) -> Self {
        if let issue = error as? Self { return issue }
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost: return .offline
        case .timedOut: return .timedOut
        default: return error as? OathSwapFailure == .noRoute ? .noRoute : .unavailable
        }
    }

    struct Reasons: Decodable, Sendable {
        struct Tool: Decodable { let code: String?; let message: String? }
        struct Path: Decodable { let subpaths: [String: [Tool]]? }
        struct Filter: Decodable {
            let reason: String?

            // LI.FI also reports this filter as prose without a tool error code.
            // Match only the rejection category. No amounts or text from a
            // discarded route can become quote terms or user-facing copy.
            var exceedsPriceImpactLimit: Bool {
                guard let reason, reason.utf8.count <= 256 else { return false }
                return reason.hasPrefix("Price impact of ") && reason.contains("% (in ") &&
                    reason.contains(") is higher than the max allowed ") && reason.hasSuffix("%")
            }
        }
        let failed: [Path]?
        let filteredOut: [Filter]?

        var filteredDestinationSignature: Bool {
            (filteredOut ?? []).prefix(32).contains {
                $0.reason?.prefix(200).contains("requires a signature on the destination chain") == true ||
                $0.reason?.prefix(200).contains("required a signature on the destination chain") == true
            }
        }

        var issue: OathSwapRouteIssue? {
            var reasons = Set<OathSwapRouteIssue>()
            var minimums = Set<String>()
            var hasUnspecifiedMinimum = false
            var hasUnknownFailure = (failed?.count ?? 0) > 32
            for path in (failed ?? []).prefix(32) {
                if (path.subpaths?.count ?? 0) > 32 { hasUnknownFailure = true }
                for tools in (path.subpaths ?? [:]).values.prefix(32) {
                    if tools.count > 32 { hasUnknownFailure = true }
                    for tool in tools.prefix(32) {
                        switch tool.code {
                        case "INSUFFICIENT_LIQUIDITY": reasons.insert(.liquidity)
                        case "AMOUNT_TOO_LOW", "FEES_HIGHER_THAN_AMOUNT":
                            reasons.insert(.tooLow)
                            hasUnspecifiedMinimum = true
                        case "AMOUNT_TOO_HIGH": reasons.insert(.tooHigh)
                        case "DIFFERENT_RECIPIENT_NOT_SUPPORTED": reasons.insert(.unsupportedRecipient)
                        case "TOOL_TIMEOUT": reasons.insert(.timedOut)
                        case "RATE_LIMIT_EXCEEDED": reasons.insert(.rateLimited)
                        case "PRICE_IMPACT_TOO_HIGH": reasons.insert(.priceImpactTooHigh)
                        case "CANNOT_GUARANTEE_MIN_AMOUNT": reasons.insert(.priceChanged)
                        case "RPC_ERROR": reasons.insert(.unavailable)
                        case "TOOL_SPECIFIC_ERROR" where tool.message?.hasPrefix("Temporary swap limits: minimum swap amount is") == true:
                            reasons.insert(.tooLow)
                            if let minimum = Self.minimumUSD(tool.message) { minimums.insert(minimum) }
                            else { hasUnspecifiedMinimum = true }
                        case "TOOL_SPECIFIC_ERROR" where tool.message == "Couldn't resolve RPC provider":
                            reasons.insert(.unavailable)
                        case "TOOL_SPECIFIC_ERROR" where tool.message?.hasPrefix("Tool (") == true &&
                            tool.message?.prefix(256).contains(") does not match expected slippage ") == true:
                            reasons.insert(.priceChanged)
                        // Unsupported paths are not competing executable quotes. An
                        // unknown failure, however, cannot establish an amount limit.
                        case "NO_POSSIBLE_ROUTE", "UNSUPPORTED_LIQUIDITY_SOURCE": continue
                        default: hasUnknownFailure = true
                        }
                    }
                }
            }
            for item in (filteredOut ?? []).prefix(32) {
                if item.exceedsPriceImpactLimit { reasons.insert(.priceImpactTooHigh) }
                if item.reason?.hasPrefix("The source or destination wallet is not linked to the original SEI address") == true {
                    reasons.insert(.seiAccountUnlinked)
                }
                let code = item.reason?.prefix(64).split(separator: ":", maxSplits: 1).first
                if code == "ROUTE_SLIPPAGE_FLOOR_UNREACHABLE" { reasons.insert(.priceChanged) }
            }
            // An actual route rejected for price impact explains the missing
            // payout even when unrelated exchanges also failed or were disabled.
            if reasons.contains(.priceImpactTooHigh) { return .priceImpactTooHigh }
            // Provider failures are not evidence that a supported pair has no route.
            if hasUnknownFailure { return .unavailable }
            if reasons.count > 1 {
                return [.rateLimited, .timedOut, .unavailable].first(where: reasons.contains) ?? .unavailable
            }
            guard reasons.count == 1 else { return nil }
            if reasons.first == .tooLow, !hasUnspecifiedMinimum, minimums.count == 1, let minimum = minimums.first {
                return .minimumAmountUSD(minimum)
            }
            return reasons.first
        }

        var diagnosticCodes: [String] {
            let codes = (failed ?? []).prefix(32).flatMap { ($0.subpaths ?? [:]).values.prefix(32).flatMap { $0.prefix(32) } }
                .compactMap(\.code).filter { code in
                    !code.isEmpty && code.utf8.count <= 64 && code.utf8.allSatisfy { (65...90).contains($0) || $0 == 95 }
                }
            return Array(Set(codes).sorted().prefix(3))
        }

        /// The provider's prose is untrusted. Extract only a bounded positive USD
        /// decimal from this observed envelope; never display the raw message.
        private static func minimumUSD(_ message: String?) -> String? {
            let prefix = "Temporary swap limits: minimum swap amount is $"
            guard let message, message.hasPrefix(prefix) else { return nil }
            let amount = String(message.dropFirst(prefix.count))
            let parts = amount.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...24).contains(amount.utf8.count), (1...2).contains(parts.count),
                  parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let value = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")),
                  !value.isNaN, value > 0 else { return nil }
            return NSDecimalNumber(decimal: value).stringValue
        }
    }
}

/// Decode the quote amounts and the steps needed to verify the route's chain sequence.
struct OathLiFiRoutes: Decodable, Sendable {
    struct Step: Decodable, Sendable {
        struct Tool: Decodable, Sendable { let name: String }
        struct Action: Decodable, Sendable { let fromChainId: UInt64; let toChainId: UInt64 }
        let toolDetails: Tool
        let action: Action
        var providerStep: Data?
        var quotedTerms: OathLiFiQuote?
        private enum CodingKeys: String, CodingKey { case toolDetails, action, tool }
        init(toolDetails: Tool, action: Action, quotedTerms: OathLiFiQuote? = nil) {
            self.quotedTerms = quotedTerms
            self.toolDetails = toolDetails
            self.action = action
        }
        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: CodingKeys.self)
            toolDetails = try keys.decode(Tool.self, forKey: .toolDetails)
            action = try keys.decode(Action.self, forKey: .action)
            if keys.contains(.tool) {
                // Discovery can omit the executable and even parts of the estimate.
                quotedTerms = try? OathLiFiQuote(from: decoder)
                let payload = try SolanaJSON(from: decoder)
                providerStep = try JSONEncoder().encode(payload)
            }
        }
    }
    struct Token: Decodable, Sendable {
        let chainId: UInt64
        let address: String
        let decimals: Int
        var priceUSD: OathLiFiToken.Price? = nil
    }
    struct Route: Decodable, Sendable {
        let fromChainId, toChainId: UInt64
        let fromToken, toToken: Token
        let fromAmount, toAmount, toAmountMin: String
        let gasCostUSD: String?
        let steps: [Step]
        var fromAddress: String? = nil
        var toAddress: String? = nil
        var fromAmountUSD: OathLiFiToken.Price? = nil
        var toAmountUSD: OathLiFiToken.Price? = nil
        var comparablePayout: String { String(toAmount.drop(while: { $0 == "0" })) }

        var canPrepare: Bool {
            steps.count == 1 || ((2...16).contains(steps.count) && steps.allSatisfy { $0.providerStep != nil })
        }

        func matches(_ review: OathSwapReview) -> Bool {
            func matches(_ token: Token, _ asset: OathSwapAsset) -> Bool {
                asset.matchesToken(chainID: token.chainId, address: token.address, decimals: token.decimals)
            }
            guard fromChainId == review.source.network.id, toChainId == review.destination.network.id,
                  matches(fromToken, review.source), matches(toToken, review.destination), fromAmount == review.atomic,
                  OathSendAmount.units(toAmount, decimals: toToken.decimals) != nil,
                  OathSendAmount.units(toAmountMin, decimals: toToken.decimals) != nil,
                  !toAmount.allSatisfy({ $0 == "0" }), OathSendAmount.validate(toAmountMin, balance: toAmount) == nil,
                  steps.allSatisfy({ OathLiFiToken.usableText($0.toolDetails.name) }),
                  steps.first?.action.fromChainId == fromChainId, steps.last?.action.toChainId == toChainId else { return false }
            if let accounts = review.accounts {
                if let fromAddress, review.source.network.addressKey(fromAddress) != review.source.network.addressKey(accounts.sender) { return false }
                if let toAddress, review.destination.network.addressKey(toAddress) != review.destination.network.addressKey(accounts.recipient) { return false }
            }
            return zip(steps, steps.dropFirst()).allSatisfy { $0.action.toChainId == $1.action.fromChainId }
        }
    }
    let routes: [Route]
    var unavailableRoutes: OathSwapRouteIssue.Reasons? = nil
}
