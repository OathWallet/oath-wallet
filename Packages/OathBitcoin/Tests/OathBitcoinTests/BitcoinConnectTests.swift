import Foundation
import XCTest
@testable import OathBitcoin

protocol BitcoinConnectFixture {}

extension BitcoinConnectFixture {
    // Published, deterministic test material. Never used on mainnet.
    var seed: Data { Data(0..<32) }
    func address(_ type: BitcoinAddressType = .nativeSegwit, change: UInt32 = 0, index: UInt32 = 0) throws -> BitcoinDerivedAddress {
        let branch = try BitcoinKeys.wallet(seed: seed).branches.first { $0.type == type && $0.change == change }!
        return try BitcoinKeys.addresses(branch: branch, range: index..<(index + 1))[0]
    }
    func coin(_ value: Int64, type: BitcoinAddressType = .nativeSegwit, index: UInt32 = 0,
              change: UInt32 = 0, compressed: Bool = true) throws -> BitcoinSendCoin {
        let a = try compressed ? address(type, change: change, index: index) : BitcoinKeys.addresses(
            branch: BitcoinKeys.singleKey(bytes: Data(repeating: 0, count: 31) + Data([1]), compressed: false).branches[0], range: 0..<1)[0]
        // Synthetic funding transaction for pure signing tests; Core tests below
        // use real mined/funded transactions instead.
        var raw = BitcoinWire.little(UInt32(2)) + Data([1]) + Data(repeating: 1, count: 32)
        raw += BitcoinWire.little(index) + Data([0]) + BitcoinWire.little(UInt32.max) + Data([1])
        raw += BitcoinWire.little(UInt64(value)) + BitcoinWire.vector(Data(hex: a.script)!)
        raw += BitcoinWire.little(UInt32(0))
        return .init(accountID: "test", txid: try BitcoinTransactions.txid(raw), vout: 0, value: value,
                     address: a, previousTransaction: raw, compressed: compressed)
    }

    func request(_ method: String = "sendTransfer", network: BitcoinConnectNetwork = .signet, extra: [String:Any] = [:]) throws -> BitcoinConnectRequest {
        let account = try network.address(mainnetAddress: address().address)
        var params: [String:Any] = ["account":account]
        if method == "sendTransfer" {
            params["recipientAddress"] = try network.address(mainnetAddress: address(index:12).address)
            params["amount"] = "10000"
        }
        params.merge(extra) { _, new in new }
        return try .init(method:method,chain:network.chain,account:account,params:JSONSerialization.data(withJSONObject:params))
    }
    func plan(_ coins: [BitcoinSendCoin], request: BitcoinConnectRequest? = nil) throws -> BitcoinConnectPlan {
        let request = try request ?? self.request()
        let change = try address(change:1)
        let (psbt,inputs) = try BitcoinConnectClient.transfer(request,coins:coins.map { .init(txid:$0.txid,vout:UInt32($0.vout),value:UInt64($0.value),address:$0.address) },change:change,rate:2)
        return try BitcoinConnectSigning.review(request:request,psbt:psbt,inputs:inputs,addresses:coins.map(\.address)+[change],previous:Dictionary(uniqueKeysWithValues:coins.map { ($0.txid,$0.previousTransaction) }))
    }
}

final class BitcoinConnectTests: XCTestCase, BitcoinConnectFixture {
    func testPayoutChecksExactTransactionOutputsAndConfirmedInclusion() async throws {
        let funding = try coin(12_345), raw = funding.previousTransaction, hash = funding.txid, recipient = funding.address.address
        func client(confirmed: Bool, bytes: Data) -> BitcoinConnectClient {
            BitcoinConnectClient(transport: { request, _ in
                XCTAssertNil(request.httpBody)
                XCTAssertTrue(request.url!.path.contains(hash))
                return request.url!.lastPathComponent == "raw" ? bytes : Data("{\"confirmed\":\(confirmed)}".utf8)
            })
        }
        let accepted = try await client(confirmed: false, bytes: raw).confirmedSwapPayout(hash: hash, recipient: recipient, amount: "12345")
        XCTAssertFalse(accepted)
        let paid = try await client(confirmed: true, bytes: raw).confirmedSwapPayout(hash: hash, recipient: recipient, amount: "12345")
        XCTAssertTrue(paid)
        let wrongAmount = try await client(confirmed: true, bytes: raw).confirmedSwapPayout(hash: hash, recipient: recipient, amount: "12344")
        XCTAssertFalse(wrongAmount)
        let wrongOwner = try await client(confirmed: true, bytes: raw).confirmedSwapPayout(hash: hash, recipient: address(index: 1).address, amount: "12345")
        XCTAssertFalse(wrongOwner)
        do {
            _ = try await client(confirmed: true, bytes: coin(12_346).previousTransaction).confirmedSwapPayout(hash: hash, recipient: recipient, amount: "12345")
            XCTFail("Different transaction bytes accepted")
        } catch BitcoinConnectError.wrongInput { }
    }

