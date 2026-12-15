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
        XCTAssertTrue(app.tabBars.buttons["Account"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["account-otp"].exists)
        let add = app.buttons["add-tomatoes"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        revealStorefrontAction(add, in: app)
        add.tap()
        let basket = app.buttons["open-basket"]
        let basketUpdated = NSPredicate(format: "label CONTAINS %@", "(1)")
        expectation(for: basketUpdated, evaluatedWith: basket)
        waitForExpectations(timeout: 5)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Account"].waitForExistence(timeout: 5))
        XCTAssertFalse(mobile.exists)
        basket.tap()
        XCTAssertEqual(app.staticTexts["quantity-tomatoes"].label, "1")
        app.buttons["close-basket"].tap()
        signOut(app)

        XCTAssertTrue(mobile.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)
        XCTAssertFalse(app.tabBars.buttons["Account"].exists)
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
        XCTAssertFalse(app.tabBars.buttons["Orders"].exists)

        signInWithStagingFixture(app)
        XCTAssertTrue(app.tabBars.buttons["Account"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["category-produce"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["featured-offer"].exists)
        capture("ZooGet iPhone storefront with Orders", app)
        selectTab("Orders", in: app)
        XCTAssertTrue(app.staticTexts["You haven’t placed any orders yet."].waitForExistence(timeout: 5))
        tapVisible(app.buttons["open-sample-tracking"], in: app)
        XCTAssertTrue(app.staticTexts["sample-tracking-note"].waitForExistence(timeout: 5))
        capture("ZooGet iPhone sample orders", app)

        app.buttons["customer-order-9D34D7A1-4C90-480F-9528-0468BB0E3221"].tap()
        let pin = app.staticTexts["revealed-delivery-pin"]
        let showPIN = app.buttons["show-delivery-pin"]
        XCTAssertTrue(showPIN.waitForExistence(timeout: 5))
        XCTAssertFalse(pin.exists)
        tapVisible(showPIN, in: app)
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertEqual(pin.label, "0 4 1 5 9 2")
        tapVisible(app.buttons["hide-delivery-pin"], in: app)
        XCTAssertFalse(pin.exists)

        app.navigationBars["Sample order"].buttons.firstMatch.tap()
        tapVisible(app.buttons["customer-order-411DE0EA-5935-4843-B915-33B9B8B6606F"], in: app)
        XCTAssertTrue(app.staticTexts["Delivered"].waitForExistence(timeout: 5))
        XCTAssertFalse(showPIN.exists)
        app.navigationBars["Sample order"].buttons.firstMatch.tap()
        app.buttons["close-sample-tracking"].tap()
        selectTab("Home", in: app)

        signOut(app)
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)
    }

    @MainActor
    func testTabsKeepSearchBasketAndSavedProductAcrossAccountAndRelaunch() {
        let app = launch("--uitest-pack-details")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        for title in ["Home", "Categories", "Search", "Orders", "Account"] {
            XCTAssertTrue(app.tabBars.buttons[title].waitForExistence(timeout: 5))
        }
        let search = app.textFields["catalog-search"]
        XCTAssertFalse(search.exists)
        XCTAssertTrue(app.buttons["category-produce"].waitForExistence(timeout: 5))
        capture("ZooGet Home", app)
        tapVisible(app.buttons["open-search"], in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Search"].isSelected)
        search.tap()
        search.typeText("garden\n")
        let favourite = app.buttons["favourite-tomatoes"]
        let detail = app.buttons["product-details-tomatoes"]
        let add = app.buttons["add-tomatoes"]
        tapVisible(favourite, in: app)
        XCTAssertTrue(favourite.isSelected)
        tapVisible(detail, in: app)
        XCTAssertTrue(app.staticTexts["pack-label"].waitForExistence(timeout: 5))
        capture("ZooGet Product details", app)
        app.buttons["close-product-details"].tap()
        tapVisible(add, in: app)
        let basket = app.buttons["open-basket"]
        XCTAssertTrue(basket.waitForExistence(timeout: 5))
        XCTAssertTrue(basket.label.contains("Basket (1)"))
        capture("ZooGet Search and floating basket", app)

        selectTab("Orders", in: app)
        XCTAssertTrue(app.staticTexts["You haven’t placed any orders yet."].waitForExistence(timeout: 5))
        capture("ZooGet Orders empty", app)
        selectTab("Account", in: app)
        XCTAssertTrue(app.buttons["account-language"].waitForExistence(timeout: 5))
        capture("ZooGet Account", app)
        tapVisible(app.buttons["account-language"], in: app)
        XCTAssertTrue(app.tabBars.buttons["கணக்கு"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["ஆர்டர்கள்"].exists)
        tapVisible(app.buttons["account-language"], in: app)
        XCTAssertTrue(app.tabBars.buttons["Account"].waitForExistence(timeout: 5))
        tapVisible(app.buttons["account-favourites"], in: app)
        XCTAssertTrue(app.buttons["close-favourites"].waitForExistence(timeout: 5))
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        capture("ZooGet Favourites", app)
        app.buttons["close-favourites"].tap()
        tapVisible(app.buttons["account-orders"], in: app)
        XCTAssertTrue(app.tabBars.buttons["Orders"].isSelected)
        selectTab("Search", in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "garden")
        // Dismiss the keyboard before checking the floating basket on compact phones.
        if app.keyboards.firstMatch.exists { search.typeText("\n") }
        XCTAssertEqual(app.staticTexts["quick-quantity-tomatoes"].label, "Tomatoes, 1")
        XCTAssertTrue(basket.label.contains("Basket (1)"))
        tapVisible(basket, in: app)
        XCTAssertTrue(app.staticTexts["quantity-tomatoes"].waitForExistence(timeout: 5))
        capture("ZooGet Basket", app)
        app.buttons["close-basket"].tap()

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["open-favourites"].waitForExistence(timeout: 6))
        app.buttons["open-favourites"].tap()
        XCTAssertTrue(app.buttons["close-favourites"].waitForExistence(timeout: 5))
        // The Home tile can remain in the accessibility hierarchy behind the sheet.
        let saved = app.scrollViews["saved-products"]
        let savedHeart = saved.buttons["favourite-tomatoes"]
        XCTAssertTrue(savedHeart.waitForExistence(timeout: 5))
        XCTAssertTrue(savedHeart.isSelected)
        tapVisible(savedHeart, in: app)
        XCTAssertTrue(saved.buttons["product-details-tomatoes"].waitForNonExistence(timeout: 5))
        app.buttons["close-favourites"].tap()
        XCTAssertTrue(basket.label.contains("Basket (1)"))
    }

    @MainActor
    func testLeavingOrdersHidesRevealedPINOnReturn() {
        let app = launch("--uitest")
        defer { app.terminate() }
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-9D34D7A1-4C90-480F-9528-0468BB0E3221"]
        XCTAssertTrue(order.waitForExistence(timeout: 5))
        capture("ZooGet Orders history", app)
        order.tap()
        let show = app.buttons["show-delivery-pin"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        capture("ZooGet Tracking timeline", app)
        tapVisible(show, in: app)
        let pin = app.staticTexts["revealed-delivery-pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        selectTab("Home", in: app)
        selectTab("Orders", in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        XCTAssertFalse(pin.exists)
    }

    @MainActor
    func testOrderUpdateOpensVerifiedLateTargetAndRemembersReadingIt() {
        let app = launch("--uitest-delivery-target")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        let id = "A5416653-5459-4809-A15C-ADCD058C2330"
        selectTab("Orders", in: app)
        XCTAssertTrue(app.buttons["customer-order-\(id)"].waitForExistence(timeout: 6))
        app.buttons["open-updates"].tap()
        XCTAssertTrue(app.buttons["read-all-updates"].waitForExistence(timeout: 6))
        capture("ZooGet Order updates", app)
        tapVisible(app.buttons["order-update-\(id)"], in: app)
        let target = app.descendants(matching: .any)["customer-delivery-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 6))
        XCTAssertTrue(target.label.contains("Test delivery target"))
        XCTAssertTrue(target.label.contains("Delivery is running late"))
        XCTAssertTrue(target.label.contains("IST"))
        XCTAssertFalse(app.buttons["show-delivery-pin"].exists)
        capture("ZooGet Late delivery target", app)
        app.terminate()
        app.launch()
        selectTab("Orders", in: app)
        XCTAssertTrue(app.buttons["customer-order-\(id)"].waitForExistence(timeout: 6))
        app.buttons["open-updates"].tap()
        XCTAssertTrue(app.buttons["order-update-\(id)"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["read-all-updates"].exists)
    }

    @MainActor
    func testBuyAgainWaitsForAnExplicitQuantityAndUsesCurrentBasket() {
        let app = launch("--uitest-item-refunds")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        openBuyAgain(in: app)
        let id = "FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"
        let add = app.buttons["add-\(id)"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)
        XCTAssertFalse(app.staticTexts["quick-quantity-\(id)"].exists)
        tapVisible(add, in: app)
        let basket = app.buttons["open-basket"]
        XCTAssertTrue(basket.waitForExistence(timeout: 5))
        XCTAssertTrue(basket.label.contains("Basket (1)"))
        XCTAssertTrue(basket.label.filter { !$0.isWhitespace }.contains("₹28"))
        capture("ZooGet Buy again", app)
        tapVisible(basket, in: app)
        let quantity = app.staticTexts["quantity-\(id)"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 5))
        XCTAssertEqual(quantity.label, "1")
    }

    @MainActor
    func testBuyAgainDoesNotSubstituteAnUnlistedProductWithTheSameName() {
        let app = launch("--uitest-order-aftercare")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        openBuyAgain(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["buy-again-unavailable"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-tomatoes"].exists)
        XCTAssertFalse(app.buttons["open-basket"].exists)
        app.buttons["close-buy-again"].tap()
        selectTab("Home", in: app)
        XCTAssertTrue(app.buttons["add-tomatoes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["open-basket"].label.contains("Basket (0)"))
    }

    @MainActor
    private func openBuyAgain(in app: XCUIApplication) {
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()
        tapVisible(app.buttons["buy-again"], in: app)
        XCTAssertTrue(app.buttons["close-buy-again"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testTamilShoppingAtAccessibilityTextSize() {
        let app = launch("--uitest", largeText: true)
        defer { app.terminate() }
        let language = app.buttons["language-toggle"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        tapVisible(language, in: app)
        XCTAssertTrue(app.tabBars.buttons["ஆர்டர்கள்"].waitForExistence(timeout: 5))
        capture("ZooGet Tamil Home at accessibility size", app)
        tapVisible(app.buttons["category-produce"], in: app)
        let tomato = app.buttons["add-tomatoes"]
        reveal(tomato, in: app)
        XCTAssertTrue(tomato.isHittable)
        XCTAssertEqual(tomato.label, "சேர் தக்காளி")
        XCTAssertFalse(app.buttons["add-ponni-rice"].exists)
        tomato.tap()
        let basket = app.buttons["open-basket"]
        XCTAssertTrue(basket.waitForExistence(timeout: 5))
        XCTAssertTrue(basket.label.contains("கூடை (1)"))
        capture("ZooGet Tamil Categories at accessibility size", app)
        tapVisible(basket, in: app)
        XCTAssertTrue(app.staticTexts["தக்காளி"].waitForExistence(timeout: 5))
        capture("ZooGet Tamil Basket at accessibility size", app)
        tapVisible(app.buttons["remove-tomatoes"], in: app)
        XCTAssertTrue(app.staticTexts["உங்கள் கூடை காலியாக உள்ளது."].waitForExistence(timeout: 5))
    }

    @MainActor
    func testEmptyCatalogRefreshShowsNewlyListedProducts() {
        let app = launch("--uitest-catalog-refresh")
        defer { app.terminate() }
        signInWithStagingFixture(app)

        let refresh = app.buttons["catalog-refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-tomatoes"].exists)
        reveal(refresh, in: app)
        refresh.tap()
        XCTAssertTrue(app.buttons["add-tomatoes"].waitForExistence(timeout: 5))
        XCTAssertFalse(refresh.exists)
    }

    @MainActor
    func testPrintedMRPAndPackDetailsAreAvailableBeforeAddingTheItem() {
        let app = launch("--uitest-pack-details")
        defer { app.terminate() }
        signInWithStagingFixture(app)

        let offer = app.buttons["featured-offer"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        XCTAssertTrue(offer.label.filter { !$0.isWhitespace }.contains("Save₹2onMRP"))
        tapVisible(offer, in: app)
        XCTAssertTrue(app.staticTexts["pack-label"].waitForExistence(timeout: 5))
        app.buttons["close-product-details"].tap()

        let details = app.buttons["pack-details-tomatoes"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        reveal(details, in: app)
        XCTAssertTrue(app.staticTexts["printed-mrp-tomatoes"].label.contains("30"))
        details.tap()
        let label = app.staticTexts["pack-label"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertEqual(label.label, "Wash before use.")
        app.buttons["close-product-details"].tap()

        let add = app.buttons["add-tomatoes"]
        reveal(add, in: app)
        add.tap()
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "28"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testReturningToTheAppRefreshesAnEmptyCatalog() {
        let app = launch("--uitest-catalog-refresh")
        defer { app.terminate() }
        signInWithStagingFixture(app)

        let refresh = app.buttons["catalog-refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-tomatoes"].exists)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["add-tomatoes"].waitForExistence(timeout: 5))
        XCTAssertFalse(refresh.exists)
    }

    @MainActor
    func testStagingCheckoutRetriesTheSameHoldAndShowsTheOrder() {
        let app = launch("--uitest-staging-checkout")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        holdFixtureBasket(app)
        let add = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        let basket = app.buttons["open-basket"]
        let reserve = app.buttons["reserve-basket"]
        let place = app.buttons["place-test-order"]
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        tapVisible(place, in: app)
        let retry = app.buttons["retry-test-order"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["release-basket"].exists)
        tapVisible(retry, in: app)
        XCTAssertTrue(app.staticTexts["test-order-confirmed"].waitForExistence(timeout: 5))

        tapVisible(app.buttons["open-placed-order"], in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 5))
        selectTab("Home", in: app)
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(0)"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)

        revealStorefrontAction(add, in: app)
        add.tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)
        basket.tap()
        XCTAssertTrue(reserve.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["test-order-confirmed"].exists)
    }

    @MainActor
    func testRazorpayCheckoutChecksServerStatusBeforeShowingAnOrder() {
        let app = launch("--uitest-razorpay-checkout")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        holdFixtureBasket(app)

        let pay = app.buttons["pay-razorpay-test-order"]
        XCTAssertTrue(pay.waitForExistence(timeout: 5))
        XCTAssertTrue(pay.label.contains("₹"))
        capture("ZooGet Checkout on hold", app)
        tapVisible(pay, in: app)

        let status = app.buttons["check-razorpay-payment"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["razorpay-payment-confirmed"].exists)
        tapVisible(status, in: app)
        XCTAssertTrue(app.staticTexts["razorpay-payment-confirmed"].waitForExistence(timeout: 5))
        tapVisible(app.buttons["open-placed-order"], in: app)
        XCTAssertTrue(app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"].waitForExistence(timeout: 5))
        selectTab("Home", in: app)
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(0)"), evaluatedWith: app.buttons["open-basket"])
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testRestoredPaymentDoesNotShareOrAnnounceTheRefreshedCart() {
        let app = launch("--uitest-razorpay-checkout")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        holdFixtureBasket(app)
        let pay = app.buttons["pay-razorpay-test-order"]
        XCTAssertTrue(pay.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["checkout-share"].exists)
        tapVisible(pay, in: app)
        XCTAssertTrue(app.buttons["check-razorpay-payment"].waitForExistence(timeout: 5))

        app.terminate()
        app.launchArguments.append("--uitest-repriced")
        app.launch()
        let cart = app.buttons["open-basket"]
        XCTAssertTrue(app.buttons["header-basket"].waitForExistence(timeout: 7))
        XCTAssertTrue(cart.label.contains("Review checkout"))
        XCTAssertTrue(cart.label.filter { !$0.isWhitespace }.contains("₹28"))
        XCTAssertFalse(cart.label.contains("42"))
        tapVisible(cart, in: app)
        XCTAssertTrue(app.buttons["check-razorpay-payment"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["checkout-share"].exists)
        XCTAssertFalse(app.buttons["checkout-search"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["basket-subtotal"].label.filter { !$0.isWhitespace }.contains("₹28"))
    }

    @MainActor
    func testOrderCancellationRecoversAfterAnInterruptedResponseAndShowsRefundStatus() {
        let app = launch("--uitest-order-cancellation")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()

        let cancel = app.buttons["cancel-customer-order"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        reveal(cancel, in: app)
        cancel.tap()
        let dialog = app.alerts["Cancel this test order?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 6))
        dialog.buttons["Keep order"].tap()
        XCTAssertTrue(cancel.exists)

        cancel.tap()
        dialog.buttons["Cancel test order"].tap()
        let status = app.staticTexts["order-refund-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertEqual(status.label, "Test refund pending")
        XCTAssertTrue(app.staticTexts["order-status-cancelled"].exists)
        XCTAssertFalse(cancel.exists)
        XCTAssertFalse(app.buttons["show-delivery-pin"].exists)

        let check = app.buttons["check-order-refund"]
        reveal(check, in: app)
        check.tap()
        expectation(for: NSPredicate(format: "label == %@", "Test refund complete"), evaluatedWith: status)
        waitForExpectations(timeout: 6)
        XCTAssertFalse(check.exists)
    }

    @MainActor
    func testDeliveredOrderShowsItemRefundAndRefreshesItsStatus() {
        let app = launch("--uitest-item-refunds")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()

        let refundID = "14742CAB-96B5-4F27-81E8-692B26E7DBF1"
        let item = app.descendants(matching: .any)["order-item-refund-\(refundID)"]
        let status = app.staticTexts["order-item-refund-status-\(refundID)"]
        XCTAssertTrue(app.staticTexts["order-item-refunds"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["order-status-delivered"].exists)
        XCTAssertTrue(item.exists)
        XCTAssertTrue(app.staticTexts["Tomatoes × 1"].exists)
        XCTAssertTrue(item.label.contains("₹28"))
        XCTAssertEqual(status.label, "Test refund pending")
        XCTAssertFalse(app.buttons["show-delivery-pin"].exists)
        XCTAssertFalse(app.buttons["cancel-customer-order"].exists)

        app.buttons["refresh-orders"].tap()
        expectation(for: NSPredicate(format: "label == %@", "Test refund complete"), evaluatedWith: status)
        waitForExpectations(timeout: 6)
    }

    @MainActor
    func testTestReceiptAndSupportRetryReuseTheSameTicket() {
        let app = launch("--uitest-order-aftercare")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()
        let open = app.buttons["open-order-aftercare"]
        reveal(open, in: app)
        open.tap()

        XCTAssertTrue(app.staticTexts["staging-order-receipt"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Razorpay Test Mode"].exists)
        XCTAssertTrue(app.staticTexts["Tomatoes × 2"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["receipt-real-charge"].label.contains("₹0"))
        XCTAssertTrue(app.descendants(matching: .any)["receipt-processed-refund"].label.contains("₹28"))
        XCTAssertFalse(app.staticTexts["12 Market Street"].exists)
        capture("ZooGet Receipt", app)
        let picker = app.descendants(matching: .any)["order-support-category"].firstMatch
        reveal(picker, in: app)
        picker.tap()
        let delivery = app.buttons["Delivery"].firstMatch
        XCTAssertTrue(delivery.waitForExistence(timeout: 6))
        delivery.tap()
        let submit = app.buttons["submit-order-support"]
        reveal(submit, in: app)
        submit.tap()
        XCTAssertTrue(app.staticTexts["order-support-error"].waitForExistence(timeout: 6))
        reveal(submit, in: app)
        submit.tap()
        XCTAssertTrue(app.staticTexts["order-support-sent"].waitForExistence(timeout: 6))
        let ticket = app.descendants(matching: .any)["support-ticket-6A67A5BE-1EF2-430E-819C-EF38BD0A3B61"]
        XCTAssertTrue(ticket.exists)
        XCTAssertTrue(ticket.label.contains("Open"))
    }

    @MainActor
    func testPilotCancellationShowsFullPaidAmountAndRecoversLostResponse() {
        let app = launch("--uitest-pilot-order-cancellation")
        defer { app.terminate() }
        signInWithPhoneFixture(app)
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()
        let cancel = app.buttons["cancel-customer-order"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        reveal(cancel, in: app)
        cancel.tap()
        let dialog = app.alerts["Cancel this order?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 6))
        XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "₹33.25")).firstMatch.exists)
        dialog.buttons["Keep order"].tap()
        XCTAssertTrue(cancel.exists)
        cancel.tap()
        dialog.buttons["Cancel order"].tap()
        let refund = app.staticTexts["order-refund-status"]
        XCTAssertTrue(refund.waitForExistence(timeout: 8))
        XCTAssertEqual(refund.label, "Refund pending")
        XCTAssertTrue(app.staticTexts["order-status-cancelled"].exists)
        let check = app.buttons["check-order-refund"]
        reveal(check, in: app)
        check.tap()
        let resume = app.buttons["continue-order-refund"]
        reveal(resume, in: app)
        XCTAssertTrue(resume.isEnabled)
        XCTAssertEqual(refund.label, "Refund pending")
        resume.tap()
        expectation(for: NSPredicate(format: "label == %@", "Refund processed"), evaluatedWith: refund)
        waitForExpectations(timeout: 6)
        XCTAssertFalse(resume.exists)
    }

    @MainActor
    func testPilotReceiptShowsCapturedTotalAndRetriesSupportAfterRelaunch() {
        let app = launch("--uitest-pilot-order-aftercare")
        defer { app.terminate() }
        signInWithPhoneFixture(app)

        app.terminate()
        app.launch()
        selectTab("Orders", in: app)
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()
        let open = app.buttons["open-order-aftercare"]
        reveal(open, in: app)
        open.tap()

        XCTAssertTrue(app.staticTexts["pilot-order-receipt"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Razorpay payment"].exists)
        XCTAssertFalse(app.staticTexts["Razorpay Test Mode"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["receipt-real-charge"].exists)
        let recall = app.descendants(matching: .any)["receipt-fulfillment-notice"].firstMatch
        XCTAssertTrue(recall.exists)
        XCTAssertTrue(recall.label.contains("A product recall affects this order."))
        let total = app.descendants(matching: .any)["receipt-paid-total"]
        reveal(total, in: app)
        XCTAssertTrue(total.label.contains("₹33.25"))
        XCTAssertTrue(app.descendants(matching: .any)["receipt-delivery-fee"].label.contains("₹4"))
        XCTAssertTrue(app.descendants(matching: .any)["receipt-included-tax"].label.contains("₹0.9"))
        XCTAssertTrue(app.descendants(matching: .any)["receipt-additional-tax"].label.contains("₹1.25"))
        let review = app.descendants(matching: .any)["receipt-refund-under-review"].firstMatch
        reveal(review, in: app)
        XCTAssertTrue(review.label.contains("Refund under review"))
        XCTAssertTrue(review.label.filter { !$0.isWhitespace }.contains("₹28"))
        XCTAssertFalse(app.descendants(matching: .any)["receipt-processed-refund"].exists)

        let picker = app.descendants(matching: .any)["order-support-category"].firstMatch
        reveal(picker, in: app)
        picker.tap()
        let delivery = app.buttons["Delivery"].firstMatch
        XCTAssertTrue(delivery.waitForExistence(timeout: 6))
        delivery.tap()
        let submit = app.buttons["submit-order-support"]
        reveal(submit, in: app)
        submit.tap()
        XCTAssertTrue(app.staticTexts["order-support-error"].waitForExistence(timeout: 6))
        reveal(submit, in: app)
        submit.tap()
        XCTAssertTrue(app.staticTexts["order-support-sent"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any)["support-ticket-6A67A5BE-1EF2-430E-819C-EF38BD0A3B61"].exists)
    }

    @MainActor
    func testAddressBookOutsideCoverageAndSavedPlaceRecovery() {
        continueAfterFailure = false
        let app = launch("--uitest-outside-address")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        let header = app.buttons["open-delivery-address"]
        let add = app.buttons["add-delivery-address"]
        let search = app.textFields["delivery-place-search"]
        let current = app.buttons["use-device-delivery-location"]
        let outside = app.staticTexts["outside-delivery-title"]
        let confirm = app.buttons["confirm-delivery-address"]
        let selected = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'delivery-select-'")).firstMatch
        let pin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'delivery-pin-'")).firstMatch
        tapVisible(header, in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        capture("ZooGet Location picker", app)
        tapVisible(current, in: app)
        XCTAssertTrue(outside.waitForExistence(timeout: 7))
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
        capture("ZooGet Outside delivery area", app)
        tapVisible(app.buttons["change-outside-location"], in: app)
        tapVisible(add, in: app)
        tapVisible(app.buttons["expand-delivery-map"], in: app)
        capture("ZooGet Delivery pin", app)
        tapVisible(app.buttons["apply-delivery-pin"], in: app)
        let street = app.textFields["delivery-address-line"]
        tapVisible(street, in: app)
        street.typeText("12 Market Street\n")
        let landmark = app.textFields["delivery-landmark"]
        XCTAssertTrue(landmark.waitForExistence(timeout: 5))
        landmark.typeText("Clock tower\n")
        tapVisible(app.buttons["delivery-label-work"], in: app)
        tapVisible(confirm, in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        XCTAssertTrue(header.label.contains("Work"))
        XCTAssertFalse(outside.exists)
        capture("ZooGet Shop with address", app)
        tapVisible(header, in: app)
        tapVisible(pin, in: app)
        XCTAssertTrue(pin.label.contains("Unpin"))
        capture("ZooGet Saved addresses", app)
        tapVisible(search, in: app)
        search.typeText("clock\n")
        XCTAssertTrue(selected.exists)
        XCTAssertFalse(add.exists)
        tapVisible(app.buttons["clear-delivery-place-search"], in: app)
        tapVisible(current, in: app)
        XCTAssertTrue(outside.waitForExistence(timeout: 6))
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        capture("ZooGet Outside with saved place", app)
        tapVisible(selected, in: app)
        XCTAssertTrue(outside.waitForNonExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(header.waitForExistence(timeout: 7))
        expectation(for: NSPredicate(format: "label CONTAINS %@", "Work"), evaluatedWith: header)
        waitForExpectations(timeout: 6)
        selectTab("Account", in: app)
        tapVisible(app.buttons["account-address"], in: app)
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(pin.label.contains("Unpin"))
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'delivery-edit-'")).firstMatch
        tapVisible(edit, in: app)
        let homeLabel = app.buttons["delivery-label-home"]
        XCTAssertTrue(homeLabel.waitForExistence(timeout: 5))
        if homeLabel.frame.maxY > confirm.frame.minY {
            let field = app.textFields["delivery-address-line"]
            field.swipeUp(velocity: .slow)
        }
        tapVisible(homeLabel, in: app)
        XCTAssertTrue(homeLabel.isSelected)
        tapVisible(confirm, in: app)
        tapVisible(app.buttons["account-address"], in: app)
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(pin.label.contains("Home"))
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'delivery-remove-'")).firstMatch
        tapVisible(remove, in: app)
        tapVisible(app.alerts.firstMatch.buttons.matching(identifier: "confirm-remove-delivery-place").firstMatch, in: app)
        XCTAssertTrue(selected.waitForNonExistence(timeout: 5))
        tapVisible(app.buttons["close-delivery-address"], in: app)
        selectTab("Home", in: app)
        XCTAssertFalse(header.label.contains("Market Street"))
    }

    @MainActor
    func testInsideCurrentLocationStillNeedsHouseDetailsAndExplicitConfirmation() {
        continueAfterFailure = false
        let app = launch("--uitest-delivery-address")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        tapVisible(app.buttons["open-delivery-address"], in: app)
        tapVisible(app.buttons["use-device-delivery-location"], in: app)
        let confirm = app.buttons["confirm-delivery-address"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 7))
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertTrue(app.textFields["delivery-address-line"].exists)
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
        capture("ZooGet Confirm current location", app)
        app.terminate()
        app.launch()
        let header = app.buttons["open-delivery-address"]
        XCTAssertTrue(header.waitForExistence(timeout: 7))
        XCTAssertTrue(header.label.contains("Set location"))
        tapVisible(header, in: app)
        let search = app.textFields["delivery-place-search"]
        tapVisible(search, in: app)
        search.typeText("z\n")
        tapVisible(app.buttons["delivery-search-manual"], in: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled)
    }

    @MainActor
    func testTamilOutsideAreaAtLargeText() {
        continueAfterFailure = false
        let app = launch("--uitest-outside-address", largeText: true)
        defer { app.terminate() }
        signInWithStagingFixture(app)
        tapVisible(app.buttons["language-toggle"], in: app)
        tapVisible(app.buttons["open-delivery-address"], in: app)
        XCTAssertTrue(app.textFields["delivery-place-search"].waitForExistence(timeout: 6))
        capture("ZooGet Tamil location picker", app)
        tapVisible(app.buttons["use-device-delivery-location"], in: app)
        XCTAssertTrue(app.staticTexts["outside-delivery-title"].waitForExistence(timeout: 7))
        capture("ZooGet Tamil outside area", app)
        tapVisible(app.buttons["change-outside-location"], in: app)
        XCTAssertTrue(app.buttons["add-delivery-address"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testDeliveryAddressAllowsAManualPinAndAppearsOnThePaidOrder() {
        let app = launch("--uitest-delivery-address")
        defer { app.terminate() }
        signInWithStagingFixture(app)

        let add = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        revealStorefrontAction(add, in: app)
        add.tap()
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)
        basket.tap()

        let reserve = app.buttons["reserve-basket"]
        let edit = app.buttons["basket-delivery-address"]
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        XCTAssertFalse(reserve.exists)
        edit.tap()
        tapVisible(app.buttons["add-delivery-address"], in: app)

        let line = app.textFields["delivery-address-line"]
        let landmark = app.textFields["delivery-landmark"]
        let confirm = app.buttons["confirm-delivery-address"]
        XCTAssertTrue(line.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled)
        capture("ZooGet Delivery address", app)
        reveal(line, in: app)
        line.tap()
        line.typeText("12 Market Street\n")
        reveal(landmark, in: app)
        landmark.tap()
        landmark.typeText("Clock tower\n")
        reveal(confirm, in: app)
        confirm.tap()

        XCTAssertTrue(reserve.waitForExistence(timeout: 8))
        reveal(reserve, in: app)
        reserve.tap()
        let pay = app.buttons["pay-razorpay-test-order"]
        XCTAssertTrue(pay.waitForExistence(timeout: 6))
        XCTAssertFalse(edit.exists)
        reveal(pay, in: app)
        pay.tap()

        let check = app.buttons["check-razorpay-payment"]
        XCTAssertTrue(check.waitForExistence(timeout: 6))
        reveal(check, in: app)
        check.tap()
        let viewOrders = app.buttons["open-placed-order"]
        XCTAssertTrue(viewOrders.waitForExistence(timeout: 6))
        reveal(viewOrders, in: app)
        viewOrders.tap()
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        order.tap()
        XCTAssertTrue(app.staticTexts["12 Market Street"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Nearby landmark · Clock tower"].exists)
    }

    @MainActor
    private func holdFixtureBasket(_ app: XCUIApplication) {
        let delivery = app.buttons["delivery-check"]
        XCTAssertTrue(delivery.waitForExistence(timeout: 5))
        delivery.tap()
        let coverage = app.staticTexts["delivery-result"]
        expectation(for: NSPredicate(format: "label == %@", "You are in the configured delivery area."), evaluatedWith: coverage)
        waitForExpectations(timeout: 5)

        let add = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        revealStorefrontAction(add, in: app)
        add.tap()
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)
        basket.tap()

        let reserve = app.buttons["reserve-basket"]
        tapVisible(reserve, in: app)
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
        XCTAssertFalse(app.tabBars.buttons["Account"].exists)
        app.buttons["delivery-check"].tap()
        XCTAssertTrue(app.staticTexts["delivery-result"].exists)

        tapVisible(app.buttons["category-produce"], in: app)
        XCTAssertTrue(app.tabBars.buttons["Categories"].isSelected)
        XCTAssertTrue(app.buttons["add-tomatoes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-ponni-rice"].exists)
        capture("ZooGet Categories", app)
        selectTab("Search", in: app)
        let search = app.textFields["catalog-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("tom\n")

        let add = app.buttons["add-tomatoes"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-ponni-rice"].exists)
        revealStorefrontAction(add, in: app)
        add.tap()

        tapVisible(app.buttons["open-basket"], in: app)
        XCTAssertTrue(app.staticTexts["Tomatoes"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["quantity-tomatoes"].label, "1")
        app.buttons["close-basket"].tap()

        app.terminate()
        app.launch()
        tapVisible(app.buttons["language-toggle"], in: app)
        tapVisible(app.buttons["open-basket"], in: app)
        XCTAssertTrue(app.staticTexts["தக்காளி"].waitForExistence(timeout: 5))
        app.buttons["remove-tomatoes"].tap()
        XCTAssertTrue(app.staticTexts["உங்கள் கூடை காலியாக உள்ளது."].exists)
    }

    @MainActor
    func testCheckoutSuggestionsSaveForLaterAndSearchPreserveTheRestOfTheCart() {
        let app = launch("--uitest")
        defer { app.terminate() }
        tapVisible(app.buttons["category-produce"], in: app)
        let add = app.buttons["add-tomatoes"]
        revealStorefrontAction(add, in: app)
        add.tap()
        let cart = app.buttons["open-basket"]
        tapVisible(cart, in: app)
        let suggestion = app.buttons["checkout-suggestion-ponni-rice"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["checkout-share"].exists)
        suggestion.tap()
        let rice = app.buttons["checkout-save-line-ponni-rice"]
        XCTAssertTrue(rice.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["basket-subtotal"].label.filter { !$0.isWhitespace }.contains("₹107"))
        capture("ZooGet Checkout added suggestion", app)
        tapVisible(rice, in: app)
        XCTAssertTrue(rice.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["quantity-tomatoes"].exists)
        app.buttons["checkout-search"].tap()
        XCTAssertTrue(app.textFields["catalog-search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Search"].isSelected)
        XCTAssertTrue(cart.label.filter { !$0.isWhitespace }.contains("₹28"))
        tapVisible(app.buttons["open-favourites"], in: app)
        let saved = app.descendants(matching: .any)["saved-products"]
        XCTAssertTrue(saved.buttons["product-details-ponni-rice"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testStorefrontQuantityControlsKeepTheBasketSubtotalInSync() {
        let app = launch("--uitest")
        defer { app.terminate() }

        let produce = app.buttons["category-produce"]
        XCTAssertTrue(produce.waitForExistence(timeout: 5))
        tapVisible(produce, in: app)
        XCTAssertTrue(app.tabBars.buttons["Categories"].isSelected)
        let add = app.buttons["add-tomatoes"]
        revealStorefrontAction(add, in: app)
        XCTAssertEqual(add.label, "Add Tomatoes")
        add.tap()
        let quantity = app.staticTexts["quick-quantity-tomatoes"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 5))
        XCTAssertEqual(quantity.label, "Tomatoes, 1")
        add.tap()
        XCTAssertEqual(quantity.label, "Tomatoes, 2")
        let basket = app.buttons["open-basket"]
        XCTAssertTrue(basket.label.contains("Basket (2)"))
        XCTAssertTrue(basket.label.filter { !$0.isWhitespace }.contains("₹56"))

        let remove = app.buttons["quick-remove-tomatoes"]
        XCTAssertEqual(remove.label, "Remove Tomatoes")
        remove.tap()
        XCTAssertTrue(basket.label.filter { !$0.isWhitespace }.contains("₹28"))
        remove.tap()
        XCTAssertFalse(quantity.exists)
        XCTAssertTrue(add.exists)
        XCTAssertTrue(basket.waitForNonExistence(timeout: 5))
        selectTab("Home", in: app)
        XCTAssertTrue(basket.waitForExistence(timeout: 5))
        XCTAssertTrue(basket.label.contains("Basket (0)"))
    }

    @MainActor
    private func revealStorefrontAction(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app, requireFullFrame: true)
        XCTAssertTrue(app.scrollViews.firstMatch.frame.contains(element.frame) && element.isHittable)
    }

    @MainActor
    private func launch(_ mode: String, largeText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [mode]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
        app.launchEnvironment = ["ZOOGET_TEST_DEFAULTS": "zooget.ui-tests.\(UUID().uuidString)"]
        app.launch()
        return app
    }

    @MainActor
    private func signInWithPhoneFixture(_ app: XCUIApplication) {
        let phone = app.textFields["account-phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 6))
        XCTAssertFalse(app.tabBars.buttons["Orders"].exists)
        phone.tap()
        phone.typeText("9876543210")
        let send = app.buttons["send-account-code"]
        reveal(send, in: app)
        send.tap()
        let code = app.textFields["account-otp"]
        XCTAssertTrue(code.waitForExistence(timeout: 6))
        code.tap()
        code.typeText("123456")
        let verify = app.buttons["verify-account-code"]
        reveal(verify, in: app)
        verify.tap()
        XCTAssertTrue(app.tabBars.buttons["Orders"].waitForExistence(timeout: 6))
    }

    @MainActor
    private func signInWithStagingFixture(_ app: XCUIApplication) {
        let email = app.textFields["staging-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        email.tap()
        email.typeText("test@example.invalid")
        let password = app.secureTextFields["staging-password"]
        reveal(password, in: app)
        password.tap()
        password.typeText("fixture-password")
        let signIn = app.buttons["staging-sign-in"]
        reveal(signIn, in: app)
        signIn.tap()
    }

    @MainActor
    private func selectTab(_ title: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 6), "Tab missing: \(title)")
        tab.tap()
        XCTAssertTrue(tab.isSelected, "Expected selected tab: \(title)")
    }

    @MainActor
    private func tapVisible(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        XCTAssertTrue(element.isHittable)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, requireFullFrame: Bool = false) {
        let scroll = app.scrollViews.firstMatch
        if !element.exists { _ = element.waitForExistence(timeout: 2) }
        for _ in 0..<5 {
            if element.isHittable && (!requireFullFrame || scroll.frame.contains(element.frame)) { return }
            if element.exists, !element.frame.isEmpty, element.frame.midY < scroll.frame.midY {
                scroll.swipeDown(velocity: .slow)
            } else {
                scroll.swipeUp(velocity: .slow)
            }
        }
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func signOut(_ app: XCUIApplication) {
        selectTab("Account", in: app)
        XCTAssertTrue(app.staticTexts["account-signed-in"].waitForExistence(timeout: 5))
        tapVisible(app.buttons["sign-out-account"], in: app)
    }
}
