import Foundation
import Observation

@MainActor
@Observable
final class PhoneAccountModel {
    enum Issue: Equatable {
        case invalidPhone, invalidCode, rateLimited, unavailable, codeExpired
        case sendFailed, verifyFailed, restoreFailed, storageFailed, remoteSignOutFailed
        case missingStagingCredentials, stagingSignInFailed, deletionPageUnavailable
    }

    private let client: PhoneAuthClient
    private let store: PhoneSessionStore
    private let defaults: UserDefaults
    private let stagingDeletionOptIn: Bool
    private let pilotDeletionWebOrigin: URL?
    private static let deletionReturnKey = "zooget.staging-account-deletion.return-owner"
    private var loadedSession = false
    private var requiresDeletionReturnCheck = false
    private(set) var session: PhoneSession?
    private(set) var sessionID = UUID()
    private(set) var pendingPhone: String?
    private(set) var issue: Issue?
    private(set) var isBusy = false
    private(set) var didRestoreSession = false
    private(set) var isRestoringSession = false
    @ObservationIgnored var onRevokedStagingDeletionReturn: ((String) -> Void)?
    var allowsStagingEmailSignIn: Bool { client.allowsStagingEmailSignIn }
    var allowsStagingAccountDeletion: Bool { activeSession.map(isStagingDeletionFixture) == true }
    var canRetrySessionRestore: Bool {
        issue == .restoreFailed || (issue == .storageFailed && activeSession.map(pendingDeletionReturn) == true)
    }
    var needsSessionRecovery: Bool {
        requiresDeletionReturnCheck || (!loadedSession && issue == .storageFailed) || (session != nil && activeSession == nil)
    }
    var activeSession: PhoneSession? {
        guard let session, session.expiresAt > .now else { return nil }
        return session
    }

