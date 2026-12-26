import Foundation
import OathDiagnostics

private enum EVMDuplicateBroadcast: Error { case reconcile(Int) }

public actor EVMSendClient {
    enum HeadValidation { case none, fresh, freshForWalletSync }

    /// Shared with history persistence and its bounded execution evidence cache.
    public static let maximumRPCResponseBytes = 8_388_608
    private static let recoverableReadMethods: Set<String> = [
        "eth_chainId", "eth_blockNumber", "eth_getBalance", "eth_call",
        "eth_getTransactionCount", "eth_getBlockByNumber", "eth_getBlockByHash",
        "eth_getLogs", "eth_getTransactionReceipt", "eth_getTransactionByHash",
        "eth_getCode", "eth_getStorageAt", "eth_gasPrice", "eth_feeHistory",
        "eth_maxPriorityFeePerGas", "eth_estimateGas", "linea_estimateGas"
    ]
    public nonisolated let network:EVMSendNetwork
    private let transport:any AnkrTransport
    private let endpoints:[URL]
    private let permits=AnkrPermits(count:4)
    private var verifiedEndpoints:[URL:Date] = [:]
    private var freshReadEndpoint: (url: URL, expires: ContinuousClock.Instant)?
    private var primaryLogHistoryLimit: (from: UInt64, expires: ContinuousClock.Instant)?
    public init(network:EVMSendNetwork,endpoints:[URL],transport:any AnkrTransport = AnkrHTTPTransport()) throws {
        guard !endpoints.isEmpty,endpoints.count<=4,endpoints.allSatisfy({$0.scheme=="https" && $0.host != nil}) else { throw EVMSendError.configuration }
        self.network=network;self.transport=SendMeasuredTransport(base: transport);self.endpoints=endpoints
    }
    /// Each request verifies the chain on the same provider, including fallbacks.
    /// One attempt per endpoint, with bounded retries for reads overtaking a replica.
    /// Transaction rejections and broadcasts are never automatically retried.
    func rpc(_ method:String,_ params:[SolanaJSON], optionalContractProbe: Bool = false, logScanHead: UInt64? = nil, headValidation: HeadValidation = .none, gasFunding: EVMGasEstimateFunding? = nil) async throws -> SolanaJSON {
        try await rpcWithHeadEvidence(method, params, optionalContractProbe: optionalContractProbe,
                                      logScanHead: logScanHead, headValidation: headValidation, gasFunding: gasFunding).value
    }

    func rpcWithHeadEvidence(_ method:String,_ params:[SolanaJSON], optionalContractProbe: Bool = false, logScanHead: UInt64? = nil, headValidation: HeadValidation = .none, gasFunding: EVMGasEstimateFunding? = nil) async throws -> (value: SolanaJSON, corroboratedIdleTip: Bool) {
        try await OathDiagnostics.withChain(network.rawValue) {
            var retries = 0
            while true {
                do { return try await rpcInContext(method, params, optionalContractProbe: optionalContractProbe, logScanHead: logScanHead, headValidation: headValidation, gasFunding: gasFunding) }
                catch let missing as MissingPinnedHeader {
                    // diagnostics: pinned-header-retry. rpcInContext reported each provider failure.
                    guard retries < 2 else { throw EVMSendError.rpc(missing.diagnosticCode) }
                } catch EVMSendError.rpc(-32019) where [.celo, .celoSepolia].contains(network)
                    && ["eth_getBalance","eth_call","eth_getTransactionCount","eth_getBlockByNumber","eth_estimateGas"].contains(method)
                    && retries < 2 {
                    // Forno uses a separate code while its state reader catches up.
                }
                // Repeat the same read with the original parameters and final hash check.
                retries += 1
                try await Task.sleep(for: .milliseconds(500 * retries))
            }
        }
    }
    private struct MissingPinnedHeader: Error, DiagnosticErrorProviding {
        let diagnosticCode: Int
        let diagnosticMessage = "RPC replica does not yet have the requested block header"

        init?(response: SolanaJSON, method: String, params: [SolanaJSON]) {
            guard case .number(let raw) = response["error"]["code"], let code = Int(raw), [-32000, -32001].contains(code),
                  let message = response["error"]["message"].string?.lowercased(),
                  ["header not found", "block not found", "unknown block"].contains(where: { message == $0 || message.hasPrefix($0 + ":") }) else { return nil }
            let index: Int
            switch method {
            case "eth_getBlockByNumber": index = 0
            case "eth_getBalance", "eth_getTransactionCount", "eth_call", "eth_estimateGas": index = 1
            default: return nil
            }
            guard params.indices.contains(index), let block = params[index].string, block.hasPrefix("0x"),
                  UInt64(block.dropFirst(2), radix: 16) != nil else { return nil }
            diagnosticCode = code
        }
    }
    private struct IdleHeadVote {
        let endpoint: URL
        let height: UInt64
        let hash: String
        let parent: String?
        let timestamp: UInt64
        let context: [String: String]

        func agrees(with other: Self) -> Bool {
            height == other.height && hash == other.hash && timestamp == other.timestamp
        }

        // Recheck only a direct parent of the block already seen by both other operators.
        static func laggingEndpoint(in votes: [Self]) -> URL? {
            guard votes.count == 3, let older = votes.min(by: { $0.height < $1.height }) else { return nil }
            let peers = votes.filter { $0.endpoint != older.endpoint }
            guard peers.count == 2, peers[0].agrees(with: peers[1]),
                  peers[0].height > older.height, peers[0].height - older.height == 1,
                  peers[0].timestamp >= older.timestamp,
                  Date.now.timeIntervalSince1970 - Double(peers[0].timestamp) <= 300,
                  peers.allSatisfy({ $0.parent == older.hash }) else { return nil }
            return older.endpoint
        }
    }

    private func rpcInContext(_ method:String,_ params:[SolanaJSON], optionalContractProbe: Bool, logScanHead: UInt64?, headValidation: HeadValidation, gasFunding: EVMGasEstimateFunding?) async throws -> (value: SolanaJSON, corroboratedIdleTip: Bool) {
        try await permits.acquire()
        do {
            var failure:Error=EVMSendError.transport
            var missingIndexedLookup=false
            let filecoinLogStart: UInt64?
            if network.isFilecoin, method == "eth_getLogs", let filter = params.first {
                filecoinLogStart = try? Self.uint(filter["fromBlock"])
            } else { filecoinLogStart = nil }
            // ANKR's Filecoin mainnet gateway serves a 24-hour log window.
            // A mainnet epoch is 30 seconds. Leave one minute for the head to
            // advance during pagination. Custom endpoints retain their order.
            var targets = endpoints
            if method != "eth_sendRawTransaction", method != "eth_getLogs",
               let preferred = freshReadEndpoint, ContinuousClock.now < preferred.expires,
               let index = targets.firstIndex(of: preferred.url) {
                // Continue the pinned quote reads on the provider that supplied
                // its fresh head. A lagging primary may not know that height yet.
                // Keep broadcast order and Filecoin archive routing unchanged.
                targets.insert(targets.remove(at: index), at: 0)
            }
            if network == .filecoin, let head = logScanHead, let from = filecoinLogStart,
               head >= from, head - from >= 2_878, endpoints.count == 2,
               endpoints[0].host == "rpc.ankr.com", endpoints[0].pathComponents.dropFirst().first == "filecoin",
               endpoints[1].absoluteString == "https://api.node.glif.io/rpc/v1" {
                targets.swapAt(0, 1)
            }
            // Opera and Scroll can go more than a minute between blocks. Only the wallet reader
            // may use a bounded older tip, after all three configured operators attest
            // to exactly the same latest block. A send quote always requires a fresh tip.
            let checkIdleTip = headValidation == .freshForWalletSync && (network == .fantom || network == .scroll) &&
                targets.count == 3 && Set(targets.compactMap(\.host)) ==
                    Set(["rpc.ankr.com"] + network.portfolioRecoveryEndpoints.compactMap(\.host))
            var idleVotes: [IdleHeadVote] = []
            var recheckingIdleParent = false
            defer {
                // A newer or conflicting head, missing witness, or failed lookup leaves
                // the earlier provider observations actionable.
                for vote in idleVotes {
                    OathDiagnostics.record(EVMSendError.expired, component: "evm_send", operation: method, context: vote.context)
                }
            }
            var remaining = targets[...]
            while let endpoint = remaining.popFirst() {
                var failureContext = ["chain": network.rawValue, "method": method,
                                      "host": endpoint.host ?? "unknown"]
                do {
                    try Task.checkCancellation()
                    if let from = filecoinLogStart, endpoint == endpoints.first, endpoints.count > 1,
                       let limit = primaryLogHistoryLimit, from <= limit.from, ContinuousClock.now < limit.expires {
                        continue
                    }
                    if method == "eth_sendRawTransaction", verifiedEndpoints[endpoint].map({ (0..<30).contains(Date.now.timeIntervalSince($0)) }) != true {
                        let check:SolanaJSON = .object(["jsonrpc":.string("2.0"),"id":.number("0"),"method":.string("eth_chainId"),"params":.array([])])
                        var request=URLRequest(url:endpoint);request.httpMethod="POST";request.timeoutInterval=10
                        request.setValue("OathWallet/1.0",forHTTPHeaderField:"User-Agent")
                        request.setValue("application/json",forHTTPHeaderField:"Content-Type");request.httpBody=try JSONEncoder().encode(check)
                        let (data,status)=try await transport.sendPreservingTransportError(request)
                        DiagnosticHTTP.response(data,status:status,request:request)
                        guard (200...299).contains(status) else { throw EVMSendError.http(status) }
                        guard data.count<=Self.maximumRPCResponseBytes else { throw EVMSendError.malformed }
                        let reply=try JSONDecoder().decode(SolanaJSON.self,from:data)
                        guard reply["id"].integer==0,reply["jsonrpc"].string=="2.0",try Self.uint(result(reply))==network.chainID else { throw EVMSendError.wrongNetwork }
                    }
                    let body:SolanaJSON = .array([
                        .object(["jsonrpc":.string("2.0"),"id":.number("0"),"method":.string("eth_chainId"),"params":.array([])]),
                        .object(["jsonrpc":.string("2.0"),"id":.number("1"),"method":.string(method),"params":.array(params)])])
                    var request=URLRequest(url:endpoint);request.httpMethod="POST";request.timeoutInterval=10
                    request.setValue("OathWallet/1.0",forHTTPHeaderField:"User-Agent")
                    request.setValue("application/json",forHTTPHeaderField:"Content-Type");request.httpBody=try JSONEncoder().encode(body)
                    let (data,status)=try await transport.sendPreservingTransportError(request)
                    if headValidation == .freshForWalletSync { try Task.checkCancellation() }
                    DiagnosticHTTP.response(data,status:status,request:request)
                    guard (200...299).contains(status) else { throw EVMSendError.http(status) }
                    guard data.count<=Self.maximumRPCResponseBytes,let rows=try JSONDecoder().decode(SolanaJSON.self,from:data).array,rows.count==2,
                          rows.allSatisfy({$0["jsonrpc"].string=="2.0"}),
                          let chain=rows.first(where:{$0["id"].integer==0}),let result=rows.first(where:{$0["id"].integer==1}) else { throw EVMSendError.malformed }
                    guard try Self.uint(self.result(chain))==network.chainID else { throw EVMSendError.wrongNetwork }
                    verifiedEndpoints[endpoint] = .now
                    // A Filecoin gateway can serve recent events but refuse
                    // older heights. Retry the identical filter on the archive.
                    // Keep the primary for newer ranges and all other methods.
                    if let from = filecoinLogStart, endpoint == endpoints.first, endpoints.count > 1,
                       result["result"].isNull, result["error"]["code"] == .number("1"),
                       result["error"]["message"].string == "bad tipset height: lookbacks of more than 24h0m0s are disallowed" {
                        primaryLogHistoryLimit = (from, .now.advanced(by: .seconds(60)))
                        OathDiagnostics.record(DiagnosticFailure("Filecoin provider history window exceeded"),
                            component: "permissions", operation: "history_fallback",
                            context: ["chain": network.rawValue, "method": method, "rpc_code": "1", "stage": "archive"])
                        continue
                    }
                    if DiagnosticHTTP.expectedEVMDuplicateBroadcast(data, status:status, request:request) {
                        throw EVMDuplicateBroadcast.reconcile(result["error"]["code"].text.flatMap(Int.init) ?? -32000)
                    }
                    if let lag = MissingPinnedHeader(response: result, method: method, params: params) { throw lag }
                    let value=try self.result(result, optionalContractProbe: optionalContractProbe, feeContext: ["eth_estimateGas", "linea_estimateGas", "eth_sendRawTransaction"].contains(method), gasFunding: method == "eth_estimateGas" ? gasFunding : nil)
                    var corroboratedIdleTip = false
                    if headValidation != .none {
                        // A successful RPC envelope can still come from a lagging
                        // replica. Validate inside the provider loop so a quote
                        // can use a fresh, independently chain-verified fallback.
                        // Historical reads and broadcasts never take this path.
                        guard method == "eth_getBlockByNumber", params.first == .string("latest"),
                              let hash = value["hash"].string, AnkrQuantity.hash(hash) else { throw EVMSendError.malformed }
                        let height = try Self.uint(value["number"])
                        let timestamp = try Self.uint(value["timestamp"])
                        let headOffset = Double(timestamp) - Date.now.timeIntervalSince1970
                        if recheckingIdleParent, !(-300 ... -60).contains(headOffset) {
                            failureContext["reason"] = "idle_head_changed"
                            throw EVMSendError.expired
                        }
                        if abs(headOffset) >= (network.isFilecoin ? 180 : 60) {
                            // Distinguish the failed condition without guessing
                            // whether the provider or device clock caused it.
                            // Attach it to the existing single provider report.
                            failureContext["reason"] = headOffset > 0 ? "head_timestamp_future" : "head_timestamp_stale"
                            if headValidation == .freshForWalletSync && (network == .fantom || network == .scroll) {
                                failureContext["rpc_height"] = String(height)
                                failureContext["rpc_block_time"] = String(timestamp)
                            }
                            // A much older parent may identify the one operator to recheck.
                            // Only the final, unanimous block can supply the wallet snapshot.
                            guard checkIdleTip, headOffset <= -60 else { throw EVMSendError.expired }
                            let vote = IdleHeadVote(endpoint: endpoint, height: height, hash: hash,
                                                    parent: value["parentHash"].string, timestamp: timestamp, context: failureContext)
                            if !remaining.isEmpty {
                                idleVotes.append(vote)
                                continue
                            }
                            guard idleVotes.count == 2 else { throw EVMSendError.expired }
                            if !idleVotes.allSatisfy({ $0.agrees(with: vote) && (!recheckingIdleParent || $0.parent == vote.parent) }) {
                                let votes = idleVotes + [vote]
                                guard !recheckingIdleParent, let lagging = IdleHeadVote.laggingEndpoint(in: votes) else {
                                    throw EVMSendError.expired
                                }
                                idleVotes = votes.filter { $0.endpoint != lagging }
                                recheckingIdleParent = true
                                remaining.append(lagging)
                                continue
                            }
                            guard headOffset >= -300 else { throw EVMSendError.expired }
                            corroboratedIdleTip = true
                            idleVotes.removeAll()
                        }
                        // Successful refreshes must not keep extending a backup's
                        // lease forever. Re-probe the configured primary after
                        // 30 seconds, even during continuous portfolio refreshes.
                        if freshReadEndpoint?.url != endpoint ||
                            freshReadEndpoint.map({ ContinuousClock.now >= $0.expires }) != false {
                            freshReadEndpoint = (endpoint, .now.advanced(by: .seconds(30)))
                        }
                    }
                    // Some EVM replicas can omit a mined hash from their
                    // transaction index. Check the independent provider before
                    // treating the signed payment as absent.
                    if value.isNull,
                       ["eth_getTransactionReceipt","eth_getTransactionByHash"].contains(method) {
                        missingIndexedLookup=true
                        continue
                    }
                    await permits.release()
                    return (value, corroboratedIdleTip)
                } catch {
                    // Exact duplicate control flow is handled by submit after
                    // releasing this RPC permit; it is never a retry here.
                    if error is EVMDuplicateBroadcast { throw error }
                    if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled {
                        // Cancellation ended the comparison before the remaining operators could answer.
                        idleVotes.removeAll()
                        throw CancellationError()
                    }
                    verifiedEndpoints.removeValue(forKey:endpoint)
                    // A failed preferred provider must not be retried first on
                    // every subsequent pinned read. Cancellation leaves health
                    // unchanged because it does not establish provider failure.
                    if freshReadEndpoint?.url == endpoint { freshReadEndpoint = nil }
                    // Own the native transport report with chain/method/host.
                    // The generic send() path would report here a second time
                    // after erasing TLS/certificate details into transport.
                    // Preserve each provider's reason. If all alternatives fail,
                    // wallet sync carries the last stale-head report through its
                    // failed refresh instead of emitting a second generic expiry.
                    if headValidation == .freshForWalletSync, error as? EVMSendError == .expired {
                        failure = OathDiagnostics.recordedForPropagation(error, component: "evm_send",
                            operation: method, context: failureContext)
                        continue
                    }
                    OathDiagnostics.record(error,component:"evm_send",operation:method,context:failureContext)
                    // Deterministic RPC rejection must remain visible. Network/HTTP,
                    // malformed and misrouted providers may use an independent fallback.
                    if error is SendFeeFundingError || error is EVMSendFeeFailure { throw error }
                    if case EVMSendError.rpc(let code) = error {
                        let recoverableGatewayRead = endpoint.host == "rpc.ankr.com"
                            && Self.recoverableReadMethods.contains(method)
                            && AnkrReadRetry.gatewayRecoveryCodes.contains(code)
                        let throttledMonadRead = [.monad, .monadTestnet].contains(network) && code == 429 && Self.recoverableReadMethods.contains(method)
                        if code != -32601 && code != -32004,
                           !(network.isIoTeX && code == 13 && method != "eth_sendRawTransaction"),
                           !recoverableGatewayRead && !throttledMonadRead { throw error }
                    }
                    // Preserve the existing public fallback/error contract after
                    // reporting the original cause. Never weaken TLS validation.
                    failure = error is URLError ? AnkrError.transport : error
                }
            }
            if missingIndexedLookup { await permits.release();return (.null, false) }
            throw failure
        } catch {
            // diagnostics: evm-send-permit-cleanup
            // Each failed provider was reported above. Release the permit and
            // propagate the original failure without recording it a second time.
            await permits.release()
            throw error
        }
    }
    private func result(_ j:SolanaJSON, optionalContractProbe: Bool = false, feeContext: Bool = false, gasFunding: EVMGasEstimateFunding? = nil) throws -> SolanaJSON {
        // JSON-RPC errors use signed codes (for example -32000). The quantity
        // accessor is intentionally unsigned and must not be used here.
        if case .number(let raw)=j["error"]["code"],let code=Int(raw) {
            // An absent optional ERC-20 method is expected discovery, not a
            // failed transaction. Transport and other provider errors still
            // pass through shared diagnostics; no metadata is fabricated.
            if optionalContractProbe, [3, -32000, -32015].contains(code),
               j["error"]["message"].string?.lowercased().contains("revert") == true { return .null }
            OathDiagnostics.record(DiagnosticFailure(j["error"]["message"].string ?? "RPC rejected"),component:"evm_send",operation:"rpc_response",context:["chain":network.rawValue,"rpc_code":String(code)])
            if feeContext, code == -32004, [.linea, .lineaSepolia].contains(network),
               SendFeeFundingError.isLineaTransferShortfall(j["error"]["message"].string) {
                throw SendFeeFundingError.insufficientNativeBalance
            }
            if feeContext, ([-32000, -32003].contains(code) || (network.isFilecoin && code == 1)), SendFeeFundingError.isEVMFundingMessage(j["error"]["message"].string) {
                throw SendFeeFundingError.insufficientNativeBalance
            }
            if [-32000, -32003].contains(code), gasFunding?.provesShortage(j["error"]["message"].string) == true {
                throw SendFeeFundingError.insufficientNativeBalance
            }
            if feeContext, let reason = EVMSendFeeFailure.rpcReason(j["error"]["message"].string) {
                throw reason
            }
            throw EVMSendError.rpc(code)
        }
        guard case .object(let obj)=j,let result=obj["result"],j["error"].isNull else { throw EVMSendError.malformed }
        return result // null is expected for transactions/receipts not yet visible.
    }
    static func quantity(_ j:SolanaJSON) throws -> String {
        guard let raw=j.string,raw.hasPrefix("0x") else { throw EVMSendError.malformed }
        return try EVMSendAmount.checked(AnkrQuantity.decimal(raw))
    }
    static func uint(_ j:SolanaJSON) throws -> UInt64 {
        guard let n=UInt64(try quantity(j)) else { throw EVMSendError.malformed };return n
    }
    private static func hex(_ n:UInt64)->SolanaJSON { .string("0x"+String(n,radix:16)) }
    func block(_ tag:SolanaJSON,full:Bool=false,requireFresh:Bool=false) async throws -> SolanaJSON {
        try await rpc("eth_getBlockByNumber",[tag,.bool(full)],headValidation:requireFresh ? .fresh : .none)
    }
    func call(_ ref:String,_ data:String,_ tag:SolanaJSON) async throws -> SolanaJSON { try await rpc("eth_call",[.object(["to":.string(ref),"data":.string(data)]),tag]) }
    public func balance(owner:String,reference:String) async throws -> String {
        try await balance(owner:network.address(owner),reference:EVMSendIdentity.reference(reference),tag:.string("latest"))
    }
    func balance(owner:String,reference:String,tag:SolanaJSON) async throws -> String {
        if reference == "native" { return try await Self.quantity(rpc("eth_getBalance",[.string(owner),tag])) }
        return try await Self.quantity(call(reference,"0x70a08231"+String(repeating:"0",count:24)+owner.dropFirst(2),tag))
    }
    public func balancesAfter(_ plan:EVMSendPlan,minimumHeight:UInt64) async throws -> (native:String,asset:String,height:UInt64) {
        guard plan.network==network else { throw EVMSendError.wrongNetwork }
        return try await balancesAfter(owner: plan.sender, reference: plan.reference, minimumHeight: minimumHeight)
    }
    /// Refresh the swap's actual asset, not the router call's native value. The
    /// receipt is the lower bound even when a destination indexer is still behind.
    public func swapBalancesAfterTransaction(owner: String, reference: String, hash: String,
                                            requiresSuccess: Bool) async throws -> (native: String, asset: String, height: UInt64)? {
        let owner = try network.address(owner), reference = try EVMSendIdentity.reference(reference)
        guard AnkrQuantity.hash(hash) else { throw EVMSendError.changed }
        let receipt = try await rpc("eth_getTransactionReceipt", [.string(hash)])
        if receipt.isNull { return nil } // Normal node propagation; the durable job remains pending.
        guard receipt["transactionHash"].string?.lowercased() == hash.lowercased(),
              let blockHash = receipt["blockHash"].string, AnkrQuantity.hash(blockHash) else { throw EVMSendError.malformed }
        let status = try Self.uint(receipt["status"]), height = try Self.uint(receipt["blockNumber"])
        guard status <= 1, !requiresSuccess || status == 1 else { return nil }
        guard try await block(Self.hex(height))["hash"].string == blockHash else { return nil }
        let result = try await balancesAfter(owner: owner, reference: reference, minimumHeight: height)
        guard try await block(Self.hex(height))["hash"].string == blockHash else { return nil }
        return result
    }
    private func balancesAfter(owner: String, reference: String, minimumHeight: UInt64) async throws -> (native:String,asset:String,height:UInt64) {
        var head=try await block(.string("latest")),height=try Self.uint(head["number"])
        if network.isZeroG || network.isIoTeX, height<minimumHeight {
            // A receipt can reach the hash index before a replica advances latest.
            // Read the explicit receipt boundary, never publish a pre-send balance.
            OathDiagnostics.record(EVMSendError.changed, component:"evm_send", operation:"balance_head_lag", context:["chain":network.rawValue,"stage":"balance_refresh"])
            head=try await block(Self.hex(minimumHeight));height=try Self.uint(head["number"])
        }
        guard height>=minimumHeight,height<=UInt64(Int64.max),let hash=head["hash"].string,AnkrQuantity.hash(hash) else { throw EVMSendError.changed }
        // Pin the read to one post-receipt block wherever historical state is
        // supported. HyperEVM exposes only latest state.
        let tag=network.isHyperEVM ? SolanaJSON.string("latest"):Self.hex(height)
        async let nativeWork=balance(owner:owner,reference:"native",tag:tag)
        async let tokenWork:String? = reference == "native" ? nil:balance(owner:owner,reference:reference,tag:tag)
        let (native,token)=try await (nativeWork,tokenWork)
        guard try await block(Self.hex(height))["hash"].string==hash else { throw EVMSendError.changed }
        return (native,token ?? native,height)
    }
    func decimals(_ ref:String,tag:SolanaJSON) async throws -> Int {
        if ref == "native" { return 18 }
        let n=try await Self.uint(call(ref,"0x313ce567",tag));guard n<=255 else { throw EVMSendError.metadataChanged };return Int(n)
    }
    /// Supports ERC-20 and NFT names without requiring a balance, decimals(), or
    /// totalSupply(). Each optional field is independent; one missing method must
    /// not discard another field that the contract does expose.
    public func permissionIdentity(address: String) async throws -> ContractIdentity? {
        let address = try EVMSendIdentity.address(address)
        func probe(_ selector: String) async throws -> SolanaJSON {
            do {
                return try await DiagnosticHTTP.$optionalEVMMetadataProbe.withValue(true) {
                    try await rpc("eth_call", [.object(["to": .string(address), "data": .string(selector)]), .string("latest")], optionalContractProbe: true)
                }
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                OathDiagnostics.record(error, component: "permissions", operation: "identity_field", context: ["chain": network.rawValue])
                return .null
            }
        }
        async let n = probe("0x06fdde03")
        async let s = probe("0x95d89b41")
        async let d = probe("0x313ce567")
        let (nameValue, symbolValue, decimalsValue) = try await (n, s, d)
        let symbol = ContractIdentity.abiText(symbolValue.string)
        guard let name = ContractIdentity.abiText(nameValue.string) ?? symbol else { return nil }
        // Invalid optional decimal responses remain unknown, never assumed 18.
        let decimals = (try? Self.uint(decimalsValue)).flatMap { $0 <= 255 ? Int($0) : nil }
        return try .init(network: network.rawValue, address: address, name: name, symbol: symbol, decimals: decimals, source: .onChain)
    }
    public func walletConnectApprovalToken(_ request: WalletConnectEVMRequest) async throws -> WalletConnectApprovalToken? {
        let action = WalletConnectEVMAction(request)
        guard request.chainID == network.chainID, action.kind == .approval,
              let spender = action.fields.first(where: { $0.label == .spender })?.value else { return nil }
        let ownerWord = String(repeating: "0", count: 24) + request.sender.dropFirst(2)
        let spenderWord = String(repeating: "0", count: 24) + spender.dropFirst(2)
        func probe(_ data: String) async throws -> String? {
            let result = try await DiagnosticHTTP.$optionalEVMMetadataProbe.withValue(true) {
                try await rpc("eth_call", [.object(["to": .string(request.recipient), "data": .string(data)]), .string("latest")], optionalContractProbe: true)
            }
            guard let hex = result.string, hex.count == 66 else { return nil }
            return try EVMSendAmount.checked(AnkrQuantity.decimal(hex))
        }
        async let decimalWork = probe("0x313ce567")
        async let balanceWork = probe("0x70a08231" + ownerWord)
        async let allowanceWork = probe("0xdd62ed3e" + ownerWord + spenderWord)
        async let nftWork = probe("0x01ffc9a780ac58cd" + String(repeating: "0", count: 56))
        let (rawDecimals, balance, allowance, nft) = try await (decimalWork, balanceWork, allowanceWork, nftWork)
        guard let rawDecimals, let decimals = Int(rawDecimals), (0...36).contains(decimals),
              let balance, let allowance, nft == nil || nft == "0" else { return nil }
        return .init(contract: request.recipient, decimals: decimals, balance: balance, allowance: allowance)
    }
    private func transaction(_ plan:EVMSendPlan,gas:Bool=true) throws -> SolanaJSON {
        var obj:[String:SolanaJSON] = ["from":.string(plan.sender),"to":.string(plan.receiver),"value":.string(try EVMSendAmount.hex(plan.value)),
            "data":.string("0x"+TronSendCrypto.hex(try EVMSendCrypto.data(plan))),"nonce":Self.hex(plan.nonce)]
        if plan.legacy { obj["gasPrice"]=Self.hex(plan.maxFeePerGas) }
        else { obj["maxFeePerGas"]=Self.hex(plan.maxFeePerGas);obj["maxPriorityFeePerGas"]=Self.hex(plan.maxPriorityFeePerGas);obj["type"] = .string("0x2") }
        if plan.removal?.kind == .delegation {
            // Estimate the complete type-4 envelope, including L1 data charges.
            // This tuple is unexecutable: EIP-7702 rejects nonce UInt64.max.
            // Nonzero signature bytes conservatively model the signed payload;
            // no wallet authorization is created before user authentication.
            obj["type"] = .string("0x4")
            obj["authorizationList"] = .array([.object(["chainId":Self.hex(plan.network.chainID),"address":.string(EVMPermissionRemoval.zero),"nonce":Self.hex(UInt64.max),"yParity":.string("0x1"),"r":.string("0x"+String(repeating:"7f",count:32)),"s":.string("0x"+String(repeating:"7f",count:32))])])
        }
        if gas { obj["gas"]=Self.hex(plan.gasLimit) };return .object(obj)
    }
    /// Sender-only checks: no gas price, nonce, recipient or simulation request.
    public func prepareSender(sender: String, reference: String, decimals: Int) async throws -> SendSenderSnapshot {
        let sender = try network.address(sender), reference = try EVMSendIdentity.reference(reference)
        let observed = Date.now
        let head = try await block(.string("latest"), requireFresh: true), height = try Self.uint(head["number"])
        guard let hash = head["hash"].string, AnkrQuantity.hash(hash),
              abs(Double(try Self.uint(head["timestamp"])) - Date.now.timeIntervalSince1970) < (network.isFilecoin ? 180 : 60) else { throw EVMSendError.expired }
        let tag = network.isHyperEVM ? SolanaJSON.string("latest") : Self.hex(height)
        async let native = balance(owner: sender, reference: "native", tag: tag)
        async let token: String? = reference == "native" ? nil : balance(owner: sender, reference: reference, tag: tag)
        async let units = self.decimals(reference, tag: tag)
        let (n, t, d) = try await (native, token, units)
        guard d == decimals else { throw EVMSendError.metadataChanged }
        guard try await block(Self.hex(height))["hash"].string == hash else { throw EVMSendError.changed }
        return try .init(chain: network.rawValue, sender: sender, reference: reference, decimals: decimals,
                         assetBalance: t ?? n, nativeBalance: n, observedAt: observed,
                         block: network.isHyperEVM ? nil : .init(height: height, hash: hash))
    }

    func preparedBalance(_ prepared: SendSenderSnapshot?, native: Bool, sender: String, reference: String, tag: SolanaJSON) async throws -> String {
        if let prepared { return native ? prepared.nativeBalance : prepared.assetBalance }
        return try await balance(owner: sender, reference: native ? "native" : reference, tag: tag)
    }
    func preparedDecimals(_ prepared: SendSenderSnapshot?, reference: String, tag: SolanaJSON) async throws -> Int {
        if let prepared { return prepared.decimals }
        return try await decimals(reference, tag: tag)
    }
    public func quote(sender:String,recipient:String,reference:String,decimals:Int,amount:String,maximum:Bool=false,removal:EVMPermissionRemoval?=nil,request:WalletConnectEVMRequest?=nil,reservations:[EVMSendReservation]=[], preparedSender: SendSenderSnapshot? = nil, measureSwapFee: Bool = false, walletSwap: Bool = false, swapSpend: EVMSwapSpend? = nil) async throws -> EVMSendPlan {
        guard swapSpend == nil || (walletSwap && request != nil) else { throw EVMSendError.changed }
        let sender=try network.address(sender),recipient=try network.address(recipient),reference=try EVMSendIdentity.reference(reference)
        let requested=try EVMSendAmount.checked(amount)
        if let request {
            guard request.chainID==network.chainID,request.sender==sender,request.recipient==recipient,request.value==requested,
                  reference=="native",decimals==18,!maximum,removal==nil else { throw EVMSendError.changed }
            try request.call.validate()
        }
        if let removal {
            try removal.validate()
            guard reference=="native",decimals==18,amount=="0",!maximum,recipient==removal.contract else { throw PermissionError.changed }
            let state = try await permissionState(owner: sender, removal: removal)
            if state == "0", removal.kind == .token || removal.kind == .collection {
                // A verified zero allowance or false operator approval needs no transaction.
                throw PermissionError.alreadyRemoved
            }
            guard state == removal.expected else { throw PermissionError.changed }
        }
        guard sender != recipient || removal?.kind == .delegation || request != nil else { throw EVMSendError.sameRecipient }
        guard (requested != "0" || removal != nil || request != nil),recipient != "0x"+String(repeating:"0",count:40) else { throw EVMSendError.amount }
        let head=try await block(.string("latest"),requireFresh:true),height=try Self.uint(head["number"])
        guard let hash=head["hash"].string,AnkrQuantity.hash(hash) else { throw EVMSendError.malformed }
        let tag=network.isHyperEVM ? SolanaJSON.string("latest"):Self.hex(height)
        let hasBaseFee = !head["baseFeePerGas"].isNull
        let legacy=request?.legacy ?? !hasBaseFee
        guard legacy || hasBaseFee else { throw EVMSendError.wrongNetwork }
        let base=hasBaseFee ? try Self.uint(head["baseFeePerGas"]) : 0
        let prepared = preparedSender.flatMap { value in
            value.matches(chain: network.rawValue, sender: sender, reference: reference, decimals: decimals,
                          block: .init(height: height, hash: hash)) ? value : nil
        }
        async let nativeWork = preparedBalance(prepared, native: true, sender: sender, reference: reference, tag: tag)
        async let tokenWork:String? = reference == "native" ? nil:preparedBalance(prepared, native: false, sender: sender, reference: reference, tag: tag)
        async let decimalsWork = preparedDecimals(prepared, reference: reference, tag: tag)
        async let nonceWork=rpc("eth_getTransactionCount",[.string(sender),tag])
        async let pendingWork=rpc("eth_getTransactionCount",[.string(sender),.string(network.nonceTag)])
        async let priceWork=rpc("eth_gasPrice",[])
        // IoTeX gasPrice can equal the base fee even though its pool requires
        // a positive tip. Ask for the priority fee independently of gasPrice.
        async let priorityWork:SolanaJSON? = network.isIoTeX && !legacy && request?.maxPriorityFeePerGas == nil ? rpc("eth_maxPriorityFeePerGas",[]) : nil
        let confirmedNative=try await nativeWork
        // An unfunded delegated address has no actor yet. Lotus can reject its
        // pending-nonce lookup; the actionable reason is the missing FIL fee.
        if network.isFilecoin, confirmedNative == "0" { throw SendFeeFundingError.insufficientNativeBalance }
        let (token,actualDecimals,nonceJSON,pendingJSON,priceJSON,priorityJSON)=try await (tokenWork,decimalsWork,nonceWork,pendingWork,priceWork,priorityWork)
        let confirmed=try Self.uint(nonceJSON),pending=try Self.uint(pendingJSON),price=try Self.uint(priceJSON)
        // Mined sends can remain in the finality journal. Their spend
        // is reflected in the anchored balance and must not be subtracted twice.
        for row in reservations { try row.validate(network:network,sender:sender) }
        let state=EVMSendPendingState(confirmedNonce:confirmed,reservations:reservations.filter{$0.lastNonce>=confirmed})
        try state.validate(network:network,sender:sender)
        let nonce=try state.nextNonce(confirmed:confirmed,pending:pending)
        let (native,asset)=try await spendable(sender:sender,reference:reference,native:confirmedNative,asset:token ?? confirmedNative,state:state,confirmed:confirmed,nonce:nonce)
        try await checkPendingTokenSpend(swapSpend, sender: sender, state: state, confirmed: confirmed, tag: tag)
        guard actualDecimals==decimals else { throw EVMSendError.metadataChanged }
        if removal?.kind == .delegation { guard !legacy,recipient==sender,nonce<UInt64.max-1,try await rpc("eth_getCode",[.string(EVMPermissionRemoval.zero),.string("latest")]).string=="0x" else {throw PermissionError.unsupported} }
        guard request?.nonce == nil || request?.nonce == nonce else { throw EVMSendError.changed }
        guard price>0 else { throw EVMSendFeeFailure.invalidEstimate }
        guard base<=100_000_000_000_000,price<=100_000_000_000_000 else { throw EVMSendFeeFailure.feeLimitExceeded }
        var tip=legacy ? 0 : (price>base ? price-base:0)
        if let priorityJSON { tip=try Self.uint(priorityJSON) }
        guard tip<=100_000_000_000_000 else { throw EVMSendFeeFailure.feeLimitExceeded }
        var ceiling=legacy ? (request?.gasPrice ?? price) : (request?.maxFeePerGas ?? max(price,base*2+tip))
        tip = legacy ? 0 : (request?.maxPriorityFeePerGas ?? min(tip,ceiling))
        guard ceiling>=base,ceiling>0 else { throw EVMSendFeeFailure.feeCapTooLow }
        guard ceiling<=100_000_000_000_000,tip<=ceiling else { throw EVMSendFeeFailure.feeLimitExceeded }
        let walletManagesFees = (walletSwap || measureSwapFee) && request != nil &&
            request?.gasPrice == nil && request?.maxFeePerGas == nil && request?.maxPriorityFeePerGas == nil
        let walletPricesSwap = walletManagesFees && !legacy
        var requiredPrice = max(price, base + tip)
        guard !network.isIoTeX || legacy || (tip>0 && ceiling>base) else { throw EVMSendError.changed }
        let want=maximum ? asset:requested
        guard !EVMSendAmount.less(asset,want),(want != "0" || removal != nil || request != nil) else { throw EVMSendError.insufficientFunds }
        guard native != "0" else { throw SendFeeFundingError.insufficientNativeBalance }
        let now=Date.now
        func make(_ gas:UInt64,_ value:String,_ extra:UInt64=0) -> EVMSendPlan {
            .init(network:network,sender:sender,recipient:recipient,reference:reference,decimals:decimals,requestedAmount:want,
                  amount:value,assetBalance:asset,nativeBalance:native,nonce:nonce,gasLimit:gas,maxFeePerGas:ceiling,maxPriorityFeePerGas:tip,blockHeight:height,createdAt:now,legacy:legacy,extraFee:extra,removal:removal,call:request?.call,pendingState:state,swapSpend:swapSpend)
        }
        // Max needs a provisional value before its gas reserve is known. An
        // ordinary payment must estimate with the actual value: a payable
        // recipient can reject zero or take a different execution path.
        // Neither probe is signed; the final positive payload is simulated below.
        let feeAdjustedTransfer = ([.celo, .celoSepolia, .chiliz, .chilizSpicy].contains(network) || network.isFilecoin || network.isSei || network.isZeroG || network.isIoTeX || network.isCronos) && request == nil && removal == nil
        // Estimate inside the dApp's explicit gas budget. An unconstrained
        // estimate can include approximation headroom above a valid budget.
        // Never raise a supplied limit or silently change the approved fees.
        let probe=make(request?.gas ?? network.maximumGas,request == nil && !feeAdjustedTransfer && reference == "native" && (maximum || want==native) ? "0":want)
        let estimate:UInt64
        if [.linea, .lineaSepolia].contains(network) && removal?.kind != .delegation {
            // Linea computes a calldata-dependent priority fee. Supplying the
            // provisional eth_gasPrice cap makes the node reject its own higher
            // recommendation before it can return an estimate.
            var fields:[String:SolanaJSON] = ["from":.string(sender),"to":.string(probe.receiver),
                "value":.string(try EVMSendAmount.hex(reference == "native" && !maximum ? want:probe.value)),
                "data":.string("0x"+TronSendCrypto.hex(try EVMSendCrypto.data(probe)))]
            if request?.gas != nil { fields["gas"] = Self.hex(probe.gasLimit) }
            let payload = SolanaJSON.object(fields)
            let line = try await rpc("linea_estimateGas",[payload])
            estimate=try Self.uint(line["gasLimit"])
            let base=try Self.uint(line["baseFeePerGas"]),priority=try Self.uint(line["priorityFeePerGas"])
            guard base<=100_000_000_000_000,priority<=100_000_000_000_000 else { throw EVMSendFeeFailure.feeLimitExceeded }
            if request?.gasPrice != nil || request?.maxFeePerGas != nil {
                guard ceiling>=base+priority,(legacy || tip>=priority) else { throw EVMSendFeeFailure.feeCapTooLow }
            } else { tip=priority;ceiling=max(ceiling,base*2+priority);requiredPrice=max(requiredPrice,base+priority) }
        } else if feeAdjustedTransfer || walletPricesSwap || (measureSwapFee && request != nil && want != "0") {
            // Estimate execution units before reserving gas. Including fee caps here
            // makes near-Max payments fail the node's upfront affordability check,
            // or turns a token's native-gas shortage into a generic gas-limit rejection.
            // Keep the real positive value for payable contracts; the adjusted final
            // value is simulated again below WITH the real fee caps before signing.
            var fields: [String: SolanaJSON] = ["from":.string(sender),"to":.string(probe.receiver),
                "value":.string(try EVMSendAmount.hex(probe.value)),
                "data":.string("0x"+TronSendCrypto.hex(try EVMSendCrypto.data(probe))),
                "nonce":Self.hex(probe.nonce)]
            if let gas = request?.gas { fields["gas"] = Self.hex(gas) }
            estimate=try await Self.uint(rpc("eth_estimateGas",[.object(fields),simulationTag(probe)]))
        } else {
            // Keep fee caps in the actual estimate (including Arbitrum's L1
            // cost). A balance-limited rejection must reach the same native-
            // fee notice as the affordability check below, not generic -32000.
            let funding = EVMGasEstimateFunding(nativeBalance: native, value: probe.value,
                feePerGas: probe.maxFeePerGas, gasLimit: probe.gasLimit)
            estimate=try await Self.uint(rpc("eth_estimateGas",[transaction(probe,gas:request?.gas != nil),simulationTag(probe)],gasFunding:funding))
        }
        guard estimate>=network.minimumGas else { throw EVMSendFeeFailure.invalidEstimate }
        guard estimate<=network.maximumGas else { throw EVMSendFeeFailure.gasLimitTooHigh }
        let intrinsic=removal?.kind == .delegation ? max(46_000,estimate):estimate
        guard intrinsic<=network.maximumGas else {throw EVMSendFeeFailure.gasLimitTooHigh}
        var gas=request?.gas ?? (intrinsic==network.minimumGas ? intrinsic:min(network.maximumGas,intrinsic+intrinsic/5+1_000))
        if legacy, walletManagesFees, request?.gas == nil, network.oracle == nil {
            // Telos can fit the measured execution at its fixed gas price while
            // the optional gas-unit buffer alone crosses the signing limit.
            let affordableGas = EVMSendPlan.maximumFee / ceiling
            guard intrinsic <= affordableGas else { throw EVMSendFeeFailure.feeLimitExceeded }
            gas = min(gas, affordableGas)
        }
        guard gas>=intrinsic else { throw EVMSendFeeFailure.gasLimitTooLow }
        guard gas<=network.maximumGas else { throw EVMSendFeeFailure.gasLimitTooHigh }
        // The 2x base-fee allowance is optional headroom. Keep the market price,
        // simulated gas units and absolute signing limit when Oath sets its own swap fees.
        func cappedPrice(reserving extra: UInt64) throws -> UInt64 {
            guard extra <= EVMSendPlan.maximumFee else { throw EVMSendFeeFailure.feeLimitExceeded }
            let limit = (EVMSendPlan.maximumFee - extra) / gas
            if ceiling <= limit { return ceiling }
            guard walletPricesSwap, limit >= requiredPrice else { throw EVMSendFeeFailure.feeLimitExceeded }
            return limit
        }
        ceiling = try cappedPrice(reserving: 0)
        var extra = try await extraFee(make(gas,want))
        let includingDataFee = try cappedPrice(reserving: extra)
        if includingDataFee < ceiling {
            ceiling = includingDataFee
            // Rollups can price the encoded fee fields. Check the final envelope.
            extra = try await extraFee(make(gas,want))
        }
        let executionFee = gas * ceiling
        guard extra <= EVMSendPlan.maximumFee - executionFee else { throw EVMSendFeeFailure.feeLimitExceeded }
        let total = executionFee + extra
        guard !EVMSendAmount.less(native,String(total)) else { throw SendFeeFundingError.insufficientNativeBalance }
        let available=try EVMSendAmount.subtract(native,String(total))
        if feeAdjustedTransfer,reference == "native",available == "0" { throw SendFeeFundingError.insufficientNativeBalance }
        if request != nil,EVMSendAmount.less(available,want) {
            // A funded wallet whose input consumes the fee reserve needs a smaller
            // input, not a deposit. Preserve the measured fee for Max/recovery.
            if measureSwapFee || (walletSwap && available != "0") { throw EVMSwapFeeShortfall(fee: total) }
            throw SendFeeFundingError.insufficientNativeBalance
        }
        let value=reference == "native" && EVMSendAmount.less(available,want) ? available:want
        let plan=make(gas,value,extra);try plan.validate()
        try await simulate(plan)
        // Recheck the original block AFTER simulation to detect intervening
        // reorganizations. Unlike independent balance/fee reads, this is ordered.
        let check=try await block(Self.hex(height))
        guard check["hash"].string==hash else { throw EVMSendError.changed }
        return plan
    }
    private static func selector(_ signature:String) -> Data { Data(TronSendCrypto.keccak(Data(signature.utf8)).prefix(4)) }
    private func oracleUInt(_ oracle:String,_ signature:String,_ value:UInt64,_ tag:SolanaJSON = .string("latest")) async throws -> UInt64 {
        let data=Self.selector(signature)+(try TronSendCrypto.uint256(String(value)))
        return try await Self.uint(call(oracle,"0x"+TronSendCrypto.hex(data),tag))
    }
    func extraFee(_ plan:EVMSendPlan,buffer:Bool=true) async throws -> UInt64 {
        guard let oracle=network.oracle else { return 0 }
        let bytes=try EVMSendCrypto.unsignedBytes(plan)
        let l1:UInt64,operatorFee:UInt64
        if network.opStack {
            async let dataCost=oracleUInt(oracle,"getL1FeeUpperBound(uint256)",UInt64(bytes.count))
            async let execution=oracleUInt(oracle,"getOperatorFee(uint256)",plan.gasLimit)
            (l1,operatorFee)=try await (dataCost,execution)
        } else {
            let padding=(32-bytes.count%32)%32
            let data=try Self.selector("getL1Fee(bytes)")+TronSendCrypto.uint256("32")+TronSendCrypto.uint256(String(bytes.count))+bytes+Data(repeating:0,count:padding)
            l1=try await Self.uint(call(oracle,"0x"+TronSendCrypto.hex(data),.string("latest")));operatorFee=0
        }
        let sum=l1.addingReportingOverflow(operatorFee)
        let reserve=sum.partialValue.multipliedReportingOverflow(by:buffer ? 2:1)
        guard !sum.overflow,!reserve.overflow,reserve.partialValue<=EVMSendPlan.maximumFee else { throw EVMSendFeeFailure.feeLimitExceeded }
        return reserve.partialValue
    }
    private func actualFee(_ receipt:SolanaJSON,gas:UInt64,price:UInt64,height:UInt64) async throws -> UInt64 {
        let execution=gas.multipliedReportingOverflow(by:price)
        var extra:UInt64=0
        if network.oracle != nil {
            extra=try Self.uint(receipt["l1Fee"])
            if network.opStack,let oracle=network.oracle {
                let op=try await oracleUInt(oracle,"getOperatorFee(uint256)",gas,Self.hex(height))
                let sum=extra.addingReportingOverflow(op);guard !sum.overflow else { throw EVMSendError.malformed };extra=sum.partialValue
            }
        }
        let total=execution.partialValue.addingReportingOverflow(extra)
        guard !execution.overflow,!total.overflow else { throw EVMSendError.malformed }
        return total.partialValue
    }
    /// Use the same pending nonce and reservation rules as signing for a swap's input token and fee asset.
    public func swapBalances(sender: String, reference: String, decimals: Int,
                             reservations: [EVMSendReservation]) async throws -> (native: String, asset: String) {
        let snapshot = try await prepareSender(sender: sender, reference: reference, decimals: decimals)
        let tag: SolanaJSON
        if network.isHyperEVM { tag = .string("latest") }
        else if let block = snapshot.block { tag = Self.hex(block.height) }
        else { throw EVMSendError.changed }
        async let mined = rpc("eth_getTransactionCount", [.string(snapshot.sender), tag])
        async let next = rpc("eth_getTransactionCount", [.string(snapshot.sender), .string(network.nonceTag)])
        let (confirmed, pending) = try await (Self.uint(mined), Self.uint(next))
        for row in reservations { try row.validate(network: network, sender: snapshot.sender) }
        let state = EVMSendPendingState(confirmedNonce: confirmed, reservations: reservations.filter { $0.lastNonce >= confirmed })
        try state.validate(network: network, sender: snapshot.sender)
        return try await spendable(sender: snapshot.sender, reference: snapshot.reference, native: snapshot.nativeBalance,
            asset: snapshot.assetBalance, state: state, confirmed: confirmed, nonce: state.nextNonce(confirmed: confirmed, pending: pending))
    }

    /// Price a later call that depends on an unmined approval. Include its own calldata-dependent L1/operator fee.
    /// Only a fresh, normally simulated plan is ever signable when this later stage is reached.
    public func deferredSwapFee(_ request: WalletConnectEVMRequest?, gasLimit: UInt64?, after approval: EVMSendPlan,
                                nonceOffset: UInt64) async throws -> UInt64 {
        guard approval.network == network,
              (1...2).contains(nonceOffset), approval.nonce <= UInt64.max - nonceOffset else { throw EVMSendError.changed }
        if request == nil {
            // CELO's native ERC-20 approval can be simulated before LI.FI releases swap
            // calldata. Only use this estimate for a chain with no calldata-priced fee.
            guard network == .celo, network.oracle == nil, let gasLimit,
                  (network.minimumGas...network.maximumGas).contains(gasLimit) else { throw EVMSendFeeFailure.invalidEstimate }
            return try approval.swapFeeBudget(quotedGasLimit: gasLimit)
        }
        guard let request, request.chainID == network.chainID, approval.sender == request.sender else { throw EVMSendError.changed }
        let limit = gasLimit ?? network.maximumGas
        guard (network.minimumGas...network.maximumGas).contains(limit) else { throw EVMSendFeeFailure.invalidEstimate }
        let execution = limit.multipliedReportingOverflow(by: approval.maxFeePerGas)
        guard !execution.overflow, execution.partialValue <= EVMSendPlan.maximumFee else { throw EVMSendFeeFailure.feeLimitExceeded }
        let envelope = EVMSendPlan(network: network, sender: request.sender, recipient: request.recipient, reference: "native",
            decimals: 18, requestedAmount: request.value, amount: request.value, assetBalance: approval.nativeBalance,
            nativeBalance: approval.nativeBalance, nonce: approval.nonce + nonceOffset, gasLimit: limit,
            maxFeePerGas: approval.maxFeePerGas, maxPriorityFeePerGas: approval.maxPriorityFeePerGas,
            blockHeight: approval.blockHeight, legacy: approval.legacy, call: request.call)
        let dataFee = try await extraFee(envelope)
        guard dataFee <= EVMSendPlan.maximumFee - execution.partialValue else { throw EVMSendFeeFailure.feeLimitExceeded }
        return execution.partialValue + dataFee
    }

    private func spendable(sender:String,reference:String,native:String,asset:String,state:EVMSendPendingState,confirmed:UInt64,nonce:UInt64) async throws -> (native:String,asset:String) {
        let reserved=try state.balances(native:native,asset:asset,reference:reference,confirmed:confirmed)
        guard nonce>confirmed,network.nonceTag=="pending" else { return reserved }
        async let pendingNative=balance(owner:sender,reference:"native",tag:.string("pending"))
        async let pendingToken:String? = reference=="native" ? nil:balance(owner:sender,reference:reference,tag:.string("pending"))
        let (observedNative,observedToken)=try await (pendingNative,pendingToken)
        return EVMSendPendingState.minimum(reserved, native: observedNative, asset: observedToken ?? observedNative)
    }
    // Router transactions have native value even when spending an ERC-20.
    // Recheck a shared input against this exact nonce snapshot in case another
    // transaction was signed after the swap screen measured its funding.
    private func checkPendingTokenSpend(_ spend: EVMSwapSpend?, sender: String, state: EVMSendPendingState,
                                        confirmed: UInt64, tag: SolanaJSON) async throws {
        guard case .token(let token, let amount) = spend,
              state.reservations.contains(where: { $0.lastNonce >= confirmed && $0.reference == token }) else { return }
        let balance = try await balance(owner: sender, reference: token, tag: tag)
        var required = try EVMSendAmount.checked(amount)
        for row in state.reservations where row.lastNonce >= confirmed && row.reference == token {
            required = try EVMSendAmount.add(required, row.amount)
        }
        guard !EVMSendAmount.less(balance, required) else { throw EVMSendError.insufficientFunds }
    }
    private func simulationTag(_ plan:EVMSendPlan)->SolanaJSON {
        .string(plan.pendingState.map{$0.confirmedNonce<plan.nonce} == true ? network.nonceTag:"latest")
    }
    private func simulate(_ plan:EVMSendPlan) async throws {
        async let estimate=rpc("eth_estimateGas",[transaction(plan),simulationTag(plan)])
        async let result=rpc("eth_call",[transaction(plan),simulationTag(plan)])
        let (used,output)=try await (estimate,result)
        guard try Self.uint(used)<=plan.gasLimit else { throw EVMSendFeeFailure.gasLimitTooLow }
        guard let raw=output.string,raw.hasPrefix("0x") else { throw EVMSendError.malformed }
        let tokenCall = plan.call.map { ["095ea7b3","a9059cbb","23b872dd"].contains(TronSendCrypto.hex($0.bytes.prefix(4))) } ?? false
        if plan.reference != "native" || plan.removal?.kind == .token || tokenCall,raw != "0x" {
            guard raw.count==66,try Self.quantity(output)=="1" else { throw EVMSendError.simulationFailed }
        }
    }
    public func preflight(_ plan:EVMSendPlan) async throws {
        if plan.multisig != nil { try await preflightMultisig(plan); return }
        try plan.validate();guard plan.network==network else { throw EVMSendError.wrongNetwork }
        // Simulation and rollup-fee checks use the reviewed plan, independent
        // of the fresh nonce/balance snapshot. Keep the provider concurrency cap.
        async let simulation:Void=simulate(plan)
        async let extra=extraFee(plan,buffer:false)
        if let removal=plan.removal {
            guard try await permissionState(owner:plan.sender,removal:removal)==removal.expected else { throw EVMSendError.changed }
        }
        let head=try await block(.string("latest")),height=try Self.uint(head["number"])
        guard height>=plan.blockHeight,let hash=head["hash"].string,AnkrQuantity.hash(hash) else { throw EVMSendError.changed }
        let tag=network.isHyperEVM ? SolanaJSON.string("latest"):Self.hex(height)
        async let nonceWork=rpc("eth_getTransactionCount",[.string(plan.sender),.string(network.nonceTag)])
        async let latestNonceWork=rpc("eth_getTransactionCount",[.string(plan.sender),tag])
        async let nativeWork=balance(owner:plan.sender,reference:"native",tag:tag)
        async let assetWork:String? = plan.reference == "native" ? nil:balance(owner:plan.sender,reference:plan.reference,tag:tag)
        async let decimalsWork=decimals(plan.reference,tag:tag)
        let (nonceJSON,latestNonce,confirmedNative,confirmedAsset,decimals)=try await (nonceWork,latestNonceWork,nativeWork,assetWork,decimalsWork)
        let confirmed=try Self.uint(latestNonce),pending=try Self.uint(nonceJSON)
        let state=plan.pendingState ?? EVMSendPendingState(confirmedNonce:plan.nonce,reservations:[])
        guard try state.nextNonce(confirmed:confirmed,pending:pending)==plan.nonce else { throw EVMSendError.changed }
        let (native,asset)=try await spendable(sender:plan.sender,reference:plan.reference,native:confirmedNative,asset:confirmedAsset ?? confirmedNative,state:state,confirmed:confirmed,nonce:plan.nonce)
        try await checkPendingTokenSpend(plan.swapSpend, sender: plan.sender, state: state, confirmed: confirmed, tag: tag)
        guard decimals==plan.decimals else { throw EVMSendError.metadataChanged }
        guard !EVMSendAmount.less(native,String(plan.fee)) else { throw SendFeeFundingError.insufficientNativeBalance }
        guard !EVMSendAmount.less(asset,plan.amount),
              (try plan.reference != "native" || !EVMSendAmount.less(native,EVMSendAmount.add(plan.amount,String(plan.fee)))) else { throw EVMSendError.insufficientFunds }
        let currentExtra=try await extra
        guard currentExtra<=plan.extraFee else { throw EVMSendError.changed }
        try await simulation
        guard try await block(Self.hex(height))["hash"].string==hash else { throw EVMSendError.changed }
    }
    public func submit(_ signed:EVMSignedSend,plan:EVMSendPlan,reconcileFirst:Bool = true) async throws -> EVMSendReceipt {
        if plan.multisig != nil { return try await submitMultisig(signed, plan: plan, reconcileFirst: reconcileFirst) }
        guard plan.network==network else { throw EVMSendError.wrongNetwork };try EVMSendCrypto.verify(signed,plan:plan)
        // No re-signing or nonce advancement after an ambiguous send.
        if reconcileFirst {
            let current=try await status(signed,plan:plan)
            if current.outcome != .unknown { return current }
        } else { try plan.validate() } // Only a fresh, authorized, journaled send may bypass recovery reads.
        let transaction = "0x"+TronSendCrypto.hex(signed.bytes)
        do {
            let result = try await DiagnosticHTTP.$submittedEVMBroadcast.withValue(.init(transaction:transaction,chainID:network.chainID)) {
                try await rpc("eth_sendRawTransaction",[.string(transaction)])
            }
            guard result.string?.lowercased()==signed.hash else { throw EVMSendError.changed }
            return .init(hash:signed.hash,outcome:.accepted)
        } catch EVMDuplicateBroadcast.reconcile(let code) {
            // A duplicate acknowledgement is not confirmation. Verify the exact
            // signed hash, sender, recipient, nonce, value, calldata and fees.
            // Never re-sign, advance the nonce or submit a second time here.
            do {
                try Task.checkCancellation()
                let current = try await status(signed,plan:plan)
                guard current.outcome != .unknown else { throw EVMSendError.rpc(code) }
                return current
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                OathDiagnostics.record(DiagnosticFailure("Already-known broadcast could not be reconciled", cause:error),
                    component:"evm_send",operation:"broadcast_reconciliation",context:["chain":network.rawValue,"stage":"broadcast","rpc_code":String(code)])
                throw error
            }
        } catch {
            if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            // A transport failure may arrive after the node accepted the bytes.
            // Reconcile the exact signed payment once; never sign or broadcast
            // again here. Explicit RPC rejections retain their original handling.
            let uncertainReply: Bool
            switch error {
            case EVMSendError.transport, EVMSendError.http, EVMSendError.malformed, AnkrError.transport:
                uncertainReply = true
            default:
                uncertainReply = error is URLError || error is DecodingError
            }
            guard uncertainReply else { throw error }
            let broadcastError = error
            do {
                let current = try await status(signed,plan:plan)
                if current.outcome != .unknown { return current }
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                OathDiagnostics.record(error,component:"evm_send",operation:"broadcast_reconciliation",context:["chain":network.rawValue,"stage":"broadcast"])
            }
            throw broadcastError
        }
    }
    private func receiptLookup(_ hash:String) async -> Result<SolanaJSON,Error> {
        do { return .success(try await rpc("eth_getTransactionReceipt",[.string(hash)])) }
        catch {
            OathDiagnostics.record(error,component:"evm_send",operation:"receipt_lookup",context:["chain":network.rawValue,"stage":"receipt"])
            return .failure(error)
        }
    }
    public func status(_ signed:EVMSignedSend,plan:EVMSendPlan) async throws -> EVMSendReceipt {
        if plan.multisig != nil { return try await statusMultisig(signed, plan: plan) }
        guard plan.network==network else { throw EVMSendError.wrongNetwork };try EVMSendCrypto.verify(signed,plan:plan)
        async let receiptWork=receiptLookup(signed.hash)
        async let transactionWork=rpc("eth_getTransactionByHash",[.string(signed.hash)])
        let (receiptResult,tx)=try await (receiptWork,transactionWork)
        try Task.checkCancellation()
        if !tx.isNull { try matches(tx,signed:signed,plan:plan) }
        let receipt: SolanaJSON
        switch receiptResult {
        case .success(let value): receipt=value
        case .failure(let error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            // Receipt availability determines confirmation, not acceptance.
            guard !tx.isNull else { throw error }
            return .init(hash:signed.hash,outcome:.accepted)
        }
        if !receipt.isNull {
            guard !tx.isNull else { return .init(hash:signed.hash,outcome:.unknown) }
            return try await settled(receipt,tx:tx,signed:signed,plan:plan)
        }
        // A mempool entry is acceptance, never confirmation. Even after provider
        // eviction an EVM signature has no time expiry, so keep its reservation.
        if network.isHyperEVM { return .init(hash:signed.hash,outcome:tx.isNull ? .unknown:.accepted) }
        do {
            let final=try await block(.string(network.finalityTag)),height=try Self.uint(final["number"])
            let consumed=try await Self.uint(rpc("eth_getTransactionCount",[.string(plan.sender),Self.hex(height)]))
            if consumed>plan.nonce {
                return try await replacement(signed,plan:plan,through:height)
            }
        } catch {
            if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            OathDiagnostics.record(error,component:"evm_send",operation:"replacement_lookup",context:["chain":network.rawValue,"stage":"receipt"])
            // A stale mempool entry may have a finalized replacement. Keep
            // checking it, but an unavailable check cannot erase acceptance.
            guard !tx.isNull else { throw error }
        }
        return .init(hash:signed.hash,outcome:tx.isNull ? .unknown:.accepted)
    }
    private func matches(_ tx:SolanaJSON,signed:EVMSignedSend,plan:EVMSendPlan) throws {
        guard tx["hash"].string?.lowercased()==signed.hash,tx["from"].string?.lowercased()==plan.sender,
              tx["to"].string?.lowercased()==plan.receiver,try Self.uint(tx["chainId"])==network.chainID,
              try Self.uint(tx["type"])==(plan.legacy ? 0:plan.removal?.kind == .delegation ? 4:2),try Self.uint(tx["nonce"])==plan.nonce,try Self.uint(tx["gas"])==plan.gasLimit,
              try Self.uint(tx[plan.legacy ? "gasPrice":"maxFeePerGas"])==plan.maxFeePerGas,
              (try plan.legacy || Self.uint(tx["maxPriorityFeePerGas"])==plan.maxPriorityFeePerGas),
              try Self.quantity(tx["value"])==plan.value,tx["input"].string?.lowercased()=="0x"+TronSendCrypto.hex(try EVMSendCrypto.data(plan)) else { throw EVMSendError.changed }
    }
    private func settled(_ receipt:SolanaJSON,tx:SolanaJSON,signed:EVMSignedSend,plan:EVMSendPlan) async throws -> EVMSendReceipt {
        let height=try Self.uint(receipt["blockNumber"])
        guard receipt["transactionHash"].string?.lowercased()==signed.hash,receipt["from"].string?.lowercased()==plan.sender,
              receipt["to"].string?.lowercased()==plan.receiver,let hash=receipt["blockHash"].string,AnkrQuantity.hash(hash) else { throw EVMSendError.changed }
        // The two RPC reads overlap: the exact signed transaction can still be
        // pending when read just before its receipt becomes available. Keep it
        // accepted, without inclusion/fees/finality, until the next status read
        // supplies consistent mined evidence. Missing or partial fields are not
        // the explicit-null pending representation and must still fail below.
        if case .object(let transaction) = tx,
           transaction["blockHash"] == .null, transaction["blockNumber"] == .null {
            return .init(hash:signed.hash,outcome:.accepted)
        }
        guard tx["blockHash"].string==hash,try Self.uint(tx["blockNumber"])==height else { throw EVMSendError.changed }
        async let blockWork=block(Self.hex(height))
        async let finalWork = OathDiagnostics.attemptOptional("evm_receipt_finality", body: {
            try await Self.uint(self.block(.string(self.network.finalityTag))["number"])
        })
        async let headWork=block(.string("latest"))
        let (included,final,head)=try await (blockWork,finalWork,headWork)
        try Task.checkCancellation()
        // The receipt index may be ahead of the canonical block reader. A
        // missing block or lagging tip provides no inclusion or fee evidence.
        if try included.isNull || Self.uint(head["number"]) < height {
            return .init(hash:signed.hash,outcome:.accepted)
        }
        guard let canonicalHash=included["hash"].string,AnkrQuantity.hash(canonicalHash),
              try Self.uint(included["number"])==height else { throw EVMSendError.changed }
        // A valid block replacing this receipt's block is a reorg, not failure.
        guard canonicalHash==hash else { return .init(hash:signed.hash,outcome:.accepted) }
        let gas=try Self.uint(receipt["gasUsed"]),price=try Self.uint(receipt["effectiveGasPrice"]),status=try Self.uint(receipt["status"])
        // Lotus reports total charged FIL divided by gas used. The tip is
        // charged on gas limit, so this rounded price can exceed the fee cap.
        guard gas<=plan.gasLimit,(network.isFilecoin || price<=plan.maxFeePerGas),(status<=1 || (network.isIoTeX && ((100...116).contains(status) || (200...215).contains(status)))) else { throw EVMSendError.malformed }
        let fee: UInt64
        if network.isFilecoin {
            fee = try FilecoinSendFee.actual(gasUsed:gas,gasLimit:plan.gasLimit,
                baseFee:Self.uint(included["baseFeePerGas"]),feeCap:plan.maxFeePerGas,premium:plan.legacy ? plan.maxFeePerGas:plan.maxPriorityFeePerGas)
            guard gas == 0 ? price == 0 : fee / gas == price else { throw EVMSendError.changed }
        } else { fee = try await actualFee(receipt,gas:gas,price:price,height:height) }
        let success=status==1
        if !success, network.isSei || network.isZeroG || network.isIoTeX {
            OathDiagnostics.record(EVMSendError.execution, component:"evm_send", operation:"receipt_status", context:["chain":network.rawValue,"stage":"receipt"])
        }
        var delivered:String?
        if success,plan.reference != "native" {
            guard let logs=receipt["logs"].array,logs.count<=10_000 else { throw EVMSendError.malformed }
            let from="0x"+String(repeating:"0",count:24)+plan.sender.dropFirst(2),to="0x"+String(repeating:"0",count:24)+plan.recipient.dropFirst(2)
            var transferred="0"
            for log in logs where log["address"].string?.lowercased()==plan.reference {
                if let topics=log["topics"].array,topics.map({$0.string?.lowercased()})==[EVMSendIdentity.transferTopic,from,to] {
                    transferred=try EVMSendAmount.add(transferred,Self.quantity(log["data"]))
                }
            }
            delivered=transferred
            if transferred != plan.amount {
                OathDiagnostics.record(EVMSendError.execution,component:"evm_send",operation:"verify_token_delivery",context:["chain":network.rawValue,"stage":"receipt"])
            }
        }
        if final.map({ $0 >= height }) != true {
            return .init(hash:signed.hash,outcome:.accepted,inclusion:.init(succeeded:success,
                blockHash:hash,fee:fee,height:height,timestamp:Double(try Self.uint(included["timestamp"])),deliveredAmount:delivered))
        }
        return .init(hash:signed.hash,outcome:success ? .confirmed:.failed,fee:fee,height:height,timestamp:Double(try Self.uint(included["timestamp"])),deliveredAmount:delivered)
    }
    private func replacement(_ signed:EVMSignedSend,plan:EVMSendPlan,through:UInt64) async throws -> EVMSendReceipt {
        guard through>=plan.blockHeight else { throw EVMSendError.changed }
        var low=plan.blockHeight,high=through
        // Find the first finalized block where this nonce was consumed. Bounded
        // binary search, never scan the entire chain or infer cancellation by age.
        for _ in 0..<63 {
            if low>=high { break };let mid=low+(high-low)/2
            // Filecoin epochs can contain no block. Resolve those gaps before
            // querying state; a null round is not proof of a missing payment.
            let stateHeight=try await replacementStateHeight(mid)
            let nonce=try await Self.uint(rpc("eth_getTransactionCount",[.string(plan.sender),Self.hex(stateHeight)]))
            if nonce>plan.nonce { high=mid } else { low=mid+1 }
        }
        let candidate=try await block(Self.hex(low),full:true)
        guard let rows=candidate["transactions"].array,rows.count<=100_000 else { throw EVMSendError.malformed }
        for tx in rows where tx["from"].string?.lowercased()==plan.sender {
            if try Self.uint(tx["nonce"])==plan.nonce {
                guard let hash=tx["hash"].string?.lowercased(),AnkrQuantity.hash(hash) else { throw EVMSendError.malformed }
                if hash==signed.hash { return .init(hash:signed.hash,outcome:.accepted) }
                let cancelled=try tx["to"].string?.lowercased()==plan.sender && Self.quantity(tx["value"])=="0" && tx["input"].string=="0x"
                return .init(hash:signed.hash,outcome:cancelled ? .cancelled:.replaced,replacementHash:hash)
            }
        }
        // An incomplete/pruned provider cannot prove replacement.
        throw EVMSendError.malformed
    }
    private func replacementStateHeight(_ height:UInt64) async throws -> UInt64 {
        guard network.isFilecoin else { return height }
        let tipset=try await rpc("Filecoin.ChainGetTipSetByHeight",[.number(String(height)),.array([])])
        guard let resolved=tipset["Height"].integer,resolved<=height,
              let cids=tipset["Cids"].array,!cids.isEmpty else { throw EVMSendError.malformed }
        return resolved
    }
}

extension EVMSendClient {
    public func permissionState(owner:String,removal r:EVMPermissionRemoval,atBlock:UInt64?=nil) async throws -> String {
        let owner=try EVMSendIdentity.address(owner),tag=atBlock.map(Self.hex) ?? .string("latest")
        guard try EVMSendIdentity.address(r.contract)==r.contract,try EVMSendIdentity.address(r.spender)==r.spender else { throw PermissionError.malformed }
        let data:Data
        switch r.kind {
        case .delegation: guard r.contract==owner else {throw PermissionError.changed};return try await accountDelegation(owner:owner,atBlock:atBlock) ?? EVMPermissionRemoval.zero
        case .token: data=try EVMPermissionRemoval.selector("allowance(address,address)")+EVMPermissionRemoval.word(owner)+EVMPermissionRemoval.word(r.spender)
        case .collection: data=try EVMPermissionRemoval.selector("isApprovedForAll(address,address)")+EVMPermissionRemoval.word(owner)+EVMPermissionRemoval.word(r.spender)
        case .collectible:
            guard let id=r.tokenID else { throw PermissionError.malformed }
            let ownerData=try EVMPermissionRemoval.selector("ownerOf(uint256)")+TronSendCrypto.uint256(id)
            let actual=try await call(r.contract,"0x"+TronSendCrypto.hex(ownerData),tag)
            guard actual.string?.lowercased()=="0x"+TronSendCrypto.hex(try EVMPermissionRemoval.word(owner)) else { return EVMPermissionRemoval.zero }
            data=try EVMPermissionRemoval.selector("getApproved(uint256)")+TronSendCrypto.uint256(id)
        case .permit2,.permit2Nonce:
            guard r.contract==EVMPermissionRemoval.permit2,let token=r.tokenID else { throw PermissionError.malformed }
            data=try EVMPermissionRemoval.selector("allowance(address,address,address)")+EVMPermissionRemoval.word(owner)+EVMPermissionRemoval.word(token)+EVMPermissionRemoval.word(r.spender)
        }
        guard let raw=try await call(r.contract,"0x"+TronSendCrypto.hex(data),tag).string,
              raw.hasPrefix("0x") else { throw PermissionError.malformed }
        let bytes=try TronIdentity.hex(raw)
        if r.kind == .permit2 || r.kind == .permit2Nonce {
            guard bytes.count==96,bytes.prefix(12).allSatisfy({$0==0}),
                  bytes[32..<58].allSatisfy({$0==0}),bytes[64..<90].allSatisfy({$0==0}) else { throw PermissionError.malformed }
            return try stride(from:0,to:96,by:32).map { try AnkrQuantity.decimal("0x"+TronSendCrypto.hex(bytes[$0..<$0+32])) }.joined(separator:":")
        }
        guard bytes.count==32 else { throw PermissionError.malformed }
        if r.kind == .collectible { guard bytes.prefix(12).allSatisfy({$0==0}) else { throw PermissionError.malformed };return "0x"+TronSendCrypto.hex(bytes.suffix(20)) }
        let n=try AnkrQuantity.decimal(raw)
        if r.kind == .collection && n != "0" && n != "1" { throw PermissionError.malformed }
        return n
    }
    public func permissionRemoved(owner:String,removal:EVMPermissionRemoval,atBlock:UInt64?=nil) async throws -> Bool {
        let state=try await permissionState(owner:owner,removal:removal,atBlock:atBlock)
        switch removal.kind {
        case .delegation: return state==EVMPermissionRemoval.zero
        case .collectible: return state != removal.spender
        case .permit2: return state.split(separator:":").first == "0"
        case .permit2Nonce:
            guard let nonce=UInt64(state.split(separator:":").last ?? ""),let previous=UInt64(removal.expected.split(separator:":").last ?? "") else { throw PermissionError.malformed }
            return nonce>previous
        default:return state=="0"
        }
    }
    public func accountDelegation(owner:String,atBlock:UInt64?=nil) async throws -> String? {
        let owner=try EVMSendIdentity.address(owner)
        guard let raw=try await rpc("eth_getCode",[.string(owner),atBlock.map(Self.hex) ?? .string("latest")]).string else { throw PermissionError.malformed }
        let bytes=try TronIdentity.hex(raw)
        if bytes.count==23,bytes.prefix(3)==Data([0xef,1,0]) { return "0x"+TronSendCrypto.hex(bytes.suffix(20)) }
        return nil // A non-delegated EOA, or an ordinary contract, has no EIP-7702 delegation.
    }
}
