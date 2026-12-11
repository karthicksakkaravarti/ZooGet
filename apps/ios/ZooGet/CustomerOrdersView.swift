import SwiftUI

struct CustomerOrdersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: CustomerOrdersModel
    @State private var samplePresented = false
    let language: Language

    init(source: CustomerOrdersModel.Source, language: Language) {
        self.language = language
        _model = State(initialValue: CustomerOrdersModel(source: source))
    }

    private var copy: CustomerOrdersCopy { language.ordersCopy }

    var body: some View {
        NavigationStack {
            ScrollView {
                if model.canAccess {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.isSample {
                            Text(copy.sampleExplanation)
                                .font(.footnote)
                                .foregroundStyle(Brand.muted)
                                .accessibilityIdentifier("sample-tracking-note")
                        }
                        orderList
                        if model.canTrySample {
                            Button(copy.trySample) { samplePresented = true }
                                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                                .accessibilityIdentifier("open-sample-tracking")
                        }
                    }
                    .frame(maxWidth: 570)
                    .frame(maxWidth: .infinity)
                    .padding(20)
                }
            }
            .refreshable { await model.refresh() }
            .navigationTitle(model.isSample ? copy.sampleTitle : copy.title)
            .toolbar {
                if !model.isSample {
                    ToolbarItem(placement: .topBarLeading) { refreshButton }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.copy.close) { dismiss() }
                        .accessibilityIdentifier(model.isSample ? "close-sample-tracking" : "close-orders")
                }
            }
            .background(Brand.cream.ignoresSafeArea())
            .navigationDestination(for: UUID.self) { id in
                orderDetails(id)
            }
        }
        .foregroundStyle(Brand.navy)
        .tint(Brand.navy)
        .task { await model.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.hidePIN() }
        }
        .onChange(of: model.canAccess) { _, allowed in
            guard !allowed else { return }
            model.hidePIN()
            dismiss()
        }
        .sheet(isPresented: $samplePresented) {
            CustomerOrdersView(source: .sample, language: language)
        }
    }

    @ViewBuilder
    private var orderList: some View {
        switch model.state {
        case .loading:
            ProgressView(copy.loading).tint(Brand.navy)
        case .unavailable:
            notice(copy.unavailable, icon: "shippingbox")
        case .failed:
            notice(copy.failed, icon: "wifi.exclamationmark")
        case let .loaded(orders):
            if orders.isEmpty {
                notice(copy.empty, icon: "shippingbox")
            } else {
                ForEach(orders) { order in
                    NavigationLink(value: order.id) {
                        row(order)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("customer-order-\(order.id.uuidString)")
                }
            }
        }
    }

    private func row(_ order: CustomerOrder) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) {
                    orderHeading(order)
                    Spacer(minLength: 12)
                    orderAmount(order)
                }
                VStack(alignment: .leading, spacing: 6) {
                    orderHeading(order)
                    orderAmount(order)
                }
            }
            statusPill(order.status)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Brand.line).allowsHitTesting(false) }
        .contentShape(.rect(cornerRadius: 17))
    }

    private func orderHeading(_ order: CustomerOrder) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(reference(order))
                .font(.headline)
                .foregroundStyle(Brand.navy)
            Text(date(order.createdAt))
                .font(.footnote)
                .foregroundStyle(Brand.muted)
        }
    }

    private func orderAmount(_ order: CustomerOrder) -> some View {
        HStack(spacing: 9) {
            Text(language.price(order.subtotalPaise)).font(.headline)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(Brand.navy)
    }

    private func statusPill(_ status: CustomerOrder.Status) -> some View {
        Text(language.orderStatus(status))
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(Brand.navy)
            .background(status == .outForDelivery ? Brand.goldWash : Brand.cream, in: Capsule())
    }

    private func orderDetails(_ id: UUID) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let order = model.order(id) {
                    detailsCard {
                        orderHeading(order)
                        Divider()
                        timeline(order.status)
                    }
                    if order.status == .outForDelivery {
                        detailsCard { deliveryPIN(order.id) }
                    }
                    if let address = order.deliveryAddress {
                        detailsCard {
                            Text(language.deliveryAddressCopy.title).font(.headline).accessibilityAddTraits(.isHeader)
                            DeliveryAddressLines(
                                addressLine: address.addressLine, landmark: address.landmark, language: language
                            )
                            .accessibilityIdentifier("order-delivery-address")
                        }
                    }
                    detailsCard { orderItems(order) }
                } else if model.canAccess {
                    notice(model.isRefreshing ? copy.loading : copy.detailsUnavailable, icon: "shippingbox")
                }
            }
            .frame(maxWidth: 570)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .refreshable { await model.refresh() }
        .navigationTitle(model.isSample ? copy.sampleDetailTitle : copy.detailTitle)
        .navigationBarTitleDisplayMode(.inline)
        .background(Brand.cream.ignoresSafeArea())
        .toolbar {
            if !model.isSample {
                ToolbarItem(placement: .topBarTrailing) { refreshButton }
            }
        }
        .onDisappear { model.hidePIN() }
    }

    private func timeline(_ status: CustomerOrder.Status) -> some View {
        let statuses = CustomerOrder.Status.allCases
        let current = statuses.firstIndex(of: status) ?? 0
        return VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(statuses.enumerated()), id: \.element.id) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 11) {
                    Image(systemName: index < current ? "checkmark.circle.fill" : index == current ? "record.circle.fill" : "circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(index == current ? Brand.navy : Brand.muted)
                        .accessibilityHidden(true)
                    Text(language.orderStatus(step))
                        .font(index == current ? .body.weight(.bold) : .body)
                        .foregroundStyle(index <= current ? Brand.navy : Brand.muted)
                }
                .accessibilityAddTraits(index == current ? .isSelected : [])
                .accessibilityIdentifier("order-status-\(step.rawValue)")
            }
        }
    }

    @ViewBuilder
    private func deliveryPIN(_ orderID: UUID) -> some View {
        Text(copy.pin).font(.headline).accessibilityAddTraits(.isHeader)
        switch model.deliveryPIN(for: orderID) {
        case let .revealed(pin):
            Text(pin)
                .font(.title.weight(.heavy).monospacedDigit())
                .accessibilityLabel(pin.map(String.init).joined(separator: " "))
                .privacySensitive()
                .accessibilityIdentifier("revealed-delivery-pin")
            Text(copy.handoff).font(.footnote).foregroundStyle(Brand.muted)
            Button(copy.hidePIN) { model.hidePIN() }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityIdentifier("hide-delivery-pin")
        case .loading:
            ProgressView(copy.pinLoading)
        case .unavailable:
            Text(copy.pinUnavailable).font(.footnote).foregroundStyle(Brand.muted)
            showPINButton(orderID)
        case .failed:
            Text(copy.pinFailed).font(.footnote).foregroundStyle(Brand.muted)
            showPINButton(orderID)
        case nil:
            showPINButton(orderID)
        }
    }

    private func showPINButton(_ orderID: UUID) -> some View {
        Button(copy.showPIN) { Task { await model.showPIN(for: orderID) } }
            .buttonStyle(Brand.Action())
            .disabled(model.isRefreshing)
            .accessibilityIdentifier("show-delivery-pin")
    }

    @ViewBuilder
    private func orderItems(_ order: CustomerOrder) -> some View {
        Text(copy.items).font(.headline).accessibilityAddTraits(.isHeader)
        ForEach(order.items) { item in
            LabeledContent {
                Text(language.price(item.quantity * item.unitPricePaise))
                    .foregroundStyle(Brand.navy)
            } label: {
                Text("\(language == .tamil ? item.nameTa : item.nameEn) × \(item.quantity.formatted())")
                    .foregroundStyle(Brand.navy)
            }
        }
        Divider()
        LabeledContent(language.copy.subtotal, value: language.price(order.subtotalPaise))
            .font(.body.weight(.semibold))
    }

    private func detailsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 17))
            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Brand.line).allowsHitTesting(false) }
    }

    private func notice(_ message: String, icon: String) -> some View {
        detailsCard {
            Label(message, systemImage: icon).foregroundStyle(Brand.navy)
        }
        .accessibilityIdentifier("orders-notice")
    }

    private var refreshButton: some View {
        Button { Task { await model.refresh() } } label: {
            Label(copy.refresh, systemImage: "arrow.clockwise")
        }
        .disabled(model.isRefreshing)
        .accessibilityIdentifier("refresh-orders")
    }

    private func reference(_ order: CustomerOrder) -> String {
        "\(copy.order) #\(order.id.uuidString.prefix(8))"
    }

    private func date(_ value: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language == .tamil ? "ta_IN" : "en_IN")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: value)
    }
}

