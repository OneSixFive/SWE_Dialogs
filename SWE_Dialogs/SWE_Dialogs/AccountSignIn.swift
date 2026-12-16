import AuthenticationServices
import CryptoKit
import Foundation
import SwiftUI
import UIKit

/// Google sign-in without the Google SDK: OAuth code flow with PKCE in a web
/// authentication session, using the iOS client (no client secret). The
/// backend's one-time state goes into the id_token as its nonce, exactly like
/// the Android flow, so `/auth/google` and `/me/identities/google` verify it.
enum GoogleSignInFlow {
    static var isAvailable: Bool { !BackendConfig.googleIOSClientID.isEmpty }

    /// "123-abc.apps.googleusercontent.com" -> "com.googleusercontent.apps.123-abc"
    private static var callbackScheme: String {
        BackendConfig.googleIOSClientID.split(separator: ".").reversed().joined(separator: ".")
    }

    static func idToken(nonce: String, session: WebAuthenticationSession) async throws -> String {
        let clientID = BackendConfig.googleIOSClientID
        let redirectURI = "\(callbackScheme):/oauth2redirect"
        let verifier = AccountSignInCrypto.randomURLSafe(byteCount: 32)
        let challenge = AccountSignInCrypto.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = AccountSignInCrypto.randomURLSafe(byteCount: 16)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]
        guard let authorizeURL = components.url else { throw AccountSignInError.failed }

        let callback = try await session.authenticate(using: authorizeURL, callbackURLScheme: callbackScheme)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value
        else {
            throw AccountSignInError.failed
        }

        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody([
            ("code", code),
            ("client_id", clientID),
            ("code_verifier", verifier),
            ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"),
        ])
        let (data, response) = try await BackgroundTaskGuard.run(named: "GoogleOAuthTokenExchange") {
            try await URLSession.shared.data(for: request)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let token = try? JSONDecoder().decode(GoogleTokenResponse.self, from: data)
        else {
            throw AccountSignInError.failed
        }
        return token.idToken
    }

    private static func formBody(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8) ?? Data()
    }

    private struct GoogleTokenResponse: Decodable {
        let idToken: String

        enum CodingKeys: String, CodingKey {
            case idToken = "id_token"
        }
    }
}

/// Sign in with Apple from a plain button (used for linking in Mer, where the
/// system Apple button would not fit the panel).
final class AppleIDAuthorizer: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Error>?

    func authorize(hashedNonce: String) async throws -> ASAuthorization {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.email]
        request.nonce = hashedNonce
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization)
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

enum AccountSignInCrypto {
    static func randomURLSafe(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "Unable to generate random bytes.")
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256Hex(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// True for the user closing the Apple sheet or the Google web page.
    static func isCancellation(_ error: Error) -> Bool {
        if let error = error as? ASAuthorizationError, error.code == .canceled { return true }
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { return true }
        return error is CancellationError
    }
}

enum AccountSignInError: LocalizedError {
    case failed

    var errorDescription: String? { "Inloggningen misslyckades. Försök igen." }
}