    func testQuotedBitcoinFeeCanOnlyRoundUpToAnExactRelayDustOutput() throws {
        let base = try plan([coin(200_000)])
        let witness = Data([0, 20]) + Data(repeating: 3, count: 20)
        func split(feeOutput: UInt64, payment: UInt64, owned: Bool = false) -> BitcoinConnectPlan {
            let outputs = [BitcoinConnectOutput(address: "fee", script: witness, value: feeOutput, owned: owned),
                           BitcoinConnectOutput(address: "deposit", script: witness, value: payment, owned: false)]
            return BitcoinConnectPlan(request: base.request, psbt: base.psbt, inputs: base.inputs, ownedInputs: base.ownedInputs,
                                      reviewedAddresses: base.reviewedAddresses, outputs: outputs, fee: 1606,
                                      debit: payment + feeOutput + 1606, createdAt: base.createdAt)
        }
        let exact = split(feeOutput: 294, payment: 99_750)
        XCTAssertEqual(try exact.swapFeeTopUp(input: 100_000, extra: 0, includedFee: 250), 44)
        XCTAssertThrowsError(try exact.swapFeeTopUp(input: 100_000, extra: 0, includedFee: nil))
        XCTAssertThrowsError(try split(feeOutput: 295, payment: 99_750).swapFeeTopUp(input: 100_000, extra: 0, includedFee: 250))
        XCTAssertThrowsError(try split(feeOutput: 294, payment: 99_751).swapFeeTopUp(input: 100_000, extra: 0, includedFee: 250))
        XCTAssertThrowsError(try split(feeOutput: 294, payment: 99_750, owned: true).swapFeeTopUp(input: 100_000, extra: 0, includedFee: 250))
        XCTAssertEqual(try split(feeOutput: 300, payment: 99_700).swapFeeTopUp(input: 100_000, extra: 0, includedFee: nil), 0)
    }

    func testSwapUsesReceivingAndChangeInputsWithTheirOwnSigningPaths() throws {
        for type in BitcoinAddressType.allCases {
            let receiving = try coin(16_473), change = try coin(21_832, type: type, index: 3, change: 1)
            let transfer = try plan([receiving, change], request: request(network: .mainnet, extra: ["amount": "33400"]))
            let previous = [receiving.txid: receiving.previousTransaction, change.txid: change.previousTransaction]
            let source = receiving.address.address + ";" + change.address.address
            let selected = try BitcoinConnectSigning.swapSourceAddresses(source, addresses: transfer.reviewedAddresses)
            let inputs = try BitcoinConnectSigning.swapInputs(psbt: transfer.psbt, addresses: selected, previous: previous, network: .mainnet)
            XCTAssertEqual(Set(inputs.map(\.address)), Set([receiving.address.address, change.address.address]))
            XCTAssertTrue(inputs.allSatisfy { $0.sighashTypes == [1] })
            func review(_ signingInputs: [BitcoinConnectRequest.Input]) throws -> BitcoinConnectPlan {
                struct Parameters: Encodable {
                    let account, psbt: String
                    let signInputs: [BitcoinConnectRequest.Input]
                    let broadcast = true
                }
                let request = try BitcoinConnectRequest(method: "signPsbt", chain: BitcoinConnectNetwork.mainnet.chain,
                    account: receiving.address.address, params: JSONEncoder().encode(Parameters(account: receiving.address.address,
                        psbt: transfer.psbt, signInputs: signingInputs)))
                return try BitcoinConnectSigning.review(request: request, psbt: transfer.psbt, inputs: signingInputs,
                    addresses: transfer.reviewedAddresses, previous: previous)
            }
            // The old single-owner mapping fails even though the account has 38,305 sats.
            XCTAssertThrowsError(try review(inputs.map { .init(address: receiving.address.address, index: $0.index, sighashTypes: [1]) }))
            let reviewed = try review(inputs)
            XCTAssertEqual(reviewed.debit - reviewed.fee, 33_400)
            let signed = try BitcoinConnectSigning.sign(reviewed, source: .seed(seed, account: 0))
            try BitcoinConnectSigning.verify(signed, plan: reviewed)
            XCTAssertNotNil(signed.txid)
            XCTAssertEqual(try BitcoinConnectPSBT(signed.psbt).transaction.serialize(), try BitcoinConnectPSBT(transfer.psbt).transaction.serialize())
            XCTAssertThrowsError(try BitcoinConnectSigning.swapInputs(psbt: transfer.psbt, addresses: [receiving.address], previous: previous, network: .mainnet))
            var wrongParent = previous
            wrongParent[change.txid] = receiving.previousTransaction
            XCTAssertThrowsError(try BitcoinConnectSigning.swapInputs(psbt: transfer.psbt, addresses: selected, previous: wrongParent, network: .mainnet))
        }
    }

