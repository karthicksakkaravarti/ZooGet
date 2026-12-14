import Razorpay
import UIKit

@MainActor
final class NativeRazorpayCheckout: NSObject, RazorpayPaymentCompletionProtocolWithData {
    struct Receipt: Sendable {
        let orderID: String
        let paymentID: String
        let signature: String
    }

    enum Outcome: Sendable {
        case completed(Receipt)
        case dismissed
        case failed
        case unavailable
    }

    private static var active: NativeRazorpayCheckout?

    private let orderID: String
    private var completion: CheckedContinuation<Outcome, Never>?
    private var checkout: RazorpayCheckout?
    private var timeoutTask: Task<Void, Never>?

    private init(orderID: String, completion: CheckedContinuation<Outcome, Never>) {
        self.orderID = orderID
        self.completion = completion
    }

    static func present(
        keyID: String, orderID: String, amountPaise: Int, expiresAt: Date, mode: RazorpayPaymentMode
    ) async -> Outcome {
        let remaining = expiresAt.timeIntervalSinceNow
        guard active == nil, !Task.isCancelled, remaining.isFinite, remaining > 0, amountPaise >= 100,
              mode.acceptsKey(keyID),
              orderID.range(of: #"^order_[A-Za-z0-9]{1,64}$"#, options: .regularExpression) != nil,
              let presenter = foregroundPresenter() else {
            return .unavailable
        }

        let timeout = max(1, Int(min(remaining, 600)))
        return await withCheckedContinuation { continuation in
            let session = NativeRazorpayCheckout(orderID: orderID, completion: continuation)
            // Keep the SDK and its delegate alive until it reports a result.
            active = session
            let checkout = RazorpayCheckout.initWithKey(keyID, andDelegateWithData: session)
            session.checkout = checkout
            checkout.open([
                "key": keyID,
                "order_id": orderID,
                "amount": amountPaise,
                "currency": "INR",
                "name": "ZooGet",
                "description": mode == .pilotLive ? "ZooGet order" : "ZooGet Test Mode",
                "timeout": timeout,
                "theme": ["color": "#0B2245"]
            ], displayController: presenter)
            session.timeoutTask = Task { @MainActor [weak session] in
                // Give the SDK a chance to report its own timeout before closing its UI.
                try? await Task.sleep(for: .seconds(timeout + 5))
                guard !Task.isCancelled, let session, active === session else { return }
                session.checkout?.close()
                session.finish(.failed)
            }
        }
    }

    nonisolated func onPaymentSuccess(_ paymentID: String, andData response: [AnyHashable: Any]?) {
        let callbackOrderID = response?["razorpay_order_id"] as? String
        let callbackPaymentID = response?["razorpay_payment_id"] as? String
        let signature = response?["razorpay_signature"] as? String
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard callbackOrderID == orderID, callbackPaymentID == nil || callbackPaymentID == paymentID,
                  paymentID.range(of: #"^pay_[A-Za-z0-9]{1,64}$"#, options: .regularExpression) != nil,
                  let signature,
                  signature.range(of: #"^[A-Fa-f0-9]{64}$"#, options: .regularExpression) != nil else {
                finish(.failed)
                return
            }
            finish(.completed(Receipt(orderID: orderID, paymentID: paymentID, signature: signature)))
        }
    }

    nonisolated func onPaymentError(_ code: Int32, description: String, andData response: [AnyHashable: Any]?) {
        Task { @MainActor [weak self] in
            self?.finish(code == 2 ? .dismissed : .failed)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard Self.active === self, let completion else { return }
        self.completion = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        checkout = nil
        Self.active = nil
        completion.resume(returning: outcome)
    }

    private static func foregroundPresenter() -> UIViewController? {
        let keyWindows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap(\.keyWindow)
        guard keyWindows.count == 1, var presenter = keyWindows[0].rootViewController else { return nil }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        guard presenter.viewIfLoaded?.window === keyWindows[0], !presenter.isBeingDismissed,
              !presenter.isBeingPresented else { return nil }
        return presenter
    }
}
