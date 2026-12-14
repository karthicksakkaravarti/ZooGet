import MapKit
import SwiftUI

struct DeliveryWorkspace: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: DeliveryWorkModel

    init(client: DeliveryClient, account: PhoneAccountModel, ownerID: UUID) {
        _model = State(initialValue: DeliveryWorkModel(client: client, account: account, ownerID: ownerID))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if case let .finished(orderID) = model.notice {
                        Label("Delivery \(orderID.deliveryReference) confirmed", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 16))
                    } else if case let .assignmentEnded(orderID) = model.notice {
                        DeliveryAssignmentEnded(orderID: orderID)
                    }
                    if let failure = model.refreshFailure {
                        refreshState(failure)
                    } else if !model.hasLoaded {
                        ProgressView("Loading deliveries…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    } else if model.orders.isEmpty && model.pending == nil {
                        DeliveryScreenState(
                            title: "No assigned deliveries",
                            message: "Orders appear here when the hub assigns them to you.",
                            symbol: "shippingbox"
                        )
                        .accessibilityIdentifier("delivery-empty-queue")
                    }
                    if let pending = model.pending, model.refreshFailure != .forbidden,
                       !model.orders.contains(where: { $0.id == pending.orderID }) {
                        NavigationLink(value: pending.orderID) {
                            Label("Check handoff \(pending.orderID.deliveryReference)", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(model.orders) { order in
                        NavigationLink(value: order.id) {
                            DeliveryCard(order: order, recallHeld: model.isRecallHeld(order.id),
                                         lotDateHeld: model.isLotDateHeld(order.id))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("delivery-order-\(order.reference)")
                    }
                }
                .deliveryContent()
            }
            .refreshable { await model.refresh() }
            .navigationTitle("My deliveries")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Refresh deliveries", systemImage: "arrow.clockwise") {
                        Task { await model.refresh() }
                    }
                    .disabled(model.isRefreshing || model.isConfirming)
                    .accessibilityIdentifier("delivery-refresh")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Account", systemImage: "person.crop.circle") {
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            Task { await model.account.signOut() }
                        }
                    }
                    .disabled(model.isConfirming || model.account.isBusy)
                    .accessibilityIdentifier("delivery-account")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                DeliveryDetail(id: id, model: model)
            }
            .background(Brand.cream.ignoresSafeArea())
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.refresh() }
        }
    }

    @ViewBuilder
    private func refreshState(_ failure: DeliveryClient.Failure) -> some View {
        VStack(spacing: 8) {
            if failure == .forbidden {
                DeliveryScreenState(
                    title: "Delivery partner access needed",
                    message: "Sign in with a delivery partner account assigned to the city-center hub.",
                    symbol: "lock.shield"
                )
                Button("Switch account") { Task { await model.account.signOut() } }
                    .buttonStyle(Brand.Action())
            } else if failure == .sessionExpired {
                DeliveryScreenState(
                    title: "Sign-in expired",
                    message: "Sign in again to view your assigned deliveries.",
                    symbol: "person.crop.circle.badge.exclamationmark"
                )
                Button("Sign in again") { Task { await model.account.signOut() } }
                    .buttonStyle(Brand.Action())
            } else {
                DeliveryScreenState(
                    title: "Couldn’t refresh deliveries",
                    message: "Check your connection and try again.",
                    symbol: "wifi.exclamationmark"
                )
                Button("Retry") { Task { await model.refresh() } }
                    .buttonStyle(Brand.Action())
                    .disabled(model.isRefreshing)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DeliveryCard: View {
    let order: DeliveryOrder
    let recallHeld: Bool
    let lotDateHeld: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(order.reference).font(.title3.weight(.bold)).monospaced()
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.muted)
                    .accessibilityHidden(true)
            }
            DeliveryBadges(order: order)
            if recallHeld || lotDateHeld {
                Label(recallHeld ? "Recall hold" : "Date hold", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
            }
            Text(order.items.map(\.nameEn).joined(separator: ", "))
                .font(.subheadline)
                .foregroundStyle(Brand.muted)
                .lineLimit(2)
        }
        .deliveryPanel()
    }
}

