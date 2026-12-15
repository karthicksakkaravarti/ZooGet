import CryptoKit
import SwiftUI

struct CustomerOrdersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: CustomerOrdersModel
    @State private var path: [UUID] = []
    @State private var updatesPresented = false
    @State private var notificationDestination: UUID?
    @State private var samplePresented = false
    @State private var cancelConfirmationPresented = false
    @State private var aftercarePresented = false
    @State private var checkedFulfillmentID: UUID?
    @State private var fulfillmentRequestID: UUID?
    let language: Language
    let isTab: Bool
    let storefront: StorefrontModel?
    let onBuyAgain: ((CustomerOrder) -> Void)?

    init(
        source: CustomerOrdersModel.Source,
        language: Language,
        isTab: Bool = false,
        storefront: StorefrontModel? = nil,
        onBuyAgain: ((CustomerOrder) -> Void)? = nil
    ) {
        self.language = language
        self.isTab = isTab
        self.storefront = storefront
        self.onBuyAgain = onBuyAgain
        _model = State(initialValue: CustomerOrdersModel(source: source))
    }

    private var copy: CustomerOrdersCopy { language.ordersCopy }
    private var cancellationCopy: CustomerCancellationCopy { language.cancellationCopy }

    private enum RefreshTarget: Equatable {
        case list
        case detail(UUID)
    }

    private var refreshTarget: RefreshTarget? {
        guard scenePhase == .active, model.canAccess, !model.isSample,
              !samplePresented, !aftercarePresented, !updatesPresented else { return nil }
        return path.last.map(RefreshTarget.detail) ?? .list
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if model.canAccess {
                    LazyVStack(alignment: .leading, spacing: 12) {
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
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
            }
            .refreshable { await model.refresh() }
            .navigationTitle(model.isSample ? copy.sampleTitle : copy.title)
            .toolbar {
                if !model.isSample {
                    if storefront != nil {
                        ToolbarItem(placement: .topBarTrailing) { updatesButton }
                    }
                    ToolbarItem(placement: isTab ? .topBarTrailing : .topBarLeading) { refreshButton() }
                }
                if !isTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(language.copy.close) { dismiss() }
                            .accessibilityIdentifier(model.isSample ? "close-sample-tracking" : "close-orders")
                    }
                }
            }
            .background(Brand.cream.ignoresSafeArea())
            .navigationDestination(for: UUID.self) { id in
                orderDetails(id)
            }
        }
        .foregroundStyle(Brand.navy)
        .tint(Brand.navy)
        .redacted(reason: scenePhase == .active ? [] : .placeholder)
        .accessibilityHidden(scenePhase != .active)
        .task(id: refreshTarget) {
            // Only the visible destination owns the refresh loop, even with a retained tab stack.
            guard let target = refreshTarget else { return }
            // A rapid tab switch can cancel the previous request before its defer has run.
            while model.isRefreshing {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard !Task.isCancelled, target == refreshTarget else { return }
            switch target {
            case .list: await model.refresh()
            case let .detail(id): await followOrder(id)
            }
        }
        .onDisappear { hidePrivateDetails() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                hidePrivateDetails()
                cancelConfirmationPresented = false
            }
        }
        .onChange(of: model.canAccess) { _, allowed in
            guard !allowed else { return }
            samplePresented = false
            aftercarePresented = false
            cancelConfirmationPresented = false
            path.removeAll()
            model.clearPrivatePresentation()
            if !isTab { dismiss() }
        }
        .sheet(isPresented: $updatesPresented, onDismiss: {
            defer { notificationDestination = nil }
            if let id = notificationDestination, model.order(id) != nil { path = [id] }
        }) {
            updatesSheet
        }
        .onChange(of: path.last) { _, id in
            if let id, let order = model.order(id) { markRead(order) }
        }
        .sheet(isPresented: $samplePresented) {
            CustomerOrdersView(source: .sample, language: language)
        }
    }

    private var updatesTitle: String { language == .english ? "Order updates" : "ஆர்டர் அறிவிப்புகள்" }

    private var recentOrders: [CustomerOrder] {
        guard model.canAccess, case let .loaded(orders) = model.state else { return [] }
        return orders
    }

    private var updateKeys: Set<String> { Set(recentOrders.map(\.updateKey)) }

    private func markRead(_ order: CustomerOrder) {
        storefront?.markOrderUpdatesRead([order.updateKey], visible: updateKeys)
    }

    private var updatesButton: some View {
        let unread = updateKeys.subtracting(storefront?.readOrderUpdates ?? []).count
        return Button { updatesPresented = true } label: {
            Image(systemName: unread > 0 ? "bell.badge.fill" : "bell")
                .symbolRenderingMode(.palette)
                .foregroundStyle(unread > 0 ? Brand.gold : Brand.navy, Brand.navy)
        }
        .accessibilityLabel(updatesTitle)
        .accessibilityValue(language == .english ? "\(unread) unread" : "படிக்காதவை \(unread)")
        .accessibilityIdentifier("open-updates")
    }

    private var updatesSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.canAccess {
                        switch model.state {
                        case .loading: ProgressView(copy.loading)
                        case .failed, .unavailable:
                            notice(copy.failed, icon: "wifi.exclamationmark", retry: true)
                        case let .loaded(orders):
                            if orders.isEmpty {
                                notice(copy.empty, icon: "bell")
                            } else {
                                if let storefront, !updateKeys.isSubset(of: storefront.readOrderUpdates) {
                                    Button(language == .english ? "Mark all as read" : "அனைத்தையும் படித்ததாகக் குறி") {
                                        storefront.markOrderUpdatesRead(updateKeys, visible: updateKeys)
                                    }
                                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                                    .accessibilityIdentifier("read-all-updates")
                                }
                                ForEach(orders) { order in
                                    updateRow(order)
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .background(Brand.cream.ignoresSafeArea())
            .refreshable { await model.refresh() }
            .navigationTitle(updatesTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.copy.close) { updatesPresented = false }
                        .accessibilityIdentifier("close-updates")
                }
            }
        }
        .tint(Brand.navy)
        .foregroundStyle(Brand.navy)
        .redacted(reason: scenePhase == .active ? [] : .placeholder)
        .accessibilityHidden(scenePhase != .active)
    }

    private func updateRow(_ order: CustomerOrder) -> some View {
        let unread = storefront?.readOrderUpdates.contains(order.updateKey) != true
        return Button {
            markRead(order)
            notificationDestination = order.id
            updatesPresented = false
        } label: {
            HStack(spacing: 12) {
                Image(systemName: order.status.symbol)
                    .frame(minWidth: 42, minHeight: 42)
                    .background(unread ? Brand.gold : Brand.goldWash, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    if unread {
                        Text(language == .english ? "New" : "புதியது")
                            .font(.caption.bold())
                    }
                    Text(language.orderStatus(order.status)).font(.headline)
                    if let refund = order.refund {
                        Text(language.refundStatus(refund.status, pilot: order.usesPilotCancellation))
                            .font(.subheadline)
                    }
                    ForEach(order.itemRefunds) { refund in
                        Text("\(language.itemRefundStatus(refund.status)) · \(language.price(refund.amountPaise))")
                            .font(.subheadline)
                    }
                    Text(reference(order)).font(.footnote).foregroundStyle(Brand.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(.white, in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Brand.line) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("order-update-\(order.id.uuidString)")
    }

    @ViewBuilder
    private var orderList: some View {
        switch model.state {
        case .loading:
            ProgressView(copy.loading)
                .tint(Brand.navy)
                .frame(maxWidth: .infinity, minHeight: 150)
        case .unavailable:
            notice(copy.unavailable, icon: "shippingbox")
        case .failed:
            notice(copy.failed, icon: "wifi.exclamationmark", retry: true)
        case let .loaded(orders):
            if orders.isEmpty {
                notice(copy.empty, icon: "shippingbox")
            } else {
                orderGroup(orders.filter { $0.status.isActive }, active: true)
                orderGroup(orders.filter { !$0.status.isActive }, active: false)
            }
        }
    }

    @ViewBuilder
    private func orderGroup(_ orders: [CustomerOrder], active: Bool) -> some View {
        if !orders.isEmpty {
            Text(active ? copy.inProgress : copy.history)
                .font(.title3.weight(.bold))
                .padding(.top, active ? 0 : 6)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(active ? "orders-active" : "orders-history")
            ForEach(orders) { order in
                NavigationLink(value: order.id) {
                    row(order)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("customer-order-\(order.id.uuidString)")
            }
        }
    }

    private func row(_ order: CustomerOrder) -> some View {
        let active = order.status.isActive
        let primary = active ? Color.white : Brand.navy
        let secondary = active ? Brand.cream : Brand.muted
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: order.status.symbol)
                    .font(.headline)
                    .foregroundStyle(Brand.navy)
                    .frame(width: 40, height: 40)
                    .background(active ? Brand.gold : Brand.goldWash, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(language.orderStatus(order.status))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(date(order.createdAt))
                        .font(.footnote)
                        .foregroundStyle(secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(active ? Brand.gold : Brand.muted)
                    .accessibilityHidden(true)
            }
            if active {
                progressStrip(order.status)
            } else {
                Divider()
            }
            Text(order.items.map { language == .tamil ? $0.nameTa : $0.nameEn }.joined(separator: ", "))
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .privacySensitive()
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(reference(order))
                    Spacer(minLength: 12)
                    rowSubtotal(order)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(reference(order))
                    rowSubtotal(order)
                }
            }
            .font(.footnote)
            .foregroundStyle(secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(primary)
        .background(active ? Brand.navy : .white, in: shape)
        .overlay { shape.strokeBorder(active ? Brand.navy : Brand.line).allowsHitTesting(false) }
        .contentShape(shape)
    }

    private func progressStrip(_ status: CustomerOrder.Status) -> some View {
        let stages = CustomerOrder.Status.stages
        let current = stages.firstIndex(of: status) ?? 0
        return HStack(spacing: 4) {
            ForEach(stages.indices, id: \.self) { index in
                Capsule()
                    .fill(index <= current ? Brand.gold : Color.white.opacity(0.23))
                    .frame(height: 4)
            }
        }
        .accessibilityHidden(true)
    }

    private func rowSubtotal(_ order: CustomerOrder) -> some View {
        Text("\(language.copy.subtotal) \(language.price(order.subtotalPaise))")
            .fontWeight(.semibold)
            .monospacedDigit()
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

    private func orderDetails(_ id: UUID) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let order = model.order(id) {
                    if let notice = model.fulfillmentNotice(for: id) {
                        OrderFulfillmentNoticeBanner(notice: notice, language: language)
                            .accessibilityIdentifier("order-fulfillment-notice")
                    }
                    if let target = model.deliveryTarget(for: id) {
                        CustomerDeliveryTargetView(target: target, language: language)
                    }
                    detailsCard {
                        orderHeading(order)
                        Divider()
                        if order.status == .cancelled {
                            Label(language.orderStatus(order.status), systemImage: "xmark.circle")
                                .accessibilityIdentifier("order-status-cancelled")
                        } else {
                            timeline(order.status)
                        }
                    }
                    if model.canShowPIN(for: id), scenePhase == .active, !aftercarePresented {
                        detailsCard {
                            if !model.allowsAftercare || checkedFulfillmentID == id {
                                deliveryPIN(order.id)
                            } else if model.isRefreshing || fulfillmentRequestID != nil {
                                ProgressView(copy.loading)
                            } else {
                                Text(copy.pinUnavailable).font(.footnote)
                                Button(language.copy.retry) { Task { await refreshOrderDetails(id) } }
                                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                                    .accessibilityIdentifier("retry-fulfillment")
                            }
                        }
                    }
                    if order.refund != nil || model.canCancel(order) || model.cancellationFeedback(for: order.id) != nil {
                        detailsCard { cancellationDetails(order) }
                    }
                    if !order.itemRefunds.isEmpty {
                        detailsCard { itemRefundDetails(order) }
                    }
                    if model.allowsAftercare {
                        Button {
                            aftercarePresented = true
                            hidePrivateDetails()
                        } label: {
                            Label(CustomerOrderAftercareCopy(language: language).title, systemImage: "doc.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(Brand.Action(fill: Brand.goldWash))
                        .accessibilityIdentifier("open-order-aftercare")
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
                    detailsCard {
                        orderItems(order)
                        if order.status == .delivered, !model.isSample, let onBuyAgain {
                            Button {
                                guard let current = model.order(id), current.status == .delivered else { return }
                                onBuyAgain(current)
                            } label: {
                                Label(copy.buyAgain, systemImage: "arrow.clockwise")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(Brand.Action())
                            .disabled(model.isRefreshing)
                            .accessibilityIdentifier("buy-again")
                        }
                    }
                } else if model.canAccess {
                    notice(model.isRefreshing ? copy.loading : copy.detailsUnavailable, icon: "shippingbox")
                }
            }
            .frame(maxWidth: 570)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .refreshable { await refreshOrderDetails(id) }
        .navigationTitle(model.isSample ? copy.sampleDetailTitle : copy.detailTitle)
        .navigationBarTitleDisplayMode(.inline)
        .background(Brand.cream.ignoresSafeArea())
        .toolbar {
            if !model.isSample {
                ToolbarItem(placement: .topBarTrailing) { refreshButton(for: id) }
            }
        }
        .alert(model.order(id)?.usesPilotCancellation == true
            ? language.paidCancelConfirmationTitle : cancellationCopy.confirmTitle,
            isPresented: $cancelConfirmationPresented, presenting: model.order(id)) { order in
            Button(cancellationCopy.keep, role: .cancel) {}
            Button(order.usesPilotCancellation ? cancellationCopy.cancelOrder : cancellationCopy.confirm, role: .destructive) {
                Task { await model.updateCancellation(for: order.id, action: .cancel) }
            }
        } message: { order in
            Text(order.fullRefundAmountPaise.map(language.paidCancelConfirmation) ?? cancellationCopy.confirmNote)
        }
        .sheet(isPresented: $aftercarePresented) {
            CustomerOrderAftercareView(orderID: id, model: model, language: language)
        }
        .onDisappear { hidePrivateDetails() }
    }

    private func timeline(_ status: CustomerOrder.Status) -> some View {
        let statuses = CustomerOrder.Status.stages
        let current = statuses.firstIndex(of: status) ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(statuses.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: 12) {
                    Image(systemName: index < current ? "checkmark" : step.symbol)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(index < current ? Color.white : Brand.navy)
                        .frame(width: 32, height: 32)
                        .background(index < current ? Brand.navy : index == current ? Brand.gold : Brand.cream, in: Circle())
                        .accessibilityHidden(true)
                    Text(language.orderStatus(step))
                        .font(index == current ? .body.weight(.bold) : .subheadline)
                        .foregroundStyle(index <= current ? Brand.navy : Brand.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(index == current ? .isSelected : [])
                        .accessibilityIdentifier("order-status-\(step.rawValue)")
                }
                if index < statuses.count - 1 {
                    Rectangle()
                        .fill(index < current ? Brand.navy : Brand.line)
                        .frame(width: 2, height: 8)
                        .padding(.leading, 15)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder
    private func deliveryPIN(_ orderID: UUID) -> some View {
        Label(copy.pin, systemImage: "lock.shield").font(.headline).accessibilityAddTraits(.isHeader)
        switch model.deliveryPIN(for: orderID) {
        case let .revealed(pin):
            Text(pin)
                .font(.title.weight(.heavy).monospacedDigit())
                .accessibilityLabel(pin.map(String.init).joined(separator: " "))
                .privacySensitive()
                .accessibilityIdentifier("revealed-delivery-pin")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Brand.cream, in: RoundedRectangle(cornerRadius: 12))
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
    private func cancellationDetails(_ order: CustomerOrder) -> some View {
        if let refund = order.refund {
            Text(language.refundStatus(refund.status, pilot: order.usesPilotCancellation)).font(.headline)
                .accessibilityIdentifier("order-refund-status")
            if refund.amountPaise > 0 {
                LabeledContent(order.usesPilotCancellation ? language.paidRefundAmount : cancellationCopy.amount,
                               value: language.price(refund.amountPaise))
                    .accessibilityIdentifier("order-refund-amount")
            }
            if refund.status == .pending || (order.usesPilotCancellation && refund.status == .needsReview) {
                Button(cancellationCopy.checkStatus) {
                    Task { await model.updateCancellation(for: order.id, action: .status) }
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(model.isUpdatingCancellation || model.isRefreshing)
                .accessibilityIdentifier("check-order-refund")
                if order.usesPilotCancellation && refund.status == .pending {
                    Button(language.continuePaidRefund) {
                        Task { await model.updateCancellation(for: order.id, action: .cancel) }
                    }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .disabled(model.isUpdatingCancellation || model.isRefreshing)
                    .accessibilityIdentifier("continue-order-refund")
                }
            }
        } else if model.canCancel(order), model.cancellationFeedback(for: order.id) == nil {
            Button(cancellationCopy.cancelOrder) { cancelConfirmationPresented = true }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(model.isUpdatingCancellation || model.isRefreshing)
                .accessibilityIdentifier("cancel-customer-order")
        }
        if let feedback = model.cancellationFeedback(for: order.id) {
            switch feedback {
            case .cancelling:
                ProgressView(cancellationCopy.cancelling)
            case .checking:
                ProgressView(cancellationCopy.checking)
            case .noLongerAvailable, .unavailable, .uncertain:
                Text(language.cancellationFeedback(feedback, pilot: order.usesPilotCancellation))
                    .font(.footnote).foregroundStyle(Brand.muted)
                    .accessibilityIdentifier("order-cancellation-message")
                if order.refund == nil {
                    Button(copy.refresh) { Task { await refreshOrderDetails(order.id) } }
                        .buttonStyle(Brand.Action(fill: Brand.goldWash))
                        .disabled(model.isRefreshing || model.isUpdatingCancellation)
                        .accessibilityIdentifier("refresh-cancellation")
                }
            }
        }
    }

    @ViewBuilder
    private func itemRefundDetails(_ order: CustomerOrder) -> some View {
        Text(language == .tamil ? "பொருட்களுக்கான சோதனைத் திருப்புத் தொகைகள்" : "Test item refunds")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("order-item-refunds")
        ForEach(order.itemRefunds) { refund in
            if let item = order.items.first(where: { $0.id == refund.productID }) {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent {
                        Text(language.price(refund.amountPaise))
                    } label: {
                        Text("\(language == .tamil ? item.nameTa : item.nameEn) × \(refund.quantity.formatted())")
                    }
                    .accessibilityIdentifier("order-item-refund-\(refund.id.uuidString)")
                    Text(language.itemRefundStatus(refund.status))
                        .font(.footnote)
                        .foregroundStyle(Brand.muted)
                        .accessibilityIdentifier("order-item-refund-status-\(refund.id.uuidString)")
                }
            }
        }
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

    private func notice(_ message: String, icon: String, retry: Bool = false) -> some View {
        detailsCard {
            VStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .frame(width: 58, height: 58)
                    .background(Brand.goldWash, in: Circle())
                    .accessibilityHidden(true)
                Text(message)
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.center)
                if retry {
                    Button(language.copy.retry) { Task { await model.refresh() } }
                        .buttonStyle(Brand.Action())
                        .disabled(model.isRefreshing)
                        .accessibilityIdentifier("retry-orders")
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orders-notice")
    }

    private func refreshButton(for orderID: UUID? = nil) -> some View {
        Button {
            Task {
                if let orderID { await refreshOrderDetails(orderID) }
                else { await model.refresh() }
            }
        } label: {
            Label(copy.refresh, systemImage: "arrow.clockwise")
        }
        .disabled(model.isRefreshing || model.isUpdatingCancellation)
        .accessibilityIdentifier("refresh-orders")
    }

    private func refreshOrderDetails(_ orderID: UUID) async {
        guard !model.isRefreshing, !model.isUpdatingCancellation, !cancelConfirmationPresented,
              refreshTarget == .detail(orderID) else { return }
        hidePrivateDetails()
        await model.refresh()
        guard !Task.isCancelled, refreshTarget == .detail(orderID) else { return }
        await checkFulfillment(for: orderID)
    }

    // Stay current while tracking an active order. A background refresh must
    // never clear a displayed handoff code or interrupt a cancellation.
    private func followOrder(_ id: UUID) async {
        guard !model.isSample, !model.isUpdatingCancellation,
              model.cancellationFeedback(for: id) == nil else { return }
        if model.order(id) == nil || model.order(id)?.status.isActive == true {
            await refreshOrderDetails(id)
        } else {
            await checkFulfillment(for: id)
        }
        while !Task.isCancelled, model.order(id)?.status.isActive == true {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard !Task.isCancelled, model.order(id)?.status.isActive == true else { return }
            guard !model.isRefreshing, !model.isUpdatingCancellation, fulfillmentRequestID == nil,
                  !cancelConfirmationPresented, !aftercarePresented,
                  model.cancellationFeedback(for: id) == nil else { continue }
            switch model.deliveryPIN(for: id) {
            case .revealed, .loading: continue
            default: break
            }
            await refreshOrderDetails(id)
        }
    }

    private func hidePrivateDetails() {
        model.hidePIN()
        model.hideDeliveryTarget()
        checkedFulfillmentID = nil
        fulfillmentRequestID = nil
    }

    private func checkFulfillment(for orderID: UUID) async {
        guard model.allowsAftercare, model.order(orderID) != nil else { return }
        hidePrivateDetails()
        let requestID = UUID()
        fulfillmentRequestID = requestID
        defer {
            if fulfillmentRequestID == requestID { fulfillmentRequestID = nil }
        }
        if let receipt = try? await model.receipt(for: orderID),
           !Task.isCancelled, model.canAccess, fulfillmentRequestID == requestID {
            if receipt.status == .outForDelivery { checkedFulfillmentID = orderID }
            if receipt.status.isActive {
                await model.refreshDeliveryTarget(for: orderID, receipt: receipt)
            }
        }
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

private extension CustomerOrder.Status {
    static var stages: [Self] { allCases.filter { $0 != .cancelled } }

    var isActive: Bool {
        self != .cancelled && self != .delivered
    }

    var symbol: String {
        switch self {
        case .confirmed: "checkmark.seal.fill"
        case .picking: "basket.fill"
        case .packed: "shippingbox.fill"
        case .outForDelivery: "scooter"
        case .delivered: "house.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }
}

private struct CustomerOrdersCopy {
    let title: String
    let detailTitle: String
    let order: String
    let inProgress: String
    let history: String
    let buyAgain: String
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

private struct CustomerCancellationCopy {
    let cancelOrder: String
    let confirmTitle: String
    let confirm: String
    let confirmNote: String
    let keep: String
    let cancelling: String
    let amount: String
    let checkStatus: String
    let checking: String
}

extension Language {
    var ordersTitle: String { ordersCopy.title }

    fileprivate var ordersCopy: CustomerOrdersCopy {
        switch self {
        case .english:
            CustomerOrdersCopy(
                title: "Orders", detailTitle: "Order details", order: "Order",
                inProgress: "In progress", history: "Past orders", buyAgain: "Buy again",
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
                inProgress: "நடப்பில் உள்ளவை", history: "முந்தைய ஆர்டர்கள்", buyAgain: "மீண்டும் வாங்கு",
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

    func orderStatus(_ status: CustomerOrder.Status) -> String {
        switch (self, status) {
        case (.english, .confirmed): "Order confirmed"
        case (.english, .picking): "Picking items"
        case (.english, .packed): "Packed"
        case (.english, .outForDelivery): "Out for delivery"
        case (.english, .delivered): "Delivered"
        case (.english, .cancelled): "Order cancelled"
        case (.tamil, .confirmed): "ஆர்டர் உறுதியானது"
        case (.tamil, .picking): "பொருட்கள் எடுக்கப்படுகின்றன"
        case (.tamil, .packed): "பொருட்கள் தயார்"
        case (.tamil, .outForDelivery): "விநியோகத்தில் உள்ளது"
        case (.tamil, .delivered): "வழங்கப்பட்டது"
        case (.tamil, .cancelled): "ஆர்டர் ரத்து செய்யப்பட்டது"
        }
    }

    fileprivate var cancellationCopy: CustomerCancellationCopy {
        switch self {
        case .english:
            CustomerCancellationCopy(
                cancelOrder: "Cancel order", confirmTitle: "Cancel this test order?", confirm: "Cancel test order",
                confirmNote: "If picking has yet to start, ZooGet will cancel the order and request a full refund for its Test Mode payment.",
                keep: "Keep order", cancelling: "Cancelling order…", amount: "Test refund amount",
                checkStatus: "Check refund status", checking: "Checking refund…"
            )
        case .tamil:
            CustomerCancellationCopy(
                cancelOrder: "ஆர்டரை ரத்து செய்", confirmTitle: "இந்தச் சோதனை ஆர்டரை ரத்து செய்யவா?", confirm: "சோதனை ஆர்டரை ரத்து செய்",
                confirmNote: "பொருட்களை எடுப்பதற்கு முன் ஆர்டரை ரத்து செய்யலாம். சோதனைக் கட்டணத்தின் முழுத் தொகையையும் திருப்பிக் கோருவோம்.",
                keep: "ஆர்டரை வைத்திரு", cancelling: "ஆர்டர் ரத்து செய்யப்படுகிறது…", amount: "திருப்பி வழங்கும் சோதனைத் தொகை",
                checkStatus: "திருப்பித் தரும் நிலையைப் பார்", checking: "திருப்பித் தரும் நிலை சரிபார்க்கப்படுகிறது…"
            )
        }
    }

    fileprivate var paidCancelConfirmationTitle: String {
        self == .tamil ? "இந்த ஆர்டரை ரத்து செய்யவா?" : "Cancel this order?"
    }

    fileprivate var paidRefundAmount: String {
        self == .tamil ? "திருப்பித் தரும் தொகை" : "Refund amount"
    }

    fileprivate var continuePaidRefund: String {
        self == .tamil ? "திருப்புத் தொகையைத் தொடர்" : "Continue refund"
    }

    fileprivate func paidCancelConfirmation(_ amount: Int) -> String {
        self == .tamil
            ? "பொருட்களை எடுக்கத் தொடங்கும் முன் ரத்து செய்தால் \(price(amount)) அசல் கட்டண முறைக்குத் திருப்பிக் கோரப்படும்."
            : "If picking has yet to start, ZooGet will request a refund of \(price(amount)) to your original payment method."
    }

    fileprivate func refundStatus(_ status: CustomerOrderRefund.Status, pilot: Bool = false) -> String {
        if pilot {
            return switch (self, status) {
            case (.english, .pending): "Refund pending"
            case (.english, .processed): "Refund processed"
            case (.english, .failed), (.english, .needsReview): "Refund needs review"
            case (.tamil, .pending): "திருப்புத் தொகை நிலுவையில் உள்ளது"
            case (.tamil, .processed): "தொகை திருப்பித் தரப்பட்டது"
            case (.tamil, .failed), (.tamil, .needsReview): "திருப்புத் தொகையை ஆய்வு செய்ய வேண்டும்"
            case (_, .notRequired): price(0)
            }
        }
        return switch (self, status) {
        case (.english, .pending): "Test refund pending"
        case (.english, .processed): "Test refund complete"
        case (.english, .failed), (.english, .needsReview): "Test refund needs review"
        case (.english, .notRequired): "Payment collected ₹0"
        case (.tamil, .pending): "சோதனைத் தொகை திருப்பித் தர நிலுவையில் உள்ளது"
        case (.tamil, .processed): "சோதனைத் தொகை திருப்பித் தரப்பட்டது"
        case (.tamil, .failed), (.tamil, .needsReview): "சோதனைத் தொகையைத் திருப்பித் தர ஆய்வு தேவை"
        case (.tamil, .notRequired): "பெறப்பட்ட கட்டணம் ₹0"
        }
    }

    fileprivate func itemRefundStatus(_ status: CustomerOrderItemRefund.Status) -> String {
        switch status {
        case .pending: refundStatus(.pending)
        case .processed: refundStatus(.processed)
        case .failed: refundStatus(.failed)
        }
    }

    fileprivate func cancellationFeedback(_ feedback: CustomerOrdersModel.CancellationFeedback, pilot: Bool = false) -> String {
        switch (self, feedback) {
        case (.english, .cancelling): cancellationCopy.cancelling
        case (.english, .checking): cancellationCopy.checking
        case (.english, .noLongerAvailable): "The order status changed. Refresh for the latest details."
        case (.english, .unavailable): pilot ? "Cancellation and refund checks are currently unavailable."
            : "Test cancellation and refund checks are currently unavailable."
        case (.english, .uncertain): "Refresh the order to check the result before trying again."
        case (.tamil, .cancelling): cancellationCopy.cancelling
        case (.tamil, .checking): cancellationCopy.checking
        case (.tamil, .noLongerAvailable): "ஆர்டரின் நிலை மாறிவிட்டது. சமீபத்திய விவரங்களைப் பார்க்க புதுப்பிக்கவும்."
        case (.tamil, .unavailable): pilot ? "ஆர்டர் ரத்தும், திருப்புத் தொகை நிலைச் சரிபார்ப்பும் தற்போது கிடைக்கவில்லை."
            : "சோதனை ஆர்டர் ரத்தும், கட்டணத் திருப்பு நிலைச் சரிபார்ப்பும் தற்போது கிடைக்கவில்லை."
        case (.tamil, .uncertain): "மீண்டும் முயலும் முன் முடிவைக் காண ஆர்டரைப் புதுப்பிக்கவும்."
        }
    }
}

extension CustomerOrder {
    // The same status read in a different language or row order is still the same update.
    var updateKey: String {
        let refunds = itemRefunds.map { "\($0.id.uuidString)-\($0.status.rawValue)" }.sorted()
        let values = [id.uuidString, status.rawValue, refund?.status.rawValue ?? ""] + refunds
        return Data(SHA256.hash(data: Data(values.joined(separator: "|").utf8))).base64EncodedString()
    }
}
