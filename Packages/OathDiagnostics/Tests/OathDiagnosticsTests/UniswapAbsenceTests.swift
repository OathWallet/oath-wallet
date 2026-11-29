import Foundation
import XCTest
@testable import OathDiagnostics

final class UniswapAbsenceTests: XCTestCase {
    func testNoQuoteExclusionIsBoundToGatewayMethodStatusAndEnvelope() {
        let body = Data(#"{"code":"NO_ROUTE"}"#.utf8)
        var request = URLRequest(url: URL(string: "https://oath-uniswap-swap.example.workers.dev/quote")!)
        request.httpMethod = "POST"
        XCTAssertTrue(DiagnosticHTTP.expectedUniswapNoQuote(body, status: 404, request: request))
        for status in [200, 400, 401, 403, 429, 500] {
            XCTAssertFalse(DiagnosticHTTP.expectedUniswapNoQuote(body, status: status, request: request))
        }
        for value in [#"{"code":"NOT_FOUND"}"#, #"{"code":"NO_ROUTE","extra":"private"}"#, "proxy 404", "{}"] {
            XCTAssertFalse(DiagnosticHTTP.expectedUniswapNoQuote(Data(value.utf8), status: 404, request: request))
        }
        for url in ["https://example.com/quote", "https://oath-uniswap-swap.example.workers.dev/submit",
                    "http://oath-uniswap-swap.example.workers.dev/quote", "https://oath-uniswap-swap.example.workers.dev/quote?data=private"] {
            var other = request; other.url = URL(string: url)
            XCTAssertFalse(DiagnosticHTTP.expectedUniswapNoQuote(body, status: 404, request: other))
        }
        request.httpMethod = "GET"
        XCTAssertFalse(DiagnosticHTTP.expectedUniswapNoQuote(body, status: 404, request: request))
    }
}
