import SwiftUI

@main
struct ZooGetDeliveryApp: App {
    var body: some Scene {
        WindowGroup {
            Group {
                if let configuration = DeliveryConfiguration(bundle: .main) {
                    DeliveryEntry(configuration: configuration)
                } else {
                    DeliveryScreenState(
                        title: "Staging setup needed",
                        message: "Install a ZooGet Delivery staging build to sign in.",
                        symbol: "gearshape"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.cream.ignoresSafeArea())
                }
            }
            .preferredColorScheme(.light)
            .tint(Brand.navy)
        }
    }
}

private struct DeliveryConfiguration {
    let baseURL: URL
    let key: String

    init?(bundle: Bundle) {
        guard bundle.object(forInfoDictionaryKey: "ZooGetStagingEmailSignIn") as? String == "1",
              let origin = bundle.object(forInfoDictionaryKey: "ZooGetSupabaseURL") as? String,
              origin == "https://ylmsejecbgavymaqscjt.supabase.co",
              let baseURL = URL(string: origin),
              let key = bundle.object(forInfoDictionaryKey: "ZooGetSupabasePublishableKey") as? String,
              key.hasPrefix("sb_publishable_"), key.count > "sb_publishable_".count else { return nil }
        self.baseURL = baseURL
        self.key = key
    }
}

private struct DeliveryEntry: View {
    @State private var account: PhoneAccountModel
    let client: DeliveryClient

    init(configuration: DeliveryConfiguration) {
        let auth = PhoneAuthClient(baseURL: configuration.baseURL, key: configuration.key)
        let store = PhoneSessionStore(baseURL: configuration.baseURL, service: "app.zooget.delivery.supabase.session")
        _account = State(initialValue: PhoneAccountModel(client: auth, store: store))
        client = DeliveryClient(baseURL: configuration.baseURL, key: configuration.key)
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
            } else if let session = account.activeSession, session.email != nil,
                      let ownerID = UUID(uuidString: session.ownerID) {
                DeliveryWorkspace(client: client, account: account, ownerID: ownerID)
                    .id(account.sessionID)
            } else {
                DeliverySignIn(account: account)
            }
        }
        .background(Brand.cream.ignoresSafeArea())
        .task { await account.restoreSession() }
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
            VStack(alignment: .leading, spacing: 26) {
                header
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
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(Brand.Action())
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("delivery-sign-in")
                }
                .padding(20)
                .background(.white, in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Brand.line) }
            }
            .foregroundStyle(Brand.navy)
            .frame(maxWidth: 484)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image("DeliveryMark").resizable().scaledToFit()
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)
            Text("ZooGet Delivery")
                .font(.largeTitle.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            Text("Sign in with your staging delivery partner account.")
                .font(.body)
                .foregroundStyle(Brand.muted)
        }
    }

    private func signIn() {
        guard canSubmit else { return }
        field = nil
        let submittedPassword = password
        password = ""
        Task { await account.signInWithStagingEmail(email, password: submittedPassword) }
    }

    private func signInMessage(_ issue: PhoneAccountModel.Issue) -> String {
        switch issue {
        case .storageFailed: "Your sign-in couldn’t be saved on this device."
        case .rateLimited: "Too many attempts. Wait a moment and try again."
        case .unavailable: "Staging email sign-in is unavailable."
        case .remoteSignOutFailed: "You signed out on this device. The server couldn’t confirm it."
        default: "Check your delivery partner email and password, then try again."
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
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.line) }
    }
}
