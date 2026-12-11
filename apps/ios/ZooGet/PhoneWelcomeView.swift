import SwiftUI

struct PhoneWelcomeView: View {
    let model: PhoneAccountModel
    @Binding var language: Language
    @State private var phone = ""
    @State private var code = ""
    @State private var email = ""
    @State private var password = ""
    @FocusState private var focusedField: Field?

    private enum Field { case phone, code, email, password }

    private var labels: PhoneAccountCopy { language.phoneAccountCopy }
    private var copy: WelcomeCopy { language.welcomeCopy }

    var body: some View {
        WelcomeLayout(language: $language) {
            VStack(alignment: .leading, spacing: 20) {
                if let phone = model.pendingPhone {
                    WelcomeHeading(title: copy.verify, subtitle: labels.sent(phone))
                    codeForm(phone: phone)
                } else if model.allowsStagingEmailSignIn {
                    WelcomeHeading(title: copy.signIn, subtitle: labels.stagingInstructions)
                    emailForm
                } else {
                    WelcomeHeading(title: copy.signIn, subtitle: copy.phoneInstructions)
                    phoneForm
                }
            }
        }
        .onChange(of: model.pendingPhone) { _, number in
            code = ""
            if number != nil { focusedField = .code }
        }
    }

    private var phoneForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            field(label: copy.mobileNumber, kind: .phone) {
                HStack(spacing: 12) {
                    Text("+91")
                        .font(.body.weight(.semibold).monospacedDigit())
                        .accessibilityHidden(true)
                    Rectangle().fill(Brand.line).frame(width: 1, height: 22)
                        .accessibilityHidden(true)
                    TextField(copy.mobileNumber, text: $phone, prompt: prompt(copy.phonePlaceholder))
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .focused($focusedField, equals: .phone)
                        .accessibilityLabel(labels.phone)
                        .accessibilityIdentifier("account-phone")
                        .onChange(of: phone) { _, value in
                            if value.hasPrefix("+91"), let normalized = PhoneAuthClient.indianPhoneNumber(value) {
                                phone = String(normalized.dropFirst(3))
                            }
                        }
                }
            }
            message
            primary(labels.send, identifier: "send-account-code") { await model.requestCode(for: phone) }
        }
        .disabled(model.isBusy)
    }

    private var emailForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            field(label: copy.email, kind: .email) {
                TextField(copy.email, text: $email, prompt: prompt("you@example.com"))
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .password }
                    .accessibilityLabel(copy.email)
                    .accessibilityIdentifier("staging-email")
            }
            field(label: labels.password, kind: .password) {
                SecureField(labels.password, text: $password, prompt: prompt(copy.passwordPlaceholder))
                    .textContentType(.password)
                    .focused($focusedField, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { submit(signInUsingEmail) }
                    .accessibilityLabel(labels.password)
                    .accessibilityIdentifier("staging-password")
            }
            message
            primary(labels.signIn, identifier: "staging-sign-in", action: signInUsingEmail)
        }
        .disabled(model.isBusy)
    }

    private func codeForm(phone: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            field(label: copy.verificationCode, kind: .code) {
                TextField(copy.verificationCode, text: $code, prompt: prompt(copy.codePlaceholder))
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focusedField, equals: .code)
                    .accessibilityLabel(labels.code)
                    .accessibilityIdentifier("account-otp")
            }
            message
            primary(labels.verify, identifier: "verify-account-code") { await model.verify(code) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { codeActions(phone: phone) }
                VStack(alignment: .leading) { codeActions(phone: phone) }
            }
        }
        .disabled(model.isBusy)
    }

    @ViewBuilder
    private func codeActions(phone: String) -> some View {
        Button(labels.resend) {
            submit {
                await model.requestCode(for: phone)
                if model.issue == nil {
                    code = ""
                    focusedField = .code
                }
            }
        }
        .buttonStyle(WelcomeLink())
        .accessibilityIdentifier("resend-account-code")
        Button(copy.editNumber) {
            focusedField = nil
            model.editNumber()
        }
        .buttonStyle(WelcomeLink())
        .accessibilityIdentifier("change-account-number")
    }

    @ViewBuilder
    private var message: some View {
        if let issue = model.issue {
            Label(language.phoneAccountIssue(issue), systemImage: "exclamationmark.circle")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color(red: 0.55, green: 0.18, blue: 0.15))
                .accessibilityIdentifier("account-message")
        }
    }

    private func prompt(_ text: String) -> Text {
        Text(verbatim: text).foregroundStyle(Brand.muted)
    }

    private func field<Content: View>(label: String, kind: Field, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            content()
                .font(.body)
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
                .frame(minHeight: 52)
                .background(.white, in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(focusedField == kind ? Brand.navy : Brand.muted.opacity(0.76),
                                      lineWidth: focusedField == kind ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
        }
    }

    private func primary(_ title: String, identifier: String, action: @escaping () async -> Void) -> some View {
        Button { submit(action) } label: {
            HStack(spacing: 10) {
                if model.isBusy { ProgressView().tint(Brand.navy).accessibilityHidden(true) }
                Text(title)
            }
        }
        .buttonStyle(WelcomePrimaryButton())
        .accessibilityIdentifier(identifier)
    }

    private func submit(_ action: @escaping () async -> Void) {
        guard !model.isBusy else { return }
        focusedField = nil
        Task { await action() }
    }

    private func signInUsingEmail() async {
        await model.signInWithStagingEmail(email, password: password)
        password = ""
    }
}

