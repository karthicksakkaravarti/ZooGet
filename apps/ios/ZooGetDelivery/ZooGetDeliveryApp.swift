import SwiftUI

@main
struct ZooGetDeliveryApp: App {
    @AppStorage("zooget.delivery.language") private var language = ""
    @Environment(\.scenePhase) private var phase

    #if DEBUG && targetEnvironment(simulator)
    init() {
        if DeliveryFixture.enabled { language = "en" }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                if let client = Self.configuredClient(bundle: .main), let auth = client.authClient() {
                    DeliveryEntry(client: client, auth: auth)
                } else {
                    DeliveryScreenState(
                        title: "Setup needed",
                        message: "Install the ZooGet Delivery build provided by your hub.",
                        symbol: "gearshape"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.cream.ignoresSafeArea())
                }
            }
            .preferredColorScheme(.light)
            .tint(Brand.navy)
            .environment(\.locale, language.isEmpty ? Locale.current : Locale(identifier: language))
            .opacity(phase == .active ? 1 : 0)
            .accessibilityHidden(phase != .active)
            .background(Brand.cream.ignoresSafeArea())
        }
    }
    private static func configuredClient(bundle: Bundle) -> DeliveryClient? {
        #if DEBUG && targetEnvironment(simulator)
        if DeliveryFixture.enabled { return DeliveryFixture.client }
        #endif
        guard let origin = bundle.object(forInfoDictionaryKey: "ZooGetSupabaseURL") as? String,
              let baseURL = URL(string: origin),
              let key = bundle.object(forInfoDictionaryKey: "ZooGetSupabasePublishableKey") as? String else { return nil }
        return DeliveryClient(
            baseURL: baseURL, key: key,
            stagingEmailOptIn: bundle.object(forInfoDictionaryKey: "ZooGetStagingEmailSignIn") as? String == "1",
            paidPilotOptIn: bundle.object(forInfoDictionaryKey: "ZooGetPilotFulfillment") as? String == "1",
            pilotProjectURL: bundle.object(forInfoDictionaryKey: "ZooGetPilotQuoteProjectURL") as? String
        )
    }
}

private struct DeliveryEntry: View {
    @State private var account: PhoneAccountModel
    let client: DeliveryClient

    init(client: DeliveryClient, auth: PhoneAuthClient) {
        var store = PhoneSessionStore(baseURL: client.baseURL, service: "app.zooget.delivery.supabase.session")
        #if DEBUG && targetEnvironment(simulator)
        if DeliveryFixture.enabled { store = DeliveryFixture.store }
        #endif
        _account = State(initialValue: PhoneAccountModel(client: auth, store: store))
        self.client = client
    }