private struct DeliveryDetail: View {
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var pinFocused: Bool
    @State private var pin = ""
    let id: UUID
    let model: DeliveryWorkModel

    private var savedHandoff: Bool { model.pending?.orderID == id }
    private var order: DeliveryOrder? { model.orders.first { $0.id == id } }
    private var recallHeld: Bool { model.isRecallHeld(id) }
    private var lotDateHeld: Bool { model.isLotDateHeld(id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if case let .finished(confirmedID) = model.notice, confirmedID == id {
                    DeliveryScreenState(
                        title: "Delivery confirmed",
                        message: "\(id.deliveryReference) is marked delivered.",
                        symbol: "checkmark.circle.fill"
                    )
                    .deliveryPanel()
                    .accessibilityIdentifier("delivery-confirmation")
                } else if case let .assignmentEnded(endedID) = model.notice, endedID == id {
                    DeliveryAssignmentEnded(orderID: id)
                } else {
                    if let order {
                        orderSummary(order)
                    } else if !savedHandoff || model.refreshFailure == .forbidden {
                        DeliveryScreenState(
                            title: "Delivery unavailable",
                            message: "This order is no longer in your assigned deliveries.",
                            symbol: "shippingbox"
                        )
                    }
                    if model.refreshFailure != .forbidden {
                        if recallHeld || lotDateHeld {
                            VStack(alignment: .leading, spacing: 12) {
                                Label(recallHeld ? "Fulfillment paused for a product recall."
                                    : "Delivery paused for a date check. Contact the hub before handing over this order.",
                                      systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityIdentifier(recallHeld ? "delivery-recall-hold" : "delivery-lot-date-hold")
                                refreshDeliveries
                            }
                            .deliveryPanel()
                        } else if savedHandoff || order?.canConfirmDelivery == true {
                            confirmHandoff
                        }
                    }
                    if case let .handoff(failedID, failure) = model.notice, failedID == id {
                        Label(handoffMessage(failure), systemImage: "exclamationmark.circle")
                            .font(.footnote.weight(.semibold))
                            .accessibilityIdentifier("delivery-handoff-notice")
                    }
                }
            }
            .deliveryContent()
        }
        .navigationTitle(id.deliveryReference)
        .navigationBarTitleDisplayMode(.inline)
        .background(Brand.cream.ignoresSafeArea())
        .refreshable { await model.refresh() }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pin = ""; pinFocused = false }
        }
        .onChange(of: model.canSubmitHandoff(id)) { _, canSubmit in
            if !canSubmit { pin = ""; pinFocused = false }
        }
    }

    private func orderSummary(_ order: DeliveryOrder) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            DeliveryBadges(order: order)
            if let address = order.deliveryAddress {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Delivery address", systemImage: "mappin.and.ellipse")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: address.addressLine)
                        .font(.subheadline)
                        .privacySensitive()
                        .accessibilityIdentifier("delivery-address")
                    Text("Landmark")
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 4)
                    Text(verbatim: address.landmark)
                        .font(.subheadline)
                        .privacySensitive()
                        .accessibilityIdentifier("delivery-landmark")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !recallHeld, !lotDateHeld, let latitude = order.latitude, let longitude = order.longitude {
                Button {
                    guard !model.isRecallHeld(id), !model.isLotDateHeld(id) else { return }
                    let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    let destination = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
                    destination.name = "ZooGet \(order.reference)"
                    destination.openInMaps(launchOptions: [
                        MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
                    ])
                } label: {
                    Label("Open route in Maps", systemImage: "map")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityIdentifier("delivery-open-route")
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Items")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(order.items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(item.quantity) × \(item.nameEn)")
                        Spacer(minLength: 0)
                        Text(Self.price(item.quantity * item.unitPricePaise)).monospacedDigit()
                    }
                    .font(.subheadline)
                }
                Divider()
                LabeledContent("Subtotal", value: Self.price(order.subtotalPaise))
                    .font(.subheadline.weight(.semibold))
            }
        }
        .deliveryPanel()
    }

    private var confirmHandoff: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(savedHandoff ? "Check handoff" : "Confirm delivery")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if (savedHandoff || model.pending == nil) && !model.canSubmitHandoff(id) {
                Text("Refresh deliveries to check this assignment.")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
                refreshDeliveries
            } else if model.pending == nil || savedHandoff {
                Text(savedHandoff
                     ? "Enter the same PIN to check your previous confirmation."
                     : "Ask the customer for the six-digit PIN shown in their order.")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
                SecureField("6-digit PIN", text: $pin)
                    .keyboardType(.numberPad)
                    .autocorrectionDisabled()
                    .focused($pinFocused)
                    .privacySensitive()
                    .modifier(DeliveryInput())
                    .accessibilityIdentifier("delivery-pin")
                    .onChange(of: pin) { _, value in
                        pin = String(value.filter { "0123456789".contains($0) }.prefix(6))
                        model.dismissHandoffNotice(for: id)
                    }
                Button(action: submit) {
                    Group {
                        if model.isConfirming { ProgressView().accessibilityLabel("Confirming delivery") }
                        else { Text(savedHandoff ? "Check handoff" : "Confirm delivery") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(Brand.Action())
                .disabled(model.isConfirming || model.isRefreshing || !DeliveryClient.isValidPIN(pin))
                .accessibilityIdentifier("delivery-confirm")
            } else {
                Text("Finish checking your previous handoff before confirming this delivery.")
                    .font(.footnote.weight(.semibold))
            }
        }
        .deliveryPanel()
    }

    private var refreshDeliveries: some View {
        Button("Refresh deliveries", systemImage: "arrow.clockwise") {
            Task { await model.refresh() }
        }
        .buttonStyle(Brand.Action(fill: Brand.goldWash))
        .disabled(model.isRefreshing || model.isConfirming)
    }

    private func submit() {
        let submittedPIN = pin
        pin = ""
        pinFocused = false
        Task { await model.confirm(id, pin: submittedPIN) }
    }

    private func handoffMessage(_ failure: DeliveryClient.Failure) -> LocalizedStringKey {
        switch failure {
        case .invalidPIN: "That PIN doesn’t match. Ask the customer to check their PIN."
        case .lockedPIN: "Too many incorrect attempts. Try again in 15 minutes."
        case .forbidden, .staleOrder: "This delivery can no longer be confirmed here."
        case .sessionExpired: "Refresh your session and check this delivery again."
        case .recallHold: "Fulfillment paused for a product recall."
        case .lotDateHold: "Delivery paused for a date check. Contact the hub before handing over this order."
        case .invalidRequest: "This delivery could not be confirmed. Refresh and try again."
        case .requestFailed: "Couldn’t reach ZooGet. Check your connection and try again."
        }
    }

    private static func price(_ paise: Int) -> String {
        (Double(paise) / 100).formatted(.currency(code: "INR").locale(Locale(identifier: "en_IN")))
    }
}