    func testSwapSourcePoolRejectsMissingForeignAndDuplicateAddresses() throws {
        let own = try address(), change = try address(change: 1), foreign = try address(index: 10)
        for source in ["", own.address + ";", own.address + ";" + own.address, own.address + ";" + foreign.address] {
            XCTAssertThrowsError(try BitcoinConnectSigning.swapSourceAddresses(source, addresses: [own, change]))
        }
        let sources = try BitcoinConnectSigning.swapSourceAddresses(own.address + ";" + change.address, addresses: [change, own, own])
        XCTAssertEqual(sources, [own, change])
    }

    func testCoinReadIncludesFundedChangeAndReceivingAddresses() async throws {
        let receiving = try address(index: 7), change = try address(change: 1, index: 4)
        let firstHash = String(repeating: "12", count: 32), secondHash = String(repeating: "34", count: 32)
        let client = BitcoinConnectClient(transport: { request, _ in
            XCTAssertNil(request.httpBody)
            let path = request.url!.path
            let value: UInt64, hash: String
            if path == "/api/address/\(receiving.address)/utxo" { value = 16_473; hash = firstHash }
            else if path == "/api/address/\(change.address)/utxo" { value = 21_832; hash = secondHash }
            else { throw BitcoinConnectError.wrongAccount }
            return try JSONSerialization.data(withJSONObject: [["txid": hash, "vout": 0, "value": value]])
        })
        let sources = try BitcoinConnectSigning.swapSourceAddresses(receiving.address + ";" + change.address, addresses: [receiving, change])
        let coins = try await client.coins(addresses: sources + [receiving], network: .mainnet)
        XCTAssertEqual(coins.count, 2)
        XCTAssertEqual(coins.reduce(UInt64(0)) { $0 + $1.value }, 38_305)
        XCTAssertEqual(Set(coins.map { $0.address.address }), [receiving.address, change.address])
    }