    var body: some View {
        Group {
            if !account.didRestoreSession {
                ProgressView("Checking your session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if account.needsSessionRecovery {
                VStack(spacing: 16) {
                    DeliveryScreenState(
                        title: "Sign in again",
                        message: "Refresh your session or sign in with your delivery partner account.",
                        symbol: "person.crop.circle.badge.exclamationmark"
                    )
                    Button("Retry session") { Task { await account.restoreSession() } }
                        .buttonStyle(Brand.Action())
                    Button("Clear saved sign-in") { account.discardSavedSession() }
                        .frame(minHeight: 44)
                }
                .disabled(account.isBusy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = account.activeSession {
                if let ownerID = UUID(uuidString: session.ownerID), client.accepts(session, riderID: ownerID) {
                    DeliveryWorkspace(client: client, account: account, ownerID: ownerID)
                        .id(account.sessionID)
                } else {
                    VStack(spacing: 16) {
                        DeliveryScreenState(
                            title: "Sign in again",
                            message: "Use the delivery partner account provided by your hub.",
                            symbol: "person.crop.circle.badge.exclamationmark"
                        )
                        Button("Clear saved sign-in") { Task { await account.signOut() } }
                            .buttonStyle(Brand.Action())
                            .disabled(account.isBusy)
                    }
                }
            } else if client.isPaidPilot {
                DeliveryPhoneSignIn(account: account)
            } else {
                DeliverySignIn(account: account)
            }
        }
        .background(Brand.cream.ignoresSafeArea())
        .task { await account.restoreSession() }
        .task(id: account.session?.expiresAt) {
            guard let expiry = account.activeSession?.expiresAt else { return }
            do {
                while expiry > .now { try await Task.sleep(for: .seconds(expiry.timeIntervalSinceNow)) }
                if !Task.isCancelled { await account.restoreSession() }
            } catch is CancellationError {
                // The user signed out or a token refresh replaced the expiry.
            } catch {}
        }
    }
}

private struct DeliverySignIn: View {
    let account: PhoneAccountModel
    @State private var email = ""
    @State private var password = ""
    @FocusState private var field: Field?

    private enum Field { case email, password }

    private var canSubmit: Bool {
        !account.isBusy && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DeliverySignInHeader(message: "Sign in with your staging delivery partner account.")
                VStack(alignment: .leading, spacing: 18) {
                    Text("Sign in").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Email").font(.subheadline.weight(.semibold))
                        TextField("Delivery partner email", text: $email)
                            .textContentType(.username)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($field, equals: .email)
                            .submitLabel(.next)
                            .onSubmit { field = .password }
                            .modifier(DeliveryInput())
                            .accessibilityIdentifier("delivery-email")
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Password").font(.subheadline.weight(.semibold))
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($field, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(signIn)
                            .modifier(DeliveryInput())
                            .accessibilityIdentifier("delivery-password")
                    }
                    if let issue = account.issue {
                        Label(signInMessage(issue), systemImage: "exclamationmark.circle")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Brand.navy)
                            .accessibilityIdentifier("delivery-sign-in-notice")
                    }
                    Button(action: signIn) {
                        Group {
                            if account.isBusy { ProgressView().accessibilityLabel("Signing in") }
                            else { Text("Sign in") }
                        }
                        .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(Brand.Action())
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("delivery-sign-in")
                }
                .padding(20)
                .background(.white, in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Brand.line).allowsHitTesting(false) }
            }
            .foregroundStyle(Brand.navy)
            .frame(maxWidth: 484)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func signIn() {
        guard canSubmit else { return }
        field = nil
        let submittedPassword = password
        password = ""
        Task { await account.signInWithStagingEmail(email, password: submittedPassword) }
    }

    private func signInMessage(_ issue: PhoneAccountModel.Issue) -> LocalizedStringKey {
        switch issue {
        case .storageFailed: "Your sign-in couldn’t be saved on this device."
        case .rateLimited: "Too many attempts. Wait a moment and try again."
        case .unavailable: "Staging email sign-in is unavailable."
        case .remoteSignOutFailed: "You signed out on this device. The server couldn’t confirm it."
        default: "Check your delivery partner email and password, then try again."
        }
    }
}

private struct DeliveryPhoneSignIn: View {
    let account: PhoneAccountModel
    @State private var phone = ""
    @State private var code = ""
    @FocusState private var field: Field?

    private enum Field { case phone, code }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DeliverySignInHeader(message: "Sign in with the mobile number registered by your hub.")

                VStack(alignment: .leading, spacing: 14) {
                    if account.pendingPhone == nil {
                        Text("Mobile number").font(.subheadline.weight(.semibold))
                        TextField("Indian mobile number", text: $phone)
                            .textContentType(.telephoneNumber)
                            .keyboardType(.phonePad)
                            .focused($field, equals: .phone)
                            .modifier(DeliveryInput())
                            .accessibilityIdentifier("delivery-phone")
                    } else {
                        Text("SMS verification code").font(.subheadline.weight(.semibold))
                        TextField("Six-digit SMS code", text: $code)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.numberPad)
                            .focused($field, equals: .code)
                            .modifier(DeliveryInput())
                            .accessibilityIdentifier("delivery-code")
                    }
                    if let issue = account.issue {
                        Label(message(for: issue), systemImage: "exclamationmark.circle")
                            .font(.footnote.weight(.medium))
                            .accessibilityIdentifier("delivery-sign-in-notice")
                    }
                    if account.pendingPhone == nil {
                        Button {
                            Task {
                                await account.requestCode(for: phone)
                                if account.pendingPhone != nil { field = .code }
                            }
                        } label: {
                            Text("Send code").frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(Brand.Action())
                        .disabled(phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("delivery-send-code")
                    } else {
                        Button { Task { await account.verify(code) } } label: {
                            Text("Verify and sign in").frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(Brand.Action())
                        .disabled(code.isEmpty)
                        .accessibilityIdentifier("delivery-verify-code")
                        Button("Change phone number") {
                            account.editNumber()
                            code = ""
                            field = .phone
                        }
                        .frame(minHeight: 44)
                    }
                    if account.isBusy { ProgressView().accessibilityLabel("Signing in") }
                }
                .disabled(account.isBusy)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Brand.line).allowsHitTesting(false) }
            }
            .foregroundStyle(Brand.navy)
            .frame(maxWidth: 484)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func message(for issue: PhoneAccountModel.Issue) -> LocalizedStringKey {
        switch issue {
        case .invalidPhone: "Enter a valid Indian mobile number."
        case .invalidCode: "Enter the six-digit code from your SMS."
        case .rateLimited: "Too many attempts. Wait a moment and try again."
        case .codeExpired: "That code expired. Request another code."
        case .unavailable: "SMS sign-in is currently unavailable."
        case .sendFailed: "Couldn’t send a code. Check the number or contact your hub."
        case .storageFailed: "Your sign-in couldn’t be saved on this device."
        default: "Couldn’t sign in. Check your code and try again."
        }
    }
}

struct DeliveryInput: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            .background(Brand.cream, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.line).allowsHitTesting(false) }
    }
}

private struct DeliverySignInHeader: View {
    let message: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image("DeliveryMark")
                    .resizable().scaledToFit()
                    .frame(width: 62, height: 62)
                    .clipShape(.rect(cornerRadius: 17))
                    .accessibilityHidden(true)
                Spacer()
                DeliveryLanguageButton()
            }
            Text(verbatim: "ZooGet Delivery")
                .font(.largeTitle.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            Text(message).font(.body).foregroundStyle(Brand.cream)
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(Brand.navy, in: .rect(cornerRadius: 24))
    }
}

struct DeliveryLanguageButton: View {
    @Environment(\.locale) private var locale
    @AppStorage("zooget.delivery.language") private var language = ""

    var body: some View {
        let useTamil = locale.language.languageCode?.identifier != "ta"
        Button { language = useTamil ? "ta" : "en" } label: {
            HStack(spacing: 7) {
                Image(systemName: "globe").accessibilityHidden(true)
                Text(verbatim: useTamil ? "தமிழ்" : "English")
            }
        }
        .buttonStyle(Brand.Action(fill: Brand.goldWash))
        .accessibilityIdentifier("delivery-language")
    }
}
