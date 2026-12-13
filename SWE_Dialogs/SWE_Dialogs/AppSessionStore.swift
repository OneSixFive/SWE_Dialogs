import AuthenticationServices
import Combine
import Foundation
import SwiftUI

@MainActor
final class AppSessionStore: ObservableObject {
    @Published private(set) var isAuthenticated: Bool
    @Published private(set) var user: BackendUser?
    @Published var errorMessage: String?
    @Published var isSigningIn = false
    /// Mer › Kopplade konton: result line, and whether a link is running.
    @Published var linkMessage: String?
    @Published private(set) var isLinking = false
    private let appleAuthorizer = AppleIDAuthorizer()

    /// A guest account (onboarding without sign-in): progress lives on the server
    /// under a random device secret kept in the Keychain. Signing in from Mer
    /// links Apple/Google to it.
    var isGuest: Bool {
        user?.providers == ["guest"]
    }

    init() {
        #if DEBUG
        // Simulator-only design review: `-UIPreviewUser` shows the signed-in
        // UI with local seeded data and no backend session.
        if ProcessInfo.processInfo.arguments.contains("-UIPreviewUser") {
            user = BackendUser(id: 990_001, appleSub: nil, email: "preview@svenska.local")
            isAuthenticated = true
            return
        }
        #endif
        user = Self.loadCachedUser()
        isAuthenticated = KeychainStore.loadSessionToken() != nil
        if KeychainStore.loadGuestSecret() != nil, user == nil || isGuest {
            // Guest sessions expire like any other; the device secret renews them.
            isAuthenticated = isAuthenticated || user != nil
            Task {
                try? await authenticateGuest()
            }
        } else if isAuthenticated {
            Task {
                await refreshCurrentUser()
            }
        }
    }

    /// Signs in as this device's guest, creating the guest account on first use.
    func authenticateGuest() async throws {
        let secret: String
        if let stored = KeychainStore.loadGuestSecret() {
            secret = stored
        } else {
            secret = AccountSignInCrypto.randomURLSafe(byteCount: 32)
            try KeychainStore.saveGuestSecret(secret)
        }
        let response = try await BackendClient.shared.authenticateGuest(deviceSecret: secret)
        try KeychainStore.saveSessionToken(response.sessionToken)
        user = response.user
        Self.cacheUser(response.user)
        isAuthenticated = true
    }

    func handleSignInCompletion(_ result: Result<ASAuthorization, Error>, nonce: String?) {
        Task {
            await signIn(result, nonce: nonce)
        }
    }

    func signOut() {
        KeychainStore.deleteSessionToken()
        KeychainStore.deleteGuestSecret()
        // The next start on this device begins with onboarding again.
        UserDefaults.standard.removeObject(forKey: OnboardingKeys.completed)
        Walkthrough.reset()
        Self.clearCachedUser()
        user = nil
        errorMessage = nil
        linkMessage = nil
        isAuthenticated = false
    }

    func refreshCurrentUser() async {
        guard KeychainStore.loadSessionToken() != nil else {
            signOut()
            return
        }

        do {
            let currentUser = try await BackendClient.shared.currentUser()
            user = currentUser
            Self.cacheUser(currentUser)
            isAuthenticated = true
        } catch {
            if case BackendError.apiError(let status, _) = error, status == 401 {
                if KeychainStore.loadGuestSecret() != nil, isGuest, (try? await authenticateGuest()) != nil {
                    return
                }
                signOut()
            } else if user == nil {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func signIn(_ result: Result<ASAuthorization, Error>, nonce: String?) async {
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }

        do {
            let authorization = try result.get()
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                throw AppSessionError.invalidCredential
            }
            guard let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8)
            else {
                throw AppSessionError.missingIdentityToken
            }

            let response = try await BackendClient.shared.exchangeAppleToken(idToken: idToken, nonce: nonce)
            try KeychainStore.saveSessionToken(response.sessionToken)
            // A plain sign-in replaces any guest on this device (its progress stays on the server).
            KeychainStore.deleteGuestSecret()
            user = response.user
            Self.cacheUser(response.user)
            isAuthenticated = true
        } catch {
            errorMessage = error.localizedDescription
            isAuthenticated = KeychainStore.loadSessionToken() != nil
        }
    }

    func signInWithGoogle(using webSession: WebAuthenticationSession) async {
        guard !isSigningIn else { return }
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }

