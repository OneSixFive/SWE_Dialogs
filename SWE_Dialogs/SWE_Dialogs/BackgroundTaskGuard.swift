import Foundation
import UIKit

/// Safe single-use wrapper around `UIApplication.beginBackgroundTask` / `endBackgroundTask`
/// so short in-flight HTTP calls can finish when the learner briefly switches apps.
nonisolated final class BackgroundExecutionToken: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var expired = false
    private let onExpire: (@Sendable () -> Void)?

    init(name: String, onExpire: (@Sendable () -> Void)? = nil) {
        self.onExpire = onExpire
        let beginBlock = {
            MainActor.assumeIsolated {
                self.identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                    self?.handleExpiration()
                }
            }
        }
        if Thread.isMainThread {
            beginBlock()
        } else {
            DispatchQueue.main.sync(execute: beginBlock)
        }
    }

    var didExpire: Bool {
        lock.lock()
        defer { lock.unlock() }
        return expired
    }

    func end() {
        let taskID: UIBackgroundTaskIdentifier = {
            lock.lock()
            defer { lock.unlock() }
            let current = identifier
            identifier = .invalid
            return current
        }()
        guard taskID != .invalid else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                UIApplication.shared.endBackgroundTask(taskID)
            }
        } else {
            DispatchQueue.main.async {
                UIApplication.shared.endBackgroundTask(taskID)
            }
        }
    }

    private func handleExpiration() {
        lock.lock()
        expired = true
        let callback = onExpire
        lock.unlock()
        callback?()
        end()
    }

    deinit {
        end()
    }
}

enum BackgroundTaskGuard {
    nonisolated static func begin(
        named name: String,
        onExpire: (@Sendable () -> Void)? = nil
    ) -> BackgroundExecutionToken {
        BackgroundExecutionToken(name: name, onExpire: onExpire)
    }

    static func run<T>(
        named name: String,
        onExpire: (@Sendable () -> Void)? = nil,
        operation: () async throws -> T
    ) async rethrows -> T {
        let token = BackgroundExecutionToken(name: name, onExpire: onExpire)
        defer { token.end() }
        return try await operation()
    }

    /// Returns true when a network error matches an iOS background socket suspension / drop.
    nonisolated static func isTransientSuspensionNetworkError(
        _ error: Error,
        token: BackgroundExecutionToken? = nil,
        wasBackgrounded: Bool
    ) -> Bool {
        if token?.didExpire == true {
            return true
        }
        guard wasBackgrounded else { return false }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .networkConnectionLost,
                 .notConnectedToInternet,
                 .timedOut,
                 .cannotConnectToHost,
                 .cannotFindHost,
                 .dataNotAllowed,
                 .internationalRoamingOff,
                 .callIsActive:
                return true
            default:
                break
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            // 53 = ECONNABORTED (iOS suspended socket), 54 = ECONNRESET, 57 = ENOTCONN, 60 = ETIMEDOUT
            if [53, 54, 57, 60].contains(nsError.code) {
                return true
            }
        }
        if nsError.domain == NSURLErrorDomain {
            let code = URLError.Code(rawValue: nsError.code)
            if [.networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost].contains(code) {
                return true
            }
        }
        return false
    }
}
