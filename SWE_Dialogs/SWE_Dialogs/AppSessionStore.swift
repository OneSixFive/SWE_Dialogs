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
        if isAuthenticated {
            Task {
                await refreshCurrentUser()
            }
        }
    }

    func handleSignInCompletion(_ result: Result<ASAuthorization, Error>, nonce: String?) {
        Task {
            await signIn(result, nonce: nonce)
        }
    }

    func signOut() {
        KeychainStore.deleteSessionToken()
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
            let response = try await action()
            user = response.user
            Self.cacheUser(response.user)
            linkMessage = response.outcome == "already_linked" ? "\(provider) var redan kopplat." : "\(provider) är kopplat."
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
