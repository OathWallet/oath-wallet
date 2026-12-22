import XCTest

/// Real user input, real network metadata, and the production database on a
/// disposable simulator. Only the public BIP-39 test vector is imported.
@MainActor final class OathTokenSearchUITests: XCTestCase {
    func testReceiveKeepsLargeSheetAndPresentsNetworkAndShareSeparately() {
        continueAfterFailure = false
        let app = configuredApp()
        app.launchArguments += ["-oath-home-scroll-fixture", "-oath-transfer-fixture"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["home.receive"].waitForExistence(timeout: 20))
        app.buttons["home.receive"].tap()
        let filter = app.buttons["search.chain.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        let pickerY = app.navigationBars.firstMatch.frame.minY
        XCTAssertLessThan(pickerY, app.frame.height / 4)
        filter.tap()
        let closeNetworks = app.buttons["search.chain.close"]
        XCTAssertTrue(closeNetworks.waitForExistence(timeout: 5))
        app.buttons["search.chain.ethereum"].tap()
        XCTAssertTrue(closeNetworks.waitForNonExistence(timeout: 5))
        let asset = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'receive.asset.' AND identifier ENDSWITH 'ethereum:native'")).firstMatch
        XCTAssertTrue(asset.waitForExistence(timeout: 10))
        asset.tap()
        let share = app.buttons["receive.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 8))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: share)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        XCTAssertEqual(app.navigationBars.firstMatch.frame.minY, pickerY, accuracy: 5)
        let qr = app.descendants(matching: .any)["receive.qr"].firstMatch
        XCTAssertTrue(qr.waitForExistence(timeout: 5))
        let address = app.staticTexts["receive.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        let originalAddress = address.label
        XCTAssertFalse(originalAddress.isEmpty)
        let qrY = qr.frame.minY
        share.tap()
        let option = app.buttons["receive.shareQR"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(option.frame.minY, qrY + 80)
        let closeShare = app.buttons["options.close"]
        XCTAssertTrue(closeShare.waitForExistence(timeout: 5))
        closeShare.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5))
        XCTAssertTrue(qr.waitForExistence(timeout: 5))
        XCTAssertTrue(address.label == originalAddress)
        XCTAssertEqual(qr.frame.minY, qrY, accuracy: 5)
        XCTAssertTrue(share.isHittable)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertTrue(asset.isHittable)
        XCTAssertEqual(app.navigationBars.firstMatch.frame.minY, pickerY, accuracy: 5)
    }

    func testSendScannerAndOptionsDismissToPreviousStep() {
        continueAfterFailure = false
        let app = configuredApp()
        app.launchArguments += ["-oath-home-scroll-fixture", "-oath-transfer-fixture"]
        app.launch()
        defer { app.terminate() }
        let send = app.buttons["home.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 20))
        send.tap()
        let coin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'send.asset.' AND identifier ENDSWITH 'bitcoin:native'")).firstMatch
        XCTAssertTrue(coin.waitForExistence(timeout: 8))
        let pickerY = app.navigationBars.firstMatch.frame.minY
        XCTAssertLessThan(pickerY, app.frame.height / 4)
        coin.tap()
        let field = app.textFields["send.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(app.navigationBars.firstMatch.frame.minY, pickerY, accuracy: 5)
        app.buttons["send.scan"].tap()
        let closeCamera = app.buttons["send.scanner.close"]
        XCTAssertTrue(closeCamera.waitForExistence(timeout: 8))
        // The first camera prompt belongs to SpringBoard. Test navigation
        // without granting camera access or requiring a physical camera.
        let cameraPrompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if cameraPrompt.waitForExistence(timeout: 2) {
            cameraPrompt.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch.tap()
        }
        closeCamera.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let recipient = "1BoatSLRHtKNngkdXEeobR76b53LETtpyT"
        field.typeText(recipient + "\n")
        let options = app.buttons["send.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8))
        let amountBar = app.navigationBars.firstMatch
        let amountY = amountBar.frame.minY
        XCTAssertEqual(amountY, pickerY, accuracy: 5)
        options.tap()
        let closeOptions = app.buttons["send.options.close"]
        XCTAssertTrue(closeOptions.waitForExistence(timeout: 5))
        closeOptions.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertEqual(app.navigationBars.firstMatch.frame.minY, amountY, accuracy: 5)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, recipient)
    }

    /// Read-only inspection of the installed wallet; no fixture import, reset,
    /// token selection, transaction, or wallet mutation occurs in this check.
    func testSixChainSearchOnExistingDeviceWallet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 120), "Unlock Oath to inspect token search")
        let fixtures = [
            ("chiliz", "WCHZ", "0x677f7e16c7dd57be1d4c8ad1244883214953dc47"),
            ("polkadot", "USDt", "assets:1984"),
            ("filecoin", "WFIL", "0x60e1773636cf5e4a227d9ac24f20feca034ee25a"),
            ("sei", "WSEI", "0xe30fedd158a2e3b13e9badaeabafc5516e95e8c7"),
            ("zerog", "W0G", "0x1cd0690ff9a693f5ef2dd976660a8dafc81a109c"),
            ("iotex", "WIOTX", "0xa00744882684c3e4747faefd68d283ea44099d03")
        ]
        for (chain, symbol, reference) in fixtures {
            for query in [chain == "polkadot" ? "polkadot " + symbol : symbol, reference] {
                search(query, in: app)
                let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@",
                    "token.result." + chain + ":", "home.token." + chain + ":")).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 45), "Missing " + chain + " search result")
            }
            capture("device-discovery-" + chain)
        }
    }

    /// Exercise the exact three user entry points. A discovered row must save
    /// without a review sheet, then open the normal destination for that entry.
    func testUSDTDiscoveryInSendReceiveAndHomeSearch() {
        continueAfterFailure = false
        let app = configuredApp()
        app.launch()
        defer { app.terminate() }
        createFixtureWallet(app)

        var selectedIDs: [String] = []
        for entry in ["home.send", "home.receive"] {
            let action = app.buttons[entry]
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: action)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, entry)
            action.tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), entry)
            field.tap(); field.typeText("Usdt")
            let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "token.result.")).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["Tokens found"].exists)
            XCTAssertFalse(app.staticTexts["Choose a network to review and add this token to your wallet."].exists)
            capture("unified-search-" + entry)
            // Public fixture addresses can receive tokens between runs. Pick
            // an actually untracked result, not a symbol assumed to be absent.
            selectedIDs.append(String(first.identifier.dropFirst("token.result.".count)))
            XCTAssertTrue(first.isHittable); first.tap()
            if entry == "home.send" {
                XCTAssertTrue(app.textFields["send.address"].waitForExistence(timeout: 20), "Direct selection must open recipient entry")
            } else {
                XCTAssertTrue(app.descendants(matching: .any)["receive.qr"].waitForExistence(timeout: 20), "Direct selection must open the real receive QR")
            }
            XCTAssertFalse(app.buttons["token.confirm"].exists)
            returnToHome(app)
        }
        // Both modal selections must already be normal saved rows in Search.
        search("Usdt", in: app)
        for identity in selectedIDs {
            XCTAssertTrue(app.buttons["home.token." + identity].waitForExistence(timeout: 15))
        }
        capture("unified-search-saved-and-discovered")
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "token.result.")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        let identity = String(result.identifier.dropFirst("token.result.".count))
        // Dismiss the keyboard before reaching the first remaining catalog row.
        XCTAssertTrue(result.isHittable); result.tap()
        XCTAssertTrue(app.buttons["asset.receive"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["token.confirm"].exists)
        returnToHome(app)
        search("Usdt", in: app)
        XCTAssertTrue(app.buttons["home.token." + identity].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["token.result." + identity].exists)
        capture("unified-search-saved-token")
    }

    func testSearchAndDirectAddOnEverySupportedTokenNetwork() {
        continueAfterFailure = false
        let app = configuredApp()
        app.launch()
        defer { app.terminate() }
        createFixtureWallet(app)
        for fixture in OathTokenUIFixture.all {
            search(fixture.address, in: app)
            let result = discovered(fixture, in: app)
            XCTAssertTrue(result.waitForExistence(timeout: 60), "Missing live result: \(fixture.chain)")
            result.tap()
            XCTAssertTrue(app.buttons["asset.receive"].waitForExistence(timeout: 30), fixture.chain)
            XCTAssertFalse(app.buttons["token.confirm"].exists)
            returnToHome(app)
            search(fixture.address, in: app)
            let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.token.")).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 15), "Saved token missing: \(fixture.chain)")
            XCTAssertFalse(discovered(fixture, in: app).exists)
        }
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["keypad.digit.2"].waitForExistence(timeout: 15))
        enterPIN(app)
        XCTAssertTrue(app.buttons["home.receive"].waitForExistence(timeout: 20))
        for fixture in OathTokenUIFixture.all {
            search(fixture.address, in: app)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.token.")).firstMatch
                .waitForExistence(timeout: 10), "Token lost after restart: \(fixture.chain)")
        }
    }

    func testArabicContractSearchAndDirectAdd() {
        continueAfterFailure = false
        let app = configuredApp()
        app.launch(); createFixtureWallet(app)
        defer { app.terminate() }
        app.buttons["home.settings"].tap()
        app.buttons["settings.language"].tap()
        let languageSearch = app.searchFields["settings.languageSearch"]
        XCTAssertTrue(languageSearch.waitForExistence(timeout: 8))
        languageSearch.tap(); languageSearch.typeText("Arabic")
        let arabic = app.cells["language.choice.ar"]
        XCTAssertTrue(arabic.waitForExistence(timeout: 5)); arabic.tap()
        XCTAssertTrue(app.buttons["options.close"].waitForExistence(timeout: 5))
        app.buttons["options.close"].tap()
        XCTAssertTrue(app.staticTexts["الرصيد الإجمالي"].waitForExistence(timeout: 8))
        let fixture = OathTokenUIFixture.all.first { $0.chain == "tron" }!
        search(fixture.address, in: app)
        let result = discovered(fixture, in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 45))
        capture("unified-search-arabic")
        result.tap()
        XCTAssertTrue(app.buttons["asset.receive"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["token.confirm"].exists)
    }

    private func discovered(_ fixture: OathTokenUIFixture, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "token.result." + fixture.chain + ":")).firstMatch
    }

    private func returnToHome(_ app: XCUIApplication) {
        for _ in 0..<6 where !app.buttons["home.receive"].isHittable {
            if app.buttons["multisig.gotIt"].exists { app.buttons["multisig.gotIt"].tap(); continue }
            if app.buttons["asset.receive"].exists && app.buttons["asset.receive"].isHittable {
                let back = app.buttons["asset.back"]
                if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
                continue
            }
            let close = app.buttons.matching(NSPredicate(format: "label == 'Close' OR label == 'Cancel' OR label == 'Cancel Search' OR label == 'Back'")).firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 8)); close.tap()
        }
        let home = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: app.buttons["home.receive"])
        XCTAssertEqual(XCTWaiter.wait(for: [home], timeout: 8), .completed)
    }

    private func configuredApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-oath.languagePreference", "en", "-oath.walletTestScope", UUID().uuidString,
            "-oath-artwork-reduce-motion"]
        return app
    }

    private func createFixtureWallet(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["onboarding.importWallet"].waitForExistence(timeout: 20))
        app.buttons["onboarding.importWallet"].tap()
        let phrase = app.textViews["recovery.phrase"]
        XCTAssertTrue(phrase.waitForExistence(timeout: 10))
        phrase.typeText(String(repeating: "abandon ", count: 11) + "about")
        app.buttons["recovery.keyboardDone"].tap()
        // The system toolbar can expose its localized title instead of the
        // SwiftUI identifier on newer iOS releases.
        let importAction = app.buttons["recovery.import"].exists ? app.buttons["recovery.import"] : app.buttons["Import"]
        importAction.tap()
        XCTAssertTrue(app.staticTexts["passcode.title"].waitForExistence(timeout: 10))
        enterPIN(app)
        let confirm = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Confirm Passcode"),
            object: app.staticTexts["passcode.title"])
        XCTAssertEqual(XCTWaiter.wait(for: [confirm], timeout: 10), .completed)
        enterPIN(app)
        app.completeWalletCustomization()
        XCTAssertTrue(app.buttons["home.receive"].waitForExistence(timeout: 25))
        if app.buttons["Back Up to iCloud"].waitForExistence(timeout: 8) {
            app.navigationBars["Backup"].buttons["Close"].tap()
        }
    }

    private func enterPIN(_ app: XCUIApplication) {
        for digit in [2, 9, 4, 8, 1, 6] { app.buttons["keypad.digit.\(digit)"].tap() }
    }

    private func search(_ address: String, in app: XCUIApplication) {
        if !app.searchFields.firstMatch.isHittable {
            let tabs = app.tabBars.firstMatch
            let search = tabs.buttons["Search"].exists ? tabs.buttons["Search"] : tabs.buttons["بحث"]
            XCTAssertTrue(search.exists)
            if search.isHittable { search.tap() }
            else {
                let frame = search.frame
                XCTAssertTrue(app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
                search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let current = field.value as? String ?? ""
        // UIKit supplies the placeholder as value when the field is empty.
        if !current.isEmpty && current != field.placeholderValue {
            let clear = field.buttons.firstMatch
            XCTAssertTrue(clear.exists, "Use the native clear action regardless of cursor position")
            clear.tap()
            field.tap()
        }
        field.typeText(address)
        XCTAssertEqual(field.value as? String, address, "Search input must match the public test query")
        let hide = app.buttons["keyboard.keyboardDone"]
        if hide.waitForExistence(timeout: 1) { hide.tap() }
        else { field.typeText("\n") }
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
    }
}