struct WelcomeLayout<Content: View>: View {
    @Binding var language: Language
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        Image("StorePin").resizable().scaledToFit().frame(width: 26, height: 34)
                        Image("Wordmark").resizable().scaledToFit().frame(width: 94)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("ZooGet")
                    Spacer(minLength: 0)
                    Button { language = language.other } label: {
                        Label(language.alternateTitle, systemImage: "globe")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .frame(minHeight: 44)
                            .background(Brand.goldWash, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("language-toggle")
                }
                Color.clear.aspectRatio(2.32, contentMode: .fit)
                    .overlay {
                        Image("WelcomeMarket").resizable().scaledToFill()
                    }
                    .clipShape(.rect(cornerRadius: 22))
                    .accessibilityHidden(true)
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Brand.cream.ignoresSafeArea())
        .foregroundStyle(Brand.navy)
        .tint(Brand.navy)
    }
}

struct WelcomeHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.largeTitle.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(Brand.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct WelcomePrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.bold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
            .foregroundStyle(Brand.navy)
            .background(Brand.gold, in: .rect(cornerRadius: 15))
            .opacity(isEnabled && !configuration.isPressed ? 1 : 0.66)
    }
}

struct WelcomeLink: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .multilineTextAlignment(.center)
            .foregroundStyle(Brand.navy)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(isEnabled && !configuration.isPressed ? 1 : 0.55)
    }
}

struct WelcomeCopy {
    let signIn: String
    let phoneInstructions: String
    let mobileNumber: String
    let phonePlaceholder: String
    let email: String
    let passwordPlaceholder: String
    let verify: String
    let verificationCode: String
    let codePlaceholder: String
    let editNumber: String
    let restoring: String
    let recover: String
    let startOver: String
    let unavailable: String
    let unavailableInstructions: String
}

extension Language {
    var welcomeCopy: WelcomeCopy {
        switch self {
        case .english:
            WelcomeCopy(
                signIn: "Sign in to ZooGet", phoneInstructions: "Use your mobile number to shop in Ramanathapuram.",
                mobileNumber: "Mobile number", phonePlaceholder: "10-digit number", email: "Email address",
                passwordPlaceholder: "Enter your password",
                verify: "Check your messages", verificationCode: "Verification code", codePlaceholder: "6-digit code",
                editNumber: "Change number", restoring: "Checking your sign-in…", recover: "Restore your sign-in",
                startOver: "Sign in again", unavailable: "Store unavailable", unavailableInstructions: "Please try again later."
            )
        case .tamil:
            WelcomeCopy(
                signIn: "ZooGet-இல் உள்நுழையுங்கள்",
                phoneInstructions: "ராமநாதபுரத்தில் பொருட்கள் வாங்க உங்கள் மொபைல் எண்ணைப் பயன்படுத்துங்கள்.",
                mobileNumber: "மொபைல் எண்", phonePlaceholder: "10 இலக்க எண்", email: "மின்னஞ்சல் முகவரி",
                passwordPlaceholder: "கடவுச்சொல்லை உள்ளிடுங்கள்", verify: "உங்கள் SMS-ஐப் பார்க்கவும்",
                verificationCode: "சரிபார்ப்புக் குறியீடு", codePlaceholder: "6 இலக்கக் குறியீடு",
                editNumber: "எண்ணை மாற்றுங்கள்", restoring: "உள்நுழைவைச் சரிபார்க்கிறோம்…",
                recover: "உள்நுழைவை மீட்டெடுக்கவும்", startOver: "மீண்டும் உள்நுழையுங்கள்",
                unavailable: "கடை கிடைக்கவில்லை", unavailableInstructions: "சிறிது நேரம் கழித்து முயற்சி செய்யுங்கள்."
            )
        }
    }
}