    init(
        client: PhoneAuthClient,
        store: PhoneSessionStore? = nil,
        defaults: UserDefaults = .standard,
        stagingDeletionOptIn: Bool = Bundle.main.object(forInfoDictionaryKey: "ZooGetStagingAccountDeletion") as? String == "1",
        pilotDeletionOptIn: Bool = Bundle.main.object(forInfoDictionaryKey: "ZooGetPilotAccountDeletionRequests") as? String == "1",
        pilotDeletionProjectOrigin: String? = Bundle.main.object(forInfoDictionaryKey: "ZooGetPilotQuoteProjectURL") as? String,
        pilotDeletionWebOrigin: String? = Bundle.main.object(forInfoDictionaryKey: "ZooGetPilotAccountDeletionWebOrigin") as? String
    ) {
        self.client = client
        self.store = store ?? PhoneSessionStore(baseURL: client.baseURL)
        self.defaults = defaults
        self.stagingDeletionOptIn = stagingDeletionOptIn
        self.pilotDeletionWebOrigin = pilotDeletionOptIn && pilotDeletionProjectOrigin == client.baseURL.absoluteString &&
            client.baseURL.absoluteString != "https://ylmsejecbgavymaqscjt.supabase.co" &&
            client.baseURL.absoluteString.range(of: #"\Ahttps://[a-z0-9]{20}\.supabase\.co\z"#, options: .regularExpression) != nil
            ? Self.approvedDeletionOrigin(pilotDeletionWebOrigin) : nil
    }

    func restoreSession(checkDeletionReturn: Bool = false) async {
        guard !isBusy else { return }
        defer { didRestoreSession = true }
        guard loadSavedSession(), let session else { return }
        let hasDeletionReturn = pendingDeletionReturn(for: session)
        let isCheckingDeletionReturn = checkDeletionReturn && hasDeletionReturn
        guard session.needsRefresh || isCheckingDeletionReturn else { return }
        if isCheckingDeletionReturn { requiresDeletionReturnCheck = true }
        isRestoringSession = true
        isBusy = true
        issue = nil
        defer {
            isRestoringSession = false
            isBusy = false
        }

        do {
            let updated = try await client.refresh(session)
            guard !hasDeletionReturn || updated.ownerID == session.ownerID else {
                issue = .restoreFailed
                return
            }
            if save(updated) {
                self.session = updated
                if isCheckingDeletionReturn { clearDeletionReturn(for: session.ownerID) }
            }
        } catch PhoneAuthClient.Failure.invalidSession {
            self.session = nil
            if hasDeletionReturn { onRevokedStagingDeletionReturn?(session.ownerID) }
            do {
                try store.clear()
                clearDeletionReturn(for: session.ownerID)
                issue = hasDeletionReturn ? nil : .restoreFailed
            } catch {
                if hasDeletionReturn { loadedSession = false }
                issue = .storageFailed
            }
        } catch {
            issue = .restoreFailed
        }
    }

    func prepareStagingDeletion() -> String? {
        guard !isBusy, let session = activeSession, isStagingDeletionFixture(session) else { return nil }
        issue = nil
        defaults.set(session.ownerID, forKey: Self.deletionReturnKey)
        return session.ownerID
    }

    func stagingDeletionPageFailed(for ownerID: String) {
        guard let session = activeSession, session.ownerID == ownerID, pendingDeletionReturn(for: session) else { return }
        clearDeletionReturn(for: ownerID)
        issue = .deletionPageUnavailable
    }

    func pilotDeletionPage(inTamil: Bool) -> URL? {
        guard !isBusy, let user = activeSession, PhoneAuthClient.indianPhoneNumber(user.phone) != nil,
              let pilotDeletionWebOrigin,
              var url = URLComponents(url: pilotDeletionWebOrigin, resolvingAgainstBaseURL: false) else { return nil }
        url.path = "/account/delete"
        url.fragment = inTamil ? "ta" : nil
        return url.url
    }

    func pilotDeletionPageFailed(for ownerID: String) {
        guard activeSession?.ownerID == ownerID, pilotDeletionWebOrigin != nil else { return }
        issue = .deletionPageUnavailable
    }

    func requestCode(for input: String) async {
        guard !isBusy, loadSavedSession(), session == nil else { return }
        guard let phone = PhoneAuthClient.indianPhoneNumber(input) else {
            issue = .invalidPhone
            return
        }

        isBusy = true
        issue = nil
        defer { isBusy = false }
        do {
            try await client.requestCode(for: phone)
            pendingPhone = phone
        } catch {
            issue = userIssue(for: error, fallback: .sendFailed)
        }
    }

    func verify(_ code: String) async {
        guard !isBusy, session == nil, let pendingPhone else { return }
        guard PhoneAuthClient.isValidCode(code) else {
            issue = .invalidCode
            return
        }

        isBusy = true
        issue = nil
        defer { isBusy = false }
        do {
            let verified = try await client.verifyCode(code, for: pendingPhone)
            await acceptSession(verified)
        } catch {
            issue = userIssue(for: error, fallback: .verifyFailed)
        }
    }

    func signInWithStagingEmail(_ input: String, password: String) async {
        guard allowsStagingEmailSignIn, !isBusy, loadSavedSession(), session == nil else { return }
        let email = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !password.isEmpty else {
            issue = .missingStagingCredentials
            return
        }

        isBusy = true
        issue = nil
        defer { isBusy = false }
        do {
            let verified = try await client.signInWithStagingEmail(email, password: password)
            await acceptSession(verified)
        } catch {
            issue = userIssue(for: error, fallback: .stagingSignInFailed)
        }
    }

    func editNumber() {
        guard !isBusy else { return }
        pendingPhone = nil
        issue = nil
    }

    func signOut() async {
        guard !isBusy, let session else { return }
        isBusy = true
        issue = nil
        defer { isBusy = false }

        do {
            try store.clear()
            clearDeletionReturn(for: session.ownerID)
            self.session = nil
            pendingPhone = nil
        } catch {
            issue = .storageFailed
            return
        }
        do {
            let current = session.needsRefresh ? try await client.refresh(session) : session
            try await client.signOut(current)
        } catch PhoneAuthClient.Failure.invalidSession {
            // An invalid refresh token cannot start another session.
        } catch {
            issue = .remoteSignOutFailed
        }
    }

    func discardSavedSession() {
        guard !isBusy, needsSessionRecovery else { return }
        do {
            try store.clear()
            if let ownerID = session?.ownerID ?? (requiresDeletionReturnCheck ? defaults.string(forKey: Self.deletionReturnKey) : nil) {
                clearDeletionReturn(for: ownerID)
            }
            session = nil
            pendingPhone = nil
            issue = nil
            loadedSession = true
        } catch {
            issue = .storageFailed
        }
    }

    private func isStagingDeletionFixture(_ session: PhoneSession) -> Bool {
        guard stagingDeletionOptIn, allowsStagingEmailSignIn, let email = session.email else { return false }
        return email.range(of: #"\Azooget-deletion-[a-f0-9]{16,32}@example\.com\z"#, options: .regularExpression) != nil
    }

    private static func approvedDeletionOrigin(_ value: String?) -> URL? {
        guard let value, let url = URLComponents(string: value), let host = url.host,
              value == "https://\(host)", host != "zoo-get.vercel.app",
              host.range(of: #"\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z"#, options: .regularExpression) != nil,
              host.range(of: #"\.(localhost|internal|local|test|invalid|example)\z"#, options: .regularExpression) == nil
        else { return nil }
        return url.url
    }

    private func pendingDeletionReturn(for session: PhoneSession) -> Bool {
        isStagingDeletionFixture(session) && defaults.string(forKey: Self.deletionReturnKey) == session.ownerID
    }

    private func clearDeletionReturn(for ownerID: String) {
        if defaults.string(forKey: Self.deletionReturnKey) == ownerID {
            defaults.removeObject(forKey: Self.deletionReturnKey)
            requiresDeletionReturnCheck = false
        }
    }

    private func loadSavedSession() -> Bool {
        if loadedSession { return true }
        do {
            let saved = try store.load()
            if saved?.email == nil || allowsStagingEmailSignIn { session = saved }
            loadedSession = true
            return true
        } catch {
            issue = .storageFailed
            return false
        }
    }

    private func acceptSession(_ verified: PhoneSession) async {
        pendingPhone = nil
        if save(verified) {
            sessionID = UUID()
            session = verified
        } else {
            try? await client.signOut(verified)
        }
    }

    private func save(_ session: PhoneSession) -> Bool {
        do {
            try store.save(session)
            return true
        } catch {
            issue = .storageFailed
            return false
        }
    }

    private func userIssue(for error: Error, fallback: Issue) -> Issue {
        switch error as? PhoneAuthClient.Failure {
        case .rateLimited: .rateLimited
        case .codeExpired: .codeExpired
        case .unavailable: .unavailable
        default: fallback
        }
    }
}
