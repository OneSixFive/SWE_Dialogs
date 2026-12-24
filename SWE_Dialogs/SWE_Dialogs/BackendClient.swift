import Foundation

protocol LessonSessionUploading {
    func lessonSession(lessonID: String) async throws -> BackendLessonSession

    func upsertLessonSession(
        lessonID: String,
        state: LessonState,
        generatedLesson: GeneratedLesson?,
        messages: [LessonChatMessage],
        baseServerUpdatedAt: String?,
        resetGeneration: Bool
    ) async throws -> BackendLessonSession

    func uploadLessonAudio(lessonID: String, data: Data) async throws
    func lessonAudio(lessonID: String) async throws -> Data
}

final class BackendClient {
    static let shared = BackendClient()

    private let baseURL: URL
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(baseURL: URL = BackendConfig.baseURL) {
        self.baseURL = baseURL

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: configuration)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(Self.decodeDate)
        self.decoder = decoder
    }

    func exchangeAppleToken(idToken: String, nonce: String?) async throws -> BackendAuthResponse {
        let request = AppleAuthRequest(idToken: idToken, nonce: nonce)
        return try await sendJSON(path: "/auth/apple", body: request, requiresAuth: false)
    }

    /// One-time state + nonce for a Google sign-in (shared with Android, hence the path).
    func startGoogleAuth(verifierHash: String) async throws -> String {
        let response: AuthStartResponse = try await sendJSON(
            path: "/auth/android/start",
            body: AuthStartRequest(provider: "google", verifierHash: verifierHash),
            requiresAuth: false
        )
        return response.state
    }

    func exchangeGoogleToken(_ proof: GoogleAuthProof) async throws -> BackendAuthResponse {
        try await sendJSON(path: "/auth/google", body: proof, requiresAuth: false)
    }

    func linkGoogle(_ proof: GoogleAuthProof) async throws -> BackendLinkResponse {
        try await sendJSON(path: "/me/identities/google", body: proof, requiresAuth: true)
    }

    func linkApple(idToken: String, nonce: String?) async throws -> BackendLinkResponse {
        try await sendJSON(path: "/me/identities/apple", body: AppleAuthRequest(idToken: idToken, nonce: nonce), requiresAuth: true)
    }

    func authenticateGuest(deviceSecret: String) async throws -> BackendAuthResponse {
        try await sendJSON(path: "/auth/guest", body: GuestAuthRequest(deviceSecret: deviceSecret), requiresAuth: false)
    }

    func startPlacement(recommendationOnly: Bool) async throws -> PlacementResponse {
        try await sendJSON(
            path: "/me/placement",
            method: "POST",
            queryItems: recommendationOnly ? [URLQueryItem(name: "recommendation_only", value: "true")] : [],
            requiresAuth: true
        )
    }

    func placementStatus(assessmentID: String) async throws -> PlacementResponse {
        try await sendJSON(
            path: "/me/placement/\(assessmentID)",
            queryItems: [],
            requiresAuth: true
        )
    }

    func answerPlacement(assessmentID: String, questionNumber: Int, answer: String, skipped: Bool) async throws -> PlacementResponse {
        try await sendJSON(
            path: "/me/placement/\(assessmentID)/answers",
            body: PlacementAnswerRequest(questionNumber: questionNumber, answer: answer, skipped: skipped),
            requiresAuth: true
        )
    }

    func applyPlacement(assessmentID: String) async throws -> PlacementApplyResponse {
        try await sendJSON(path: "/me/placement/\(assessmentID)/apply", method: "POST", requiresAuth: true)
    }

    func currentUser() async throws -> BackendUser {
        try await sendJSON(path: "/me", queryItems: [], requiresAuth: true)
    }

    func lessonSessions(summaryOnly: Bool) async throws -> [BackendLessonSession] {
        let response: BackendLessonSessionsResponse = try await sendJSON(
            path: "/me/lesson-sessions",
            queryItems: [
                URLQueryItem(name: "summary_only", value: summaryOnly ? "true" : "false")
            ],
            requiresAuth: true
        )
        return response.sessions
    }

    func lessonSession(lessonID: String) async throws -> BackendLessonSession {
        try await sendJSON(
            path: "/me/lesson-sessions/\(lessonID)",
            queryItems: [],
            requiresAuth: true
        )
    }

    /// How long opening a lesson waits for the server before offering "Försök igen".
    private static let lessonOpenTimeout: TimeInterval = 8

    /// The learner's own server session while opening a lesson; nil when there is none.
    func lessonSessionForOpening(lessonID: String) async throws -> BackendLessonSession? {
        do {
            let data = try await sendData(
                path: "/me/lesson-sessions/\(lessonID)",
                method: "GET",
                queryItems: [],
                bodyData: nil,
                requiresAuth: true,
                timeout: Self.lessonOpenTimeout
            )
            return try decoder.decode(BackendLessonSession.self, from: data)
        } catch BackendError.apiError(status: 404, message: _) {
            return nil
        }
    }

    /// Returns nil when the server answers 304 for `etag`.
    func curriculum(etag: String?) async throws -> BackendCurriculumDownload? {
        try await cachedDocument(path: "/curriculum", etag: etag)
    }

    /// Returns nil when the server answers 304 for `etag`.
    func readyLessons(etag: String?) async throws -> BackendCurriculumDownload? {
        try await cachedDocument(path: "/lessons/ready", etag: etag)
    }

    func decodeReadyLessons(from data: Data) throws -> ReadyLessonList {
        try decoder.decode(ReadyLessonList.self, from: data)
    }

    private func cachedDocument(path: String, etag: String?) async throws -> BackendCurriculumDownload? {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "GET"
        // The app keeps the document and its ETag itself.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        try applyAuthentication(to: &request)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.invalidResponse
        }
        if http.statusCode == 304 {
            return nil
        }
        guard (200...299).contains(http.statusCode) else {
            throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: data))
        }
        return BackendCurriculumDownload(data: data, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    func syncCompletedLessonProgress(lessonIDs: [String]) async throws -> BackendLessonProgressSyncResponse {
        try await sendJSON(
            path: "/me/lesson-progress/sync",
            body: LessonProgressSyncRequest(completedLessonIDs: lessonIDs),
            requiresAuth: true
        )
    }

    func markLessonsCompleted(lessonIDs: [String]) async throws -> BackendLessonProgressSyncResponse {
        try await sendJSON(
            path: "/me/lesson-progress/mark-completed",
            body: LessonProgressSyncRequest(completedLessonIDs: lessonIDs),
            requiresAuth: true
        )
    }

    func resetCompletedLessons() async throws -> BackendLessonProgressResetResponse {
        try await sendJSON(
            path: "/me/lesson-progress/reset-completed",
            body: EmptyRequestBody(),
            requiresAuth: true
        )
    }

    func uploadLessonAudio(lessonID: String, data: Data) async throws {
        _ = try await sendData(
            path: "/me/lesson-sessions/\(lessonID)/audio",
            method: "PUT",
            queryItems: [],
            bodyData: data,
            contentType: "audio/wav",
            requiresAuth: true
        )
    }

    func lessonAudio(lessonID: String) async throws -> Data {
        try await sendData(
            path: "/me/lesson-sessions/\(lessonID)/audio",
            method: "GET",
            queryItems: [],
            bodyData: nil,
            requiresAuth: true
        )
    }

    func lessonAudioStatus(lessonID: String) async throws -> BackendLessonAudioStatus {
        try await sendJSON(
            path: "/me/lesson-sessions/\(lessonID)/audio/status",
            queryItems: [],
            requiresAuth: true
        )
    }

    func requestLessonAudio(lessonID: String) async throws -> BackendLessonAudioStatus {
        try await sendJSON(
            path: "/me/lesson-sessions/\(lessonID)/audio/generate",
            method: "POST",
            requiresAuth: true
        )
    }

    func lessonAudio(lessonID: String, expectedContentHash: String) async throws -> BackendLessonAudioDownload {
        var url = baseURL.appending(path: "/me/lesson-sessions/\(lessonID)/audio")
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "expected_content_hash", value: expectedContentHash)]
            url = components.url ?? url
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        guard let token = KeychainStore.loadSessionToken(), !token.isEmpty else {
            throw BackendError.missingSession
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: data))
        }
        guard let responseHash = http.value(forHTTPHeaderField: "X-Lesson-Audio-Content-Hash"),
              responseHash == expectedContentHash else {
            throw BackendError.apiError(status: 409, message: "Lesson audio generation changed.")
        }
        return BackendLessonAudioDownload(
            data: data,
            contentHash: responseHash,
            etag: http.value(forHTTPHeaderField: "ETag")
        )
    }

    func upsertLessonSession(
        lessonID: String,
        state: LessonState,
        generatedLesson: GeneratedLesson?,
        messages: [LessonChatMessage],
        baseServerUpdatedAt: String?,
        resetGeneration: Bool
    ) async throws -> BackendLessonSession {
        let request = LessonSessionUpsertRequest(
            state: state,
            generatedLesson: generatedLesson,
            messages: messages,
            clientUpdatedAt: state.updatedAt,
            baseServerUpdatedAt: baseServerUpdatedAt,
            resetGeneration: resetGeneration,
            lessonArtifactID: generatedLesson?.artifactID
        )
        return try await sendJSON(
            path: "/me/lesson-sessions/\(lessonID)",
            method: "PUT",
            body: request,
            requiresAuth: true
        )
    }

    func loadingEstimates() async throws -> LoadingEstimates {
        try await sendJSON(path: "/me/loading-estimates", queryItems: [], requiresAuth: true)
    }

    func startSpeakingSession(lessonID: String) async throws -> SpeakingSessionStart {
        let url = baseURL.appending(path: "/me/lesson-sessions/\(lessonID)/speaking/sessions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        try applyAuthentication(to: &request)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: data))
        }
        do {
            return try decoder.decode(SpeakingSessionStart.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    /// Whether the lesson's speaking plan has already been written by the creator model.
    func speakingPlanStatus(lessonID: String) async throws -> SpeakingPlanStatus {
        try await sendJSON(
            path: "/me/lesson-sessions/\(lessonID)/speaking/plan",
            queryItems: [],
            requiresAuth: true
        )
    }

    /// Drops the lesson's stored speaking plan and has the server write a new one; the next start waits for it.
    func regenerateSpeakingPlan(lessonID: String) async throws {
        let url = baseURL.appending(path: "/me/lesson-sessions/\(lessonID)/speaking/plan/regenerate")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        try applyAuthentication(to: &request)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: data))
        }
    }

    /// Sends one learner recording (or nil for the tutor's opening) and streams the tutor's reply.
    func speakingTurnEvents(
        lessonID: String,
        sessionID: String,
        audio: Data?,
        clientTurnID: String? = nil
    ) -> AsyncThrowingStream<SpeakingTurnEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let url = baseURL.appending(
                        path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)/turns"
                    )
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    // The opening may wait for the lesson's speaking plan to be prepared first.
                    request.timeoutInterval = audio == nil ? 90 : 60
                    if let audio {
                        request.httpBody = audio
                        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
                    }
                    if let clientTurnID, !clientTurnID.isEmpty {
                        request.setValue(clientTurnID, forHTTPHeaderField: "X-Speaking-Turn-Id")
                    }
                    try applyAuthentication(to: &request)

                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw BackendError.invalidResponse
                    }
                    guard (200...299).contains(http.statusCode) else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 16_384 { break }
                        }
                        throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: body))
                    }
                    for try await line in bytes.lines where !line.isEmpty {
                        continuation.yield(try SpeakingTurnEvent(line: line))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Snapshot of a live or recently completed Speaking session for foreground recovery.
    func speakingSessionStatus(lessonID: String, sessionID: String) async throws -> SpeakingSessionStatus {
        try await sendJSON(
            path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)",
            queryItems: [],
            requiresAuth: true
        )
    }

    /// Attaches to an in-flight turn or replays the latest committed tutor turn (empty stream on 204).
    func speakingLatestTurnEvents(
        lessonID: String,
        sessionID: String
    ) -> AsyncThrowingStream<SpeakingTurnEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let url = baseURL.appending(
                        path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)/turns/latest"
                    )
                    var request = URLRequest(url: url)
                    request.httpMethod = "GET"
                    request.timeoutInterval = 90
                    try applyAuthentication(to: &request)

                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw BackendError.invalidResponse
                    }
                    if http.statusCode == 204 {
                        continuation.finish()
                        return
                    }
                    guard (200...299).contains(http.statusCode) else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 16_384 { break }
                        }
                        throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: body))
                    }
                    for try await line in bytes.lines where !line.isEmpty {
                        continuation.yield(try SpeakingTurnEvent(line: line))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The Replier: a reply the learner could give to the tutor's latest line.
    func speakingReplyHint(lessonID: String, sessionID: String) async throws -> String {
        let data = try await sendData(
            path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)/reply-hint",
            method: "POST",
            queryItems: [],
            bodyData: nil,
            requiresAuth: true
        )
        do {
            return try decoder.decode(SpeakingReplyHint.self, from: data).reply
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    /// English translation of the tutor's latest line, with the line it translates.
    func speakingTutorTranslation(lessonID: String, sessionID: String) async throws -> SpeakingTutorTranslation {
        let data = try await sendData(
            path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)/translation",
            method: "GET",
            queryItems: [],
            bodyData: nil,
            requiresAuth: true
        )
        do {
            return try decoder.decode(SpeakingTutorTranslation.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    /// English translation of the Replier's suggested reply for the current turn.
    func speakingReplyHintTranslation(lessonID: String, sessionID: String) async throws -> SpeakingTutorTranslation {
        let data = try await sendData(
            path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)/reply-hint/translation",
            method: "GET",
            queryItems: [],
            bodyData: nil,
            requiresAuth: true
        )
        do {
            return try decoder.decode(SpeakingTutorTranslation.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    /// Line-by-line English translation of a lesson's generated dialogue.
    func lessonDialogueTranslation(
        lessonID: String,
        artifactID: String?
    ) async throws -> LessonDialogueTranslation {
        var queryItems: [URLQueryItem] = []
        if let artifactID, !artifactID.isEmpty {
            queryItems.append(URLQueryItem(name: "artifact_id", value: artifactID))
        }
        let data = try await sendData(
            path: "/me/lesson-sessions/\(lessonID)/dialogue-translation",
            method: "GET",
            queryItems: queryItems,
            bodyData: nil,
            requiresAuth: true
        )
        do {
            return try decoder.decode(LessonDialogueTranslation.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    func endSpeakingSession(lessonID: String, sessionID: String) async {
        await BackgroundTaskGuard.run(named: "EndSpeakingSession") {
            let url = baseURL.appending(path: "/me/lesson-sessions/\(lessonID)/speaking/sessions/\(sessionID)")
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            request.timeoutInterval = 10
            do {
                try applyAuthentication(to: &request)
                _ = try await session.data(for: request)
            } catch {
                // The server session also expires at the hard practice timeout.
            }
        }
    }

    func generateLesson(
        payload: LessonPayload,
        model: String,
        reasoningEffort: String,
        privateAlternative: Bool = false,
        requestAudio: Bool = true
    ) async throws -> GeneratedLesson {
        _ = model
        _ = reasoningEffort
        let request = LessonArtifactResolveRequest(
            lessonID: payload.id,
            mode: privateAlternative ? "private" : "shared",
            requestAudio: requestAudio
        )
        var response: BackendLessonArtifactResolveResponse = try await sendJSON(
            path: "/lessons/artifacts/resolve",
            body: request,
            requiresAuth: true
        )
        for _ in 0..<180 {
            if let lesson = response.artifact?.generatedLesson {
                return lesson
            }
            guard let jobID = response.jobID else { throw BackendError.invalidResponse }
            try await Task.sleep(nanoseconds: UInt64(max(response.retryAfterSeconds ?? 1, 1)) * 1_000_000_000)
            response = try await sendJSON(
                path: "/lessons/artifacts/jobs/\(jobID)",
                queryItems: [],
                requiresAuth: true
            )
            if response.status == "failed" {
                throw BackendError.apiError(status: 502, message: "Lesson generation failed.")
            }
        }
        throw BackendError.apiError(status: 504, message: "Lesson generation timed out.")
    }

    /// The shared lesson someone already generated, without generating one (free).
    /// Nil when none exists yet; `audioReady` says whether its audio is ready too.
    func cachedSharedLesson(payload: LessonPayload) async throws -> (lesson: GeneratedLesson, audioReady: Bool)? {
        var request = LessonArtifactResolveRequest(lessonID: payload.id, mode: "shared", requestAudio: false)
        request.onlyIfCached = true
        let data = try await sendData(
            path: "/lessons/artifacts/resolve",
            body: request,
            requiresAuth: true,
            timeout: Self.lessonOpenTimeout
        )
        let response = try decoder.decode(BackendLessonArtifactResolveResponse.self, from: data)
        guard let lesson = response.artifact?.generatedLesson else { return nil }
        return (lesson, response.audio?.status == "ready")
    }

    func regenerateLesson(
        payload: LessonPayload,
        operationKey: String,
        baseServerUpdatedAt: String
    ) async throws -> BackendLessonRegenerationResponse {
        let request = LessonRegenerationRequest(
            operationKey: operationKey,
            baseServerUpdatedAt: baseServerUpdatedAt
        )
        for _ in 0..<180 {
            let response: BackendLessonRegenerationResponse = try await sendJSON(
                path: "/me/lesson-sessions/\(payload.id)/regenerate",
                body: request,
                requiresAuth: true
            )
            if response.status == "succeeded",
               response.artifact != nil,
               response.session != nil {
                return response
            }
            guard response.status == "running" else {
                throw BackendError.apiError(status: 502, message: "Lesson regeneration failed.")
            }
            try await Task.sleep(
                nanoseconds: UInt64(max(response.retryAfterSeconds ?? 1, 1)) * 1_000_000_000
            )
        }
        throw BackendError.apiError(status: 504, message: "Lesson regeneration timed out.")
    }

    func sendLessonMessage(
        payload: LessonPayload,
        generatedLesson: GeneratedLesson,
        state: LessonState,
        chatHistory: [LessonChatMessage],
        latestUserMessage: String,
        model: String,
        reasoningEffort: String,
        translationLookup: TranslationLookupMetadata? = nil
    ) async throws -> InteractorResponse {
        let request = LessonMessageRequest(
            payload: payload,
            generatedLesson: generatedLesson,
            state: state,
            chatHistory: chatHistory,
            latestUserMessage: latestUserMessage,
            model: model,
            reasoningEffort: reasoningEffort,
            translationLookup: translationLookup
        )
        return try await sendJSON(path: "/lessons/message", body: request, requiresAuth: true)
    }

    func vocabularyPractices() async throws -> [VocabularyPracticeSummary] {
        let response: VocabularyPracticesEnvelope = try await sendJSON(
            path: "/me/vocabulary-practices",
            queryItems: [],
            requiresAuth: true
        )
        return response.practices
    }

    func vocabularyPractice(id: String) async throws -> VocabularyPractice {
        try await sendJSON(
            path: "/me/vocabulary-practices/\(id)",
            queryItems: [],
            requiresAuth: true
        )
    }

    func createVocabularyPractice() async throws -> VocabularyPractice {
        try await sendJSON(
            path: "/me/vocabulary-practices",
            method: "POST",
            requiresAuth: true
        )
    }

    func sendVocabularyPracticeMessage(
        id: String,
        message: String,
        translationLookup: TranslationLookupMetadata? = nil
    ) async throws -> VocabularyPractice {
        try await sendJSON(
            path: "/me/vocabulary-practices/\(id)/messages",
            body: VocabularyPracticeMessageRequest(
                latestUserMessage: message,
                translationLookup: translationLookup
            ),
            requiresAuth: true
        )
    }

    func advanceVocabularyPractice(id: String) async throws -> VocabularyPractice {
        try await sendJSON(
            path: "/me/vocabulary-practices/\(id)/next",
            method: "POST",
            requiresAuth: true
        )
    }

    func abandonVocabularyPractice(id: String) async throws -> VocabularyPractice {
        try await sendJSON(
            path: "/me/vocabulary-practices/\(id)/abandon",
            method: "POST",
            requiresAuth: true
        )
    }

    private func sendJSON<Response: Decodable, Body: Encodable>(
        path: String,
        body: Body,
        requiresAuth: Bool
    ) async throws -> Response {
        let data = try await sendData(path: path, method: "POST", queryItems: [], body: body, requiresAuth: requiresAuth)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    private func sendJSON<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        body: Body,
        requiresAuth: Bool
    ) async throws -> Response {
        let data = try await sendData(path: path, method: method, queryItems: [], body: body, requiresAuth: requiresAuth)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    private func sendJSON<Response: Decodable>(
        path: String,
        queryItems: [URLQueryItem],
        requiresAuth: Bool
    ) async throws -> Response {
        let data = try await sendData(path: path, method: "GET", queryItems: queryItems, bodyData: nil, requiresAuth: requiresAuth)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    private func sendJSON<Response: Decodable>(
        path: String,
        method: String,
        queryItems: [URLQueryItem] = [],
        requiresAuth: Bool
    ) async throws -> Response {
        let data = try await sendData(
            path: path,
            method: method,
            queryItems: queryItems,
            bodyData: nil,
            requiresAuth: requiresAuth
        )
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw BackendError.decodeFailed(error.localizedDescription)
        }
    }

    private func sendData<Body: Encodable>(
        path: String,
        method: String = "POST",
        queryItems: [URLQueryItem] = [],
        body: Body,
        requiresAuth: Bool,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        let bodyData = try encoder.encode(body)
        return try await sendData(
            path: path,
            method: method,
            queryItems: queryItems,
            bodyData: bodyData,
            contentType: "application/json",
            requiresAuth: requiresAuth,
            timeout: timeout
        )
    }

    private func sendData(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        bodyData: Data?,
        contentType: String? = nil,
        requiresAuth: Bool,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        var url = baseURL.appending(path: path)
        if !queryItems.isEmpty,
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = queryItems
            if let queryURL = components.url {
                url = queryURL
            }
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout {
            request.timeoutInterval = timeout
        }
        if let bodyData {
            request.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }

        if requiresAuth {
            try applyAuthentication(to: &request)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BackendError.invalidResponse
        }

        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 409,
               let conflict = try? decoder.decode(BackendLessonSessionConflictEnvelope.self, from: data) {
                throw BackendError.lessonSessionConflict(conflict.detail.current)
            }
            throw BackendError.apiError(status: http.statusCode, message: errorMessage(from: data))
        }
        return data
    }

    private func applyAuthentication(to request: inout URLRequest) throws {
        guard let token = KeychainStore.loadSessionToken(), !token.isEmpty else {
            throw BackendError.missingSession
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }

    private func errorMessage(from data: Data) -> String {
        if let envelope = try? decoder.decode(BackendErrorEnvelope.self, from: data) {
            return envelope.detail.description
        }
        return String(data: data, encoding: .utf8) ?? "Unknown backend error."
    }

    nonisolated private static func decodeDate(from decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)

        let fractionalDateFormatter = ISO8601DateFormatter()
        fractionalDateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standardDateFormatter = ISO8601DateFormatter()
        standardDateFormatter.formatOptions = [.withInternetDateTime]

        if let date = fractionalDateFormatter.date(from: value) ?? standardDateFormatter.date(from: value) {
            return date
        }

        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Invalid ISO-8601 date: \(value)"
        )
    }

}

extension BackendClient: LessonSessionUploading {}

struct BackendAuthResponse: Decodable {
    let sessionToken: String
    let user: BackendUser

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case user
    }
}

struct BackendUser: Codable {
    let id: Int
    let appleSub: String?
    let email: String?
    /// Linked sign-in methods ("apple", "google"); nil from older cached users.
    var providers: [String]? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case appleSub = "apple_sub"
        case email
        case providers
    }
}

struct BackendLinkResponse: Decodable {
    /// "linked", "already_linked", or "switched" (a guest signed in to an account with its own progress).
    let outcome: String
    let user: BackendUser
    /// Set when the app was signed in as a guest: keep this session instead.
    var sessionToken: String? = nil

    enum CodingKeys: String, CodingKey {
        case outcome
        case user
        case sessionToken = "session_token"
    }
}

struct GuestAuthRequest: Encodable {
    let deviceSecret: String

    enum CodingKeys: String, CodingKey {
        case deviceSecret = "device_secret"
    }
}

struct PlacementSentence: Decodable, Equatable {
    let id: String
    let english: String
}

struct PlacementResult: Decodable, Equatable {
    let level: String
    let stage: Int
    let week: Int
    let lessonID: String
    let message: String

    enum CodingKeys: String, CodingKey {
        case level, stage, week, message
        case lessonID = "lesson_id"
    }
}

struct PlacementResponse: Decodable {
    let assessmentID: String
    let status: String
    let questionNumber: Int
    let maxQuestions: Int
    let sentence: PlacementSentence?
    let result: PlacementResult?

    enum CodingKeys: String, CodingKey {
        case status, sentence, result
        case assessmentID = "assessment_id"
        case questionNumber = "question_number"
        case maxQuestions = "max_questions"
    }
}

struct PlacementAnswerRequest: Encodable {
    let questionNumber: Int
    let answer: String
    let skipped: Bool

    enum CodingKeys: String, CodingKey {
        case answer, skipped
        case questionNumber = "question_number"
    }
}

struct PlacementApplyResponse: Decodable {
    let lessonID: String
    let completedCount: Int

    enum CodingKeys: String, CodingKey {
        case lessonID = "lesson_id"
        case completedCount = "completed_count"
    }
}

struct GoogleAuthProof: Encodable {
    let state: String
    let verifier: String
    let idToken: String

    enum CodingKeys: String, CodingKey {
        case state
        case verifier
        case idToken = "id_token"
    }
}

private struct AuthStartRequest: Encodable {
    let provider: String
    let verifierHash: String

    enum CodingKeys: String, CodingKey {
        case provider
        case verifierHash = "verifier_hash"
    }
}

private struct AuthStartResponse: Decodable {
    let state: String
}

struct BackendLessonSessionsResponse: Decodable {
    let sessions: [BackendLessonSession]
}

struct BackendLessonSession: Decodable {
    let lessonID: String
    let status: String
    let isCompleted: Bool
    let hasAudio: Bool?
    let audioAutoGenerate: Bool?
    let hasSpeakingComplete: Bool?
    let completedAt: Date?
    let clientUpdatedAt: Date
    // This is an opaque optimistic-concurrency token. Preserve it byte-for-byte.
    let serverUpdatedAt: String
    let state: LessonState?
    let generatedLesson: GeneratedLesson?
    let messages: [LessonChatMessage]?
    let stateSchemaVersion: Int?
    let contentSchemaVersion: Int?
    let lessonArtifactID: String?

    enum CodingKeys: String, CodingKey {
        case lessonID = "lesson_id"
        case status
        case isCompleted = "is_completed"
        case hasAudio = "has_audio"
        case audioAutoGenerate = "audio_auto_generate"
        case hasSpeakingComplete = "has_speaking_complete"
        case completedAt = "completed_at"
        case clientUpdatedAt = "client_updated_at"
        case serverUpdatedAt = "server_updated_at"
        case state
        case generatedLesson = "generated_lesson"
        case messages
        case stateSchemaVersion = "state_schema_version"
        case contentSchemaVersion = "content_schema_version"
        case lessonArtifactID = "lesson_artifact_id"
    }
}

struct BackendLessonAudioStatus: Decodable, Equatable {
    let lessonID: String
    let contentHash: String?
    let status: String
    let attemptCount: Int
    let retryable: Bool
    let updatedAt: String?
    let errorCode: String?

    enum CodingKeys: String, CodingKey {
        case lessonID = "lesson_id"
        case contentHash = "content_hash"
        case status
        case attemptCount = "attempt_count"
        case retryable
        case updatedAt = "updated_at"
        case errorCode = "error_code"
    }
}

struct BackendCurriculumDownload {
    let data: Data
    let etag: String?
}

struct BackendLessonAudioDownload {
    let data: Data
    let contentHash: String
    let etag: String?
}

/// Typical waits for lesson creation, from the server's latest recorded jobs.
struct LoadingEstimates: Decodable, Equatable {
    var lessonTextSeconds: TimeInterval
    var lessonAudioSeconds: TimeInterval

    static let fallback = LoadingEstimates(lessonTextSeconds: 25, lessonAudioSeconds: 45)

    enum CodingKeys: String, CodingKey {
        case lessonTextSeconds = "lesson_text_seconds"
        case lessonAudioSeconds = "lesson_audio_seconds"
    }
}

struct SpeakingReplyHint: Decodable {
    let reply: String
}

struct SpeakingTutorTranslation: Decodable, Equatable {
    /// The tutor line that was translated.
    let text: String
    let translation: String
}

struct LessonDialogueTranslation: Decodable, Equatable {
    let artifactID: String
    let translations: [String]
    let questionTranslations: [String]

    enum CodingKeys: String, CodingKey {
        case artifactID = "artifact_id"
        case translations
        case questionTranslations = "question_translations"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        artifactID = try container.decode(String.self, forKey: .artifactID)
        translations = try container.decode([String].self, forKey: .translations)
        questionTranslations = try container.decodeIfPresent([String].self, forKey: .questionTranslations) ?? []
    }
}

struct SpeakingSessionStart: Decodable {
    let sessionID: String
    let timeoutSeconds: Int
    /// The server's estimate of how long the tutor's opening will take, from recent preparations.
    let expectedWaitSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case timeoutSeconds = "timeout_seconds"
        case expectedWaitSeconds = "expected_wait_seconds"
    }
}

struct SpeakingPlanStatus: Decodable {
    /// The creator model has already written this lesson's plan.
    let exists: Bool
    let generating: Bool
}

struct SpeakingSessionStatus: Decodable, Equatable {
    let sessionID: String
    let status: String
    let turnNumber: Int
    let latestClientTurnID: String?
    let latestTutorText: String?
    let hasLatestAudio: Bool
    let practiceComplete: Bool
    let remainingSeconds: Int

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case status
        case turnNumber = "turn_number"
        case latestClientTurnID = "latest_client_turn_id"
        case latestTutorText = "latest_tutor_text"
        case hasLatestAudio = "has_latest_audio"
        case practiceComplete = "practice_complete"
        case remainingSeconds = "remaining_seconds"
    }
}

enum SpeakingTurnEvent: Equatable {
    case turn(turnNumber: Int?, say: String, practiceComplete: Bool)
    case audio(Data)
    case done
    case interrupted(String)

    init(line: String) throws {
        struct Payload: Decodable {
            let type: String
            let turnNumber: Int?
            let say: String?
            let practiceComplete: Bool?
            let pcm: String?
            let detail: String?

            enum CodingKeys: String, CodingKey {
                case type
                case turnNumber = "turn_number"
                case say
                case practiceComplete = "practice_complete"
                case pcm
                case detail
            }
        }
        let payload = try JSONDecoder().decode(Payload.self, from: Data(line.utf8))
        switch payload.type {
        case "turn":
            self = .turn(
                turnNumber: payload.turnNumber,
                say: payload.say ?? "",
                practiceComplete: payload.practiceComplete ?? false
            )
        case "audio":
            guard let pcm = payload.pcm, let data = Data(base64Encoded: pcm) else {
                throw BackendError.invalidResponse
            }
            self = .audio(data)
        case "done":
            self = .done
        case "error":
            self = .interrupted(payload.detail ?? "The tutor audio was interrupted.")
        default:
            throw BackendError.invalidResponse
        }
    }
}

private struct BackendLessonSessionConflictEnvelope: Decodable {
    let detail: Detail

    struct Detail: Decodable {
        let message: String
        let current: BackendLessonSession
    }
}

struct BackendLessonProgressSyncResponse: Decodable {
    let completedCount: Int
    let courseLevel: String
    let stageNumber: Int
    let currentLessonID: String

    enum CodingKeys: String, CodingKey {
        case completedCount = "completed_count"
        case courseLevel = "course_level"
        case stageNumber = "stage_number"
        case currentLessonID = "current_lesson_id"
    }
}

struct BackendLessonProgressResetResponse: Decodable {
    let resetCount: Int
    let courseLevel: String
    let stageNumber: Int
    let currentLessonID: String

    enum CodingKeys: String, CodingKey {
        case resetCount = "reset_count"
        case courseLevel = "course_level"
        case stageNumber = "stage_number"
        case currentLessonID = "current_lesson_id"
    }
}

private struct EmptyRequestBody: Encodable {}

private struct AppleAuthRequest: Encodable {
    let idToken: String
    let nonce: String?

    enum CodingKeys: String, CodingKey {
        case idToken = "id_token"
        case nonce
    }
}

private struct LessonArtifactResolveRequest: Encodable {
    let lessonID: String
    let mode: String
    let requestAudio: Bool
    /// Only look up the shared cache; the server answers "not_cached" instead of generating.
    var onlyIfCached = false

    enum CodingKeys: String, CodingKey {
        case lessonID = "lesson_id"
        case mode
        case requestAudio = "request_audio"
        case onlyIfCached = "only_if_cached"
    }
}

private struct LessonRegenerationRequest: Encodable {
    let operationKey: String
    let baseServerUpdatedAt: String

    enum CodingKeys: String, CodingKey {
        case operationKey = "operation_key"
        case baseServerUpdatedAt = "base_server_updated_at"
    }
}

private struct BackendLessonArtifactResolveResponse: Decodable {
    let resolution: String
    let artifact: Artifact?
    let audio: Audio?
    let jobID: Int?
    let status: String?
    let retryAfterSeconds: Int?

    struct Artifact: Decodable {
        let generatedLesson: GeneratedLesson

        enum CodingKeys: String, CodingKey {
            case generatedLesson = "generated_lesson"
        }
    }

    struct Audio: Decodable {
        let status: String
    }

    enum CodingKeys: String, CodingKey {
        case resolution
        case artifact
        case audio
        case jobID = "job_id"
        case status
        case retryAfterSeconds = "retry_after_seconds"
    }
}

struct BackendLessonRegenerationResponse: Decodable {
    let operationKey: String
    let status: String
    let artifact: Artifact?
    let session: BackendLessonSession?
    let audio: AudioSummary?
    let retryAfterSeconds: Int?

    struct Artifact: Decodable {
        let generatedLesson: GeneratedLesson

        enum CodingKeys: String, CodingKey {
            case generatedLesson = "generated_lesson"
        }
    }

    struct AudioSummary: Decodable {
        let status: String
        let contentHash: String?

        enum CodingKeys: String, CodingKey {
            case status
            case contentHash = "content_hash"
        }
    }

    enum CodingKeys: String, CodingKey {
        case operationKey = "operation_key"
        case status
        case artifact
        case session
        case audio
        case retryAfterSeconds = "retry_after_seconds"
    }
}

private struct LessonMessageRequest: Encodable {
    let payload: LessonPayload
    let generatedLesson: GeneratedLesson
    let state: LessonState
    let chatHistory: [LessonChatMessage]
    let latestUserMessage: String
    let model: String
    let reasoningEffort: String
    let translationLookup: TranslationLookupMetadata?

    enum CodingKeys: String, CodingKey {
        case payload
        case generatedLesson = "generated_lesson"
        case state
        case chatHistory = "chat_history"
        case latestUserMessage = "latest_user_message"
        case model
        case reasoningEffort = "reasoning_effort"
        case translationLookup = "translation_lookup"
    }
}

private struct LessonSessionUpsertRequest: Encodable {
    let state: LessonState
    let generatedLesson: GeneratedLesson?
    let messages: [LessonChatMessage]
    let clientUpdatedAt: Date
    let baseServerUpdatedAt: String?
    let resetGeneration: Bool
    let lessonArtifactID: String?

    enum CodingKeys: String, CodingKey {
        case state
        case generatedLesson = "generated_lesson"
        case messages
        case clientUpdatedAt = "client_updated_at"
        case baseServerUpdatedAt = "base_server_updated_at"
        case resetGeneration = "reset_generation"
        case lessonArtifactID = "lesson_artifact_id"
    }
}

private struct LessonProgressSyncRequest: Encodable {
    let completedLessonIDs: [String]

    enum CodingKeys: String, CodingKey {
        case completedLessonIDs = "completed_lesson_ids"
    }
}

struct TranslationLookupMetadata: Encodable, Hashable {
    let selectedText: String
    let sourceKind: String
    let sourceID: String
    let sourceSurface: String?
    let surroundingText: String?
    let visibleCourseLevel: String?
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case selectedText = "selected_text"
        case sourceKind = "source_kind"
        case sourceID = "source_id"
        case sourceSurface = "source_surface"
        case surroundingText = "surrounding_text"
        case visibleCourseLevel = "visible_course_level"
        case createdAt = "created_at"
    }
}

private struct VocabularyPracticeMessageRequest: Encodable {
    let latestUserMessage: String
    let translationLookup: TranslationLookupMetadata?

    enum CodingKeys: String, CodingKey {
        case latestUserMessage = "latest_user_message"
        case translationLookup = "translation_lookup"
    }
}

private struct BackendErrorEnvelope: Decodable {
    let detail: BackendErrorDetail
}

private enum BackendErrorDetail: Decodable, CustomStringConvertible {
    case string(String)
    case fallback(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            self = .fallback("Backend request failed.")
        }
    }

    var description: String {
        switch self {
        case .string(let value), .fallback(let value):
            return value
        }
    }
}

enum BackendError: LocalizedError {
    case missingSession
    case invalidResponse
    case lessonSessionConflict(BackendLessonSession)
    case apiError(status: Int, message: String)
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingSession:
            return "Sign in with Apple first."
        case .invalidResponse:
            return "Invalid backend response."
        case .lessonSessionConflict:
            return "Lesson session changed on the server."
        case .apiError(let status, let message):
            if status == 401 {
                return "Your session expired. Sign in again."
            }
            return "Backend error (\(status)): \(message)"
        case .decodeFailed(let message):
            return "Failed to read backend response: \(message)"
        }
    }
}
