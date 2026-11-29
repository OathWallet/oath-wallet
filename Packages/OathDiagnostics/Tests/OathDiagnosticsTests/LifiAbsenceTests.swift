import Foundation
import XCTest
@testable import OathDiagnostics

final class LifiAbsenceTests: XCTestCase {
    func testSuiShortfallRequiresNativeSourceAndSpecificBuilderFailure() throws {
        let token = "0x2::sui::SUI"
        let base = "https://oath-lifi-swap.thuglifex.workers.dev/v1/"
        let quote = URLRequest(url: URL(string: base + "quote?fromChain=9270000000000000&fromToken=" + token)!)
        var step = URLRequest(url: URL(string: base + "advanced/stepTransaction")!)
        step.httpMethod = "POST"
        step.httpBody = try JSONSerialization.data(withJSONObject: ["action": ["fromChainId": UInt64(9270000000000000), "fromToken": ["address": token]]])
        let message = "[sui] Failed to generate transaction via aftermath: Transaction resolution failed: InsufficientCoinBalance in command 3"
        func reply(_ message: String) throws -> Data { try JSONSerialization.data(withJSONObject: ["message": message, "code": 1001]) }
        for request in [quote, step] {
            XCTAssertTrue(DiagnosticHTTP.liFiSuiCoinShortfall(try reply(message), status: 422, request: request))
            XCTAssertFalse(DiagnosticHTTP.liFiSuiCoinShortfall(try reply(message), status: 429, request: request))
            XCTAssertFalse(DiagnosticHTTP.liFiSuiCoinShortfall(try reply("InsufficientCoinBalance"), status: 422, request: request))
        }
        let other = URLRequest(url: URL(string: base + "quote?fromChain=9270000000000000&fromToken=0x2::other::COIN")!)
        XCTAssertFalse(DiagnosticHTTP.liFiSuiCoinShortfall(try reply(message), status: 422, request: other))
    }
    func testBitcoinConstructionShortfallRequiresTheExactEndpointAndReply() throws {
        let origin = "https://oath-lifi-swap.thuglifex.workers.dev"
        var quote = URLRequest(url: URL(string: origin + "/v1/quote?fromChain=20000000000001&fromAmount=38305")!)
        var step = URLRequest(url: URL(string: origin + "/v1/advanced/stepTransaction")!)
        step.httpMethod = "POST"
        step.httpBody = Data(#"{"action":{"fromChainId":20000000000001,"fromAmount":"38305"}}"#.utf8)
        func response(value: String = "38504", fee: String = "921", code: Int = 1004) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["code": code, "message":
                "Insufficient UTXOs value to cover tx value (" + value + ") and fees (" + fee + ")"])
        }
        for request in [quote, step] {
            XCTAssertEqual(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(), status: 422, request: request), 1120)
            XCTAssertEqual(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(value: "38305", fee: "769.5"), status: 422, request: request), 770)
            XCTAssertEqual(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(fee: "921.0"), status: 422, request: request), 1120)
            for fee in ["0", "-1", "NaN", "1.2e5", "921) extra text (0", String(repeating: "9", count: 30)] {
                XCTAssertNil(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(fee: fee), status: 422, request: request))
            }
            XCTAssertNil(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(value: "1"), status: 422, request: request))
            XCTAssertNil(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(code: 1010), status: 422, request: request))
            XCTAssertNil(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(), status: 429, request: request))
        }
        quote.url = URL(string: origin + "/v1/quote?fromChain=56&fromAmount=38305")!
        XCTAssertNil(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(), status: 422, request: quote))
        step.url = URL(string: origin + "/v1/advanced/routes")!
        XCTAssertNil(DiagnosticHTTP.liFiBitcoinFeeReserve(try response(), status: 422, request: step))
    }

    func testPartnerGatewayPreservesExpectedAbsenceButNeverHidesAuthentication() {
        let origin = "https://oath-lifi-swap.thuglifex.workers.dev"
        let missingRoute = Data(#"{"code":1002,"message":"No routes found"}"#.utf8)
        let missingStatus = Data(#"{"code":1003,"message":"Transaction not indexed"}"#.utf8)
        let auth = Data(#"{"code":1010,"message":"LI.FI authentication failed"}"#.utf8)
        var routes = URLRequest(url: URL(string: origin + "/v1/advanced/routes")!)
        routes.httpMethod = "POST"
        let status = URLRequest(url: URL(string: origin + "/v1/status?txHash=fixture")!)
        XCTAssertTrue(DiagnosticHTTP.expectedLiFiNoQuote(missingRoute, status: 404, request: routes))
        XCTAssertTrue(DiagnosticHTTP.expectedLiFiStatusNotFound(missingStatus, status: 404, request: status))
        let token = "0x1111111111111111111111111111111111111111"
        let missingToken = Data("{\"code\":1003,\"message\":\"Could not find token '\(token)' on chain '1' (\(token))\"}".utf8)
        let lookup = URLRequest(url: URL(string: origin + "/v1/token?chain=1&token=" + token)!)
        XCTAssertTrue(DiagnosticHTTP.expectedMarketDataAbsence(missingToken, status: 404, request: lookup))
        for code in [401, 403, 429, 503] {
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(auth, status: code, request: routes))
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiStatusNotFound(auth, status: code, request: status))
            XCTAssertFalse(DiagnosticHTTP.expectedMarketDataAbsence(auth, status: code, request: lookup))
        }
        for host in ["oath-lifi-swap.thuglifex.workers.dev.evil.invalid", "other.workers.dev"] {
            routes.url = URL(string: "https://" + host + "/v1/advanced/routes")
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(missingRoute, status: 404, request: routes))
        }
    }

    func testUnindexedTransactionIsExpectedOnlyAtTheStatusEndpoint() {
        let body = Data(#"{"code":1003,"message":"Transaction not indexed"}"#.utf8)
        var request = URLRequest(url: URL(string: "https://li.quest/v1/status?txHash=signature")!)
        XCTAssertTrue(DiagnosticHTTP.expectedLiFiStatusNotFound(body, status: 404, request: request))
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiStatusNotFound(body, status: 429, request: request))
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiStatusNotFound(Data("{}".utf8), status: 404, request: request))
        request.url = URL(string: "https://example.com/v1/status?txHash=signature")
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiStatusNotFound(body, status: 404, request: request))
        request.url = URL(string: "https://li.quest/v1/quote?txHash=signature")
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiStatusNotFound(body, status: 404, request: request))
    }

    func testOnlyDocumentedNoQuoteIsAnExpectedRouteOutcome() {
        let body = Data(#"{"code":1002,"message":"No routes found"}"#.utf8)
        var request = URLRequest(url: URL(string: "https://li.quest/v1/advanced/routes")!)
        request.httpMethod = "POST"
        XCTAssertTrue(DiagnosticHTTP.expectedLiFiNoQuote(body, status: 404, request: request))
        var partner = URLRequest(url: URL(string: "http://127.0.0.1:18974/v1/advanced/routes")!)
        partner.httpMethod = "POST"
        XCTAssertTrue(DiagnosticHTTP.expectedLiFiNoQuote(body, status: 404, request: partner))
        partner.url = URL(string: "https://swap.oathwallet.org/v1/advanced/stepTransaction")
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(body, status: 404, request: partner))
        for status in [200, 400, 401, 403, 429, 500] {
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(body, status: status, request: request))
        }
        for other in [#"{"code":1006,"message":"Server error"}"#, #"{"code":1002}"#, "proxy 404"] {
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(Data(other.utf8), status: 404, request: request))
        }
        request.httpMethod = "GET"
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(body, status: 404, request: request))
        for url in ["https://li.quest/v1/tokens", "https://example.com/v1/advanced/routes"] {
            request.url = URL(string: url)
            request.httpMethod = "POST"
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(body, status: 404, request: request))
        }
    }

    func testRejectedSwapTokenMatchesTheRequestedChainAndContract() throws {
        let address = "0xabcdefabcdefabcdefabcdefabcdefabcdefabcd"
        let mint = "MintCaseSensitive"
        let error = { (chain: String, token: String) in
            Data(#"{"code":1011,"message":"Token \#(chain)-\#(token) is invalid or in deny list."}"#.utf8)
        }
        var route = URLRequest(url: URL(string: "https://li.quest/v1/advanced/routes")!)
        route.httpMethod = "POST"
        route.httpBody = try JSONSerialization.data(withJSONObject: ["fromChainId": 56, "fromTokenAddress": address,
            "toChainId": 1151111081099710, "toTokenAddress": mint])
        let quote = URLRequest(url: URL(string: "https://li.quest/v1/quote?fromChain=56&fromToken=\(address)&toChain=1151111081099710&toToken=\(mint)")!)
        for request in [route, quote] {
            XCTAssertTrue(DiagnosticHTTP.expectedLiFiNoQuote(error("56", address), status: 400, request: request))
            XCTAssertTrue(DiagnosticHTTP.expectedLiFiNoQuote(error("1151111081099710", mint), status: 400, request: request))
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(error("1", address), status: 400, request: request))
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(error("1151111081099710", mint.lowercased()), status: 400, request: request))
            XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(error("56", address), status: 429, request: request))
        }
        route.url = URL(string: "https://other.example/v1/advanced/routes")
        XCTAssertFalse(DiagnosticHTTP.expectedLiFiNoQuote(error("56", address), status: 400, request: route))
    }

    func testRejectedOptionalContractMatchesOnlyItsOwnLookup() throws {
        let token = "0x1111111111111111111111111111111111111111"
        let request = URLRequest(url: URL(string: "https://li.quest/v1/token?chain=1&token=" + token)!)
        let message = "Token 1-\(token) is invalid or in deny list."
        func matches(_ text: String, code: Int = 1011, status: Int = 400) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: ["message": text, "code": code])
            return DiagnosticHTTP.expectedMarketDataAbsence(data, status: status, request: request)
        }
        XCTAssertTrue(try matches(message))
        XCTAssertFalse(try matches(message, code: 1003))
        XCTAssertFalse(try matches(message, status: 403))
        XCTAssertFalse(try matches(message.replacingOccurrences(of: "1-", with: "10-")))
        XCTAssertFalse(try matches(message.replacingOccurrences(of: token, with: "unknown")))
    }

    func testOnlyExactOptionalTokenAbsenceIsExcluded() throws {
        let token = "0x0000000000000000000000000000000000000001"
        let request = URLRequest(url: URL(string: "https://li.quest/v1/token?chain=1&token=" + token)!)
        let row: [String: Any] = ["message": "Could not find token '\(token)' on chain '1' (\(token))", "code": 1003]
        let bytes = try JSONSerialization.data(withJSONObject: row)
        XCTAssertTrue(DiagnosticHTTP.expectedMarketDataAbsence(bytes, status: 404, request: request))
        for status in [200, 400, 401, 403, 429, 500, 503] {
            XCTAssertFalse(DiagnosticHTTP.expectedMarketDataAbsence(bytes, status: status, request: request))
        }
        for url in ["https://other.example/v1/token?chain=1&token=" + token,
                    "https://li.quest/v1/tokens?chain=1&token=" + token,
                    "https://li.quest/v1/token?chain=2&token=" + token,
                    "https://li.quest/v1/token?chain=1&token=OTHER",
                    "https://li.quest/v1/token?chain=1&token=" + token + "&apiKey=fixture"] {
            XCTAssertFalse(DiagnosticHTTP.expectedMarketDataAbsence(bytes, status: 404, request: URLRequest(url: URL(string: url)!)))
        }
        for body in [Data("proxy 404".utf8), try JSONSerialization.data(withJSONObject: ["code": 1003]),
                     try JSONSerialization.data(withJSONObject: ["code": 1001, "message": row["message"]!]),
                     try JSONSerialization.data(withJSONObject: ["code": 1003, "message": "authentication failed"])] {
            XCTAssertFalse(DiagnosticHTTP.expectedMarketDataAbsence(body, status: 404, request: request))
        }
        var post = request; post.httpMethod = "POST"
        XCTAssertFalse(DiagnosticHTTP.expectedMarketDataAbsence(bytes, status: 404, request: post))
        var body = request; body.httpBody = Data("fixture".utf8)
        XCTAssertFalse(DiagnosticHTTP.expectedMarketDataAbsence(bytes, status: 404, request: body))
    }
}
