import OathDiagnostics
import Foundation

public protocol AnkrTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
    func sendResponse(_ request: URLRequest) async throws -> AnkrHTTPResponse
    /// The Advanced API owns retry classification and reports the original
    /// transport error before converting it to its public domain error.
    func sendPreservingTransportError(_ request: URLRequest) async throws -> (Data, Int)
    func sendResponsePreservingTransportError(_ request: URLRequest) async throws -> AnkrHTTPResponse
}
public struct AnkrHTTPResponse: Sendable {
    public let data: Data
    public let status: Int
    public let retryAfter: String?
    public init(data: Data, status: Int, retryAfter: String? = nil) {
        self.data = data; self.status = status; self.retryAfter = retryAfter
    }
}
extension AnkrTransport {
    public func sendResponsePreservingTransportError(_ request: URLRequest) async throws -> AnkrHTTPResponse {
        try await sendResponse(request)
    }
    public func sendPreservingTransportError(_ request: URLRequest) async throws -> (Data, Int) {
        try await send(request)
    }
    public func sendResponse(_ request: URLRequest) async throws -> AnkrHTTPResponse {
        let (data, status) = try await send(request)
        return .init(data: data, status: status)
    }
}
public struct AnkrHTTPTransport: AnkrTransport {
    private let session: URLSession
    private let marketRequests: PublicMarketRequests
    public init(maximumConnectionsPerHost: Int = 4) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = min(64, max(1, maximumConnectionsPerHost))
        session = URLSession(configuration: config)
        marketRequests = .shared
    }
    init(session: URLSession, marketRequests: PublicMarketRequests = .shared) {
        self.session = session
        self.marketRequests = marketRequests
    }
    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let response = try await sendResponse(request)
        return (response.data, response.status)
    }
    public func sendResponse(_ request: URLRequest) async throws -> AnkrHTTPResponse {
        let response = try await marketRequests.send(request) { try await raw(request) }
        return .init(data: response.data, status: response.status, retryAfter: response.retryAfter)
    }
    public func sendPreservingTransportError(_ request: URLRequest) async throws -> (Data, Int) {
        let response = try await sendResponsePreservingTransportError(request)
        return (response.data, response.status)
    }
    public func sendResponsePreservingTransportError(_ request: URLRequest) async throws -> AnkrHTTPResponse {
        // Keep anonymous market coalescing/cooldowns and Retry-After headers.
        // The owning read client reports and classifies the original native error.
        let response = try await marketRequests.send(request) {
            try await raw(request, preserveTransportError: true)
        }
        return .init(data: response.data, status: response.status, retryAfter: response.retryAfter)
    }
    private func raw(_ request: URLRequest, preserveTransportError: Bool = false) async throws -> PublicMarketRequests.Response {
        // Balances currently ignore pageSize on some chains (observed >12,000
        // assets). Bound the actual byte stream, not just Content-Length.
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else { throw AnkrError.invalidResponse }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 64 * 1024 * 1024 { throw AnkrError.responseTooLarge }
            }
            try Task.checkCancellation()
            DiagnosticHTTP.response(data, status: response.statusCode, request: request)
            return .init(data: data, status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
        } catch is CancellationError { throw CancellationError() }
        catch let error as AnkrError {
            try Task.checkCancellation()
            OathDiagnostics.record(error); throw error
        }
        catch {
            // URLSession can cancel a request independently of its Swift task.
            // Preserve that cancellation before clients classify/retry outages.
            // A failure already queued by URLSession may also arrive after
            // navigation cancelled its task. Teardown must not emit an outage.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            // Advanced API exchange owns this report and needs the native code
            // to distinguish a TLS failure from a retryable connection loss.
            if preserveTransportError { throw error }
            OathDiagnostics.record(error, component: "network", context: DiagnosticHTTP.context(request))
            throw AnkrError.transport
        }
    }
}

/// A monotonic cancellation boundary shared by one refresh generation. Invalidate
/// it before cancelling individual workers: an unwinding worker can release a
/// permit before a later worker's Task cancellation flag has been set.
public final class AnkrRequestScope: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.withLock { cancelled = true } }
    func checkCancellation() throws {
        try Task.checkCancellation()
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
}

