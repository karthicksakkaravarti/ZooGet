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
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        app.scrollViews.firstMatch.swipeUp()
        add.tap()
        let basket = app.buttons["open-basket"]
        let basketUpdated = NSPredicate(format: "label CONTAINS %@", "(1)")
        expectation(for: basketUpdated, evaluatedWith: basket)
        waitForExpectations(timeout: 5)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["open-account"].waitForExistence(timeout: 5))
        XCTAssertFalse(mobile.exists)
        basket.tap()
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
        XCTAssertFalse(app.buttons["open-orders"].exists)

        signInWithStagingFixture(app)
        XCTAssertTrue(app.buttons["open-account"].waitForExistence(timeout: 5))
        capture("ZooGet iPhone storefront with Orders", app)
        app.buttons["open-orders"].tap()
        XCTAssertTrue(app.staticTexts["You haven’t placed any orders yet."].waitForExistence(timeout: 5))
        app.buttons["open-sample-tracking"].tap()
        XCTAssertTrue(app.staticTexts["sample-tracking-note"].waitForExistence(timeout: 5))
        capture("ZooGet iPhone sample orders", app)

        app.buttons["customer-order-9D34D7A1-4C90-480F-9528-0468BB0E3221"].tap()
        let pin = app.staticTexts["revealed-delivery-pin"]
        let showPIN = app.buttons["show-delivery-pin"]
        XCTAssertTrue(showPIN.waitForExistence(timeout: 5))
        XCTAssertFalse(pin.exists)
        showPIN.tap()
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertEqual(pin.label, "0 4 1 5 9 2")
        capture("ZooGet iPhone sample delivery PIN", app)
        app.buttons["hide-delivery-pin"].tap()
        XCTAssertFalse(pin.exists)

        app.navigationBars["Sample order"].buttons.firstMatch.tap()
        app.buttons["customer-order-411DE0EA-5935-4843-B915-33B9B8B6606F"].tap()
        XCTAssertTrue(app.staticTexts["Delivered"].waitForExistence(timeout: 5))
        XCTAssertFalse(showPIN.exists)
        app.navigationBars["Sample order"].buttons.firstMatch.tap()
        app.buttons["close-sample-tracking"].tap()
        app.buttons["close-orders"].tap()

        signOut(app)
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-basket"].exists)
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

        let details = app.buttons["pack-details-tomatoes"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        reveal(details, in: app)
        XCTAssertTrue(app.staticTexts["printed-mrp-tomatoes"].label.contains("30"))
        details.tap()
        let label = app.staticTexts["pack-label"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertEqual(label.label, "Wash before use.")
        app.buttons["Done"].tap()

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
        place.tap()
        let retry = app.buttons["retry-test-order"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["release-basket"].exists)
        retry.tap()
        XCTAssertTrue(app.staticTexts["test-order-confirmed"].waitForExistence(timeout: 5))

        app.buttons["open-placed-order"].tap()
        let order = app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"]
        XCTAssertTrue(order.waitForExistence(timeout: 5))
        app.buttons["close-orders"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(0)"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)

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
        pay.tap()

        let status = app.buttons["check-razorpay-payment"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["razorpay-payment-confirmed"].exists)
        status.tap()
        XCTAssertTrue(app.staticTexts["razorpay-payment-confirmed"].waitForExistence(timeout: 5))
        app.buttons["open-placed-order"].tap()
        XCTAssertTrue(app.buttons["customer-order-A5416653-5459-4809-A15C-ADCD058C2330"].waitForExistence(timeout: 5))
        app.buttons["close-orders"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(0)"), evaluatedWith: app.buttons["open-basket"])
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testOrderCancellationRecoversAfterAnInterruptedResponseAndShowsRefundStatus() {
        let app = launch("--uitest-order-cancellation")
        defer { app.terminate() }
        signInWithStagingFixture(app)
        let orders = app.buttons["open-orders"]
        XCTAssertTrue(orders.waitForExistence(timeout: 6))
        orders.tap()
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
        let orders = app.buttons["open-orders"]
        XCTAssertTrue(orders.waitForExistence(timeout: 6))
        orders.tap()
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
        let orders = app.buttons["open-orders"]
        XCTAssertTrue(orders.waitForExistence(timeout: 6))
        orders.tap()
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
        app.buttons["open-orders"].tap()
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
        let orders = app.buttons["open-orders"]
        XCTAssertTrue(orders.waitForExistence(timeout: 6))
        orders.tap()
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
    func testDeliveryAddressAllowsAManualPinAndAppearsOnThePaidOrder() {
        let app = launch("--uitest-delivery-address")
        defer { app.terminate() }
        signInWithStagingFixture(app)

        let add = app.buttons["add-FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        app.scrollViews.firstMatch.swipeUp()
        reveal(add, in: app)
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

        let line = app.textFields["delivery-address-line"]
        let landmark = app.textFields["delivery-landmark"]
        let confirm = app.buttons["confirm-delivery-address"]
        XCTAssertTrue(line.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled)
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
        app.scrollViews.firstMatch.swipeUp()
        add.tap()
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 5)
        basket.tap()

        let reserve = app.buttons["reserve-basket"]
        XCTAssertTrue(reserve.waitForExistence(timeout: 5))
        reserve.tap()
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

        app.buttons["category-produce"].tap()
        let search = app.textFields["catalog-search"]
        search.tap()
        search.typeText("tom\n")

        let add = app.buttons["add-tomatoes"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-ponni-rice"].exists)
        revealStorefrontAction(add, in: app)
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
    func testStorefrontQuantityControlsKeepTheBasketSubtotalInSync() {
        let app = launch("--uitest")
        defer { app.terminate() }

        let produce = app.buttons["category-produce"]
        XCTAssertTrue(produce.waitForExistence(timeout: 5))
        produce.tap()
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
        XCTAssertTrue(basket.label.contains("Basket (0)"))
    }

    @MainActor
    private func revealStorefrontAction(_ element: XCUIElement, in app: XCUIApplication) {
        let catalog = app.scrollViews.firstMatch
        for _ in 0..<3 where !catalog.frame.contains(element.frame) || !element.isHittable {
            catalog.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(catalog.frame.contains(element.frame) && element.isHittable)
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
    private func signInWithPhoneFixture(_ app: XCUIApplication) {
        let phone = app.textFields["account-phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["open-orders"].exists)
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
        XCTAssertTrue(app.buttons["open-orders"].waitForExistence(timeout: 6))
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
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 where !element.isHittable {
            app.scrollViews.firstMatch.swipeUp()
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
        app.buttons["open-account"].tap()
        XCTAssertTrue(app.staticTexts["account-signed-in"].waitForExistence(timeout: 5))
        app.buttons["sign-out-account"].tap()
    }
}