        do {
            let proof = try await Self.googleProof(using: webSession)
            let response = try await BackendClient.shared.exchangeGoogleToken(proof)
            try KeychainStore.saveSessionToken(response.sessionToken)
            // A plain sign-in replaces any guest on this device (its progress stays on the server).
            KeychainStore.deleteGuestSecret()
            user = response.user
            Self.cacheUser(response.user)
            isAuthenticated = true
        } catch let error where AccountSignInCrypto.isCancellation(error) {
            return
        } catch {
            errorMessage = Self.message(for: error, linking: false)
        }
    }

    func linkGoogle(using webSession: WebAuthenticationSession) async {
        await link(provider: "Google") {
            try await BackendClient.shared.linkGoogle(Self.googleProof(using: webSession))
        }
    }

    func linkApple() async {
        await link(provider: "Apple") { [appleAuthorizer] in
            let nonce = AccountSignInCrypto.randomURLSafe(byteCount: 32)
            let authorization = try await appleAuthorizer.authorize(hashedNonce: AccountSignInCrypto.sha256Hex(nonce))
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                throw AppSessionError.invalidCredential
            }
            guard let tokenData = credential.identityToken, let idToken = String(data: tokenData, encoding: .utf8) else {
                throw AppSessionError.missingIdentityToken
            }
            return try await BackendClient.shared.linkApple(idToken: idToken, nonce: nonce)
        }
    }

    private func link(provider: String, _ action: () async throws -> BackendLinkResponse) async {
        guard !isLinking else { return }
        isLinking = true
        linkMessage = nil
        defer { isLinking = false }

        do {
            let wasGuest = isGuest
            let response = try await action()
            if let token = response.sessionToken {
                // The guest is now signed in with Apple/Google; the device secret is no longer needed.
                try KeychainStore.saveSessionToken(token)
                KeychainStore.deleteGuestSecret()
            }
            user = response.user
            Self.cacheUser(response.user)
            switch response.outcome {
            case "switched":
                linkMessage = "Du är inloggad på ditt befintliga konto."
            case "already_linked":
                linkMessage = "\(provider) var redan kopplat."
            default:
                linkMessage = wasGuest ? "Du är inloggad med \(provider)." : "\(provider) är kopplat."
            }
        } catch let error where AccountSignInCrypto.isCancellation(error) {
            return
        } catch {
            if case BackendError.apiError(401, _) = error {
                signOut()
                return
            }
            linkMessage = Self.message(for: error, linking: true)
        }
    }

    private static func googleProof(using webSession: WebAuthenticationSession) async throws -> GoogleAuthProof {
        let verifier = AccountSignInCrypto.randomURLSafe(byteCount: 32)
        let state = try await BackendClient.shared.startGoogleAuth(verifierHash: AccountSignInCrypto.sha256Hex(verifier))
        let idToken = try await GoogleSignInFlow.idToken(nonce: state, session: webSession)
        return GoogleAuthProof(state: state, verifier: verifier, idToken: idToken)
    }

    private static func message(for error: Error, linking: Bool) -> String {
        let noun = linking ? "Kopplingen" : "Inloggningen"
        if case BackendError.apiError(let status, let detail) = error {
            switch status {
            case 409: return detail
            case 401: return "\(noun) kunde inte verifieras. Försök igen."
            case 404, 503: return "\(noun) är inte tillgänglig just nu."
            default: break
            }
        }
        return "\(noun) misslyckades. Försök igen."
    }

    private static let cachedUserKey = "svenska_backend_user"

    private static func cacheUser(_ user: BackendUser) {
        guard let data = try? JSONEncoder().encode(user) else { return }
        UserDefaults.standard.set(data, forKey: cachedUserKey)
    }

    private static func loadCachedUser() -> BackendUser? {
        guard let data = UserDefaults.standard.data(forKey: cachedUserKey) else { return nil }
        return try? JSONDecoder().decode(BackendUser.self, from: data)
    }

    private static func clearCachedUser() {
        UserDefaults.standard.removeObject(forKey: cachedUserKey)
    }
}

enum AppSessionError: LocalizedError {
    case invalidCredential
    case missingIdentityToken

    var errorDescription: String? {
        switch self {
        case .invalidCredential:
            return "Apple did not return a usable credential."
        case .missingIdentityToken:
            return "Apple did not return an identity token."
        }
    }
}
