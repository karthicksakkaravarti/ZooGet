import SwiftUI

struct PhoneAccountView: View {
    let model: PhoneAccountModel
    let language: Language
    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var code = ""

    private var copy: PhoneAccountCopy { language.phoneAccountCopy }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let session = model.session {
                        signedIn(session.phone)
                    } else if let pendingPhone = model.pendingPhone {
                        verifyCode(for: pendingPhone)
                    } else {
                        enterPhone
                    }
                    if let issue = model.issue {
                        Text(language.phoneAccountIssue(issue))
                            .font(.footnote)
                            .foregroundStyle(Brand.navy)
                            .accessibilityIdentifier("account-message")
                    }
                    if model.isBusy { ProgressView() }
                }
                .padding(20)
                .frame(maxWidth: 450, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Brand.cream.ignoresSafeArea())
            .foregroundStyle(Brand.navy)
            .navigationTitle(model.session == nil ? copy.signIn : copy.account)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.copy.close) { dismiss() }
                        .disabled(model.isBusy)
                        .accessibilityIdentifier("close-account")
                }
            }
        }
        .tint(Brand.navy)
        .interactiveDismissDisabled(model.isBusy)
        .onChange(of: model.pendingPhone) { _, _ in code = "" }
    }

    private var enterPhone: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(copy.start)
            TextField(copy.phone, text: $phone)
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)
                .accessibilityIdentifier("account-phone")
                .textFieldStyle(.roundedBorder)
            Button(copy.send) { Task { await model.requestCode(for: phone) } }
                .buttonStyle(Brand.Action())
                .accessibilityIdentifier("send-account-code")
        }
        .disabled(model.isBusy)
    }

    private func verifyCode(for number: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(copy.sent(number))
            TextField(copy.code, text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier("account-otp")
                .textFieldStyle(.roundedBorder)
            Button(copy.verify) { Task { await model.verify(code) } }
                .buttonStyle(Brand.Action())
                .accessibilityIdentifier("verify-account-code")
            Button(copy.resend) { Task { await model.requestCode(for: number) } }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
            Button(copy.edit) { model.editNumber() }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
        }
        .disabled(model.isBusy)
    }

    private func signedIn(_ number: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.activeSession != nil {
                Text(copy.signedIn(number))
                    .accessibilityIdentifier("account-signed-in")
            } else if model.issue == nil, !model.isBusy {
                Text(copy.refreshNeeded)
            }
            if model.activeSession == nil || model.issue == .restoreFailed {
                Button(language.copy.retry) { Task { await model.restoreSession() } }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
            }
            Button(copy.signOut) { Task { await model.signOut() } }
                .buttonStyle(Brand.Action())
                .accessibilityIdentifier("sign-out-account")
        }
        .disabled(model.isBusy)
    }
}

struct PhoneAccountCopy {
    let signIn: String
    let account: String
    let start: String
    let phone: String
    let send: String
    let code: String
    let verify: String
    let resend: String
    let edit: String
    let signOut: String
    let refreshNeeded: String
    let sent: (String) -> String
    let signedIn: (String) -> String
}

extension Language {
    var phoneAccountCopy: PhoneAccountCopy {
        switch self {
        case .english:
            PhoneAccountCopy(
                signIn: "Sign in", account: "Account",
                start: "Enter your Indian mobile number to receive a sign-in code.",
                phone: "Indian mobile number", send: "Send code", code: "Six-digit SMS code",
                verify: "Verify code", resend: "Send a new code", edit: "Use a different number",
                signOut: "Sign out", refreshNeeded: "Your sign-in needs to be refreshed.",
                sent: { "Enter the six-digit code sent to \($0)." },
                signedIn: { "Mobile number: \($0)" }
            )
        case .tamil:
            PhoneAccountCopy(
                signIn: "உள்நுழை", account: "கணக்கு",
                start: "உள்நுழைவுக் குறியீட்டைப் பெற உங்கள் இந்திய மொபைல் எண்ணை உள்ளிடுங்கள்.",
                phone: "இந்திய மொபைல் எண்", send: "குறியீட்டை அனுப்பு", code: "ஆறு இலக்க SMS குறியீடு",
                verify: "குறியீட்டைச் சரிபார்", resend: "புதிய குறியீட்டை அனுப்பு",
                edit: "வேறு எண்ணைப் பயன்படுத்துங்கள்", signOut: "வெளியேறு",
                refreshNeeded: "உங்கள் உள்நுழைவைப் புதுப்பிக்க வேண்டும்.",
                sent: { "\($0) எண்ணுக்கு அனுப்பிய ஆறு இலக்கக் குறியீட்டை உள்ளிடுங்கள்." },
                signedIn: { "மொபைல் எண்: \($0)" }
            )
        }
    }

    func phoneAccountIssue(_ issue: PhoneAccountModel.Issue) -> String {
        switch (self, issue) {
        case (.english, .invalidPhone): "Enter a valid 10-digit Indian mobile number."
        case (.english, .invalidCode): "Enter the six-digit code from your text message."
        case (.english, .rateLimited): "Wait a minute before trying again."
        case (.english, .unavailable): "SMS sign-in is currently unavailable."
        case (.english, .codeExpired): "That code is no longer valid. Request a new code."
        case (.english, .sendFailed): "We couldn’t send a code. Try again in a moment."
        case (.english, .verifyFailed): "The code couldn’t be verified. Check it and try again."
        case (.english, .restoreFailed): "We couldn’t restore your sign-in. Try again or sign in with a new code."
        case (.english, .storageFailed): "We couldn’t update your saved sign-in on this device."
        case (.english, .remoteSignOutFailed): "You signed out on this device. We couldn’t reach the server to end the session."
        case (.tamil, .invalidPhone): "செல்லுபடியாகும் 10 இலக்க இந்திய மொபைல் எண்ணை உள்ளிடுங்கள்."
        case (.tamil, .invalidCode): "SMS மூலம் வந்த ஆறு இலக்கக் குறியீட்டை உள்ளிடுங்கள்."
        case (.tamil, .rateLimited): "ஒரு நிமிடம் காத்திருந்து மீண்டும் முயலுங்கள்."
        case (.tamil, .unavailable): "SMS மூலம் உள்நுழைவது தற்போது கிடைக்கவில்லை."
        case (.tamil, .codeExpired): "அந்தக் குறியீடு இனி செல்லாது. புதிய குறியீட்டைக் கோருங்கள்."
        case (.tamil, .sendFailed): "குறியீட்டை அனுப்ப முடியவில்லை. சிறிது நேரத்தில் மீண்டும் முயலுங்கள்."
        case (.tamil, .verifyFailed): "குறியீட்டைச் சரிபார்க்க முடியவில்லை. சரிபார்த்து மீண்டும் முயலுங்கள்."
        case (.tamil, .restoreFailed): "உள்நுழைவை மீட்டெடுக்க முடியவில்லை. மீண்டும் முயலுங்கள் அல்லது புதிய குறியீட்டுடன் உள்நுழையுங்கள்."
        case (.tamil, .storageFailed): "இந்தச் சாதனத்தில் சேமித்த உள்நுழைவைப் புதுப்பிக்க முடியவில்லை."
        case (.tamil, .remoteSignOutFailed): "இந்தச் சாதனத்திலிருந்து வெளியேறிவிட்டீர்கள். அமர்வை முடிக்க சேவையகத்தைத் தொடர்புகொள்ள முடியவில்லை."
        }
    }
}
