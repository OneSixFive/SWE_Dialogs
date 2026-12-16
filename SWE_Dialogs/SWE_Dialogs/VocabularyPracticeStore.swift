import Combine
import Foundation
import UIKit

@MainActor
final class VocabularyPracticeStore: ObservableObject {
    @Published private(set) var practices: [VocabularyPracticeSummary] = []
    @Published private(set) var sessions: [String: VocabularyPractice] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var isGenerating = false
    @Published var errorMessage: String?

    private var configuredUserID: Int?

    func configure(userID: Int?) {
        guard configuredUserID != userID else { return }
        configuredUserID = userID
        practices = []
        sessions = [:]
        errorMessage = nil
        guard userID != nil else { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard configuredUserID != nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let bgToken = BackgroundTaskGuard.begin(named: "RefreshVocabularyPractices")
        defer { bgToken.end() }
        do {
            practices = try await BackendClient.shared.vocabularyPractices()
            errorMessage = nil
        } catch {
            let wasBackgrounded = UIApplication.shared.applicationState != .active
            if !BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            ) {
                errorMessage = error.localizedDescription
            }
        }
    }

    func generate() async -> VocabularyPractice? {
        guard configuredUserID != nil, !isGenerating else { return nil }
        isGenerating = true
        errorMessage = nil
        defer { isGenerating = false }
        let bgToken = BackgroundTaskGuard.begin(named: "GenerateVocabularyPractice")
        defer { bgToken.end() }
        do {
            let practice = try await BackendClient.shared.createVocabularyPractice()
            update(practice)
            return practice
        } catch {
            let wasBackgrounded = UIApplication.shared.applicationState != .active
            if !BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            ) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    func load(id: String, forceRefresh: Bool = false) async -> VocabularyPractice? {
        if !forceRefresh, let session = sessions[id] { return session }
        let bgToken = BackgroundTaskGuard.begin(named: "LoadVocabularyPractice")
        defer { bgToken.end() }
        do {
            let practice = try await BackendClient.shared.vocabularyPractice(id: id)
            update(practice)
            errorMessage = nil
            return practice
        } catch {
            let wasBackgrounded = UIApplication.shared.applicationState != .active
            if !BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            ) {
                errorMessage = error.localizedDescription
            }
            return sessions[id]
        }
    }

    func send(
        id: String,
        message: String,
        translationLookup: TranslationLookupMetadata? = nil
    ) async -> VocabularyPractice? {
        let previousSession = sessions[id]
        let previousCount = previousSession?.messages.count ?? 0
        appendOptimisticUserMessage(practiceID: id, message: message)
        let bgToken = BackgroundTaskGuard.begin(named: "SendVocabularyPracticeMessage")
        defer { bgToken.end() }
        do {
            let practice = try await BackendClient.shared.sendVocabularyPracticeMessage(
                id: id,
                message: message,
                translationLookup: translationLookup
            )
            update(practice)
            errorMessage = nil
            return practice
        } catch {
            // In ASGI 2.3 the server may already have committed the reply even if the socket dropped.
            if let refreshed = try? await BackendClient.shared.vocabularyPractice(id: id) {
                update(refreshed)
                if refreshed.messages.count > previousCount {
                    errorMessage = nil
                    return refreshed
                }
            } else if let previousSession {
                sessions[id] = previousSession
            }
            let wasBackgrounded = UIApplication.shared.applicationState != .active
            if !BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            ) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    func advance(id: String) async -> VocabularyPractice? {
        let bgToken = BackgroundTaskGuard.begin(named: "AdvanceVocabularyPractice")
        defer { bgToken.end() }
        do {
            let practice = try await BackendClient.shared.advanceVocabularyPractice(id: id)
            update(practice)
            errorMessage = nil
            return practice
        } catch {
            if let refreshed = try? await BackendClient.shared.vocabularyPractice(id: id) {
                update(refreshed)
            }
            let wasBackgrounded = UIApplication.shared.applicationState != .active
            if !BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: wasBackgrounded
            ) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    func abandon(id: String) async -> VocabularyPractice? {
        let bgToken = BackgroundTaskGuard.begin(named: "AbandonVocabularyPractice")
        defer { bgToken.end() }
        do {
            let practice = try await BackendClient.shared.abandonVocabularyPractice(id: id)
            update(practice)
            errorMessage = nil
            return practice
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func session(id: String) -> VocabularyPractice? {
        sessions[id]
    }

    private func update(_ practice: VocabularyPractice) {
        sessions[practice.id] = practice
        if let index = practices.firstIndex(where: { $0.id == practice.id }) {
            practices[index] = practice.summary
        } else {
            practices.insert(practice.summary, at: 0)
        }
        practices.sort { $0.createdAt > $1.createdAt }
    }

    private func appendOptimisticUserMessage(practiceID: String, message: String) {
        guard let practice = sessions[practiceID] else { return }
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else { return }

        let userMessage = VocabularyPracticeMessage(
            id: UUID(),
            role: .user,
            content: trimmedMessage,
            createdAt: Date()
        )
        let updatedPractice = VocabularyPractice(
            id: practice.id,
            courseLevel: practice.courseLevel,
            stageNumber: practice.stageNumber,
            status: practice.status,
            currentQuestionIndex: practice.currentQuestionIndex,
            answeredCount: practice.answeredCount,
            createdAt: practice.createdAt,
            updatedAt: practice.updatedAt,
            completedAt: practice.completedAt,
            progressCutoffAbsoluteDay: practice.progressCutoffAbsoluteDay,
            quiz: practice.quiz,
            state: practice.state,
            messages: practice.messages + [userMessage]
        )

        sessions[practiceID] = updatedPractice
    }
}
