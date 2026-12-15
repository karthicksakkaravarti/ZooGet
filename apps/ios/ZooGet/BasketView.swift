import SwiftUI

struct BasketView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var addressPresented = false
    @State private var acceptedQuote: PilotCheckoutQuote?
    @State private var acceptedScope: PilotCheckoutQuoteScope?
    @State private var paymentClock = Date.now
    let model: StorefrontModel
    let language: Language
    let openOrders: () -> Void
    let openSearch: (() -> Void)?

    private var labels: StorefrontCopy { language.copy }

    private var english: Bool { language == .english }
    private var confirmed: Bool {
        if model.usesRazorpayCheckout || model.pilotQuoteEnabled {
            if case .confirmed = model.razorpayPaymentState { return true }
        } else if case .confirmed = model.testCheckoutState { return true }
        return false
    }

    private var hasAddressRow: Bool {
        model.addressEnabled && (model.reservation != nil || model.restoredCheckoutAmountPaise != nil || !model.basket.isEmpty)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                // A pinned address must not cover the basket on a compact screen or at large text sizes.
                let inline = typeSize >= .xxLarge || proxy.size.height < 590 || longAddress
                VStack(spacing: 0) {
                    checkoutHeader
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if model.pilotQuoteEnabled {
                                pilotBasket
                            } else if model.usesRazorpayCheckout {
                                razorpayBasket
                            } else {
                                simulatedBasket
                            }
                            if inline { checkoutTray }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 620)
                        .frame(maxWidth: .infinity)
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !inline { checkoutTray }
                    }
                }
            }
            .background(CheckoutPalette.canvas.ignoresSafeArea())
            .foregroundStyle(CheckoutPalette.ink)
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Brand.cartDeep)
        .onChange(of: model.pilotQuoteScope) { _, scope in
            if acceptedScope != scope { acceptedQuote = nil; acceptedScope = nil }
        }
        .interactiveDismissDisabled(model.razorpayPaymentBusy)
        .task { await model.reconcileRazorpayPayment() }
        .task(id: model.pilotPaymentExpiry) {
            paymentClock = .now
            guard let expiry = model.pilotPaymentExpiry, expiry > .now else { return }
            do {
                try await Task.sleep(for: .seconds(expiry.timeIntervalSinceNow))
                paymentClock = .now
            } catch { }
        }
        .sheet(isPresented: $addressPresented, onDismiss: {
            if model.locationStatus == .outside && !model.checkoutLocked { dismiss() }
        }) {
            DeliveryAddressView(model: model, language: language)
        }
    }

    private var checkoutHeader: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.headline)
                    .frame(width: 44, height: 44).background(.white, in: Circle())
            }
            .disabled(model.razorpayPaymentBusy)
            .accessibilityLabel(labels.close)
            .accessibilityIdentifier("close-basket")
            Text(english ? "Checkout" : "கட்டணம்")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let openSearch, !model.checkoutLocked && !confirmed {
                Button { openSearch(); dismiss() } label: {
                    Image(systemName: "magnifyingglass").font(.headline)
                        .frame(width: 44, height: 44).background(.white, in: Circle())
                }
                .accessibilityLabel(labels.search)
                .accessibilityIdentifier("checkout-search")
            }
            if !confirmed, let list = shoppingList {
                ShareLink(item: list) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up").font(.body.weight(.semibold))
                        if english && typeSize <= .large { Text("Share").font(.subheadline.bold()) }
                    }
                    .padding(.horizontal, 11)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(.white, in: Capsule())
                }
                .disabled(model.razorpayPaymentBusy)
                .accessibilityLabel(english ? "Share shopping list" : "பொருள் பட்டியலைப் பகிர்")
                .accessibilityIdentifier("checkout-share")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LinearGradient(colors: [.white.opacity(0.78), CheckoutPalette.canvas],
                                   startPoint: .top, endPoint: .bottom))
    }

    // Share an explicit allowlist, never checkout state, delivery details, order IDs or account data.
    private var shoppingList: String? {
        let lines: [String]
        if let hold = model.reservation {
            lines = hold.items.map { "\($0.quantity) × \(english ? $0.nameEn : $0.nameTa)" }
        } else {
            guard !model.checkoutLocked else { return nil }
            lines = model.basket.map { "\($0.quantity) × \(language.productName($0.product)) · \($0.product.packSize)" }
        }
        guard !lines.isEmpty else { return nil }
        return ([english ? "ZooGet shopping list" : "ZooGet பொருள் பட்டியல்"] + lines).joined(separator: "\n")
    }

    private var longAddress: Bool {
        guard hasAddressRow else { return false }
        let address = model.checkoutState.deliveryAddress ?? model.selectedDeliveryAddress?.details
        guard let address else { return false }
        return address.addressLine.count + address.landmark.count > (english ? 120 : 78)
    }

    @ViewBuilder
    private var deliveryAddress: some View {
        let copy = language.deliveryAddressCopy
        let held = model.checkoutState.deliveryAddress
        let place = model.selectedDeliveryPlace
        let saved = place?.destination
        let editable = model.canEditDeliveryAddress
        let usePlace = held == nil && !model.checkoutLocked && model.locationStatus != .outside && place != nil
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 11))
        layout {
            Image(systemName: usePlace ? place?.label.symbol ?? "mappin.circle.fill" : "mappin.circle.fill")
                .font(.title3)
                .foregroundStyle(Color(red: 0.5, green: 0.3, blue: 0.04))
                .frame(width: 36, height: 36)
                .background(Brand.goldWash, in: .rect(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if usePlace, let place {
                    Text("\(labels.deliverTo) · \(place.label.title(language))").font(.subheadline.bold())
                } else {
                    Text(copy.title).font(.subheadline.bold())
                }
                if let held {
                    DeliveryAddressLines(addressLine: held.addressLine, landmark: held.landmark, language: language)
                } else if model.checkoutLocked {
                    checkoutMessage(english ? "Uses the address confirmed at checkout."
                                    : "ஆர்டருக்கு உறுதிசெய்த முகவரி பயன்படுத்தப்படும்.")
                } else if model.locationStatus == .outside {
                    checkoutMessage(copy.outside)
                } else if let saved {
                    DeliveryAddressLines(addressLine: saved.addressLine, landmark: saved.landmark, language: language)
                    if model.locationStatus != .inside {
                        if model.locationStatus == .checking {
                            ProgressView(copy.checking).font(.footnote)
                        } else {
                            checkoutMessage(copy.failed)
                        }
                    }
                } else if model.locationStatus == .checking {
                    ProgressView(copy.checking).font(.footnote)
                } else if model.deliveryPlaceStorageFailed {
                    checkoutMessage(copy.storageFailed)
                } else if !editable {
                    checkoutMessage(copy.failed)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if editable && saved != nil {
                Button(english ? "Change" : "மாற்று") { addressPresented = true }
                    .font(.subheadline.bold())
                    .frame(minHeight: 44)
                    .fixedSize(horizontal: true, vertical: true)
                    .accessibilityLabel(copy.editAddress)
                    .accessibilityIdentifier("basket-delivery-address")
            }
        }
    }

    private enum PrimaryAction {
        case address
        case reserve(retry: Bool)
        case testOrder(retry: Bool)
        case payment(amount: Int, pilot: Bool)
        case accepted(PilotCheckoutQuote)
    }

    // Route the existing checkout states to one primary control. Server amounts remain authoritative.
    private var primaryAction: PrimaryAction? {
        guard !confirmed else { return nil }
        if model.pilotQuoteEnabled || model.usesRazorpayCheckout {
            if model.pilotQuoteEnabled, acceptedScope == model.pilotQuoteScope,
               let acceptedQuote, model.canPayPilotQuote(acceptedQuote) {
                return .accepted(acceptedQuote)
            }
            if (!model.pilotQuoteEnabled || model.pilotPaymentConfigured),
               model.canStartRazorpayPayment, let amount = model.razorpayAmountPaise {
                return .payment(amount: amount, pilot: model.pilotQuoteEnabled)
            }
        } else {
            switch model.testCheckoutState {
            case .placing, .confirmed: return nil
            case .retry: return .testOrder(retry: true)
            case .idle, .rejected:
                if model.canPlaceTestOrder { return .testOrder(retry: false) }
            }
        }
        if case .retry = model.checkoutState { return .reserve(retry: true) }
        if model.canReserve { return .reserve(retry: false) }
        if hasAddressRow, model.canEditDeliveryAddress, model.selectedDeliveryAddress == nil { return .address }
        return nil
    }

    @ViewBuilder
    private var checkoutTray: some View {
        let action = primaryAction
        if !confirmed && (hasAddressRow || action != nil) {
            VStack(spacing: 10) {
                if hasAddressRow { deliveryAddress }
                if let action {
                    if hasAddressRow { Divider() }
                    let layout = typeSize >= .xLarge || !english
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        paymentMode
                        primaryButton(action).frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider() }
        }
    }

    @ViewBuilder
    private var paymentMode: some View {
        if model.usesRazorpayCheckout {
            let pilot = model.pilotPaymentConfigured
            VStack(alignment: .leading, spacing: 2) {
                Label(english ? "Pay using" : "கட்டண முறை", systemImage: "creditcard")
                    .font(.caption2.weight(.medium)).foregroundStyle(Brand.muted)
                Text("Razorpay").font(.footnote.bold())
                if !pilot {
                    Text(english ? "Test mode" : "சோதனை முறை")
                        .font(.caption2.bold()).foregroundStyle(Brand.cartDeep)
                        .accessibilityIdentifier("checkout-test-mode")
                }
            }
            .fixedSize(horizontal: english && typeSize < .xLarge, vertical: true)
            .accessibilityElement(children: .combine)
        } else if model.stagingTestCheckoutEnabled {
            Text(language.stagingTestCheckoutCopy.label)
                .font(.caption.bold()).foregroundStyle(Brand.cartDeep)
                .frame(maxWidth: english && typeSize < .xLarge ? 95 : nil, alignment: .leading)
                .accessibilityIdentifier("checkout-test-mode")
        }
    }

    @ViewBuilder
    private func primaryButton(_ action: PrimaryAction) -> some View {
        switch action {
        case .address:
            actionButton(language.deliveryAddressCopy.setAddress, amount: model.subtotal,
                         identifier: "basket-delivery-address") { addressPresented = true }
        case .reserve(let retry):
            let title = retry ? labels.retry : (english ? "Hold items" : language.checkoutCopy.reserve)
            actionButton(title, amount: retry ? nil : model.subtotal, identifier: "reserve-basket") {
                Task { await model.reserveBasket() }
            }
            .disabled(model.account?.isBusy == true)
        case .testOrder(let retry):
            let copy = language.stagingTestCheckoutCopy
            actionButton(retry ? copy.retry : copy.place, amount: model.reservation?.subtotalPaise ?? model.restoredCheckoutAmountPaise,
                         identifier: retry ? "retry-test-order" : "place-test-order") {
                Task { await model.placeTestOrder() }
            }
            .disabled(!model.canPlaceTestOrder)
        case .payment(let amount, let pilot):
            let copy = pilot ? language.pilotRazorpayCheckoutCopy : language.razorpayCheckoutCopy
            actionButton(copy.pay, amount: amount, payable: true,
                         identifier: pilot ? "resume-pilot-checkout" : "pay-razorpay-test-order") {
                Task { await model.payWithRazorpay() }
            }
        case .accepted(let quote):
            actionButton(language.pilotRazorpayCheckoutCopy.pay, amount: quote.payablePaise,
                         payable: true, identifier: "pay-pilot-quote") {
                guard acceptedScope == model.pilotQuoteScope, model.canPayPilotQuote(quote) else { return }
                Task { await model.payWithRazorpay(acceptedQuote: quote) }
            }
        }
    }

    private func actionButton(_ title: String, amount: Int?, payable: Bool = false, identifier: String,
                              perform: @escaping () -> Void) -> some View {
        let amountTitle = payable ? (english ? "Total" : "மொத்தம்") : (english ? "Subtotal" : labels.subtotal)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        return Button(action: perform) {
            layout {
                if let amount {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(language.price(amount)).font(.headline.bold()).monospacedDigit()
                            .contentTransition(.numericText(value: Double(amount)))
                        Text(amountTitle).font(.caption.weight(.medium)).opacity(0.92)
                    }
                    .multilineTextAlignment(.leading)
                }
                HStack(spacing: 5) {
                    Text(title).font(.body.weight(.semibold)).multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(CheckoutActionStyle())
        .accessibilityLabel([title, amount.map { amountTitle + " " + language.price($0) }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var simulatedBasket: some View {
        switch model.testCheckoutState {
        case .confirmed:
            testOrderActions
        case .placing, .retry:
            basketContents
            testOrderActions
        case .idle, .rejected:
            basketContents
            checkoutActions
            if model.stagingTestCheckoutEnabled { testOrderActions }
        }
        checkoutMessage(model.stagingTestCheckoutEnabled ? language.stagingTestCheckoutCopy.label : labels.orderingPaused)
    }

    @ViewBuilder
    private var pilotBasket: some View {
        let copy = language.pilotRazorpayCheckoutCopy
        if case let .confirmed(orderID) = model.razorpayPaymentState {
            orderConfirmation(orderID, title: copy.confirmed, identifier: "pilot-payment-confirmed")
        } else {
            basketContents
            if let scope = model.pilotQuoteScope, let reservation = model.reservation {
                PilotCheckoutQuoteView(model: model, scope: scope, reservation: reservation, language: language) { quote in
                    guard model.pilotQuoteScope == scope, quote.acceptedAt != nil else { return }
                    acceptedScope = scope
                    acceptedQuote = quote
                }
                .id(scope)
            } else if !model.pilotPaymentConfigured {
                checkoutMessage(language.pilotQuoteCopy.unavailable)
            }
            checkoutActions
            if model.pilotPaymentConfigured {
                razorpayActions(copy, pilot: true)
                if let expiry = model.pilotPaymentExpiry, expiry <= paymentClock, !model.razorpayPaymentBusy {
                    Button(language == .tamil ? "தொடர்ந்து வாங்கு" : "Continue shopping") { model.continuePilotShopping() }
                        .buttonStyle(Brand.Action(fill: Brand.goldWash))
                        .accessibilityIdentifier("continue-shopping-after-expired-payment")
                }
            }
        }
        previousPilotPayments(copy)
    }

    @ViewBuilder
    private func previousPilotPayments(_ copy: RazorpayCheckoutCopy) -> some View {
        if !model.previousPilotPayments.isEmpty {
            Text(language == .tamil ? "முந்தைய கட்டணங்கள்" : "Earlier payments")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.previousPilotPayments, id: \.reservationID) { attempt in
                let id = attempt.reservationID
                VStack(alignment: .leading, spacing: 12) {
                    BasketAmount(title: "#\(id.uuidString.prefix(8))", value: language.price(attempt.amountPaise))
                    switch model.previousPilotPaymentState(id) {
                    case .working:
                        ProgressView(copy.checking)
                    case let .confirmed(orderID):
                        orderConfirmation(orderID, title: copy.confirmed, identifier: "earlier-pilot-payment-confirmed")
                        acknowledgeEarlierPayment(id)
                    case .refundRequired:
                        checkoutMessage(copy.refundReview)
                        acknowledgeEarlierPayment(id)
                    case .expiredUnpaid:
                        checkoutMessage(language.checkoutNotice(.reservationExpired))
                        acknowledgeEarlierPayment(id)
                    default:
                        checkoutMessage(copy.pending)
                        Button(copy.checkStatus) { Task { await model.checkPreviousPilotPayment(id) } }
                            .buttonStyle(Brand.Action(fill: Brand.goldWash))
                            .disabled(model.razorpayPaymentBusy || model.account?.isBusy == true)
                    }
                }
                .basketPanel()
            }
        }
    }

    private func acknowledgeEarlierPayment(_ reservationID: UUID) -> some View {
        Button(language == .tamil ? "சரி" : "Dismiss") { model.acknowledgePreviousPilotPayment(reservationID) }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .disabled(model.razorpayPaymentBusy)
    }

    @ViewBuilder
    private var razorpayBasket: some View {
        let copy = language.razorpayCheckoutCopy
        if case let .confirmed(orderID) = model.razorpayPaymentState {
            orderConfirmation(orderID, title: copy.confirmed, identifier: "razorpay-payment-confirmed")
        } else {
            basketContents
            checkoutActions
            razorpayActions(copy, pilot: false)
            checkoutMessage(copy.note)
        }
    }

    @ViewBuilder
    private func razorpayActions(_ copy: RazorpayCheckoutCopy, pilot: Bool) -> some View {
        switch model.razorpayPaymentState {
        case .idle, .confirmed:
            EmptyView()
        case .working:
            ProgressView(copy.checking)
        case .presenting:
            ProgressView(copy.opening)
        case .pending:
            checkoutMessage(copy.pending)
        case .refundRequired:
            checkoutMessage(copy.refundReview)
        case .expiredUnpaid:
            checkoutMessage(copy.expired)
            Button(copy.returnToBasket) { model.discardExpiredRazorpayHold() }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityIdentifier("discard-expired-razorpay-hold")
        case let .failed(error):
            checkoutMessage(language.razorpayCheckoutError(error, pilot: pilot))
        }
        if model.canReconcileRazorpayPayment {
            Button { Task { await model.reconcileRazorpayPayment() } } label: {
                Text(copy.checkStatus).frame(maxWidth: .infinity)
            }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .accessibilityIdentifier("check-razorpay-payment")
        }
    }

    @ViewBuilder
    private var basketContents: some View {
        if let reservation = model.reservation {
            shipment {
                ForEach(reservation.items) { item in
                    if item.id != reservation.items.first?.id { Divider() }
                    heldRow(item)
                }
            }
            if model.pilotQuoteScope == nil { bill(reservation.subtotalPaise) }
        } else if let amount = model.restoredCheckoutAmountPaise {
            bill(amount, payable: true)
        } else {
            let lines = model.basket
            if lines.isEmpty {
                emptyBasket
            } else {
                if !model.checkoutLocked && !model.catalogRefreshFailed {
                    suggestions(excluding: Set(lines.map(\.id)))
                }
                shipment {
                    ForEach(lines) { line in
                        if line.id != lines.first?.id { Divider() }
                        basketRow(line)
                    }
                }
                bill(model.subtotal, savings: savings(lines))
                if model.catalogRefreshFailed { checkoutMessage(labels.refreshError) }
            }
        }
    }

    private func savings(_ lines: [BasketLine]) -> Int {
        lines.reduce(0) { current, line in
            let price = line.product.pricePaise
            let mrp = line.product.printedMRPPaise ?? price
            return current + max(0, mrp - price) * line.quantity
        }
    }

    private func bill(_ amount: Int, savings: Int = 0, payable: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(english ? "Bill details" : "கட்டண விவரம்", systemImage: "receipt")
                .font(.headline.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("checkout-bill")
            if savings > 0 {
                BasketAmount(title: english ? "You save" : "உங்கள் சேமிப்பு", value: "−" + language.price(savings))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Brand.cartDeep)
            }
            Divider()
            subtotal(amount, title: payable ? language.pilotQuoteCopy.total : nil)
            if model.pilotQuoteEnabled && !payable {
                Text(english ? "Delivery charges and taxes are shown before you pay."
                     : "கட்டணம் செலுத்தும் முன் விநியோகக் கட்டணமும் வரியும் காட்டப்படும்.")
                    .font(.footnote).foregroundStyle(Brand.muted)
            }
        }
        .basketPanel()
    }

    private func shipment<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        let count = model.itemCount
        let countLabel = english ? "\(count) \(count == 1 ? "item" : "items")" : "\(count) பொருட்கள்"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.title2)
                    .foregroundStyle(Color(red: 0.59, green: 0.37, blue: 0.05))
                    .frame(width: 36, height: 36)
                    .background(Brand.goldWash, in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(english ? "Your delivery" : "உங்கள் விநியோகம்").font(.headline.bold())
                    Text(countLabel).font(.footnote).foregroundStyle(Brand.muted)
                        .contentTransition(.numericText(value: Double(count)))
                }
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 14)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Divider()
            rows()
        }
        .background(.white, in: .rect(cornerRadius: 21))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: count)
    }

    @ViewBuilder
    private func suggestions(excluding ids: Set<String>) -> some View {
        let available = model.products.filter { !ids.contains($0.id) }
        let deals = available.filter { ($0.printedMRPPaise ?? 0) > $0.pricePaise }
        let choices = deals.isEmpty ? available : deals
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(deals.isEmpty
                     ? (english ? "You might also like" : "உங்களுக்குப் பிடிக்கலாம்")
                     : (english ? "Special deals for you" : "உங்களுக்கான சலுகைகள்"))
                    .font(.headline.bold())
                    .padding(.horizontal, 14)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(choices.prefix(10)) { product in
                            suggestion(product)
                                .containerRelativeFrame(.horizontal) { length, _ in
                                    choices.count == 1 ? length : min(360, length * 0.86)
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 12, for: .scrollContent)
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.vertical, 14)
            .background(.white, in: .rect(cornerRadius: 21))
        }
    }

    private func suggestion(_ product: Product) -> some View {
        let name = language.productName(product)
        let mrp = product.printedMRPPaise ?? product.pricePaise
        let saved = mrp - product.pricePaise
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 9))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                thumbnail(product, edge: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(product.packSize).font(.caption).foregroundStyle(Brand.muted)
                    HStack(spacing: 5) {
                        Text(language.price(product.pricePaise)).font(.subheadline.bold())
                        if saved > 0 {
                            Text(language.price(mrp)).strikethrough().font(.caption).foregroundStyle(Brand.muted)
                                .accessibilityLabel("MRP \(language.price(mrp))")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button {
                    guard !model.checkoutLocked, !model.basket.contains(where: { $0.id == product.id }) else { return }
                    model.changeQuantity(for: product, by: 1)
                } label: {
                    Text(english ? "ADD" : labels.add)
                        .font(.footnote.bold()).foregroundStyle(Brand.cartDeep)
                        .padding(.horizontal, 9)
                        .frame(minWidth: 59, minHeight: 33)
                        .background(Color(red: 0.97, green: 1, blue: 0.97), in: .rect(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Brand.cartGreen, lineWidth: 1) }
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(labels.add) \(name)")
                .accessibilityIdentifier("checkout-suggestion-\(product.id)")
            }
            .padding(9)
            .background(.white, in: .rect(cornerRadius: 14))
            if saved > 0 {
                Label(english ? "Save \(language.price(saved)) on this pack" : "இந்தப் பொட்டலத்தில் \(language.price(saved)) சேமிப்பு",
                      systemImage: "tag.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(red: 0.34, green: 0.2, blue: 0.53))
                    .padding(8)
            }
        }
        .padding(4)
        .background(saved > 0 ? CheckoutPalette.lilac : CheckoutPalette.canvas, in: .rect(cornerRadius: 17))
    }

    @ViewBuilder
    private var emptyBasket: some View {
        switch model.catalog {
        case .loading:
            ProgressView(labels.loading).frame(maxWidth: .infinity)
        case .failed:
            checkoutMessage(labels.loadError)
            Button(labels.retry) { Task { await model.loadCatalog() } }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(model.isRefreshingCatalog)
                .accessibilityIdentifier("basket-reload-catalog")
        case .unavailable:
            checkoutMessage(labels.unavailable)
        case .ready:
            VStack(spacing: 14) {
                Image(systemName: "basket")
                    .font(.system(size: 32, weight: .semibold))
                    .frame(width: 76, height: 76)
                    .background(Brand.goldWash, in: Circle())
                    .accessibilityHidden(true)
                Text(labels.emptyBasket)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                if !model.checkoutLocked {
                    Button(language == .tamil ? "தொடர்ந்து வாங்குங்கள்" : "Continue shopping") { dismiss() }
                        .buttonStyle(Brand.Action())
                        .accessibilityIdentifier("basket-continue-shopping")
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .basketPanel()
        }
    }

    @ViewBuilder
    private var testOrderActions: some View {
        let copy = language.stagingTestCheckoutCopy
        switch model.testCheckoutState {
        case .placing:
            ProgressView(copy.placing)
        case .confirmed(let orderID):
            orderConfirmation(orderID, title: copy.confirmed, identifier: "test-order-confirmed")
        case .retry:
            checkoutMessage(copy.retryNotice)
            viewOrdersButton
        case .idle:
            EmptyView()
        case .rejected(let notice):
            checkoutMessage(language.stagingTestOrderNotice(notice))
        }
    }

    @ViewBuilder
    private func orderConfirmation(_ id: UUID, title: String, identifier: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark")
                .font(.title2.bold())
                .foregroundStyle(Brand.navy)
                .frame(width: 56, height: 56)
                .background(Brand.gold, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(identifier)
            Text("\(language.stagingTestCheckoutCopy.order) #\(id.uuidString.prefix(8))")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Brand.goldWash)
            viewOrdersButton
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .background(Brand.navy, in: RoundedRectangle(cornerRadius: 20))
    }

    private var viewOrdersButton: some View {
        Button {
            openOrders()
            dismiss()
        } label: {
            Label(language.stagingTestCheckoutCopy.openOrders, systemImage: "shippingbox.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(Brand.Action(fill: Brand.goldWash))
        .accessibilityIdentifier("open-placed-order")
    }

    private func subtotal(_ amount: Int, title: String? = nil) -> some View {
        BasketAmount(title: title ?? labels.subtotal, value: language.price(amount))
            .font(.headline)
            .accessibilityIdentifier("basket-subtotal")
    }

    @ViewBuilder
    private var checkoutActions: some View {
        let copy = language.checkoutCopy
        switch model.checkoutState {
        case let .held(reservation, releaseFailed):
            let layout = typeSize.isAccessibilitySize || language == .tamil
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                holdDetails(reservation)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copy.release) { Task { await model.releaseBasket() } }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .disabled(!model.canReleaseBasket)
                    .accessibilityIdentifier("release-basket")
            }
            if releaseFailed { checkoutMessage(copy.releaseFailed) }
        case let .releasing(reservation):
            holdDetails(reservation)
            ProgressView(copy.pending)
        case .reserving:
            ProgressView(copy.pending)
        case .retry:
            checkoutMessage(copy.retry)
        case let .idle(notice):
            if !model.canReserve, case .connected = model.configuration, !model.addressEnabled,
                      !model.checkoutLocked, !model.basket.isEmpty {
                checkoutMessage(model.account?.session == nil ? copy.signIn : copy.location)
            }
            if let notice { checkoutMessage(language.checkoutNotice(notice)) }
        }
        if model.account?.issue == .restoreFailed, model.account?.session != nil {
            checkoutMessage(copy.session)
        }
    }

    private func holdDetails(_ reservation: CheckoutReservation) -> some View {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language == .tamil ? "ta_IN" : "en_IN")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.timeStyle = .short
        let time = formatter.string(from: reservation.expiresAt)
        return Label("\(language.checkoutCopy.until) \(time) IST", systemImage: "clock")
            .font(.footnote.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("basket-hold-expiry")
    }

    private func checkoutMessage(_ message: String) -> some View {
        Label(message, systemImage: "info.circle")
            .font(.footnote)
            .foregroundStyle(Brand.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func basketRow(_ line: BasketLine) -> some View {
        let product = line.product
        let name = language.productName(product)
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            thumbnail(product)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.subheadline.weight(.semibold))
                Text("\(product.packSize) · \(language.price(product.pricePaise))")
                    .font(.footnote)
                    .foregroundStyle(Brand.muted)
                if !model.checkoutLocked {
                    HStack(spacing: 0) {
                        Button {
                            guard !model.checkoutLocked else { return }
                            if !model.favouriteIDs.contains(product.id) { model.toggleFavourite(product) }
                            if model.favouriteIDs.contains(product.id) {
                                model.changeQuantity(for: product, by: -line.quantity)
                            }
                        } label: {
                            Text(english ? "Move to favourites" : "விருப்பத்திற்கு மாற்று")
                                .font(.caption.weight(.semibold))
                                .underline(pattern: .dot)
                                .multilineTextAlignment(.leading)
                                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(english ? "Move \(name) to favourites" : "\(name) விருப்பத்திற்கு மாற்று")
                        .accessibilityIdentifier("checkout-save-line-\(line.id)")
                        Button {
                            model.changeQuantity(for: product, by: -line.quantity)
                        } label: {
                            Image(systemName: "trash")
                                .font(.footnote)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(english ? "Remove all \(name)" : "\(name) அனைத்தையும் நீக்கு")
                        .accessibilityIdentifier("checkout-remove-line-\(line.id)")
                    }
                    .foregroundStyle(Brand.muted)
                    .buttonStyle(.plain)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 5) {
                quantityControl(line, name: name)
                HStack(spacing: 6) {
                    if let mrp = product.printedMRPPaise, mrp > product.pricePaise {
                        Text(language.price(mrp * line.quantity))
                            .font(.caption).strikethrough().foregroundStyle(Brand.muted)
                            .accessibilityLabel("MRP \(language.price(mrp * line.quantity))")
                    }
                    Text(language.price(product.pricePaise * line.quantity))
                        .font(.subheadline.bold()).monospacedDigit()
                        .contentTransition(.numericText(value: Double(product.pricePaise * line.quantity)))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: typeSize >= .xxLarge ? nil : 112, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func quantityControl(_ line: BasketLine, name: String) -> some View {
        HStack(spacing: 0) {
            if !model.checkoutLocked {
                quantityButton(symbol: "minus", title: "\(labels.remove) \(name)") {
                    model.changeQuantity(for: line.product, by: -1)
                }
                .accessibilityIdentifier("remove-\(line.id)")
            }
            Text(line.quantity, format: .number)
                .font(.callout.bold())
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(line.quantity)))
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: line.quantity)
                .frame(minWidth: 24, minHeight: 44)
                .accessibilityIdentifier("quantity-\(line.id)")
            if !model.checkoutLocked {
                quantityButton(symbol: "plus", title: "\(labels.add) \(name)") {
                    model.changeQuantity(for: line.product, by: 1)
                }
                .disabled(line.quantity >= 99)
                .accessibilityIdentifier("basket-add-\(line.id)")
            }
        }
        .foregroundStyle(model.checkoutLocked ? CheckoutPalette.ink : .white)
        .background {
            if !model.checkoutLocked {
                RoundedRectangle(cornerRadius: 11)
                    .fill(CheckoutPalette.green)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 0 : 3)
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private func quantityButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func heldRow(_ item: CheckoutReservation.Item) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            // The photo can follow the catalog, but the server's stock hold owns every amount.
            if let product = model.products.first(where: { UUID(uuidString: $0.id) == item.id }) {
                thumbnail(product)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(language == .tamil ? item.nameTa : item.nameEn).font(.headline)
                Text("\(item.quantity.formatted()) × \(language.price(item.unitPricePaise))")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(language.price(item.unitPricePaise * item.quantity))
                .font(.headline)
                .monospacedDigit()
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
        }
        .padding(13)
        .accessibilityElement(children: .combine)
    }

    private func thumbnail(_ product: Product, edge: CGFloat = 68) -> some View {
        StorefrontProductPhoto(
            url: product.imageURL,
            bundledAsset: product.samplePhoto(for: model.configuration),
            fallbackSymbol: product.category.placeholderSymbol
        )
        .frame(width: edge, height: edge)
        .foregroundStyle(Brand.muted)
        .background(CheckoutPalette.canvas)
        .clipShape(.rect(cornerRadius: 14))
    }
}

struct BasketAmount: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let value: String

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: value)
                .monospacedDigit()
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum CheckoutPalette {
    static let canvas = Color(red: 244 / 255, green: 245 / 255, blue: 250 / 255)
    static let ink = Color(red: 34 / 255, green: 38 / 255, blue: 46 / 255)
    static let lilac = Color(red: 241 / 255, green: 236 / 255, blue: 253 / 255)
    static let green = LinearGradient(colors: [Brand.cartGreen, Brand.cartDeep], startPoint: .top, endPoint: .bottom)
}

struct CheckoutActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 53)
            .background(CheckoutPalette.green, in: .rect(cornerRadius: 15))
            .contentShape(.rect(cornerRadius: 15))
            .opacity(enabled ? (configuration.isPressed ? 0.88 : 1) : 0.5)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

extension View {
    func basketPanel() -> some View {
        self.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: .rect(cornerRadius: 21))
    }
}