public struct AnkrClient: Sendable {
    private let endpoint: URL
    private let transport: any AnkrTransport
    private let permits = AnkrPermits(count: 4)
    public init(apiKey: String, transport: any AnkrTransport = AnkrHTTPTransport()) throws {
        guard !apiKey.isEmpty, apiKey.count <= 256,
              apiKey.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
            throw AnkrError.configurationMissing
        }
        endpoint = URL(string: "https://rpc.ankr.com/multichain")!.appendingPathComponent(apiKey)
        self.transport = transport
    }
    public func balances(chain: AnkrChain, address: String, cursor: String? = nil,
                         onlyWhitelisted: Bool = true, requestScope: AnkrRequestScope? = nil) async throws -> AnkrPage<AnkrBalanceResult> {
        try requireSupported(chain)
        // Explicit on every page. Unfiltered discovery is a per-wallet opt-in;
        // callers retain whitelist evidence separately from token visibility.
        var params: [String: Any] = ["blockchain": [chain.rawValue], "walletAddress": address, "onlyWhitelisted": onlyWhitelisted, "nativeFirst": true, "pageSize": 1000]
        if let cursor { params["pageToken"] = cursor }
        let request = try makeRequest("ankr_getAccountBalance", address: address, params: params)
        let page: AnkrPage<AnkrBalanceResult> = try await call(request, chain: chain, scope: requestScope)
        for asset in page.value.assets {
            guard asset.blockchain == chain.rawValue else { throw AnkrError.wrongChain }
            guard asset.holderAddress.lowercased() == address.lowercased() else { throw AnkrError.wrongAccount }
            guard ["NATIVE", "ERC20"].contains(asset.tokenType), (0...255).contains(asset.tokenDecimals),
                  AnkrQuantity.address(asset.contractAddress) else { throw AnkrError.invalidResponse }
            _ = try AnkrQuantity.decimal(asset.balanceRawInteger)
        }
        return page
    }
    public func transactions(chain: AnkrChain, address: String, cursor: String? = nil,
                             fromTimestamp: Int? = nil, toTimestamp: Int? = nil, pageSize: Int = 100,
                             requestScope: AnkrRequestScope? = nil) async throws -> AnkrPage<AnkrTransactionResult> {
        try requireSupported(chain)
        let params = historyParams(chain, address, cursor, fromTimestamp, toTimestamp, pageSize, transfers: false)
        let request = try makeRequest("ankr_getTransactionsByAddress", address: address, params: params)
        let page: AnkrPage<AnkrTransactionResult> = try await call(request, chain: chain, scope: requestScope)
        for tx in page.value.transactions {
            guard tx.blockchain == chain.rawValue else { throw AnkrError.wrongChain }
            guard tx.from.lowercased() == address.lowercased() || tx.to?.lowercased() == address.lowercased() else { throw AnkrError.wrongAccount }
            guard AnkrQuantity.hash(tx.hash), AnkrQuantity.address(tx.from),
                  tx.to == nil || tx.to == "" || AnkrQuantity.address(tx.to!) else { throw AnkrError.invalidResponse }
            _ = try AnkrQuantity.decimal(tx.value)
        }
        return page
    }
    public func transfers(chain: AnkrChain, address: String, cursor: String? = nil,
                          fromTimestamp: Int? = nil, toTimestamp: Int? = nil, pageSize: Int = 100,
                          requestScope: AnkrRequestScope? = nil) async throws -> AnkrPage<AnkrTransferResult> {
        try requireSupported(chain)
        let params = historyParams(chain, address, cursor, fromTimestamp, toTimestamp, pageSize, transfers: true)
        let request = try makeRequest("ankr_getTokenTransfers", address: address, params: params)
        let page: AnkrPage<AnkrTransferResult> = try await call(request, chain: chain, scope: requestScope)
        for item in page.value.transfers {
            guard item.blockchain == chain.rawValue else { throw AnkrError.wrongChain }
            guard item.fromAddress.lowercased() == address.lowercased() || item.toAddress.lowercased() == address.lowercased() else { throw AnkrError.wrongAccount }
            guard AnkrQuantity.hash(item.transactionHash), AnkrQuantity.address(item.contractAddress),
                  AnkrQuantity.address(item.fromAddress), AnkrQuantity.address(item.toAddress),
                  (0...255).contains(item.tokenDecimals), item.logIndex >= 0, item.blockHeight >= 0,
                  item.timestamp.isFinite, item.timestamp >= 0 else { throw AnkrError.invalidResponse }
            _ = try AnkrQuantity.decimal(item.valueRawInteger)
        }
        return page
    }
    /// A single address query covers the enabled Advanced API chains. An incoming
    /// token transfer can be the only evidence of an account used by a relayer.
    public func hasIndexedActivity(address: String, chains: [AnkrChain], requestScope: AnkrRequestScope? = nil) async throws -> Bool {
        guard !chains.isEmpty, chains.allSatisfy(\.supportsAdvancedAPI) else { throw AnkrError.wrongChain }
        let aliases = Set(chains.map(\.rawValue)), owner = address.lowercased()
        var params: [String: Any] = ["blockchain": aliases.sorted(), "address": address, "pageSize": 1]
        let txRequest = try makeRequest("ankr_getTransactionsByAddress", address: address, params: params)
        let tx: AnkrPage<AnkrTransactionResult> = try await permittedCall(txRequest, scope: requestScope)
        if let row = tx.value.transactions.first {
            guard aliases.contains(row.blockchain), AnkrQuantity.hash(row.hash),
                  row.from.lowercased() == owner || row.to?.lowercased() == owner else { throw AnkrError.invalidResponse }
            return true
        }
        guard tx.value.nextPageToken?.isEmpty != false else { throw AnkrError.incompleteInventory }
        params["address"] = [address]
        let request = try makeRequest("ankr_getTokenTransfers", address: address, params: params)
        let page: AnkrPage<AnkrTransferResult> = try await permittedCall(request, scope: requestScope)
        if let row = page.value.transfers.first {
            guard aliases.contains(row.blockchain), AnkrQuantity.hash(row.transactionHash),
                  row.fromAddress.lowercased() == owner || row.toAddress.lowercased() == owner else { throw AnkrError.invalidResponse }
            return true
        }
        guard page.value.nextPageToken?.isEmpty != false else { throw AnkrError.incompleteInventory }
        // Internal native transfers can fund an otherwise passive account without
        // an external transaction or token log indexed against the owner.
        var balances: [String: Any] = ["blockchain": aliases.sorted(), "walletAddress": address,
                                       "onlyWhitelisted": true, "nativeFirst": true, "pageSize": 100]
        var cursors = Set<String>()
        repeat {
            let balanceRequest = try makeRequest("ankr_getAccountBalance", address: address, params: balances)
            let page: AnkrPage<AnkrBalanceResult> = try await permittedCall(balanceRequest, scope: requestScope)
            for asset in page.value.assets {
                guard aliases.contains(asset.blockchain), asset.holderAddress.lowercased() == owner else { throw AnkrError.wrongAccount }
                if try AnkrQuantity.decimal(asset.balanceRawInteger) != "0" { return true }
            }
            guard let next = page.value.nextPageToken, !next.isEmpty else { break }
            guard cursors.insert(next).inserted else { throw AnkrError.paginationLoop }
            balances["pageToken"] = next
        } while true
        return false
    }

    private func historyParams(_ chain: AnkrChain, _ address: String, _ cursor: String?, _ from: Int?, _ to: Int?,
                               _ pageSize: Int, transfers: Bool) -> [String: Any] {
        var p: [String: Any] = ["blockchain": [chain.rawValue], "address": transfers ? [address] : address,
                               "descOrder": true, "pageSize": min(1000, max(1, pageSize))]
        if !transfers { p["includeLogs"] = true; p["decodeLogs"] = true; p["decodeTxData"] = true }
        if let cursor { p["pageToken"] = cursor }
        if let from { p["fromTimestamp"] = from }
        if let to { p["toTimestamp"] = to }
        return p
    }
    private func makeRequest(_ method: String, address: String, params: [String: Any]) throws -> URLRequest {
        guard AnkrQuantity.address(address) else { throw AnkrError.invalidAddress }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return request
    }
    private func requireSupported(_ chain: AnkrChain) throws {
        guard chain.supportsAdvancedAPI else {
            OathDiagnostics.record(AnkrError.wrongChain, operation: "advanced_api_routing",
                context: ["chain": chain.networkID, "stage": "unsupported_advanced_api"])
            throw AnkrError.wrongChain
        }
    }
    private func call<T: Decodable & Sendable>(_ request: URLRequest, chain: AnkrChain, scope: AnkrRequestScope?) async throws -> AnkrPage<T> {
        try await OathDiagnostics.withChain(chain.networkID) {
            try await permittedCall(request, scope: scope)
        }
    }
    private func permittedCall<T: Decodable & Sendable>(_ request: URLRequest, scope: AnkrRequestScope?) async throws -> AnkrPage<T> {
        try scope?.checkCancellation()
        try await permits.acquire()
        do {
            try scope?.checkCancellation()
            let page: AnkrPage<T> = try await exchange(request, scope: scope)
            await permits.release()
            return page
        } catch {
            // diagnostics: ankr-permit-cleanup
            // exchange reports the original failure; releasing a permit does
            // not create another failure or change the error sent to callers.
            await permits.release(); throw error
        }
    }
    private func exchange<T: Decodable & Sendable>(_ request: URLRequest, scope: AnkrRequestScope?) async throws -> AnkrPage<T> {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            try scope?.checkCancellation()
            do {
                let (data, status) = try await transport.sendPreservingTransportError(request)
                try scope?.checkCancellation()
                guard data.count <= 64 * 1024 * 1024 else { throw AnkrError.responseTooLarge }
                guard status == 200 else { throw AnkrError.http(status) }
                let envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
                guard envelope.jsonrpc == "2.0", envelope.id == 1 else { throw AnkrError.invalidResponse }
                if let error = envelope.error { throw AnkrError.rpc(error.code) }
                guard let result = envelope.result else { throw AnkrError.invalidResponse }
                return AnkrPage(value: result, raw: data, fetchedAt: .now)
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                var context = DiagnosticHTTP.context(request)
                if let chain = OathDiagnostics.chain { context["chain"] = chain }
                OathDiagnostics.record(error, context: context)
                let retry: Bool
                switch error {
                case AnkrError.http(let code): retry = code == 429 || (500...599).contains(code)
                // Advanced API failures can arrive as HTTP 200 JSON-RPC
                // errors. Retry only the documented transient gateway codes.
                case AnkrError.rpc(let code):
                    retry = [-32603, -32055, -32056, -32057, -32059, -32061, -32063, -32064,
                             -32067, -32068, -32069, -32070, -32071, -32076, -32077, -32090].contains(code)
                case AnkrError.transport: retry = true
                case let error as URLError:
                    // Do not hammer the same TLS/certificate failure three times.
                    // Safe read requests can still recover transient timeouts or
                    // a dropped connection within the existing bounded budget.
                    retry = AnkrReadRetry.transientTransport(error)
                default: retry = false
                }
                if retry && attempt < 2 { try await Task.sleep(for: .milliseconds(500 * (1 << attempt))); continue }
                if error is DecodingError { throw AnkrError.invalidResponse }
                if error is URLError { throw AnkrError.transport }
                throw error
            }
        }
        throw AnkrError.transport
    }
    private struct Envelope<T: Decodable>: Decodable {
        struct RPCError: Decodable { let code: Int }
        let id: Int?
        let jsonrpc: String?
        let result: T?
        let error: RPCError?
    }
}

actor AnkrPermits {
    var count: Int
    var waiters: [(UUID, CheckedContinuation<Void, Error>)] = []
    init(count: Int) { self.count = count }
    func acquire() async throws {
        try Task.checkCancellation()
        if count > 0 { count -= 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiters.append((id, continuation)) }
            }
        } onCancel: { Task { await self.cancel(id) } }
    }
    func release() {
        if waiters.isEmpty { count += 1 } else { waiters.removeFirst().1.resume() }
    }
    func cancel(_ id: UUID) {
        guard let i = waiters.firstIndex(where: { $0.0 == id }) else { return }
        waiters.remove(at: i).1.resume(throwing: CancellationError())
    }
}
