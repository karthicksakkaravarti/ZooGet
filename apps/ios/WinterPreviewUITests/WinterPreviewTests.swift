import XCTest

#if targetEnvironment(simulator)
final class WinterPreviewTests: XCTestCase {
    // Reopen this isolated mock session with simctl after XCTest exits.
    @MainActor
    func testOpenInteractivePreview() {
        let app = signedInPreview(suite: "zooget.winter-preview.interactive")
        capture("ZooGet Winter interactive", app)
    }

    @MainActor
    func testWinterProduceReachesNativeBasketAndReturnsToAll() {
        let app = signedInPreview()
        defer { app.terminate() }
        capture("ZooGet Winter categories", app)
        addSampleTomatoesAndInspectBasket(app, captureFlow: true)
        tap(app.buttons["winter-tab-all"], scrolling: app.descendants(matching: .any)["winter-store"], towardsTop: true)
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testWinterSamplesStayOutOfTheStagingCatalogAndBasket() {
        let app = signedInPreview()
        defer { app.terminate() }
        let stagingProduct = "add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"
        XCTAssertFalse(app.buttons[stagingProduct].exists)
        addSampleTomatoesAndInspectBasket(app)

        let shop = app.buttons["winter-shop-catalog"]
        XCTAssertTrue(shop.waitForExistence(timeout: 5))
        shop.tap()
        XCTAssertTrue(app.descendants(matching: .any)["embedded-catalog"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons[stagingProduct].waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any)["winter-store"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["winter-feature-tea"].exists)
        XCTAssertFalse(app.buttons["add-tomatoes"].exists)
        let productButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "add-"))
        XCTAssertEqual(productButtons.allElementsBoundByIndex.map(\.identifier), [stagingProduct])
        XCTAssertTrue(app.buttons["open-basket"].waitForNonExistence(timeout: 3))

        // Leave the ordinary fixture untouched. Only the sample surface should return.
        let preview = app.buttons["winter-open-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["winter-store"].exists)
        XCTAssertFalse(app.buttons[stagingProduct].exists)
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
    }

    @MainActor
    func testCategoryTabResetsAfterHomeShortcutAndKeepsThreeItems() {
        let app = signedInHome(fixture: "--uitest-delivery-address")
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"]
        tap(app.buttons["category-all"], scrolling: app.scrollViews.firstMatch)
        let preview = app.buttons["winter-open-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        let product = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        let basket = app.buttons["open-basket"]
        for count in 1...3 {
            tap(product, scrolling: app.descendants(matching: .any)["embedded-catalog"])
            expectation(for: NSPredicate(format: "label CONTAINS %@", "(\(count))"), evaluatedWith: basket)
            waitForExpectations(timeout: 6)
        }
        let original = basket.label
        home.tap()
        app.tabBars.buttons["Categories"].tap()
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["winter-return-checkout"].exists)
        XCTAssertFalse(basket.exists)
        app.buttons["winter-shop-catalog"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        XCTAssertTrue(basket.waitForExistence(timeout: 6))
        XCTAssertEqual(basket.label, original)
    }

    @MainActor
    func testWinterWithoutEmbeddedRuntime() {
        let app = signedInHome(fixture: "--uitest-delivery-address", arguments: ["--catalog-no-bundle"])
        defer { app.terminate() }
        app.tabBars.buttons["Categories"].tap()
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.scrollViews["winter-store"].exists)
        capture("ZooGet Winter native fallback", app)
        addSampleTomatoesAndInspectBasket(app)
        app.buttons["winter-shop-catalog"].tap()
        XCTAssertTrue(app.buttons["winter-open-preview"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["open-basket"].exists)
    }

    @MainActor
    func testWinterRemainsAvailableDuringCheckout() {
        let app = signedInHome(fixture: "--uitest-razorpay-checkout")
        defer { app.terminate() }
        let scroll = app.scrollViews.firstMatch
        tap(app.buttons["delivery-check"], scrolling: scroll)
        expectation(for: NSPredicate(format: "label == %@", "You are in the configured delivery area."),
                    evaluatedWith: app.staticTexts["delivery-result"])
        waitForExpectations(timeout: 6)

        let add = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        tap(add, scrolling: scroll)
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 6)
        let originalBasket = basket.label
        basket.tap()
        tap(app.buttons["reserve-basket"], scrolling: scroll)
        let pay = app.buttons["pay-razorpay-test-order"]
        XCTAssertTrue(pay.waitForExistence(timeout: 6))
        let originalPayment = pay.label
        let close = app.buttons["close-basket"]
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))

