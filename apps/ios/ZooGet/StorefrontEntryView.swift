import SwiftUI

struct StorefrontEntryView: View {
    @AppStorage("zooget.language") private var language: Language = .english
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = StorefrontModel(defaults: AppPreferences.defaults)
    @State private var elapsedExpiry: Date?

    private var account: PhoneAccountModel? { model.account }

    var body: some View {
        Group {
            switch model.configuration {
            case .preview:
                StorefrontView(model: model)
            case .unavailable:
                WelcomeLayout(language: $language) {
                    WelcomeHeading(title: language.welcomeCopy.unavailable, subtitle: language.welcomeCopy.unavailableInstructions)
                        .accessibilityIdentifier("storefront-unavailable")
                }
            case .connected:
                if let account {
                    connected(account)
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            model.expireReservation()
            Task { await account?.restoreSession(checkDeletionReturn: true) }
        }
        .task(id: account?.session?.expiresAt) {
            guard let account, let session = account.activeSession else { return }
            // Expiry is time-based, so Observation needs a refresh task during a long foreground visit.
            do {
                while session.expiresAt > .now {
                    try await Task.sleep(for: .seconds(max(0, session.expiresAt.timeIntervalSinceNow)))
                }
                guard !Task.isCancelled else { return }
                elapsedExpiry = session.expiresAt
                await account.restoreSession()
            } catch is CancellationError {
                // A new expiry or app closure cancels this timer.
            } catch {}
        }
    }

    @ViewBuilder
    private func connected(_ account: PhoneAccountModel) -> some View {
        if let session = account.activeSession, session.expiresAt != elapsedExpiry,
           account.didRestoreSession, !account.needsSessionRecovery {
            StorefrontView(model: model)
                .id(account.sessionID)
        } else if !account.didRestoreSession || account.isRestoringSession {
            WelcomeLayout(language: $language) {
                ProgressView(language.welcomeCopy.restoring)
                    .tint(Brand.navy)
                    .accessibilityIdentifier("restoring-sign-in")
            }
        } else if account.needsSessionRecovery {
            WelcomeLayout(language: $language) {
                VStack(alignment: .leading, spacing: 16) {
                    WelcomeHeading(
                        title: language.welcomeCopy.recover,
                        subtitle: language.phoneAccountIssue(account.issue ?? .restoreFailed)
                    )
                    Button(language.copy.retry) { Task { await account.restoreSession(checkDeletionReturn: true) } }
                        .buttonStyle(WelcomePrimaryButton())
                        .accessibilityIdentifier("retry-saved-sign-in")
                    Button(language.welcomeCopy.startOver) { account.discardSavedSession() }
                        .buttonStyle(WelcomeLink())
                        .accessibilityIdentifier("discard-saved-sign-in")
                }
            }
        } else {
            PhoneWelcomeView(model: account, language: $language)
        }
    }
}
