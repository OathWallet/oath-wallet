import XCTest

@MainActor final class NavigationUITests: XCTestCase {
    func testSwapReceiptReturnsThroughHistoryToHome() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Swap"].tap()
        app.buttons["View receipt"].tap()
        XCTAssertTrue(app.staticTexts["receipt"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["history.wallet"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["home.history"].waitForExistence(timeout: 5))
    }

    func testSwitchWalletDiscardsReceiptsButSameWalletRetainsNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        func openHistory(search: Bool) {
            let button = app.tabBars.buttons["History"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            if search {
                let field = app.searchFields["Search transactions"]
                XCTAssertTrue(field.waitForExistence(timeout: 5))
                field.tap()
                field.typeText("USDC")
            }
        }
        func assertLabel(_ identifier: String, _ label: String) {
            let element = app.staticTexts[identifier]
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label), object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed)
        }
        for search in [false, true] {
            openHistory(search: search)
            assertLabel("history.wallet", "Wallet 1 history")
            app.buttons["transaction.row"].tap()
            assertLabel("receipt", "Wallet 1 receipt")

            app.buttons["refresh.wallet"].tap()
            assertLabel("receipt", "Wallet 1 receipt")

            app.buttons["switch.wallet"].tap()
            assertLabel("history.wallet", "Wallet 2 history")
            openHistory(search: search)
            XCTAssertFalse(app.staticTexts["receipt"].exists, "A different wallet must start at its own History root")
            app.buttons["transaction.row"].tap()
            assertLabel("receipt", "Wallet 2 receipt")

            app.buttons["switch.wallet"].tap()
            assertLabel("active.wallet", "Wallet 1")
            openHistory(search: search)
            assertLabel("history.wallet", "Wallet 1 history")
            XCTAssertFalse(app.staticTexts["receipt"].exists, "Switching back must not resurrect either old receipt")
            if search {
                let close = app.navigationBars.buttons["Close"]
                if close.exists { close.tap() } else { app.buttons["Cancel"].tap() }
            }
            app.navigationBars.buttons["BackButton"].tap()
            assertLabel("active.wallet", "Wallet 1")
        }
    }
}