        app.tabBars.buttons["Categories"].tap()
        let tea = app.buttons["winter-feature-tea"]
        let opened = tea.waitForExistence(timeout: 10)
        capture("ZooGet Categories with an active hold", app)
        XCTAssertTrue(opened)
        let resume = app.buttons["winter-return-checkout"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        addSampleTomatoesAndInspectBasket(app)

        app.buttons["winter-shop-catalog"].tap()
        let preview = app.buttons["winter-open-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertFalse(add.isEnabled)
        XCTAssertEqual(basket.label, originalBasket)
        capture("ZooGet Locked catalog after sample basket", app)

        preview.tap()
        XCTAssertTrue(tea.waitForExistence(timeout: 10))
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(pay.waitForExistence(timeout: 6))
        XCTAssertEqual(pay.label, originalPayment)
        XCTAssertTrue(app.buttons["release-basket"].exists)
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
    }

    @MainActor
    private func addSampleTomatoesAndInspectBasket(_ app: XCUIApplication, captureFlow: Bool = false) {
        let store = app.descendants(matching: .any)["winter-store"]
        tap(app.buttons["winter-deal-produce"], scrolling: store)
        // Tomatoes also appear below the campaign. Wait for the filter to finish.
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForNonExistence(timeout: 5))
        let tomatoes = app.buttons["add-tomatoes"]
        XCTAssertTrue(tomatoes.waitForExistence(timeout: 8))
        if captureFlow { capture("ZooGet Winter produce", app) }
        tap(tomatoes, scrolling: store)

        let basket = app.buttons["open-basket"]
        XCTAssertTrue(basket.waitForExistence(timeout: 6))
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 6)
        if captureFlow { capture("ZooGet Winter basket bar", app) }
        basket.tap()
        let close = app.buttons["close-basket"]
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Tomatoes"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testWinterSearchAndAisles() {
        let app = signedInPreview()
        defer { app.terminate() }
        let store = app.descendants(matching: .any)["winter-store"]
        let search = app.textFields["winter-search"]
        tap(search, scrolling: store)
        search.typeText("rice")
        XCTAssertTrue(app.buttons["add-ponni-rice"].waitForExistence(timeout: 8))
        if app.keyboards.firstMatch.exists { search.typeText("\n") }
        let clear = app.buttons["winter-clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 6))
        clear.tap()
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForExistence(timeout: 8))
        XCTAssertTrue(store.waitForExistence(timeout: 6))
        store.swipeUp(velocity: .slow)
        capture("ZooGet Winter aisles", app)
    }

    @MainActor
    private func signedInHome(fixture: String, suite: String = "zooget.winter-preview.\(UUID().uuidString)",
                              arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [fixture] + arguments
        app.launchEnvironment["ZOOGET_TEST_DEFAULTS"] = suite
        app.launch()
        let categories = app.tabBars.buttons["Categories"]
        if !suite.hasSuffix(".interactive") || !categories.waitForExistence(timeout: 3) {
            let email = app.textFields["staging-email"]
            XCTAssertTrue(email.waitForExistence(timeout: 10))
            email.tap()
            email.typeText("test@example.invalid")
            let password = app.secureTextFields["staging-password"]
            tap(password, scrolling: app.scrollViews.firstMatch)
            password.typeText("fixture-password")
            tap(app.buttons["staging-sign-in"], scrolling: app.scrollViews.firstMatch)
        }
        XCTAssertTrue(categories.waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func signedInPreview(suite: String = "zooget.winter-preview.\(UUID().uuidString)") -> XCUIApplication {
        let app = signedInHome(fixture: "--uitest-delivery-address", suite: suite)
        let categories = app.tabBars.buttons["Categories"]
        if !categories.isSelected { categories.tap() }
        let entry = app.buttons.matching(NSPredicate(
            format: "identifier IN %@", ["winter-feature-tea", "winter-open-preview"]
        )).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        if entry.identifier == "winter-open-preview" { entry.tap() }
        XCTAssertTrue(app.buttons["winter-feature-tea"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func tap(_ element: XCUIElement, scrolling scroll: XCUIElement, towardsTop: Bool = false) {
        _ = element.waitForExistence(timeout: 6)
        for _ in 0..<5 where !element.isHittable {
            XCTAssertTrue(scroll.waitForExistence(timeout: 5))
            if towardsTop {
                scroll.swipeDown(velocity: .slow)
            } else {
                scroll.swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(element.isHittable)
        element.tap()
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
