import XCTest

final class StorefrontTests: XCTestCase {
    @MainActor
    func testPreviewFiltersBasketPersistenceAndTamil() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launchEnvironment = ["ZOOGET_TEST_DEFAULTS": "zooget.ui-tests.\(UUID().uuidString)"]
        app.launch()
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
}
