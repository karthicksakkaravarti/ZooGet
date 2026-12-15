import SwiftUI

struct PilotCheckoutQuoteView: View {
    let model: StorefrontModel
    let scope: PilotCheckoutQuoteScope
    let reservation: CheckoutReservation
    let language: Language

    @State private var state: ReviewState = .ready

    private enum ReviewState {
        case ready
        case working(PilotCheckoutQuote?)
        case offered(PilotCheckoutQuote)
        case failed(PilotCheckoutQuote?)
        case expired

        var quote: PilotCheckoutQuote? {
            switch self {
            case let .offered(quote): quote
            case let .working(quote), let .failed(quote): quote
            case .ready, .expired: nil
            }
        }
    }

    private var copy: PilotQuoteCopy { language.pilotQuoteCopy }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(copy.title, systemImage: "receipt")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Divider()
            if let quote = state.quote {
                BasketAmount(title: language.copy.subtotal, value: language.price(quote.merchandisePaise))
                BasketAmount(title: copy.delivery, value: language.price(quote.deliveryFeePaise))
                BasketAmount(title: copy.additionalTax, value: language.price(quote.additionalTaxPaise))
                if quote.includedTaxPaise > 0 {
                    BasketAmount(title: copy.includedTax, value: language.price(quote.includedTaxPaise))
                        .font(.footnote)
                        .foregroundStyle(Brand.muted)
                }
                Divider()
                BasketAmount(title: copy.total, value: language.price(quote.payablePaise))
                    .font(.title3.bold())
                    .accessibilityIdentifier("pilot-quote-payable")
                if quote.cancellationPolicyRevision != nil {
                    Text(language == .tamil
                        ? "பொருட்களை எடுக்கத் தொடங்கும் முன் ரத்து செய்தால் செலுத்திய முழுத் தொகையும் திருப்பித் தரப்படும்."
                        : "Cancel before picking starts for a full refund.")
                        .font(.footnote)
                        .foregroundStyle(Brand.muted)
                }
            } else {
                BasketAmount(title: language.copy.subtotal, value: language.price(reservation.subtotalPaise))
            }

            switch state {
            case .ready:
                action(copy.review, identifier: "review-pilot-quote")
            case let .working(quote):
                ProgressView(quote == nil ? copy.loading : copy.accepting)
            case let .offered(quote):
                if quote.acceptedAt == nil {
                    action(copy.accept, accepting: quote, identifier: "accept-pilot-quote")
                } else {
                    Label(copy.accepted, systemImage: "checkmark.circle")
                        .font(.callout.weight(.semibold))
                        .accessibilityIdentifier("pilot-quote-accepted")
                    if model.canPayPilotQuote(quote) {
                        let payment = language.pilotRazorpayCheckoutCopy
                        Text(payment.note).font(.footnote).foregroundStyle(Brand.muted)
                        Button {
                            Task { await model.payWithRazorpay(acceptedQuote: quote) }
                        } label: {
                            Label("\(payment.pay) \(language.price(quote.payablePaise))", systemImage: "lock.fill")
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(Brand.Action())
                        .accessibilityIdentifier("pay-pilot-quote")
                    }
                }
            case let .failed(quote):
                Text(copy.failed).foregroundStyle(Brand.muted)
                action(language.copy.retry, accepting: quote, identifier: "retry-pilot-quote")
            case .expired:
                Text(language.checkoutNotice(.reservationExpired)).foregroundStyle(Brand.muted)
            }
            if !model.pilotPaymentConfigured {
                Text(copy.unavailable).font(.footnote).foregroundStyle(Brand.muted)
            }
        }
        .font(.subheadline)
        .basketPanel()
    }

    private func action(_ title: String, accepting quote: PilotCheckoutQuote? = nil, identifier: String) -> some View {
        Button {
            guard model.pilotQuoteScope == scope else { return }
            if case .working = state { return }
            state = .working(quote)
            Task { await review(accepting: quote) }
        } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(Brand.Action())
        .disabled(model.account?.isBusy == true)
        .accessibilityIdentifier(identifier)
    }

    private func review(accepting quote: PilotCheckoutQuote?) async {
        do {
            let result = try await model.reviewPilotQuote(for: scope, accepting: quote)
            guard model.pilotQuoteScope == scope else { return }
            state = .offered(result)
        } catch {
            guard model.pilotQuoteScope == scope else { return }
            if case .expired? = error as? PilotCheckoutQuoteError { state = .expired }
            else { state = .failed(quote) }
        }
    }
}

extension Language {
    var pilotQuoteCopy: PilotQuoteCopy { self == .english ? .english : .tamil }
}

struct PilotQuoteCopy {
    let title: String
    let delivery: String
    let additionalTax: String
    let includedTax: String
    let total: String
    let review: String
    let loading: String
    let accept: String
    let accepting: String
    let accepted: String
    let failed: String
    let unavailable: String

    static let english = Self(
        title: "Review your total", delivery: "Delivery fee", additionalTax: "Additional tax",
        includedTax: "Tax included in prices", total: "Amount to pay", review: "Review total",
        loading: "Checking your total…", accept: "Accept total", accepting: "Confirming your total…",
        accepted: "Total accepted", failed: "We couldn’t confirm your total. Try again.",
        unavailable: "Payment is currently unavailable."
    )

    static let tamil = Self(
        title: "செலுத்த வேண்டிய தொகையைச் சரிபாருங்கள்", delivery: "விநியோகக் கட்டணம்", additionalTax: "கூடுதல் வரி",
        includedTax: "விலையில் உள்ள வரி", total: "செலுத்த வேண்டிய தொகை", review: "மொத்தத் தொகையைப் பார்க்க",
        loading: "மொத்தத் தொகையைச் சரிபார்க்கிறோம்…", accept: "மொத்தத் தொகையை ஏற்க",
        accepting: "மொத்தத் தொகையை உறுதிசெய்கிறோம்…", accepted: "மொத்தத் தொகை ஏற்கப்பட்டது",
        failed: "உங்கள் மொத்தத் தொகையை உறுதிசெய்ய முடியவில்லை. மீண்டும் முயலுங்கள்.",
        unavailable: "தற்போது பணம் செலுத்தும் வசதி இல்லை."
    )
}
