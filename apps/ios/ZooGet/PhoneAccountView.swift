import SwiftUI

struct PhoneAccountView: View {
    let model: PhoneAccountModel
    let language: Language
    var isTab = false
    var onLanguageChange: (() -> Void)?
    var onAddress: (() -> Void)?
    var onOrders: (() -> Void)?
    var onFavourites: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    private var copy: PhoneAccountCopy { language.phoneAccountCopy }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let session = model.activeSession {
                    VStack(alignment: .leading, spacing: 20) {
                        identity(session)
                        sessionStatus
                        shopping
                        settings
                        deletionOptions(session)
                    }
                    .disabled(model.isBusy)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 560, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(Brand.cream.ignoresSafeArea())
            .foregroundStyle(Brand.navy)
            .navigationTitle(copy.account)
            .navigationBarTitleDisplayMode(isTab ? .large : .inline)
            .toolbar {
                if !isTab {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(language.copy.close) { dismiss() }
                            .disabled(model.isBusy)
                            .accessibilityIdentifier("close-account")
                    }
                }
            }
        }
        .tint(Brand.navy)
        .interactiveDismissDisabled(model.isBusy)
    }

    private func identity(_ session: PhoneSession) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            Image(systemName: "person.fill")
                .font(.title2)
                .foregroundStyle(Brand.navy)
                .frame(minWidth: 48, minHeight: 48)
                .background(Brand.gold, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(session.email == nil ? language.welcomeCopy.mobileNumber : language.welcomeCopy.email)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Brand.goldWash)
                Text(verbatim: session.email ?? session.phone)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
                    .redacted(reason: scenePhase == .active ? [] : .privacy)
                    .accessibilityHidden(scenePhase != .active)
                    .accessibilityIdentifier("account-signed-in")
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.navy, in: .rect(cornerRadius: 20))
    }

    @ViewBuilder
    private var sessionStatus: some View {
        if model.isBusy {
            ProgressView().frame(maxWidth: .infinity)
        }
        if let issue = model.issue {
            VStack(alignment: .leading, spacing: 8) {
                Text(language.phoneAccountIssue(issue))
                    .font(.callout)
                    .accessibilityIdentifier("account-message")
                if model.canRetrySessionRestore {
                    Button(language.copy.retry) { Task { await model.restoreSession(checkDeletionReturn: true) } }
                        .buttonStyle(Brand.Action())
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.goldWash, in: .rect(cornerRadius: 16))
        }
    }

    @ViewBuilder
    private var shopping: some View {
        if onOrders != nil || onFavourites != nil || onAddress != nil {
            section(copy.shopping) {
                if let onOrders {
                    row(language.ordersTitle, icon: "shippingbox", action: onOrders)
                        .accessibilityIdentifier("account-orders")
                }
                if let onFavourites {
                    if onOrders != nil { separator }
                    row(copy.favourites, icon: "heart", action: onFavourites)
                        .accessibilityIdentifier("account-favourites")
                }
                if let onAddress {
                    if onOrders != nil || onFavourites != nil { separator }
                    row(language.deliveryAddressCopy.title, icon: "mappin.and.ellipse", action: onAddress)
                        .accessibilityIdentifier("account-address")
                }
            }
        }
    }

    private var settings: some View {
        section(copy.settings) {
            if let onLanguageChange {
                row(copy.switchLanguage, icon: "globe", accessory: "arrow.left.arrow.right", action: onLanguageChange)
                    .accessibilityIdentifier("account-language")
                separator
            }
            row(copy.signOut, icon: "rectangle.portrait.and.arrow.right", accessory: nil) {
                Task { await model.signOut() }
            }
            .accessibilityIdentifier("sign-out-account")
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .background(.white, in: .rect(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Brand.line) }
        }
    }

    private var separator: some View {
        Rectangle().fill(Brand.line).frame(height: 1).padding(.leading, 60).accessibilityHidden(true)
    }

    private func row(
        _ title: String, icon: String, accessory: String? = "chevron.right", action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .frame(minWidth: 34, minHeight: 34)
                    .background(Brand.goldWash, in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let accessory {
                    Image(systemName: accessory)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Brand.muted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func deletionOptions(_ session: PhoneSession) -> some View {
        if model.allowsStagingAccountDeletion {
            deletionLink(copy.deleteAccount, instructions: copy.deletionInstructions, action: openAccountDeletion)
        } else if let deletionPage = model.pilotDeletionPage(inTamil: language == .tamil) {
            deletionLink(copy.requestAccountDeletion, instructions: copy.requestDeletionInstructions) {
                openURL(deletionPage) { accepted in
                    if !accepted { model.pilotDeletionPageFailed(for: session.ownerID) }
                }
            }
        }
    }

    private func deletionLink(_ title: String, instructions: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: action) {
                Label(title, systemImage: "arrow.up.right.square")
                    .font(.callout.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier(model.allowsStagingAccountDeletion ? "open-account-deletion" : "open-pilot-account-deletion")
            Text(instructions).font(.footnote).foregroundStyle(Brand.muted)
        }
    }

    private func openAccountDeletion() {
        guard let ownerID = model.prepareStagingDeletion() else { return }
        let url = language == .tamil
            ? URL(string: "https://zoo-get.vercel.app/account/delete#ta")!
            : URL(string: "https://zoo-get.vercel.app/account/delete")!
        openURL(url) { accepted in
            if !accepted { model.stagingDeletionPageFailed(for: ownerID) }
        }
    }
}

struct PhoneAccountCopy {
    let signIn: String
    let account: String
    let shopping: String
    let favourites: String
    let settings: String
    let switchLanguage: String
    let phone: String
    let send: String
    let code: String
    let verify: String
    let resend: String
    let signOut: String
    let deleteAccount: String
    let deletionInstructions: String
    let requestAccountDeletion: String
    let requestDeletionInstructions: String
    let stagingInstructions: String
    let password: String
    let sent: (String) -> String
}

extension Language {
    var phoneAccountCopy: PhoneAccountCopy {
        switch self {
        case .english:
            PhoneAccountCopy(
                signIn: "Sign in", account: "Account",
                shopping: "Shopping", favourites: "Favourites",
                settings: "Settings", switchLanguage: "Switch to தமிழ்",
                phone: "Indian mobile number", send: "Send code", code: "Six-digit SMS code",
                verify: "Verify code", resend: "Send a new code", signOut: "Sign out",
                deleteAccount: "Delete test account",
                deletionInstructions: "Sign in again on the ZooGet website to confirm deletion of this test account.",
                requestAccountDeletion: "Request account deletion",
                requestDeletionInstructions: "Verify your mobile number on the ZooGet website. You can still check existing orders and refunds while the request is reviewed.",
                stagingInstructions: "Use your ZooGet staging account.", password: "Password",
                sent: { "Enter the six-digit code sent to \($0)." }
            )
        case .tamil:
            PhoneAccountCopy(
                signIn: "உள்நுழை", account: "கணக்கு",
                shopping: "ஷாப்பிங்", favourites: "பிடித்தவை",
                settings: "அமைப்புகள்", switchLanguage: "English மொழிக்கு மாறு",
                phone: "இந்திய மொபைல் எண்", send: "குறியீட்டை அனுப்பு", code: "ஆறு இலக்க SMS குறியீடு",
                verify: "குறியீட்டைச் சரிபார்", resend: "புதிய குறியீட்டை அனுப்பு",
                signOut: "வெளியேறு",
                deleteAccount: "சோதனைக் கணக்கை நீக்கு",
                deletionInstructions: "இந்தச் சோதனைக் கணக்கை நீக்குவதை உறுதிப்படுத்த ZooGet இணையதளத்தில் மீண்டும் உள்நுழையுங்கள்.",
                requestAccountDeletion: "கணக்கை நீக்கக் கோருங்கள்",
                requestDeletionInstructions: "ZooGet இணையதளத்தில் உங்கள் கைபேசி எண்ணைச் சரிபார்க்கவும். கோரிக்கை பரிசீலிக்கப்படும்போது ஏற்கெனவே உள்ள ஆர்டர்களையும் திருப்புத் தொகைகளையும் பார்க்கலாம்.",
                stagingInstructions: "உங்கள் ZooGet சோதனைக் கணக்கைப் பயன்படுத்துங்கள்.",
                password: "கடவுச்சொல்",
                sent: { "\($0) எண்ணுக்கு அனுப்பிய ஆறு இலக்கக் குறியீட்டை உள்ளிடுங்கள்." }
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
        case (.english, .missingStagingCredentials): "Enter your staging email and password."
        case (.english, .stagingSignInFailed): "Couldn’t sign in. Confirm your staging email and check your password."
        case (.english, .deletionPageUnavailable): "Couldn’t open the ZooGet website. Try again."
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
        case (.tamil, .missingStagingCredentials): "சோதனை மின்னஞ்சலையும் கடவுச்சொல்லையும் உள்ளிடுங்கள்."
        case (.tamil, .stagingSignInFailed): "உள்நுழைய முடியவில்லை. சோதனை மின்னஞ்சலையும் கடவுச்சொல்லையும் சரிபார்க்கவும்."
        case (.tamil, .deletionPageUnavailable): "ZooGet இணையதளத்தைத் திறக்க முடியவில்லை. மீண்டும் முயலுங்கள்."
        }
    }
}
