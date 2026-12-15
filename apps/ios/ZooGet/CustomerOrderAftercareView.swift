import SwiftUI

struct CustomerOrderAftercareView: View {
    private enum ReceiptState {
        case loading, unavailable, failed, loaded(CustomerOrderReceipt)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: ReceiptState = .loading
    @State private var category: CustomerOrderSupportCategory?
    @State private var isSubmitting = false
    @State private var isRefreshing = false
    @State private var submitted = false
    @State private var supportError: CustomerOrderAftercareError?
    let orderID: UUID
    let model: CustomerOrdersModel
    let language: Language

    private var copy: CustomerOrderAftercareCopy { CustomerOrderAftercareCopy(language: language) }
    private var busy: Bool { isSubmitting || isRefreshing }

    var body: some View {
        NavigationStack {
            ScrollView {
                if model.canAccess {
                    VStack(alignment: .leading, spacing: 16) {
                        switch state {
                        case .loading:
                            ProgressView(copy.loading).frame(maxWidth: .infinity, minHeight: 150)
                        case .unavailable:
                            Label(copy.unavailable, systemImage: "doc.text")
                        case .failed:
                            card {
                                Label(copy.loadFailed, systemImage: "wifi.exclamationmark")
                                Button(language.copy.retry) { Task { await load() } }
                                    .buttonStyle(Brand.Action())
                                    .disabled(busy)
                                    .accessibilityIdentifier("retry-receipt")
                            }
                        case let .loaded(receipt):
                            card { receiptContent(receipt) }
                            card { supportContent(receipt.tickets) }
                        }
                    }
                    .frame(maxWidth: 570, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(20)
                }
            }
            .background(Brand.cream.ignoresSafeArea())
            .refreshable { await load() }
            .navigationTitle(copy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await load() }
                    } label: {
                        Label(copy.refresh, systemImage: "arrow.clockwise")
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("refresh-order-aftercare")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.copy.close) { dismiss() }
                        .disabled(isSubmitting)
                        .accessibilityIdentifier("close-order-aftercare")
                }
            }
        }
        .foregroundStyle(Brand.navy)
        .tint(Brand.navy)
        .redacted(reason: scenePhase == .active ? [] : .placeholder)
        .accessibilityHidden(scenePhase != .active)
        .interactiveDismissDisabled(isSubmitting)
        .task { await load() }
        .onChange(of: model.canAccess) { _, allowed in
            if !allowed { dismiss() }
        }
    }

    @ViewBuilder
    private func receiptContent(_ receipt: CustomerOrderReceipt) -> some View {
        let payment = receipt.pilotPayment
        let title = payment == nil ? copy.receipt : copy.paidReceipt
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "doc.text")
                .font(.headline)
                .frame(width: 40, height: 40)
                .foregroundStyle(Brand.navy)
                .background(Brand.gold, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(title) #\(receipt.orderID.uuidString.prefix(8))")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(payment == nil ? "staging-order-receipt" : "pilot-order-receipt")
                Text(date(receipt.createdAt)).font(.footnote)
                Text(language.orderStatus(receipt.status)).font(.footnote.weight(.semibold))
                    .foregroundStyle(Brand.goldWash)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background(Brand.navy, in: RoundedRectangle(cornerRadius: 14))
        if let notice = receipt.fulfillmentNotice {
            OrderFulfillmentNoticeBanner(notice: notice, language: language)
                .accessibilityIdentifier("receipt-fulfillment-notice")
        }
        Label(copy.paymentMethod(receipt.kind), systemImage: "creditcard")
            .font(.footnote.weight(.medium))
        Divider()
        ForEach(receipt.items) { item in
            LabeledContent(
                "\(language == .tamil ? item.nameTa : item.nameEn) × \(item.quantity.formatted())",
                value: language.price(item.quantity * item.unitPricePaise)
            )
        }
        Divider()
        if let payment {
            LabeledContent(language.copy.subtotal, value: language.price(receipt.subtotalPaise))
            LabeledContent(language.pilotQuoteCopy.delivery, value: language.price(payment.deliveryFeePaise))
                .accessibilityIdentifier("receipt-delivery-fee")
            if payment.includedTaxPaise > 0 {
                LabeledContent(language.pilotQuoteCopy.includedTax, value: language.price(payment.includedTaxPaise))
                    .font(.footnote)
                    .foregroundStyle(Brand.muted)
                    .accessibilityIdentifier("receipt-included-tax")
            }
            LabeledContent(language.pilotQuoteCopy.additionalTax, value: language.price(payment.additionalTaxPaise))
                .accessibilityIdentifier("receipt-additional-tax")
            LabeledContent(copy.totalPaid, value: language.price(payment.paidTotalPaise))
                .font(.headline.monospacedDigit())
                .padding(12)
                .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("receipt-paid-total")
        } else {
            LabeledContent(copy.orderValue, value: language.price(receipt.subtotalPaise))
                .fontWeight(.semibold)
            LabeledContent(copy.realCharge, value: language.price(0))
                .font(.headline.monospacedDigit())
                .padding(12)
                .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("receipt-real-charge")
        }
        if receipt.processedRefundPaise > 0 {
            LabeledContent(payment == nil ? copy.processedRefund : copy.processedPaidRefund,
                           value: language.price(receipt.processedRefundPaise))
                .accessibilityIdentifier("receipt-processed-refund")
        }
        if receipt.pendingRefundPaise > 0 {
            LabeledContent(payment == nil ? copy.pendingRefund : copy.pendingPaidRefund,
                           value: language.price(receipt.pendingRefundPaise))
        }
        if receipt.failedRefundPaise > 0 {
            LabeledContent(payment == nil ? copy.failedRefund : copy.failedPaidRefund,
                           value: language.price(receipt.failedRefundPaise))
        }
        if receipt.reviewRefundPaise > 0 {
            LabeledContent(copy.reviewPaidRefund, value: language.price(receipt.reviewRefundPaise))
                .accessibilityIdentifier("receipt-refund-under-review")
        }
    }

    @ViewBuilder
    private func supportContent(_ tickets: [CustomerOrderSupportTicket]) -> some View {
        Label(copy.support, systemImage: "bubble.left.and.bubble.right.fill")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
        ForEach(tickets) { ticket in
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(copy.category(ticket.category), value: ticket.status == .open ? copy.open : copy.resolved)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("support-ticket-\(ticket.id.uuidString)")
                Text("#\(ticket.id.uuidString.prefix(8)) · \(date(ticket.createdAt))")
                    .font(.footnote)
                    .foregroundStyle(Brand.muted)
            }
        }
        let available = CustomerOrderSupportCategory.allCases.filter { reason in
            !tickets.contains { $0.status == .open && $0.category == reason }
        }
        let canSubmit = category.map(available.contains) ?? false
        if !available.isEmpty {
            Picker(copy.issue, selection: $category) {
                Text(copy.chooseIssue).tag(nil as CustomerOrderSupportCategory?)
                ForEach(available, id: \.self) { reason in
                    Text(copy.category(reason)).tag(Optional(reason))
                }
            }
            .accessibilityIdentifier("order-support-category")
            .disabled(busy)
            Button {
                guard let category else { return }
                Task { await submit(category) }
            } label: {
                Text(copy.send).frame(maxWidth: .infinity)
            }
            .buttonStyle(Brand.Action())
            .disabled(busy || !canSubmit)
            .accessibilityIdentifier("submit-order-support")
        }
        if isSubmitting { ProgressView(copy.sending) }
        if submitted {
            Text(copy.sent).font(.footnote).accessibilityIdentifier("order-support-sent")
        }
        if let supportError {
            Text(copy.error(supportError))
                .font(.footnote)
                .foregroundStyle(Brand.muted)
                .accessibilityIdentifier("order-support-error")
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 17))
            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Brand.line).allowsHitTesting(false) }
    }

    private func date(_ value: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language == .tamil ? "ta_IN" : "en_IN")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: value)
    }

    private func load() async {
        guard !busy else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let receipt = try await model.receipt(for: orderID)
            guard !Task.isCancelled, model.canAccess else { return }
            // A support request may have reached the server before its response was lost.
            // A refreshed ticket removes that category from the picker's available options.
            if let category, receipt?.tickets.contains(where: { $0.category == category && $0.status == .open }) == true {
                self.category = nil
                supportError = nil
            }
            state = receipt.map(ReceiptState.loaded) ?? .unavailable
        } catch let error as CustomerOrderAftercareError where error == .unavailable || error == .disabled {
            if !Task.isCancelled && model.canAccess { state = .unavailable }
        } catch {
            if !Task.isCancelled && model.canAccess { state = .failed }
        }
    }

    private func submit(_ category: CustomerOrderSupportCategory) async {
        guard !busy, case let .loaded(receipt) = state,
              !receipt.tickets.contains(where: { $0.category == category && $0.status == .open }) else { return }
        isSubmitting = true
        supportError = nil
        submitted = false
        defer { isSubmitting = false }

        do {
            let ticket = try await model.openSupport(for: orderID, category: category)
            guard !Task.isCancelled, model.canAccess else { return }
            var updated = receipt
            updated.tickets.removeAll { $0.id == ticket.id }
            updated.tickets.insert(ticket, at: 0)
            state = .loaded(updated)
            self.category = nil
            submitted = true
        } catch {
            guard !Task.isCancelled, model.canAccess else { return }
            supportError = (error as? CustomerOrderAftercareError) ?? .unavailable
        }
    }
}

