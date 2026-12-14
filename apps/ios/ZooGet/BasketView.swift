import SwiftUI

struct BasketView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var addressPresented = false
    let model: StorefrontModel
    let language: Language
    let openOrders: () -> Void

    private var labels: StorefrontCopy { language.copy }

    var body: some View {
        NavigationStack {
            List {
                if model.addressEnabled, model.reservation != nil || !model.basket.isEmpty {
                    deliveryAddress
                }
                if model.pilotQuoteEnabled {
                    basketContents
                    if let scope = model.pilotQuoteScope, let reservation = model.reservation {
                        PilotCheckoutQuoteView(model: model, scope: scope, reservation: reservation, language: language)
                            .id(scope)
                    } else {
                        checkoutMessage(language.pilotQuoteCopy.unavailable)
                    }
                    checkoutActions
                } else if model.usesRazorpayCheckout {
                    razorpayBasket
                } else {
                    simulatedBasket
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.cream)
            .foregroundStyle(Brand.navy)
            .navigationTitle(labels.basket)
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
        .sheet(isPresented: $addressPresented) {
            DeliveryAddressView(model: model, language: language)
        }
    }

    @ViewBuilder
    private var deliveryAddress: some View {
        let copy = language.deliveryAddressCopy
        let held = model.reservation?.deliveryAddress
        let saved = model.selectedDeliveryAddress
        Section(copy.title) {
            if let held {
                DeliveryAddressLines(addressLine: held.addressLine, landmark: held.landmark, language: language)
            } else if let saved, model.reservation == nil {
                DeliveryAddressLines(addressLine: saved.addressLine, landmark: saved.landmark, language: language)
            }
            if model.canEditDeliveryAddress {
                Button(saved == nil ? copy.setAddress : copy.editAddress) { addressPresented = true }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .accessibilityIdentifier("basket-delivery-address")
            }
        }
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
    private var razorpayBasket: some View {
        let copy = language.razorpayCheckoutCopy
        if case let .confirmed(orderID) = model.razorpayPaymentState {
            orderConfirmation(orderID, title: copy.confirmed, identifier: "razorpay-payment-confirmed")
        } else {
            basketContents
            checkoutActions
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
                checkoutMessage(language.razorpayCheckoutError(error))
            }
            if model.canStartRazorpayPayment, let amount = model.razorpayAmountPaise {
                Button("\(copy.pay) · \(language.price(amount))") {
                    Task { await model.payWithRazorpay() }
                }
                .buttonStyle(Brand.Action())
                .accessibilityIdentifier("pay-razorpay-test-order")
            }
            if model.canReconcileRazorpayPayment {
                Button(copy.checkStatus) { Task { await model.reconcileRazorpayPayment() } }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .accessibilityIdentifier("check-razorpay-payment")
            }
            checkoutMessage(copy.note)
        }
    }

    @ViewBuilder
    private var basketContents: some View {
        if let reservation = model.reservation {
            ForEach(reservation.items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(language == .tamil ? item.nameTa : item.nameEn).font(.headline)
                    Text("× \(item.quantity.formatted())").foregroundStyle(Brand.muted)
                    Text(language.price(item.unitPricePaise * item.quantity)).font(.headline)
                }
            }
            if model.pilotQuoteScope == nil { subtotal(reservation.subtotalPaise) }
        } else if model.usesRazorpayCheckout, let amount = model.razorpayAmountPaise {
            subtotal(amount)
        } else {
            if model.basket.isEmpty { Text(labels.emptyBasket).foregroundStyle(Brand.muted) }
            ForEach(model.basket) { line in basketRow(line) }
            if !model.basket.isEmpty { subtotal(model.subtotal) }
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
        Text(title).font(.headline)
            .accessibilityIdentifier(identifier)
        Text("\(language.stagingTestCheckoutCopy.order) #\(id.uuidString.prefix(8))")
        viewOrdersButton
    }

    private func testOrderButton(_ title: String, identifier: String) -> some View {
        Button(title) { Task { await model.placeTestOrder() } }
            .buttonStyle(Brand.Action())
            .disabled(!model.canPlaceTestOrder)
            .accessibilityIdentifier(identifier)
    }

    private var viewOrdersButton: some View {
        Button(language.stagingTestCheckoutCopy.openOrders) {
            openOrders()
            dismiss()
        }
        .buttonStyle(Brand.Action(fill: Brand.goldWash))
        .accessibilityIdentifier("open-placed-order")
    }

    private func subtotal(_ amount: Int) -> some View {
        LabeledContent(labels.subtotal, value: language.price(amount))
            .font(.body.weight(.semibold))
            .accessibilityIdentifier("basket-subtotal")
    }

    @ViewBuilder
    private var checkoutActions: some View {
        let copy = language.checkoutCopy
        switch model.checkoutState {
        case let .held(reservation, releaseFailed):
            holdDetails(reservation)
            Button(copy.release) { Task { await model.releaseBasket() } }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(!model.canReleaseBasket)
                .accessibilityIdentifier("release-basket")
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
        Button(title) { Task { await model.reserveBasket() } }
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
        return checkoutMessage("\(language.checkoutCopy.until) \(time) IST")
            .accessibilityIdentifier("basket-hold-expiry")
    }

    private func checkoutMessage(_ message: String) -> some View {
        Text(message).font(.footnote).foregroundStyle(Brand.muted)
    }

    private func basketRow(_ line: BasketLine) -> some View {
        let name = language.productName(line.product)
        return VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline)
            Text(line.product.packSize).font(.subheadline).foregroundStyle(Brand.muted)
            HStack {
                Text(language.price(line.product.pricePaise * line.quantity))
                    .font(.headline)
                Spacer()
                if !model.checkoutLocked {
                    Button {
                        model.changeQuantity(for: line.product, by: -1)
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .accessibilityLabel("\(labels.remove) \(name)")
                    .accessibilityIdentifier("remove-\(line.product.id)")
                }
                Text(line.quantity, format: .number)
                    .monospacedDigit()
                    .accessibilityIdentifier("quantity-\(line.product.id)")
                if !model.checkoutLocked {
                    Button {
                        model.changeQuantity(for: line.product, by: 1)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .disabled(line.quantity >= 99)
                    .accessibilityLabel("\(labels.add) \(name)")
                }
            }
        }
        .padding(.vertical, 4)
    }
}
