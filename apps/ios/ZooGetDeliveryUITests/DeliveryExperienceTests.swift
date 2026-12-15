import XCTest

final class DeliveryExperienceTests: XCTestCase {
    @MainActor
    private func launch(_ options: String..., large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-rider"] + options
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
        app.launch()
        return app
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "ZooGet Delivery " + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func control(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor
    private func tap(_ button: XCUIElement, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(button.waitForExistence(timeout: 6), file: file, line: line)
        for _ in 0..<6 where !button.isHittable {
            let scroll = app.scrollViews.firstMatch
            if button.frame.midY < scroll.frame.midY { scroll.swipeDown(velocity: .slow) }
            else { scroll.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(button.isHittable && button.isEnabled, file: file, line: line)
        button.tap()
    }

    @MainActor
    func testSignInAvailabilityAndSessionPrivacy() {
        let app = launch("--show-login")
        defer { app.terminate() }
        let email = app.textFields["delivery-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 6))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        capture("Sign in", app)
        email.tap()
        email.typeText("rider@example.invalid\n")
        let password = app.secureTextFields["delivery-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.typeText("fixture\n")
        let available = app.buttons["delivery-availability"]
        XCTAssertTrue(available.waitForExistence(timeout: 6))
        for label in ["Dashboard", "Active", "History", "Earnings", "Profile"] {
            XCTAssertTrue(app.tabBars.buttons[label].exists)
        }
        capture("Dashboard", app)
        tap(available, app)
        XCTAssertEqual(available.label, "Pause")
        tap(app.tabBars.buttons["Profile"], app)
        XCTAssertTrue(control("delivery-profile-identity", in: app).waitForExistence(timeout: 5))
        capture("Profile", app)
        tap(app.buttons["delivery-sign-out"], app)
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        XCTAssertFalse(available.exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    @MainActor
    func testNewAssignmentAlertsAndPrivateHistory() {
        let app = launch("--incoming")
        defer { app.terminate() }
        XCTAssertTrue(control("delivery-empty-queue", in: app).waitForExistence(timeout: 6))
        capture("Waiting for work", app)
        tap(app.buttons["delivery-refresh"], app)
        let dismiss = app.buttons["delivery-dismiss-alerts"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        capture("Assignment alert", app)
        tap(dismiss, app)
        XCTAssertFalse(dismiss.exists)
        tap(app.buttons["delivery-active"], app)
        let order = app.buttons["delivery-order-#B25801F3"]
        XCTAssertTrue(order.waitForExistence(timeout: 6))
        capture("Active deliveries", app)
        tap(order, app)
        XCTAssertTrue(control("delivery-address", in: app).waitForExistence(timeout: 5))
        capture("Assigned stop", app)
        tap(app.tabBars.buttons["Earnings"], app)
        XCTAssertTrue(app.staticTexts["Earnings unavailable"].waitForExistence(timeout: 5))
        capture("Earnings pending approval", app)
        tap(app.buttons["delivery-history"], app)
        XCTAssertTrue(control("delivery-history-#C2AE4481", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(control("delivery-address", in: app).exists)
        XCTAssertFalse(control("delivery-pin", in: app).exists)
        capture("History", app)
        tap(app.tabBars.buttons["Active"], app)
        XCTAssertTrue(order.waitForExistence(timeout: 5))
        XCTAssertFalse(control("delivery-address", in: app).exists)
    }

    @MainActor
    func testPackedAssignmentPickupAndIssueReport() {
        let app = launch("--packed")
        defer { app.terminate() }
        tap(app.tabBars.buttons["Active"], app)
        tap(app.buttons["delivery-order-#B25801F3"], app)
        let pickup = app.buttons["delivery-acknowledge-pickup"]
        XCTAssertTrue(pickup.waitForExistence(timeout: 5))
        XCTAssertFalse(control("delivery-pin", in: app).exists)
        capture("Packed order", app)
        tap(pickup, app)
        tap(app.alerts.firstMatch.buttons.matching(identifier: "delivery-confirm-pickup").firstMatch, app)
        XCTAssertTrue(control("delivery-pickup-confirmed", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(pickup.exists)
        tap(app.buttons["delivery-report-issue"], app)
        let category = app.buttons["delivery-issue-pickup_delay"]
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        capture("Report an issue", app)
        tap(category, app)
        tap(app.buttons["delivery-submit-issue"], app)
        XCTAssertTrue(control("delivery-issue-reported", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(control("delivery-pin", in: app).exists)
    }

    @MainActor
    func testHandoffRecoversAndHistoryHasNoCustomerDetails() {
        let app = launch("--interrupted")
        defer { app.terminate() }
        let retry = app.buttons["delivery-retry-activity"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        capture("Recovery", app)
        tap(retry, app)
        XCTAssertTrue(app.buttons["delivery-availability"].waitForExistence(timeout: 5))
        tap(app.tabBars.buttons["Active"], app)
        tap(app.buttons["delivery-order-#B25801F3"], app)
        let pin = control("delivery-pin", in: app)
        for code in ["000000", "041592"] {
            tap(pin, app)
            pin.typeText(code)
            tap(app.buttons["delivery-confirm"], app)
            if code == "000000" {
                XCTAssertTrue(control("delivery-handoff-notice", in: app).waitForExistence(timeout: 5))
            }
        }
        XCTAssertTrue(control("delivery-confirmation", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(pin.exists)
        XCTAssertFalse(control("delivery-address", in: app).exists)
        capture("Handoff complete", app)
        tap(app.tabBars.buttons["History"], app)
        XCTAssertTrue(control("delivery-history-#B25801F3", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(control("delivery-address", in: app).exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Example Street'")).firstMatch.exists)
    }

    @MainActor
    func testTamilLargeTypeAndEmptyHistory() {
        let app = launch("--empty", large: true)
        defer { app.terminate() }
        tap(app.tabBars.buttons["History"], app)
        XCTAssertTrue(app.staticTexts["No completed deliveries"].waitForExistence(timeout: 5))
        tap(app.tabBars.buttons["Profile"], app)
        tap(app.buttons["delivery-language"], app)
        XCTAssertTrue(app.tabBars.buttons["முகப்பு"].waitForExistence(timeout: 5))
        let dashboard = app.tabBars.buttons.element(boundBy: 0)
        tap(dashboard, app)
        XCTAssertTrue(app.buttons["delivery-availability"].waitForExistence(timeout: 5))
        capture("Tamil dashboard at large text", app)
        tap(app.buttons["delivery-availability"], app)
        XCTAssertFalse(app.buttons["Pause"].exists)
        tap(app.tabBars.buttons.element(boundBy: 2), app)
        XCTAssertFalse(app.staticTexts["No completed deliveries"].exists)
        capture("Tamil history at large text", app)
    }
}
