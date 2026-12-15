import XCTest

final class CatalogPilotTests: XCTestCase {
    @MainActor
    func testSignedInCatalogReturnsToNativeAddressAndSignOut() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-delivery-address"]
        app.launchEnvironment["ZOOGET_TEST_DEFAULTS"] = "zooget.catalog-tests.\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        let email = app.textFields["staging-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["embedded-catalog"].exists)
        email.tap()
        email.typeText("test@example.invalid")
        let password = app.secureTextFields["staging-password"]
        reveal(password, app)
        password.tap()
        password.typeText("fixture-password")
        let signIn = app.buttons["staging-sign-in"]
        reveal(signIn, app)
        signIn.tap()
        let tab = app.tabBars.buttons["Categories"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(app.descendants(matching: .any)["embedded-catalog"].waitForExistence(timeout: 12))
        let add = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 6)
        capture("ZooGet Embedded signed in", app)
        basket.tap()
        let address = app.buttons["basket-delivery-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
        address.tap()
        XCTAssertTrue(app.textFields["delivery-place-search"].waitForExistence(timeout: 5))
        app.buttons["close-delivery-address"].tap()
        app.buttons["close-basket"].tap()
        app.tabBars.buttons["Account"].tap()
        let signOut = app.buttons["sign-out-account"]
        reveal(signOut, app)
        signOut.tap()
        XCTAssertTrue(email.waitForExistence(timeout: 7))
        XCTAssertFalse(tab.exists)
        XCTAssertFalse(app.descendants(matching: .any)["embedded-catalog"].exists)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 6))
        for _ in 0..<5 where !element.isHittable {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        }
    }

    @MainActor
    func testReactCatalogChangesTheNativeBasketAndSurvivesTabSwitches() {
        continueAfterFailure = false
        let app = start()
        defer { app.terminate() }
        let tab = app.tabBars.buttons["Categories"]
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let add = app.buttons["add-ponni-rice"]
        XCTAssertTrue(app.descendants(matching: .any)["embedded-catalog"].waitForExistence(timeout: 15))
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(app.buttons["remove-ponni-rice"].waitForExistence(timeout: 6))
        capture("ZooGet Embedded catalog", app)
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(basket.label.contains("(1)"))
        basket.tap()
        XCTAssertTrue(app.staticTexts["Ponni rice"].waitForExistence(timeout: 6))
        app.buttons["close-basket"].tap()
        tab.tap()
        XCTAssertTrue(app.buttons["remove-ponni-rice"].waitForExistence(timeout: 8))
        app.buttons["language-toggle"].tap()
        XCTAssertTrue(app.tabBars.buttons["வகைகள்"].waitForExistence(timeout: 6))
        let remove = app.buttons["remove-ponni-rice"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "பொன்னி"), evaluatedWith: remove)
        waitForExpectations(timeout: 6)
        capture("ZooGet Embedded Tamil", app)
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testEmbeddedFavouriteSurvivesFiltersAndReflectsRemovalInNativeFavourites() {
        continueAfterFailure = false
        let app = start()
        defer { app.terminate() }
        openEmbeddedCatalog(app)
        let produce = app.buttons["category-produce"]
        let tomato = app.buttons["details-tomatoes"]
        let rice = app.buttons["details-ponni-rice"]
        XCTAssertTrue(rice.waitForExistence(timeout: 6))
        produce.tap()
        XCTAssertTrue(rice.waitForNonExistence(timeout: 6))
        XCTAssertTrue(tomato.waitForExistence(timeout: 6))
        XCTAssertTrue(produce.isSelected)
        let heart = app.buttons["favourite-tomatoes"]
        XCTAssertTrue(heart.waitForExistence(timeout: 6))
        XCTAssertFalse(heart.isSelected)
        heart.tap()
        waitForSelection(true, on: heart)
        capture("ZooGet Embedded produce favourite", app)

        app.buttons["category-pantry"].tap()
        XCTAssertTrue(rice.waitForExistence(timeout: 6))
        XCTAssertTrue(tomato.waitForNonExistence(timeout: 6))
        produce.tap()
        XCTAssertTrue(rice.waitForNonExistence(timeout: 6))
        waitForSelection(true, on: heart)
        app.tabBars.buttons["Home"].tap()
        openEmbeddedCatalog(app)
        XCTAssertTrue(tomato.waitForExistence(timeout: 6))
        XCTAssertTrue(produce.isSelected)
        XCTAssertFalse(rice.exists)
        waitForSelection(true, on: heart)
        app.buttons["open-favourites"].tap()
        let close = app.buttons["close-favourites"]
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        // The embedded card may still be present behind the native sheet.
        let saved = app.scrollViews["saved-products"]
        let savedTomato = saved.buttons["product-details-tomatoes"]
        let savedHeart = saved.buttons["favourite-tomatoes"]
        XCTAssertTrue(savedTomato.waitForExistence(timeout: 6))
        XCTAssertEqual(savedTomato.label, "Tomatoes")
        XCTAssertTrue(savedHeart.isSelected)
        capture("ZooGet Native favourites from embedded catalog", app)
        savedHeart.tap()
        XCTAssertTrue(savedTomato.waitForNonExistence(timeout: 6))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(tomato.waitForExistence(timeout: 6))
        waitForSelection(false, on: heart)
    }

    @MainActor
    func testEmbeddedDetailsAndNativeBasketShareQuantitiesAcrossTabChanges() {
        continueAfterFailure = false
        let app = start()
        defer { app.terminate() }
        openEmbeddedCatalog(app)
        let details = app.buttons["details-ponni-rice"]
        XCTAssertTrue(details.waitForExistence(timeout: 6))
        reveal(app.buttons["add-ponni-rice"], app)
        app.buttons["add-ponni-rice"].tap()
        XCTAssertTrue(app.buttons["remove-ponni-rice"].waitForExistence(timeout: 6))
        details.tap()
        let closeDetails = app.buttons["close-product-details"]
        XCTAssertTrue(closeDetails.waitForExistence(timeout: 6))
        // Both surfaces use add-<id>. Scope the action to the native detail stepper.
        let detail = app.scrollViews.containing(.staticText, identifier: "quick-quantity-ponni-rice").firstMatch
        let count = detail.staticTexts["quick-quantity-ponni-rice"]
        XCTAssertTrue(count.waitForExistence(timeout: 6))
        XCTAssertEqual(count.label, "Ponni rice, 1")
        let add = detail.buttons["add-ponni-rice"]
        if !add.isHittable { detail.swipeUp(velocity: .slow) }
        add.tap()
        waitForLabel("Ponni rice, 2", on: count)
        capture("ZooGet Native details from embedded catalog", app)
        closeDetails.tap()
        XCTAssertTrue(closeDetails.waitForNonExistence(timeout: 6))

        let embeddedQuantity = app.descendants(matching: .any)["quantity-ponni-rice"]
        waitForLabel("Ponni rice, 2 in basket", on: embeddedQuantity)
        let basket = app.buttons["open-basket"]
        XCTAssertTrue(basket.label.contains("Basket (2)"))
        basket.tap()
        let increase = app.buttons["basket-add-ponni-rice"]
        XCTAssertTrue(increase.waitForExistence(timeout: 6))
        let lines = app.scrollViews.containing(.button, identifier: "basket-add-ponni-rice").firstMatch
        let nativeQuantity = lines.staticTexts["quantity-ponni-rice"]
        XCTAssertEqual(nativeQuantity.label, "2")
        increase.tap()
        waitForLabel("3", on: nativeQuantity)
        capture("ZooGet Native basket from embedded catalog", app)
        let closeBasket = app.buttons["close-basket"]
        closeBasket.tap()
        XCTAssertTrue(closeBasket.waitForNonExistence(timeout: 6))
        waitForLabel("Ponni rice, 3 in basket", on: embeddedQuantity)
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(basket.label.contains("Basket (3)"))
        openEmbeddedCatalog(app)
        waitForLabel("Ponni rice, 3 in basket", on: embeddedQuantity)
    }

    @MainActor
    private func openEmbeddedCatalog(_ app: XCUIApplication) {
        let tab = app.tabBars.buttons["Categories"]
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        XCTAssertTrue(app.descendants(matching: .any)["embedded-catalog"].waitForExistence(timeout: 15))
    }

    @MainActor
    private func waitForSelection(_ selected: Bool, on button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 6))
        expectation(for: NSPredicate(format: "isSelected == %@", NSNumber(value: selected)), evaluatedWith: button)
        waitForExpectations(timeout: 6)
    }

    @MainActor
    private func waitForLabel(_ label: String, on element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 6))
        expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        waitForExpectations(timeout: 6)
    }

    @MainActor
    func testMissingBundleKeepsNativeCategoriesAndBasketAvailable() {
        continueAfterFailure = false
        let app = start(missingBundle: true)
        defer { app.terminate() }
        let tab = app.tabBars.buttons["Categories"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let add = app.buttons["add-ponni-rice"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["embedded-catalog"].exists)
        add.tap()
        XCTAssertTrue(app.buttons["open-basket"].waitForExistence(timeout: 6))
    }

    @MainActor
    private func start(missingBundle: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"] + (missingBundle ? ["--catalog-no-bundle"] : [])
        app.launchEnvironment["ZOOGET_TEST_DEFAULTS"] = "zooget.catalog-tests.\(UUID().uuidString)"
        app.launch()
        return app
    }

    @MainActor
    private func capture(_ title: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = title
        shot.lifetime = .keepAlways
        add(shot)
    }
}