    func testAllAddressTypesAndNetworks() throws {
        for network in BitcoinConnectNetwork.allCases {
            for type in BitcoinAddressType.allCases {
                for change: UInt32 in [0,1] {
                    let p = try plan([coin(20000,type:type,change:change)],request:request(network:network))
                    let signed = try BitcoinConnectSigning.sign(p,source:.seed(seed,account:0))
                    try BitcoinConnectSigning.verify(signed,plan:p)
                    XCTAssertEqual(signed.txid,try BitcoinTransactions.txid(signed.raw!))
                    XCTAssertEqual(p.outputs[0].value,10000)
                    XCTAssertEqual(p.outputs.reduce(0) { $0+$1.value }+p.fee,20000)
                }
            }
        }
    }
    func testMalformedAndWrongNetworkRequests() throws {
        for amount in ["-1","0","1.2","1e4","2100000000000001"] { XCTAssertThrowsError(try request(extra:["amount":amount])) }
        XCTAssertThrowsError(try request(extra:["recipientAddress":address().address]))
        XCTAssertThrowsError(try request(extra:["memo":"zz"]))
        XCTAssertThrowsError(try request(extra:["memo":String(repeating:"ab",count:81)]))
        XCTAssertThrowsError(try request(extra:["account":"other"]))
    }
    func testUncompressedLegacyImportHasEnoughFeeSpace() throws {
        let p = try plan([coin(20000,type:.legacy,compressed:false)])
        let key = Data(repeating:0,count:31) + Data([1])
        let signed = try BitcoinConnectSigning.sign(p,source:.single(key,compressed:false))
        try BitcoinConnectSigning.verify(signed,plan:p)
        XCTAssertGreaterThanOrEqual(p.fee,UInt64(signed.raw!.count) * 2)
    }
    func testDecodedRequestsRetainParameterBounds() throws {
        let original = try request()
        for (field,value) in [("memo",String(repeating:"ab",count:300)),("amount",String(UInt64.max))] {
            var json = try JSONSerialization.jsonObject(with:JSONEncoder().encode(original)) as! [String:Any]
            json[field] = value
            let decoded = try JSONDecoder().decode(BitcoinConnectRequest.self,from:JSONSerialization.data(withJSONObject:json))
            XCTAssertThrowsError(try BitcoinConnectClient.transfer(decoded,coins:[],change:address(change:1),rate:1))
        }
    }
    func testAccountAuthorizationAcceptsStoredAndNegotiatedEncodings() throws {
        for type in BitcoinAddressType.allCases {
            let stored = try address(type).address, other = try address(type,index:1).address
            for network in BitcoinConnectNetwork.allCases {
                let negotiated = try network.address(mainnetAddress:stored)
                XCTAssertTrue(network.matchesAccount(stored,negotiated))
                XCTAssertTrue(network.matchesAccount(negotiated,negotiated))
                XCTAssertFalse(network.matchesAccount(other,negotiated))
                if network != .mainnet {
                    XCTAssertFalse(BitcoinConnectNetwork.mainnet.matchesAccount(stored,negotiated))
                }
            }
        }
    }
    func testParentsSighashesAndFinalizedInputsAreValidated() throws {
        let c = try coin(20000), transfer = try plan([c])
        let own = try BitcoinConnectNetwork.signet.address(mainnetAddress:c.address.address)
        func review(_ value: BitcoinConnectPSBT, selected: Int = 0) throws {
            let req = try request("signPsbt",extra:["psbt":value.encoded,"signInputs":[["address":own,"index":selected]]])
            _ = try BitcoinConnectSigning.review(request:req,psbt:value.encoded,inputs:req.signInputs!,addresses:transfer.reviewedAddresses,previous:[c.txid:c.previousTransaction])
        }
        var parsed = try BitcoinConnectPSBT(transfer.psbt)
        parsed.set(1,BitcoinWire.little(UInt64(90000)) + BitcoinWire.vector(Data(hex:c.address.script)!),input:0)
        XCTAssertThrowsError(try review(parsed))
        parsed = try BitcoinConnectPSBT(transfer.psbt); parsed.set(3,BitcoinWire.little(UInt32(0x81)),input:0)
        XCTAssertThrowsError(try review(parsed))
        parsed = try BitcoinConnectPSBT(transfer.psbt); parsed.set(7,Data([0]),input:0)
        XCTAssertThrowsError(try review(parsed))
        parsed = try BitcoinConnectPSBT(transfer.psbt)
        XCTAssertThrowsError(try review(parsed,selected:1))
        XCTAssertThrowsError(try BitcoinConnectSigning.review(request:transfer.request,psbt:transfer.psbt,inputs:transfer.inputs,
            addresses:transfer.reviewedAddresses,previous:[c.txid:Data([0])]))
    }
    func testMixedInputPSBTPreservesUnrequestedInputs() throws {
        let first = try coin(7000,index:0), foreign = try coin(7000,index:1)
        let transfer = try plan([first,foreign])
        let input = transfer.inputs.first { $0.address == (try? BitcoinConnectNetwork.signet.address(mainnetAddress:first.address.address)) }!
        let req = try request("signPsbt",extra:["psbt":transfer.psbt,"signInputs":[["address":input.address,"index":input.index]]])
        let reviewed = try BitcoinConnectSigning.review(request:req,psbt:transfer.psbt,inputs:req.signInputs!,addresses:[first.address,try address(change:1)],
            previous:[first.txid:first.previousTransaction,foreign.txid:foreign.previousTransaction])
        let signed = try BitcoinConnectSigning.sign(reviewed,source:.seed(seed,account:0))
        let original = try BitcoinConnectPSBT(reviewed.psbt), result = try BitcoinConnectPSBT(signed.psbt)
        let unrequested = input.index == 0 ? 1 : 0
        XCTAssertEqual(original.maps[unrequested + 1],result.maps[unrequested + 1])
        try BitcoinConnectSigning.verify(signed,plan:reviewed)
        XCTAssertNil(result.field(7,input:unrequested)); XCTAssertNil(result.field(8,input:unrequested))
    }
    func testMemoMustMatchReviewedRequestAndUnsignedPacketsCannotPassVerification() throws {
        let memo = Data("Oath 🌍".utf8).map { String(format:"%02x",$0) }.joined()
        let p = try plan([coin(20000)],request:request(extra:["memo":memo]))
        let signed = try BitcoinConnectSigning.sign(p,source:.seed(seed,account:0))
        try BitcoinConnectSigning.verify(signed,plan:p)
        XCTAssertEqual(p.outputs.last?.dataOutput?.message,"Oath 🌍")
        var json = try JSONSerialization.jsonObject(with:JSONEncoder().encode(p)) as! [String:Any]
        var req = json["request"] as! [String:Any]; req["memo"] = "6162"; json["request"] = req
        let edited = try JSONDecoder().decode(BitcoinConnectPlan.self,from:JSONSerialization.data(withJSONObject:json))
        XCTAssertThrowsError(try BitcoinConnectSigning.sign(edited,source:.seed(seed,account:0)))
        XCTAssertThrowsError(try BitcoinConnectSigning.verify(.init(psbt:p.psbt,raw:signed.raw,txid:signed.txid),plan:p))
    }
    func testTamperedPlanAndWrongKeyRejected() throws {
        let p = try plan([coin(20000)])
        for key in ["fee","debit"] {
            var json = try JSONSerialization.jsonObject(with:JSONEncoder().encode(p)) as! [String:Any]
            json[key] = 1
            let edited = try JSONDecoder().decode(BitcoinConnectPlan.self,from:JSONSerialization.data(withJSONObject:json))
            XCTAssertThrowsError(try BitcoinConnectSigning.sign(edited,source:.seed(seed,account:0)))
        }
        XCTAssertThrowsError(try BitcoinConnectSigning.sign(p,source:.seed(Data(repeating:9,count:32),account:0)))
    }
    func testForeignChangeAndInsufficientFundsRejected() throws {
        XCTAssertThrowsError(try plan([coin(20000)],request:request(extra:["changeAddress":BitcoinConnectNetwork.signet.address(mainnetAddress:address(index:42).address)])))
        XCTAssertThrowsError(try plan([coin(10000)]))
    }
    func testSignOnlyPSBTPreservesTransaction() throws {
        let transfer = try plan([coin(20000)])
        let req = try request("signPsbt",extra:["psbt":transfer.psbt,"signInputs":transfer.inputs.map { ["address":$0.address,"index":$0.index] as [String:Any] }])
        let c = try coin(20000)
        let p = try BitcoinConnectSigning.review(request:req,psbt:transfer.psbt,inputs:req.signInputs!,addresses:transfer.reviewedAddresses,previous:[c.txid:c.previousTransaction])
        let signed = try BitcoinConnectSigning.sign(p,source:.seed(seed,account:0))
        XCTAssertNil(signed.raw); XCTAssertNil(signed.txid)
        try BitcoinConnectSigning.verify(signed,plan:p)
    }
    func testMessageSignatures() throws {
        for type in BitcoinAddressType.allCases {
            let a = try address(type)
            for proto in ["ecdsa","bip322"] where proto == "ecdsa" ? type != .taproot : [.nativeSegwit,.taproot].contains(type) {
                let req = try request("signMessage",extra:["message":"Oath Bitcoin test","address":BitcoinConnectNetwork.signet.address(mainnetAddress:a.address),"protocol":proto])
                let sig = try BitcoinConnectSigning.message(req,address:a,source:.seed(seed,account:0))
                XCTAssertFalse(sig.signature.isEmpty); XCTAssertEqual(sig.messageHash.count,64)
            }
        }
    }
}
