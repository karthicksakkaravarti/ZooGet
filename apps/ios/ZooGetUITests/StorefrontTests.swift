import XCTest

final class StorefrontTests: XCTestCase {
    @MainActor
    func testConnectedShopRequiresCodeAndRestoresTheSignedInAccount() {
        let app = launch("--uitest-auth")
        defer { app.terminate() }

        let mobile = app.textFields["account-phone"]
        XCTAssertTrue(mobile.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["staging-email"].exists)
        XCTAssertFalse(app.textFields["catalog-search"].exists)
        XCTAssertFalse(app.buttons["open-basket"].exists)
        app.buttons["language-toggle"].tap()
        XCTAssertTrue(app.staticTexts["ZooGet-இல் உள்நுழையுங்கள்"].exists)
        app.buttons["language-toggle"].tap()

        let sendCode = app.buttons["send-account-code"]
        sendCode.tap()
        XCTAssertTrue(app.staticTexts["account-message"].waitForExistence(timeout: 5))
        mobile.tap()
        mobile.typeText("9876543210")
        reveal(sendCode, in: app)
        sendCode.tap()

        let code = app.textFields["account-otp"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["catalog-search"].exists)
        code.tap()
        code.typeText("000000")
        let verifyCode = app.buttons["verify-account-code"]
        reveal(verifyCode, in: app)
        verifyCode.tap()
        XCTAssertTrue(app.staticTexts["account-message"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)

        code.tap()
        code.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "123456")
        reveal(verifyCode, in: app)
        verifyCode.tap()
        XCTAssertTrue(app.buttons["open-account"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["account-otp"].exists)
        let add = app.buttons["add-tomatoes"]
        reveal(add, in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["open-account"].waitForExistence(timeout: 5))
        XCTAssertFalse(mobile.exists)
        app.buttons["open-basket"].tap()
        XCTAssertEqual(app.staticTexts["quantity-tomatoes"].label, "1")
        app.buttons["close-basket"].tap()
        signOut(app)

        XCTAssertTrue(mobile.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)
        XCTAssertFalse(app.buttons["open-account"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(mobile.waitForExistence(timeout: 5))
    }

    @MainActor
    func testStagingWelcomeOffersOnlyEmailAndSignsOutToTheGate() {
        let app = launch("--uitest-staging-auth")
        defer { app.terminate() }

        let email = app.textFields["staging-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["account-phone"].exists)
        XCTAssertFalse(app.buttons["switch-staging-auth"].exists)
        XCTAssertFalse(app.buttons["open-basket"].exists)

        email.tap()
        email.typeText("test@example.invalid")
        let password = app.secureTextFields["staging-password"]
        reveal(password, in: app)
        password.tap()
        password.typeText("fixture-password")
        let signIn = app.buttons["staging-sign-in"]
        reveal(signIn, in: app)
        signIn.tap()

        XCTAssertTrue(app.buttons["open-account"].waitForExistence(timeout: 5))
        signOut(app)
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)
    }

    @MainActor
    func testUnavailableConfigurationClosesTheShop() {
        let app = launch("--uitest-unavailable")
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Store unavailable"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["account-phone"].exists)
        XCTAssertFalse(app.buttons["open-basket"].exists)
    }

    @MainActor
    func testPreviewFiltersBasketPersistenceAndTamil() {
        let app = launch("--uitest")
        defer { app.terminate() }

        XCTAssertTrue(app.staticTexts["Sample catalog"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-account"].exists)
        app.buttons["delivery-check"].tap()
        XCTAssertTrue(app.staticTexts["delivery-result"].exists)

        app.swipeUp()
        app.buttons["category-produce"].tap()
        let search = app.textFields["catalog-search"]
        search.tap()
        search.typeText("tom")
        app.swipeUp()

        let add = app.buttons["add-tomatoes"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-ponni-rice"].exists)
        add.tap()

        app.buttons["open-basket"].tap()
        XCTAssertTrue(app.staticTexts["Tomatoes"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["quantity-tomatoes"].label, "1")
        app.buttons["close-basket"].tap()

        app.terminate()
        app.launch()
        app.buttons["language-toggle"].tap()
        app.buttons["open-basket"].tap()
        XCTAssertTrue(app.staticTexts["தக்காளி"].waitForExistence(timeout: 5))
        app.buttons["remove-tomatoes"].tap()
        XCTAssertTrue(app.staticTexts["உங்கள் கூடை காலியாக உள்ளது."].exists)
    }

    @MainActor
    private func launch(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [mode]
        app.launchEnvironment = ["ZOOGET_TEST_DEFAULTS": "zooget.ui-tests.\(UUID().uuidString)"]
        app.launch()
        return app
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 where !element.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
    }

    @MainActor
    private func signOut(_ app: XCUIApplication) {
        app.buttons["open-account"].tap()
        XCTAssertTrue(app.staticTexts["account-signed-in"].waitForExistence(timeout: 5))
        app.buttons["sign-out-account"].tap()
    }
}
