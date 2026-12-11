import Foundation
import Observation

@MainActor
@Observable
final class PhoneAccountModel {
    enum Issue: Equatable {
        case invalidPhone, invalidCode, rateLimited, unavailable, codeExpired
        case sendFailed, verifyFailed, restoreFailed, storageFailed, remoteSignOutFailed
        case missingStagingCredentials, stagingSignInFailed
    }

    private let client: PhoneAuthClient
    private let store: PhoneSessionStore
    private var loadedSession = false
    private(set) var session: PhoneSession?
    private(set) var sessionID = UUID()
    private(set) var pendingPhone: String?
    private(set) var issue: Issue?
    private(set) var isBusy = false
    private(set) var didRestoreSession = false
    private(set) var isRestoringSession = false
    var allowsStagingEmailSignIn: Bool { client.allowsStagingEmailSignIn }
    var needsSessionRecovery: Bool {
        (!loadedSession && issue == .storageFailed) || (session != nil && activeSession == nil)
    }
    var activeSession: PhoneSession? {
        guard let session, session.expiresAt > .now else { return nil }
        return session
    }

    init(client: PhoneAuthClient, store: PhoneSessionStore? = nil) {
        self.client = client
        self.store = store ?? PhoneSessionStore(baseURL: client.baseURL)
    }

    func restoreSession() async {
        guard !isBusy else { return }
        defer { didRestoreSession = true }
        guard loadSavedSession(), let session, session.needsRefresh else { return }
        isRestoringSession = true
        isBusy = true
        issue = nil
        defer {
            isRestoringSession = false
            isBusy = false
        }

        do {
            let updated = try await client.refresh(session)
            if save(updated) { self.session = updated }
        } catch PhoneAuthClient.Failure.invalidSession {
            self.session = nil
            do {
                try store.clear()
                issue = .restoreFailed
            } catch {
                issue = .storageFailed
            }
        } catch {
            issue = .restoreFailed
        }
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
            session = nil
            pendingPhone = nil
            issue = nil
            loadedSession = true
        } catch {
            issue = .storageFailed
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
