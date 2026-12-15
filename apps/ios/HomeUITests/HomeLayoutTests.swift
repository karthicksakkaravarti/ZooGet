import XCTest

#if targetEnvironment(simulator)
final class HomeLayoutTests: XCTestCase {
    private let carrot = "dd2fcab1-afc0-42e0-8efd-a043cca6ae0b"
    private let rice = "564d9b3e-8b36-4e1d-adc4-42e015bf630f"

    @MainActor
    func testPublicationRefreshAndUndoOnOneSession() {
        let app = signedInHome()
        defer { app.terminate() }
        let banner = app.descendants(matching: .any)["home-banner"]
        let list = app.descendants(matching: .any)["home-store"]
        XCTAssertFalse(app.tabBars.buttons["Categories"].exists)
        expect(banner, "Winter sale")
        XCTAssertTrue(app.buttons["home-hero-" + carrot].exists)
        capture("ZooGet published Home", app)
        let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.14))
        let bottom = list.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.86))
        top.press(forDuration: 0.15, thenDragTo: bottom, withVelocity: .slow, thenHoldForDuration: 0.4)
        expect(banner, "Fresh arrivals")
        let featured = app.buttons["home-featured-" + rice]
        XCTAssertTrue(featured.waitForExistence(timeout: 6))
        XCTAssertLessThan(featured.frame.minY, banner.frame.minY)
        capture("ZooGet rearranged Home", app)
        app.tabBars.buttons["Search"].tap()
        app.tabBars.buttons["Home"].tap()
        expect(banner, "Winter sale")
        XCTAssertTrue(featured.waitForNonExistence(timeout: 6))
        capture("ZooGet restored Home", app)
        app.buttons["language-toggle"].tap()
        expect(banner, "குளிர்காலச் சலுகை")
        capture("ZooGet Tamil Home", app)
    }

    @MainActor
    func testNativeAddressAndBasketSurviveReordering() {
        let app = signedInHome()
        defer { app.terminate() }
        let address = app.buttons["open-delivery-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        let close = app.buttons["close-delivery-address"]
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        close.tap()
        let tab = app.buttons["home-tab-produce"]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
        let list = app.descendants(matching: .any)["home-store"]
        tap(app.buttons["favourite-" + carrot], scrolling: list)
        tap(app.buttons["add-" + carrot], scrolling: list)
        let basket = app.buttons["open-basket"]
        expectation(for: NSPredicate(format: "label CONTAINS %@", "(1)"), evaluatedWith: basket)
        waitForExpectations(timeout: 6)
        let subtotal = basket.label
        XCTAssertTrue(subtotal.contains("30"))
        capture("ZooGet Home basket", app)
        app.buttons["home-tab-all"].tap()
        app.tabBars.buttons["Search"].tap()
        app.tabBars.buttons["Home"].tap()
        expect(app.descendants(matching: .any)["home-banner"], "Fresh arrivals")
        XCTAssertEqual(basket.label, subtotal)
        basket.tap()
        XCTAssertTrue(app.buttons["close-basket"].waitForExistence(timeout: 6))
        capture("ZooGet native basket", app)
    }

    @MainActor
    func testCompactCardsFloatingCartAndCheckoutRoundTrip() {
        let app = signedInHome(sample: .compact)
        defer { app.terminate() }
        let list = app.descendants(matching: .any)["home-store"]
        let addCarrot = app.buttons["add-" + carrot]
        let addRice = app.buttons["add-" + rice]
        let carrotCount = app.descendants(matching: .any)["quantity-" + carrot]
        let lessCarrot = app.buttons["remove-" + carrot]
        let cart = app.buttons["open-basket"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        expect(addCarrot, "Add Carrot")
        expect(addRice, "Add Ponni Rice")
        expect(cart, "Basket (0)")
        XCTAssertFalse(lessCarrot.exists)
        XCTAssertTrue(addCarrot.isHittable)
        capture("ZooGet compact cards before Add", app)

        addCarrot.tap()
        expect(carrotCount, "Carrot, 1 in basket")
        expectCart(cart, items: 1, rupees: 30)
        XCTAssertTrue(lessCarrot.isHittable)
        capture("ZooGet compact cards after Add", app)
        addCarrot.tap()
        expect(carrotCount, "Carrot, 2 in basket")
        expectCart(cart, items: 2, rupees: 60)
        lessCarrot.tap()
        expect(carrotCount, "Carrot, 1 in basket")
        expectCart(cart, items: 1, rupees: 30)

        tap(addRice, scrolling: list)
        expectCart(cart, items: 2, rupees: 102)
        let home = app.tabBars.buttons["Home"]
        XCTAssertTrue(cart.isHittable)
        XCTAssertGreaterThanOrEqual(cart.frame.height, 44)
        XCTAssertLessThan(cart.frame.width, app.frame.width * 0.9)
        XCTAssertLessThan(cart.frame.maxY, home.frame.midY)
        capture("ZooGet floating cart", app)
        cart.tap()

        let back = app.buttons["close-basket"]
        XCTAssertTrue(back.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["basket-delivery-address"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["reserve-basket"].exists)
        // The same product can remain in the Home accessibility tree behind Checkout.
        let plus = "basket-add-" + carrot
        let checkout = app.scrollViews.containing(.button, identifier: plus).firstMatch
        XCTAssertTrue(checkout.waitForExistence(timeout: 6))
        let checkoutCarrot = checkout.staticTexts["quantity-" + carrot]
        let checkoutRice = checkout.staticTexts["quantity-" + rice]
        expect(checkoutCarrot, "1")
        expect(checkoutRice, "1")
        capture("ZooGet Checkout with items", app)
        tap(checkout.buttons[plus], scrolling: checkout)
        expect(checkoutCarrot, "2")
        tap(checkout.buttons["remove-" + rice], scrolling: checkout)
        XCTAssertTrue(checkoutRice.waitForNonExistence(timeout: 6))
        expect(checkoutCarrot, "2")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 6))
        expectCart(cart, items: 2, rupees: 60)
        expect(carrotCount, "Carrot, 2 in basket")
        expect(addRice, "Add Ponni Rice")

        // Switching back requests the original Winter layout. The same cart must survive.
        app.tabBars.buttons["Search"].tap()
        home.tap()
        expect(app.descendants(matching: .any)["home-banner"], "Winter sale")
        expectCart(cart, items: 2, rupees: 60)
        capture("ZooGet Winter Home with floating cart", app)
    }

    @MainActor
    func testCustomBannerOpensAssignedProducts() {
        let app = signedInHome(sample: .custom)
        defer { app.terminate() }
        let banner = app.buttons["home-banner-new"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        capture("ZooGet custom theme", app)
        banner.tap()
        XCTAssertTrue(app.buttons["add-" + rice].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add-" + carrot].exists)
        XCTAssertFalse(banner.exists)
        capture("ZooGet manual tab", app)
        app.buttons["home-tab-all"].tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
    }

    @MainActor
    func testMissingBundleFallsBackToNativeStore() {
        let app = signedInHome(arguments: ["--catalog-no-bundle"])
        defer { app.terminate() }
        let filter = app.buttons["category-produce"]
        XCTAssertTrue(filter.waitForExistence(timeout: 12))
        filter.tap()
        XCTAssertTrue(app.buttons["add-" + carrot].waitForExistence(timeout: 6))
        XCTAssertFalse(app.tabBars.buttons["Categories"].exists)
    }

    @MainActor
    private func expect(_ element: XCUIElement, _ label: String) {
        expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        waitForExpectations(timeout: 10)
    }

    @MainActor
    private func expectCart(_ button: XCUIElement, items: Int, rupees: Int) {
        let label = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "View cart", "Basket (\(items))")
        expectation(for: label, evaluatedWith: button)
        waitForExpectations(timeout: 6)
        XCTAssertTrue(button.label.filter { !$0.isWhitespace }.contains("₹\(rupees)"), button.label)
    }

    private enum Sample { case publications, custom, compact }

    @MainActor
    private func signedInHome(arguments: [String] = [], sample: Sample = .publications) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-delivery-address"] + arguments
        app.launchEnvironment["ZOOGET_TEST_DEFAULTS"] = "zooget.home.\(UUID().uuidString)"
        app.launchEnvironment["ZOOGET_TEST_CATALOG"] = Self.catalog
        typealias Object = [String: Any]
        let file = Bundle(for: Self.self).url(forResource: "home-default", withExtension: "json")!
        let winter = try! JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! Object
        var fresh = winter
        var themes = winter["themes"] as! [Object]
        var theme = themes[0]
        theme.merge(["id": "dusk", "name": "Dusk", "decoration": "plain", "header": "#382175",
                     "rail": "#5936A8", "accent": "#FFC56E", "canvas": "#F5F0FF"]) { _, new in new }
        themes.append(theme)
        fresh["themes"] = themes
        fresh["themeId"] = "dusk"
        var blocks = winter["blocks"] as! [Object]
        blocks[2]["en"] = "Fresh arrivals"
        blocks[2]["ta"] = "புதிய வரவுகள்"
        blocks[4]["productIds"] = [rice]
        blocks[2]["source"] = "manual"
        blocks[2]["productIds"] = [rice]
        fresh["blocks"] = [blocks[0], blocks[1], blocks[4], blocks[2], blocks[5]]
        let sequence: [Object]
        switch sample {
        case .publications:
            sequence = [winter, fresh, winter]
        case .compact:
            var compact = winter
            var grid = blocks[5]
            grid["columns"] = 3
            compact["blocks"] = [blocks[0], blocks[1], grid]
            sequence = [compact, winter]
        case .custom:
            var tabs = winter["tabs"] as! [Object]
            var myTab = tabs[2]
            myTab.merge(["id": "special", "en": "Our picks", "source": "manual", "productIds": [rice]]) { _, new in new }
            tabs[1] = myTab
            fresh["tabs"] = tabs
            var banner = blocks[2]
            banner.merge(["kind": "banner", "id": "new", "size": 120, "target": "special",
                          "background": "#FFC56E", "en": "Shop our picks"]) { _, new in new }
            fresh["blocks"] = [blocks[0], blocks[1], banner, blocks[5]]
            sequence = [fresh]
        }
        app.launchEnvironment["ZOOGET_TEST_PUBLICATIONS"] = sequence.enumerated().map { index, layout in
            let data = try! JSONSerialization.data(withJSONObject: ["revision": index + 1, "layout": layout])
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n")
        app.launch()
        let email = app.textFields["staging-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        email.tap()
        email.typeText("test@example.invalid")
        let password = app.secureTextFields["staging-password"]
        tap(password, scrolling: app.scrollViews.firstMatch)
        password.typeText("fixture-password")
        tap(app.buttons["staging-sign-in"], scrolling: app.scrollViews.firstMatch)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        return app
    }

    // A frozen catalog_v5 response reproduced in the UI test process only.
    private static let catalog = """
    [{"id":"dd2fcab1-afc0-42e0-8efd-a043cca6ae0b","slug":"staging-carrot-500g","name_en":"Carrot","name_ta":"கேரட்","pack_size":"500 g","price_paise":3000,"category":"produce","image_url":null,"aliases_en":[],"aliases_ta":[],"printed_mrp_paise":null,"label_en":null,"label_ta":null,"expiry_kind":null,"printed_expiry":null,"printed_best_before":null},
     {"id":"0ef4e292-4b85-4ab5-bf32-d6ebb57ab08d","slug":"staging-dishwashing-bar-200g","name_en":"Dishwashing Bar","name_ta":"பாத்திரம் கழுவும் சோப்பு","pack_size":"200 g","price_paise":2500,"category":"household","image_url":null,"aliases_en":[],"aliases_ta":[],"printed_mrp_paise":null,"label_en":null,"label_ta":null,"expiry_kind":null,"printed_expiry":null,"printed_best_before":null},
     {"id":"564d9b3e-8b36-4e1d-adc4-42e015bf630f","slug":"staging-ponni-rice-1kg","name_en":"Ponni Rice","name_ta":"பொன்னி அரிசி","pack_size":"1 kg","price_paise":7200,"category":"pantry","image_url":null,"aliases_en":[],"aliases_ta":[],"printed_mrp_paise":null,"label_en":null,"label_ta":null,"expiry_kind":null,"printed_expiry":null,"printed_best_before":null},
     {"id":"adeec744-ba00-401d-8852-9e0e7225f5ee","slug":"tomato","name_en":"Tomato","name_ta":"தக்காளி","pack_size":"1kg","price_paise":4500,"category":"produce","image_url":null,"aliases_en":[],"aliases_ta":[],"printed_mrp_paise":null,"label_en":null,"label_ta":null,"expiry_kind":null,"printed_expiry":null,"printed_best_before":null}]
    """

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