private struct CustomerOrdersCopy {
    let title: String
    let detailTitle: String
    let order: String
    let loading: String
    let empty: String
    let unavailable: String
    let failed: String
    let detailsUnavailable: String
    let trySample: String
    let sampleTitle: String
    let sampleDetailTitle: String
    let sampleExplanation: String
    let refresh: String
    let items: String
    let pin: String
    let showPIN: String
    let hidePIN: String
    let pinLoading: String
    let pinUnavailable: String
    let pinFailed: String
    let handoff: String
}

extension Language {
    var ordersTitle: String { ordersCopy.title }

    fileprivate var ordersCopy: CustomerOrdersCopy {
        switch self {
        case .english:
            CustomerOrdersCopy(
                title: "Orders", detailTitle: "Order details", order: "Order",
                loading: "Loading your orders…", empty: "You haven’t placed any orders yet.",
                unavailable: "Live order tracking is unavailable.", failed: "Couldn’t load your orders. Try refreshing.",
                detailsUnavailable: "Order details are unavailable. Try refreshing.",
                trySample: "Try sample tracking", sampleTitle: "Sample tracking", sampleDetailTitle: "Sample order",
                sampleExplanation: "These are example orders for testing the delivery flow.",
                refresh: "Refresh orders", items: "Items", pin: "Delivery PIN", showPIN: "Show delivery PIN",
                hidePIN: "Hide delivery PIN", pinLoading: "Loading delivery PIN…",
                pinUnavailable: "The delivery PIN is unavailable. Refresh for the latest status.",
                pinFailed: "Couldn’t load the delivery PIN. Try again.",
                handoff: "Share this code with your rider at handoff."
            )
        case .tamil:
            CustomerOrdersCopy(
                title: "ஆர்டர்கள்", detailTitle: "ஆர்டர் விவரங்கள்", order: "ஆர்டர்",
                loading: "ஆர்டர்கள் ஏற்றப்படுகின்றன…", empty: "நீங்கள் இன்னும் ஆர்டர் செய்யவில்லை.",
                unavailable: "நேரடி ஆர்டர் கண்காணிப்பு கிடைக்கவில்லை.", failed: "ஆர்டர்களை ஏற்ற முடியவில்லை. புதுப்பித்துப் பாருங்கள்.",
                detailsUnavailable: "ஆர்டர் விவரங்கள் கிடைக்கவில்லை. புதுப்பித்துப் பாருங்கள்.",
                trySample: "மாதிரி கண்காணிப்பைப் பாருங்கள்", sampleTitle: "மாதிரி கண்காணிப்பு", sampleDetailTitle: "மாதிரி ஆர்டர்",
                sampleExplanation: "விநியோக முறையைச் சோதிக்க இவை மாதிரி ஆர்டர்கள்.",
                refresh: "ஆர்டர்களைப் புதுப்பி", items: "பொருட்கள்", pin: "விநியோக PIN", showPIN: "விநியோக PIN-ஐக் காட்டு",
                hidePIN: "விநியோக PIN-ஐ மறை", pinLoading: "விநியோக PIN ஏற்றப்படுகிறது…",
                pinUnavailable: "விநியோக PIN கிடைக்கவில்லை. தற்போதைய நிலையைப் பார்க்கப் புதுப்பியுங்கள்.",
                pinFailed: "விநியோக PIN-ஐ ஏற்ற முடியவில்லை. மீண்டும் முயலுங்கள்.",
                handoff: "பொருட்களைப் பெறும்போது இந்தக் குறியீட்டை விநியோகப் பணியாளரிடம் சொல்லுங்கள்."
            )
        }
    }

    fileprivate func orderStatus(_ status: CustomerOrder.Status) -> String {
        switch (self, status) {
        case (.english, .confirmed): "Order confirmed"
        case (.english, .picking): "Picking items"
        case (.english, .packed): "Packed"
        case (.english, .outForDelivery): "Out for delivery"
        case (.english, .delivered): "Delivered"
        case (.tamil, .confirmed): "ஆர்டர் உறுதியானது"
        case (.tamil, .picking): "பொருட்கள் எடுக்கப்படுகின்றன"
        case (.tamil, .packed): "பொருட்கள் தயார்"
        case (.tamil, .outForDelivery): "விநியோகத்தில் உள்ளது"
        case (.tamil, .delivered): "வழங்கப்பட்டது"
        }
    }
}
