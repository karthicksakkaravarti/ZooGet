import SwiftUI

struct BasketView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var addressPresented = false
    @State private var paymentClock = Date.now
    let model: StorefrontModel
    let language: Language
    let openOrders: () -> Void

    private var labels: StorefrontCopy { language.copy }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.addressEnabled, model.reservation != nil || !model.basket.isEmpty {
                        deliveryAddress
                    }
                    if model.pilotQuoteEnabled {
                        pilotBasket
                    } else if model.usesRazorpayCheckout {
                        razorpayBasket
                    } else {
                        simulatedBasket
                    }
                }
                .padding(16)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(Brand.cream.ignoresSafeArea())
            .foregroundStyle(Brand.navy)
            .navigationTitle(labels.basket)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(labels.close) { dismiss() }
                        .disabled(model.razorpayPaymentBusy)
                        .accessibilityIdentifier("close-basket")
                }
            }
        }
        .tint(Brand.navy)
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

    @ViewBuilder
    private var deliveryAddress: some View {
        let copy = language.deliveryAddressCopy
        let held = model.checkoutState.deliveryAddress
        let saved = model.selectedDeliveryAddress
        VStack(alignment: .leading, spacing: 9) {
            Label(copy.title, systemImage: "mappin.and.ellipse")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let held {
                DeliveryAddressLines(addressLine: held.addressLine, landmark: held.landmark, language: language)
            } else if model.checkoutLocked {
                checkoutMessage(language == .english ? "Uses the address confirmed at checkout."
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
            }
            if model.canEditDeliveryAddress {
                Button { addressPresented = true } label: {
                    HStack(spacing: 8) {
                        Text(saved == nil ? copy.setAddress : copy.editAddress)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                    }
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityIdentifier("basket-delivery-address")
            }
        }
        .basketPanel()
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
                PilotCheckoutQuoteView(model: model, scope: scope, reservation: reservation, language: language)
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
        if model.canStartRazorpayPayment, let amount = model.razorpayAmountPaise {
            Button {
                Task { await model.payWithRazorpay() }
            } label: {
                Label("\(copy.pay) · \(language.price(amount))", systemImage: "lock.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(Brand.Action())
            .accessibilityIdentifier(pilot ? "resume-pilot-checkout" : "pay-razorpay-test-order")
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
            VStack(alignment: .leading, spacing: 14) {
                ForEach(reservation.items) { item in
                    if item.id != reservation.items.first?.id { Divider() }
                    heldRow(item)
                }
                if model.pilotQuoteScope == nil {
                    Divider()
                    subtotal(reservation.subtotalPaise)
                }
            }
            .basketPanel()
        } else if model.usesRazorpayCheckout, let amount = model.razorpayAmountPaise {
            subtotal(amount, title: language.pilotQuoteCopy.total).basketPanel()
        } else {
            let lines = model.basket
            if lines.isEmpty {
                emptyBasket
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(lines) { line in
                        if line.id != lines.first?.id { Divider() }
                        basketRow(line)
                    }
                    Divider()
                    subtotal(model.subtotal)
                }
                .basketPanel()
                if model.catalogRefreshFailed { checkoutMessage(labels.refreshError) }
            }
        }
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
            testOrderButton(copy.retry, identifier: "retry-test-order")
            viewOrdersButton
        case .idle:
            if model.canPlaceTestOrder { testOrderButton(copy.place, identifier: "place-test-order") }
        case .rejected(let notice):
            checkoutMessage(language.stagingTestOrderNotice(notice))
            if model.canPlaceTestOrder { testOrderButton(copy.place, identifier: "place-test-order") }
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

    private func testOrderButton(_ title: String, identifier: String) -> some View {
        Button { Task { await model.placeTestOrder() } } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(Brand.Action())
        .disabled(!model.canPlaceTestOrder)
        .accessibilityIdentifier(identifier)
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
            reserveButton(labels.retry)
            checkoutMessage(copy.retry)
        case let .idle(notice):
            if model.canReserve {
                reserveButton(copy.reserve)
            } else if case .connected = model.configuration, !model.addressEnabled,
                      !model.checkoutLocked, !model.basket.isEmpty {
                checkoutMessage(model.account?.session == nil ? copy.signIn : copy.location)
            }
            if let notice { checkoutMessage(language.checkoutNotice(notice)) }
        }
        if model.account?.issue == .restoreFailed, model.account?.session != nil {
            checkoutMessage(copy.session)
        }
    }

    private func reserveButton(_ title: String) -> some View {
        Button { Task { await model.reserveBasket() } } label: {
            Label(title, systemImage: "basket.fill")
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(Brand.Action())
        .disabled(model.account?.isBusy == true)
        .accessibilityIdentifier("reserve-basket")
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
        let name = language.productName(line.product)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                thumbnail(line.product)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline)
                    Text("\(line.product.packSize) · \(language.price(line.product.pricePaise))")
                        .font(.subheadline)
                        .foregroundStyle(Brand.muted)
                }
            }
            layout {
                Text(language.price(line.product.pricePaise * line.quantity))
                    .font(.headline)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                quantityControl(line, name: name)
            }
        }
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
                .frame(minWidth: 26, minHeight: 44)
                .accessibilityIdentifier("quantity-\(line.id)")
            if !model.checkoutLocked {
                quantityButton(symbol: "plus", title: "\(labels.add) \(name)") {
                    model.changeQuantity(for: line.product, by: 1)
                }
                .disabled(line.quantity >= 99)
                .accessibilityIdentifier("basket-add-\(line.id)")
            }
        }
        .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 13))
    }

    private func quantityButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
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
        .accessibilityElement(children: .combine)
    }

    private func thumbnail(_ product: Product) -> some View {
        StorefrontProductPhoto(
            url: product.imageURL,
            bundledAsset: product.samplePhoto(for: model.configuration),
            fallbackSymbol: product.category.placeholderSymbol
        )
        .frame(width: 60, height: 60)
        .background(Brand.cream)
        .clipShape(.rect(cornerRadius: 12))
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

extension View {
    func basketPanel() -> some View {
        self.padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Brand.line)
                    .allowsHitTesting(false)
            }
    }
}