private struct DeliveryAssignmentEnded: View {
    let orderID: UUID

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(orderID.deliveryReference).monospaced()
                Text("This order is no longer in your queue. Check Hub Operations for its status.")
            }
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.subheadline.weight(.semibold))
        .deliveryPanel()
        .accessibilityIdentifier("delivery-assignment-ended")
    }
}

struct DeliveryScreenState: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let symbol: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .background(Brand.goldWash, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(message).font(.subheadline).foregroundStyle(Brand.muted)
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity)
        .foregroundStyle(Brand.navy)
    }
}

private struct DeliveryBadges: View {
    let order: DeliveryOrder

    private var status: String {
        switch order.status {
        case .confirmed: "Confirmed"
        case .picking: "Picking"
        case .packed: "Packed"
        case .outForDelivery: "Out for delivery"
        case .delivered: "Delivered"
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { badges }
            VStack(alignment: .leading, spacing: 8) { badges }
        }
        .font(.footnote.weight(.semibold))
    }

    @ViewBuilder
    private var badges: some View {
        Text(status)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 8))
        if order.isTestOrder {
            Text("Test order")
                .foregroundStyle(Brand.muted)
        }
    }
}

private extension View {
    func deliveryContent() -> some View {
        self
            .foregroundStyle(Brand.navy)
            .frame(maxWidth: 560)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    func deliveryPanel() -> some View {
        self
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Brand.line) }
    }
}

private extension UUID {
    var deliveryReference: String { "#\(uuidString.prefix(8))" }
}
