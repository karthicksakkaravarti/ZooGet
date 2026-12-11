import Foundation

struct RazorpayCheckoutCopy {
    let label: String
    let note: String
    let pay: String
    let checking: String
    let opening: String
    let pending: String
    let checkStatus: String
    let confirmed: String
    let refundReview: String
    let expired: String
    let returnToBasket: String
}

extension Language {
    var razorpayCheckoutCopy: RazorpayCheckoutCopy {
        switch self {
        case .english:
            RazorpayCheckoutCopy(
                label: "Razorpay Test Mode", note: "Razorpay simulates this payment. Real charge ₹0.",
                pay: "Pay in Test Mode", checking: "Checking payment…", opening: "Opening Razorpay…",
                pending: "Check payment status or resume checkout with the same stock hold.",
                checkStatus: "Check payment status", confirmed: "Test payment confirmed",
                refundReview: "Your test payment is in refund review. The order couldn’t be fulfilled.",
                expired: "The stock hold ended. You can check this payment again or return to your basket.",
                returnToBasket: "Return to basket"
            )
        case .tamil:
            RazorpayCheckoutCopy(
                label: "Razorpay சோதனை முறை", note: "இது Razorpay சோதனைக் கட்டணம். உண்மையான கட்டணம் ₹0.",
                pay: "சோதனைக் கட்டணம் செலுத்து", checking: "கட்டணம் சரிபார்க்கப்படுகிறது…", opening: "Razorpay திறக்கப்படுகிறது…",
                pending: "கட்டண நிலையைச் சரிபார்க்கவும் அல்லது இதே ஒதுக்கீட்டில் தொடரவும்.",
                checkStatus: "கட்டண நிலையைச் சரிபார்", confirmed: "சோதனைக் கட்டணம் உறுதியானது",
                refundReview: "சோதனைக் கட்டணம் திருப்பிச் செலுத்தும் ஆய்வில் உள்ளது. ஆர்டரை நிறைவேற்ற முடியவில்லை.",
                expired: "பொருட்களின் ஒதுக்கீடு முடிந்தது. கட்டணத்தை மீண்டும் சரிபார்க்கலாம் அல்லது கூடைக்குத் திரும்பலாம்.",
                returnToBasket: "கூடைக்குத் திரும்பு"
            )
        }
    }

    func razorpayCheckoutError(_ error: RazorpayTestPaymentError) -> String {
        switch error {
        case .disabled:
            self == .tamil ? "சோதனைக் கட்டணம் தற்காலிகமாகக் கிடைக்கவில்லை." : "Test payments are temporarily unavailable."
        case .forbidden:
            self == .tamil ? "அங்கீகரிக்கப்பட்ட சோதனை வாடிக்கையாளர் கணக்கைப் பயன்படுத்தவும்."
                : "Use your approved staging customer account to pay in Test Mode."
        case .unauthorized:
            self == .tamil ? "கட்டணத்தைச் சரிபார்க்க மீண்டும் உள்நுழையுங்கள்." : "Sign in again to check the test payment."
        case .expired:
            checkoutNotice(.reservationExpired)
        case .paymentPending, .invalidResponse, .requestFailed:
            self == .tamil ? "சோதனைக் கட்டணத்தை உறுதிப்படுத்த முடியவில்லை. அதன் நிலையைச் சரிபார்த்து மீண்டும் முயலுங்கள்."
                : "Check the test payment status before trying again."
        }
    }
}