struct OrderFulfillmentNoticeBanner: View {
    let notice: CustomerOrderReceipt.FulfillmentNotice
    let language: Language

    var body: some View {
        Label(CustomerOrderAftercareCopy(language: language).fulfillmentNotice(notice), systemImage: "exclamationmark.circle")
            .font(.subheadline.weight(.semibold))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct CustomerOrderAftercareCopy {
    let language: Language
    private var tamil: Bool { language == .tamil }

    var title: String { tamil ? "ரசீதும் உதவியும்" : "Receipt & support" }
    var loading: String { tamil ? "ஆர்டர் ரசீது ஏற்றப்படுகிறது…" : "Loading order receipt…" }
    var unavailable: String { tamil ? "இந்த ஆர்டருக்கான ரசீது கிடைக்கவில்லை." : "A receipt is unavailable for this order." }
    var loadFailed: String { tamil ? "ரசீதை ஏற்ற முடியவில்லை. மீண்டும் முயலுங்கள்." : "Couldn’t load the receipt. Try refreshing." }
    var refresh: String { tamil ? "ரசீதைப் புதுப்பி" : "Refresh receipt" }
    var receipt: String { tamil ? "சோதனை ஆர்டர் ரசீது" : "Test order receipt" }
    var paidReceipt: String { tamil ? "ஆர்டர் ரசீது" : "Order receipt" }
    var totalPaid: String { tamil ? "செலுத்திய மொத்தத் தொகை" : "Total paid" }
    var orderValue: String { tamil ? "ஆர்டர் மதிப்பு" : "Order value" }
    var realCharge: String { tamil ? "உண்மைக் கட்டணம்" : "Real charge" }
    var processedRefund: String { tamil ? "முடிந்த சோதனைத் திருப்புத் தொகை" : "Processed test refund" }
    var pendingRefund: String { tamil ? "நிலுவையிலுள்ள சோதனைத் திருப்புத் தொகை" : "Pending test refund" }
    var failedRefund: String { tamil ? "தோல்வியுற்ற சோதனைத் திருப்புத் தொகை" : "Failed test refund" }
    var processedPaidRefund: String { tamil ? "திருப்பி வழங்கப்பட்ட தொகை" : "Refund processed" }
    var pendingPaidRefund: String { tamil ? "நிலுவையிலுள்ள திருப்புத் தொகை" : "Refund pending" }
    var failedPaidRefund: String { tamil ? "தொகையைத் திருப்ப முடியவில்லை" : "Refund failed" }
    var reviewPaidRefund: String { tamil ? "ஆய்வில் உள்ள திருப்புத் தொகை" : "Refund under review" }
    var support: String { tamil ? "ஆர்டர் உதவி" : "Order support" }
    var issue: String { tamil ? "பிரச்சினை" : "Issue" }
    var chooseIssue: String { tamil ? "பிரச்சினையைத் தேர்ந்தெடு" : "Choose an issue" }
    var send: String { tamil ? "உதவிக் கோரிக்கையை அனுப்பு" : "Send support request" }
    var sending: String { tamil ? "கோரிக்கை அனுப்பப்படுகிறது…" : "Sending request…" }
    var sent: String { tamil ? "உதவிக் கோரிக்கை அனுப்பப்பட்டது." : "Support request sent." }
    var open: String { tamil ? "திறந்துள்ளது" : "Open" }
    var resolved: String { tamil ? "தீர்க்கப்பட்டது" : "Resolved" }

    func paymentMethod(_ kind: CustomerOrderReceipt.Kind) -> String {
        switch kind {
        case .sandbox: tamil ? "கட்டணமில்லா சோதனை ஆர்டர்" : "No-charge sandbox order"
        case .razorpayTest: tamil ? "Razorpay சோதனைக் கட்டணம்" : "Razorpay Test Mode"
        case .razorpayLive: tamil ? "Razorpay கட்டணம்" : "Razorpay payment"
        }
    }

    func fulfillmentNotice(_ notice: CustomerOrderReceipt.FulfillmentNotice) -> String {
        switch notice {
        case .stockReview:
            tamil ? "இந்த ஆர்டருக்கான இருப்பைச் சரிபார்க்கிறோம்." : "We’re checking stock for your order."
        case .recallHold:
            tamil ? "பொருள் திரும்பப்பெறல் காரணமாக உங்கள் ஆர்டர் நிறுத்தப்பட்டுள்ளது. விவரங்களுக்கு ஆர்டர் உதவியைப் பயன்படுத்தவும்."
                : "Your order is paused while we review a product recall. Use Order support for details."
        case .recallNotice:
            tamil ? "பொருள் திரும்பப்பெறல் உங்கள் ஆர்டரைப் பாதிக்கிறது. விவரங்களுக்கு ஆர்டர் உதவியைப் பயன்படுத்தவும்."
                : "A product recall affects this order. Use Order support for details."
        case .lotDateHold:
            tamil ? "ஒரு பொருளின் தேதியைச் சரிபார்க்கும் வரை விநியோகம் நிறுத்தப்பட்டுள்ளது. விவரங்களுக்கு ஆர்டர் உதவியைப் பயன்படுத்தவும்."
                : "Delivery is paused while we check an item’s date. Use Order support for details."
        }
    }

    func category(_ category: CustomerOrderSupportCategory) -> String {
        switch category {
        case .missingOrDamaged: tamil ? "பொருள் கிடைக்கவில்லை அல்லது சேதமானது" : "Missing or damaged item"
        case .delivery: tamil ? "விநியோகம்" : "Delivery"
        case .payment: tamil ? "கட்டணம்" : "Payment"
        case .other: tamil ? "பிற" : "Other"
        }
    }

    func error(_ error: CustomerOrderAftercareError) -> String {
        switch error {
        case .ticketAlreadyOpen:
            tamil ? "இந்தப் பிரச்சினைக்கான கோரிக்கை ஏற்கனவே திறந்துள்ளது. புதுப்பித்துப் பாருங்கள்."
                : "A request is already open for this issue. Refresh to see it."
        case .requestConflict, .invalidRequest:
            tamil ? "கோரிக்கையைப் புதுப்பித்து மீண்டும் முயலுங்கள்." : "Refresh the order and try the request again."
        case .forbidden, .disabled:
            tamil ? "இந்த ஆர்டருக்கான உதவி கிடைக்கவில்லை." : "Support is unavailable for this order."
        case .unavailable:
            tamil ? "கோரிக்கையை உறுதிப்படுத்த முடியவில்லை. அதே பிரச்சினையுடன் மீண்டும் முயலுங்கள்."
                : "Couldn’t confirm the request. Try again with the same issue."
        }
    }
}
