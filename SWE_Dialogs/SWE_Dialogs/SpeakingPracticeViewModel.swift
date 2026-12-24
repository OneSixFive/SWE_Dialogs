import AVFoundation
import Combine
import Foundation

enum SpeakingConnectionState: Equatable {
    case idle
    case preparing
    case active
    case ending
    case completed
    case failed(String)
}

enum SpeakingTurnPhase: Equatable {
    case waitingForTutor
    case tutorSpeaking
    case learnerTurn
    case recording
}

private struct PersistedSpeakingSession: Codable {
    let lessonID: String
    let sessionID: String
    let expiresAt: Date
    var lastPlayedTurnNumber: Int
    var latestTutorText: String?
}

@MainActor
final class SpeakingPracticeViewModel: ObservableObject {
    static let minimumRecordingSeconds: TimeInterval = 0.5
    static let maximumRecordingSeconds: TimeInterval = 60

    @Published private(set) var connectionState: SpeakingConnectionState = .idle
    @Published private(set) var phase: SpeakingTurnPhase = .waitingForTutor
    @Published private(set) var notice: String?
    @Published private(set) var latestTutorText: String?
    @Published var isTutorTextRevealed = false
    /// The Replier's suggested answer to the tutor's latest line; fetched only when the learner asks.
    @Published private(set) var replyHint: String?
    @Published var isReplyHintRevealed = false
    @Published private(set) var isLoadingReplyHint = false
    /// English translation of the suggested reply, shown under it when EN is tapped.
    @Published private(set) var replyHintTranslation: String?
    @Published private(set) var isReplyHintTranslationRevealed = false
    @Published private(set) var isWaitingForReplyHintTranslation = false
    /// English translation of the tutor's latest line, shown under it in the tutor's text.
    @Published private(set) var tutorTranslation: String?
    @Published private(set) var isTutorTranslationRevealed = false
    /// The learner tapped translate and is waiting for it (a silent prefetch does not count).
    @Published private(set) var isWaitingForTutorTranslation = false
    @Published private(set) var microphoneDenied = false
    /// Set from Starta until the tutor's opening is ready, for the loading line.
    @Published private(set) var openingWaitStartedAt: Date?
    @Published private(set) var expectedOpeningWait: TimeInterval = SpeakingPracticeViewModel.defaultOpeningWait
    /// The server's estimate has arrived; until then the strip says "Ansluter…".
    @Published private(set) var hasOpeningEstimate = false
    /// 3, 2, 1 in the talk key once the opening has arrived, so the tutor does not start speaking unannounced.
    @Published private(set) var countdown: Int?
    /// The creator model has already written this lesson's speaking plan, so it can be recreated.
    @Published private(set) var hasSpeakingPlan = false
    @Published private(set) var isRecreatingPlan = false
    /// A new plan was requested; the next Starta waits for it.
    @Published private(set) var planRecreated = false
    @Published private(set) var planNotice: String?

    static let defaultOpeningWait: TimeInterval = 6
    /// How long the end of practice waits for the final line's translation before closing the session.
    static let finalTranslationTimeout: TimeInterval = 8

    private let lessonID: String
    private let generationIdentity: LessonGenerationIdentity
    private let lessonSynchronizer: any LessonSynchronizing
    private let transportFactory: @MainActor () -> any SpeakingTurnTransport
    private let microphonePermissionProvider: () async -> Bool
    private let planStatusProvider: (String) async throws -> SpeakingPlanStatus
    private let planRegenerator: (String) async throws -> Void
    private var transport: (any SpeakingTurnTransport)?
    private var startTask: Task<Void, Never>?
    private var turnTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var replyHintTask: Task<Void, Never>?
    private var replyHintTranslationTask: Task<Void, Never>?
    private var tutorTranslationTask: Task<Void, Never>?
    private var timeoutWorkItem: DispatchWorkItem?
    private var recordingLimitWorkItem: DispatchWorkItem?

    private(set) var isInBackground = false
    private var sessionExpiresAt: Date?
    private var lastCommittedTurnNumber = 0
    private var lastPlayedTurnNumber = 0
    private var pendingLearnerTurn: (clientTurnID: String, wavData: Data)?
    private var needsForegroundReconciliation = false

    init(
        lessonID: String,
        lessonNumber: Int? = nil,
        generatedLesson: GeneratedLesson,
        lessonSynchronizer: any LessonSynchronizing,
        isPlanReady: Bool = false,
        transportFactory: (@MainActor () -> any SpeakingTurnTransport)? = nil,
        microphonePermissionProvider: @escaping () async -> Bool = SpeakingMicrophonePermission.request,
        planStatusProvider: @escaping (String) async throws -> SpeakingPlanStatus = {
            try await BackendClient.shared.speakingPlanStatus(lessonID: $0)
        },
        planRegenerator: @escaping (String) async throws -> Void = {
            try await BackendClient.shared.regenerateSpeakingPlan(lessonID: $0)
        }
    ) {
        self.lessonID = lessonID
        self.generationIdentity = LessonGenerationIdentity(generatedLesson)
        self.lessonSynchronizer = lessonSynchronizer
        self.transportFactory = transportFactory ?? { SpeakingTurnClient(lessonNumber: lessonNumber) }
        self.microphonePermissionProvider = microphonePermissionProvider
        self.planStatusProvider = planStatusProvider
        self.planRegenerator = planRegenerator
        // From the ready list, until `loadPlanStatus` has asked the server.
        self.hasSpeakingPlan = isPlanReady
    }

    /// The recreate key shows only before Starta, once the creator model has written this lesson's plan.
    var showsRecreatePlan: Bool {
        connectionState == .idle && (hasSpeakingPlan || isRecreatingPlan)
    }

    var canRecreatePlan: Bool {
        connectionState == .idle && hasSpeakingPlan && !isRecreatingPlan
    }

    func loadPlanStatus() async {
        guard let status = try? await planStatusProvider(lessonID) else { return }
        hasSpeakingPlan = status.exists && !status.generating
    }

    func recreatePlan() async {
        guard canRecreatePlan else { return }
        isRecreatingPlan = true
        planNotice = nil
        defer { isRecreatingPlan = false }
        do {
            try await BackendTaskHelper.run(named: "RecreateSpeakingPlan") {
                try await planRegenerator(lessonID)
            }
            hasSpeakingPlan = false
            planRecreated = true
        } catch {
            planNotice = "Planen kunde inte skapas om: \(error.localizedDescription)"
        }
    }

    deinit {
        timeoutWorkItem?.cancel()
        recordingLimitWorkItem?.cancel()
        startTask?.cancel()
        turnTask?.cancel()
        reconcileTask?.cancel()
        replyHintTask?.cancel()
        replyHintTranslationTask?.cancel()
        tutorTranslationTask?.cancel()
    }

    var canRetry: Bool {
        if case .failed = connectionState { return !microphoneDenied }
        return false
    }

    var canReplayTutor: Bool {
        connectionState == .active && phase == .learnerTurn && latestTutorText != nil
    }

    /// The hint key works on the learner's turn, also while recording, so the learner can read it out.
    var canRequestReplyHint: Bool {
        connectionState == .active && (phase == .learnerTurn || phase == .recording) && latestTutorText != nil
    }

    var isReplyHintKeyEnabled: Bool {
        replyHint != nil || (canRequestReplyHint && !isLoadingReplyHint)
    }

    var isTalkButtonEnabled: Bool {
        connectionState == .active && (phase == .learnerTurn || phase == .recording)
    }

    var isPreparingOpening: Bool {
        openingWaitStartedAt != nil && (connectionState == .preparing || connectionState == .active)
    }

    /// Reattaches to an active server session if the process was previously evicted within the 10-minute TTL.
    func resumePersistedSessionIfAvailable() async {
        guard connectionState == .idle,
              let persisted = loadPersistedSession(),
              persisted.expiresAt > Date() else {
            clearPersistedSession()
            return
        }
        guard await microphonePermissionProvider() else { return }

        let resumedTransport = transportFactory()
        configureTransportCallbacks(resumedTransport)
        do {
            try resumedTransport.resumeSession(lessonID: lessonID, sessionID: persisted.sessionID)
        } catch {
            clearPersistedSession()
            return
        }

        transport = resumedTransport
        lastCommittedTurnNumber = persisted.lastPlayedTurnNumber
        lastPlayedTurnNumber = persisted.lastPlayedTurnNumber
        latestTutorText = persisted.latestTutorText
        sessionExpiresAt = persisted.expiresAt
        scheduleTimeout(until: persisted.expiresAt)
        connectionState = .active
        phase = .waitingForTutor
        await performServerReconciliation(isInitialJetsamResume: true)
    }

    func didEnterBackground() {
        guard !isInBackground else { return }
        isInBackground = true

        switch connectionState {
        case .idle, .ending, .completed, .failed:
            break
        case .preparing:
            // Keep `startTask` running so opening preparation & speech can finish in the background.
            break
        case .active:
            switch phase {
            case .recording:
                recordingLimitWorkItem?.cancel()
                recordingLimitWorkItem = nil
                transport?.cancelRecording()
                phase = .learnerTurn
                notice = "Inspelningen avbröts i bakgrunden. Tryck för att prata igen."
                transport?.suspendForBackgroundIdle()
            case .learnerTurn:
                if turnTask == nil {
                    transport?.suspendForBackgroundIdle()
                }
            case .waitingForTutor, .tutorSpeaking:
                // Keep the audio engine running so the tutor's reply plays out in the background,
                // then `suspendForBackgroundIdle()` runs automatically once the turn lands on `.learnerTurn`.
                break
            }
        }
    }

    func didBecomeActive() {
        guard isInBackground else { return }
        isInBackground = false

        guard connectionState == .preparing || connectionState == .active else { return }
        try? transport?.resumeFromBackgroundIdle()

        // Never cancel a healthy in-flight `startTask` or `turnTask`.
        if startTask != nil || turnTask != nil {
            return
        }

        if needsForegroundReconciliation {
            scheduleServerReconciliation()
        } else if connectionState == .active, phase == .learnerTurn {
            refreshSessionStatusQuietly()
        }
    }

    func start() async {
        guard connectionState == .idle || canRetry else { return }
        startTask?.cancel()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performStart()
        }
        startTask = task
        await task.value
    }

    private func performStart() async {
        defer { startTask = nil }
        cancelTimers()
        reconcileTask?.cancel()
        reconcileTask = nil
        microphoneDenied = false
        notice = nil
        latestTutorText = nil
        isTutorTextRevealed = false
        lastCommittedTurnNumber = 0
        lastPlayedTurnNumber = 0
        pendingLearnerTurn = nil
        needsForegroundReconciliation = false
        sessionExpiresAt = nil
        clearReplyHint()
        clearTutorTranslation()
        connectionState = .preparing
        phase = .waitingForTutor
        openingWaitStartedAt = nil
        expectedOpeningWait = Self.defaultOpeningWait
        hasOpeningEstimate = false
        countdown = nil

        guard await microphonePermissionProvider() else {
            microphoneDenied = true
            connectionState = .failed("Appen behöver tillgång till mikrofonen för talövningen.")
            return
        }
        // The wait starts after the microphone prompt, not while it is open.
        openingWaitStartedAt = Date()

        let bgToken = BackgroundTaskGuard.begin(named: "StartSpeakingPractice")
        defer { bgToken.end() }

        do {
            try Task.checkCancellation()
            try await lessonSynchronizer.ensureLessonSynced(
                lessonID: lessonID,
                expectedGenerationIdentity: generationIdentity
            )
            try Task.checkCancellation()
            let transport = transportFactory()
            configureTransportCallbacks(transport)
            self.transport = transport
            let info = try await transport.start(lessonID: lessonID)
            try Task.checkCancellation()
            let expiresAt = Date().addingTimeInterval(min(max(info.timeLimit, 1), 600))
            sessionExpiresAt = expiresAt
            scheduleTimeout(until: expiresAt)
            savePersistedSession()
            if let expectedWait = info.expectedWait {
                // The server's estimate counts from its start; restart the strip with it.
                openingWaitStartedAt = Date()
                expectedOpeningWait = expectedWait
            }
            hasOpeningEstimate = true
            connectionState = .active
            runTurn(audio: nil, clientTurnID: "opening")
        } catch is CancellationError {
            clearPersistedSession()
            await stopTransport(notifyServer: true)
            clearOpeningState()
            connectionState = .idle
        } catch {
            if isInBackground || BackgroundTaskGuard.isTransientSuspensionNetworkError(
                error,
                token: bgToken,
                wasBackgrounded: isInBackground
            ) {
                // If we already opened a server session before suspension, reconcile on foreground;
                // otherwise retry `start()` cleanly when the learner returns.
                needsForegroundReconciliation = true
                transport?.suspendForBackgroundIdle()
                return
            }
            clearPersistedSession()
            await stopTransport(notifyServer: true)
            clearOpeningState()
            connectionState = .failed(error.localizedDescription)
        }
    }

    private func configureTransportCallbacks(_ transport: any SpeakingTurnTransport) {
        transport.onRecordingInterrupted = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connectionState == .active, self.phase == .recording else { return }
                self.recordingLimitWorkItem?.cancel()
                self.recordingLimitWorkItem = nil
                self.phase = .learnerTurn
                self.notice = "Inspelningen avbröts. Tryck för att prata igen."
            }
        }
    }

    /// Runs inside the opening turn once its audio has arrived; the tutor speaks when it returns.
    private func countDownToOpening() async {
        openingWaitStartedAt = nil
        hasOpeningEstimate = false
        // In the background the visual 3-2-1 is unseen; start audio immediately so iOS keeps background playback alive.
        guard !isInBackground else {
            countdown = nil
            return
        }
        for value in [3, 2, 1] {
            guard !Task.isCancelled, !isInBackground else { break }
            countdown = value
            try? await Task.sleep(for: .seconds(1))
        }
        countdown = nil
    }

    private func clearOpeningState() {
        openingWaitStartedAt = nil
        hasOpeningEstimate = false
        countdown = nil
    }

    func retry() async {
        await end()
        await start()
    }

    /// The single big button: start recording on the learner's turn, send it on the second tap.
    func talkButtonTapped() {
        guard connectionState == .active, let transport else { return }
        switch phase {
        case .learnerTurn:
            do {
                try transport.startRecording()
                notice = nil
                phase = .recording
                scheduleRecordingLimit()
            } catch {
                notice = error.localizedDescription
            }
        case .recording:
            finishRecording()
        case .waitingForTutor, .tutorSpeaking:
            break
        }
    }

    /// Plays the tutor's last reply again; the learner's turn resumes once it has finished.
    func replayTutorTapped() {
        guard canReplayTutor, let transport else { return }
        notice = nil
        phase = .tutorSpeaking
        turnTask = Task { [weak self] in
            let bgToken = BackgroundTaskGuard.begin(named: "ReplaySpeakingTutor")
            defer { bgToken.end() }
            await transport.replayLastTutorSpeech()
            guard let self, !Task.isCancelled, self.connectionState == .active else { return }
            self.turnTask = nil
            self.phase = .learnerTurn
            if self.isInBackground {
                transport.suspendForBackgroundIdle()
            }
        }
    }

    /// Shows the suggested reply, fetching it first for this tutor line; a second tap hides it.
    func replyHintTapped() {
        if isReplyHintRevealed {
            isReplyHintRevealed = false
            return
        }
        if replyHint != nil {
            isReplyHintRevealed = true
            loadReplyHintTranslation()
            return
        }
        guard canRequestReplyHint, !isLoadingReplyHint, let transport else { return }
        isLoadingReplyHint = true
        notice = nil
        replyHintTask = Task { [weak self] in
            let bgToken = BackgroundTaskGuard.begin(named: "SpeakingReplyHint")
            defer { bgToken.end() }
            do {
                let text = try await transport.suggestReply().trimmingCharacters(in: .whitespacesAndNewlines)
                guard let self, !Task.isCancelled else { return }
                self.replyHintTask = nil
                self.isLoadingReplyHint = false
                self.replyHint = text.isEmpty ? nil : text
                self.isReplyHintRevealed = self.replyHint != nil
                if self.replyHint != nil {
                    self.loadReplyHintTranslation()
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.replyHintTask = nil
                self.isLoadingReplyHint = false
                if !self.isInBackground {
                    self.notice = error.localizedDescription
                }
            }
        }
    }

    /// Shows or hides the tutor's text; showing it also fetches the translation quietly, so the translate key is instant.
    func tutorTextKeyTapped() {
        isTutorTextRevealed.toggle()
        if isTutorTextRevealed {
            loadTutorTranslation()
        }
    }

    /// Shows the English translation under the tutor's text; a second tap hides it.
    func tutorTranslationTapped() {
        if isTutorTranslationRevealed {
            isTutorTranslationRevealed = false
            return
        }
        if tutorTranslation != nil {
            isTutorTranslationRevealed = true
            return
        }
        isWaitingForTutorTranslation = true
        loadTutorTranslation()
    }

    private func loadTutorTranslation() {
        guard tutorTranslation == nil, tutorTranslationTask == nil else { return }
        guard let transport, let line = latestTutorText else {
            // Nothing to ask (e.g. the session has closed): don't leave the key spinning.
            isWaitingForTutorTranslation = false
            return
        }
        tutorTranslationTask = Task { [weak self] in
            let bgToken = BackgroundTaskGuard.begin(named: "SpeakingTutorTranslation")
            defer { bgToken.end() }
            do {
                let result = try await transport.translateTutorLine()
                guard let self, !Task.isCancelled else { return }
                self.tutorTranslationTask = nil
                let translation = result.translation.trimmingCharacters(in: .whitespacesAndNewlines)
                // The server answers for its latest line; drop it if that is not the line on screen.
                guard result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        == line.trimmingCharacters(in: .whitespacesAndNewlines),
                      !translation.isEmpty else {
                    self.isWaitingForTutorTranslation = false
                    return
                }
                self.tutorTranslation = translation
                if self.isWaitingForTutorTranslation {
                    self.isTutorTranslationRevealed = true
                    self.isWaitingForTutorTranslation = false
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.tutorTranslationTask = nil
                if self.isWaitingForTutorTranslation {
                    self.isWaitingForTutorTranslation = false
                    if !self.isInBackground {
                        self.notice = error.localizedDescription
                    }
                }
            }
        }
    }

    private func clearTutorTranslation() {
        tutorTranslationTask?.cancel()
        tutorTranslationTask = nil
        tutorTranslation = nil
        isTutorTranslationRevealed = false
        isWaitingForTutorTranslation = false
    }

    /// Shows the English translation under the suggested reply; a second tap hides it.
    func replyHintTranslationTapped() {
        if isReplyHintTranslationRevealed {
            isReplyHintTranslationRevealed = false
            return
        }
        if replyHintTranslation != nil {
            isReplyHintTranslationRevealed = true
            return
        }
        isWaitingForReplyHintTranslation = true
        loadReplyHintTranslation()
    }

    private func loadReplyHintTranslation() {
        guard replyHintTranslation == nil, replyHintTranslationTask == nil else { return }
        guard let transport, let hint = replyHint else {
            isWaitingForReplyHintTranslation = false
            return
        }
        replyHintTranslationTask = Task { [weak self] in
            let bgToken = BackgroundTaskGuard.begin(named: "SpeakingReplyHintTranslation")
            defer { bgToken.end() }
            do {
                let result = try await transport.translateReplyHint()
                guard let self, !Task.isCancelled else { return }
                self.replyHintTranslationTask = nil
                let translation = result.translation.trimmingCharacters(in: .whitespacesAndNewlines)
                guard result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        == hint.trimmingCharacters(in: .whitespacesAndNewlines),
                      !translation.isEmpty else {
                    self.isWaitingForReplyHintTranslation = false
                    return
                }
                self.replyHintTranslation = translation
                if self.isWaitingForReplyHintTranslation {
                    self.isReplyHintTranslationRevealed = true
                    self.isWaitingForReplyHintTranslation = false
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.replyHintTranslationTask = nil
                if self.isWaitingForReplyHintTranslation {
                    self.isWaitingForReplyHintTranslation = false
                    if !self.isInBackground {
                        self.notice = error.localizedDescription
                    }
                }
            }
        }
    }

    private func clearReplyHint() {
        replyHintTask?.cancel()
        replyHintTask = nil
        replyHint = nil
        isReplyHintRevealed = false
        isLoadingReplyHint = false
        replyHintTranslationTask?.cancel()
        replyHintTranslationTask = nil
        replyHintTranslation = nil
        isReplyHintTranslationRevealed = false
        isWaitingForReplyHintTranslation = false
    }

    func end() async {
        guard connectionState != .ending, connectionState != .completed else { return }
        connectionState = .ending
        cancelTimers()
        startTask?.cancel()
        startTask = nil
        turnTask?.cancel()
        turnTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        pendingLearnerTurn = nil
        needsForegroundReconciliation = false
        clearPersistedSession()
        clearReplyHint()
        clearTutorTranslation()
        await stopTransport(notifyServer: true)
        clearOpeningState()
        phase = .waitingForTutor
        connectionState = .idle
    }

    private func finishRecording() {
        recordingLimitWorkItem?.cancel()
        recordingLimitWorkItem = nil
        guard let recording = transport?.finishRecording(),
              recording.duration >= Self.minimumRecordingSeconds else {
            notice = "That was too short. Tap, speak, then tap again."
            phase = .learnerTurn
            return
        }
        let turnID = UUID().uuidString.lowercased()
        pendingLearnerTurn = (clientTurnID: turnID, wavData: recording.wavData)
        runTurn(audio: recording.wavData, clientTurnID: turnID)
    }

    private func runTurn(audio: Data?, clientTurnID: String?) {
        guard let transport else { return }
        phase = .waitingForTutor
        var beforeSpeech: (() async -> Void)?
        if audio == nil {
            beforeSpeech = { [weak self] in await self?.countDownToOpening() }
        }
        turnTask = Task { [weak self, beforeSpeech] in
            let bgToken = BackgroundTaskGuard.begin(named: "SpeakingTurn")
            defer { bgToken.end() }
            do {
                let result = try await transport.performTurn(
                    audio: audio,
                    clientTurnID: clientTurnID,
                    beforeSpeech: beforeSpeech,
                    onTurnCommitted: { [weak self] number, text in
                        guard let self else { return }
                        if let number {
                            self.lastCommittedTurnNumber = max(self.lastCommittedTurnNumber, number)
                        }
                        if !text.isEmpty {
                            self.latestTutorText = text
                        }
                        self.pendingLearnerTurn = nil
                    },
                    onTutorSpeechStarted: { [weak self] text in
                        guard let self else { return }
                        self.latestTutorText = text.isEmpty ? nil : text
                        self.isTutorTextRevealed = false
                        self.clearReplyHint()
                        self.clearTutorTranslation()
                        self.phase = .tutorSpeaking
                    }
                )
                guard let self, !Task.isCancelled, self.connectionState == .active else { return }
                self.turnTask = nil
                self.pendingLearnerTurn = nil
                if let number = result.turnNumber {
                    self.lastCommittedTurnNumber = max(self.lastCommittedTurnNumber, number)
                    self.lastPlayedTurnNumber = max(self.lastPlayedTurnNumber, number)
                } else {
                    self.lastPlayedTurnNumber = max(self.lastPlayedTurnNumber, self.lastCommittedTurnNumber)
                }
                self.savePersistedSession()
                if result.practiceComplete {
                    await self.completePractice()
                } else {
                    self.phase = .learnerTurn
                    if self.isInBackground {
                        transport.suspendForBackgroundIdle()
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, self.connectionState == .active else { return }
                self.turnTask = nil
                self.handleTurnFailure(error, wasOpening: audio == nil, bgToken: bgToken)
            }
        }
    }

    private func handleTurnFailure(_ error: Error, wasOpening: Bool, bgToken: BackgroundExecutionToken?) {
        if case BackendError.apiError(let status, _) = error, status == 404 {
            clearPersistedSession()
            Task {
                await failPractice(
                    "Talövningen pausades för länge och avslutades. Starta en ny för att fortsätta.",
                    notifyServer: false
                )
            }
            return
        }
        if isInBackground || BackgroundTaskGuard.isTransientSuspensionNetworkError(
            error,
            token: bgToken,
            wasBackgrounded: isInBackground
        ) {
            needsForegroundReconciliation = true
            transport?.suspendForBackgroundIdle()
            if !isInBackground {
                scheduleServerReconciliation()
            }
            return
        }
        if wasOpening && lastCommittedTurnNumber == 0 {
            clearPersistedSession()
            Task { await failPractice(error.localizedDescription, notifyServer: true) }
            return
        }
        // If the turn already committed on the server before audio dropped, recover it cleanly.
        if lastCommittedTurnNumber > lastPlayedTurnNumber {
            needsForegroundReconciliation = true
            scheduleServerReconciliation()
            return
        }
        // A failed learner turn keeps the practice going; the learner simply tries again.
        pendingLearnerTurn = nil
        notice = error.localizedDescription
        phase = .learnerTurn
    }

    private func scheduleServerReconciliation() {
        guard reconcileTask == nil else { return }
        reconcileTask = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performServerReconciliation(isInitialJetsamResume: false)
        }
    }

    private func refreshSessionStatusQuietly() {
        guard reconcileTask == nil, let transport, transport.currentSessionID != nil else { return }
        reconcileTask = Task { @MainActor [weak self] in
            defer { self?.reconcileTask = nil }
            guard let self else { return }
            do {
                let status = try await transport.sessionStatus()
                guard !Task.isCancelled, self.connectionState == .active else { return }
                let expiresAt = Date().addingTimeInterval(TimeInterval(max(status.remainingSeconds, 1)))
                self.sessionExpiresAt = expiresAt
                self.scheduleTimeout(until: expiresAt)
                self.savePersistedSession()
                if status.status == "completed" {
                    await self.completePractice()
                }
            } catch BackendError.apiError(let code, _) where code == 404 {
                self.clearPersistedSession()
                await self.failPractice(
                    "Talövningen pausades för länge och avslutades. Starta en ny för att fortsätta.",
                    notifyServer: false
                )
            } catch {
                // Ignore transient status refresh glitches when the learner is already on `.learnerTurn`.
            }
        }
    }

    private func performServerReconciliation(isInitialJetsamResume: Bool) async {
        defer { reconcileTask = nil }

        // Case 1: Backgrounding interrupted `start()` before `transport.start()` finished getting a sessionID.
        if transport?.currentSessionID == nil, connectionState == .preparing {
            needsForegroundReconciliation = false
            connectionState = .idle
            await start()
            return
        }

        guard let transport else { return }
        let bgToken = BackgroundTaskGuard.begin(named: "ReconcileSpeakingSession")
        defer { bgToken.end() }

        do {
            let status = try await transport.sessionStatus()
            guard !Task.isCancelled else { return }
            needsForegroundReconciliation = false

            let expiresAt = Date().addingTimeInterval(TimeInterval(max(status.remainingSeconds, 1)))
            sessionExpiresAt = expiresAt
            scheduleTimeout(until: expiresAt)
            connectionState = .active

            if status.status == "completed" {
                if status.turnNumber > lastPlayedTurnNumber, status.hasLatestAudio {
                    phase = .waitingForTutor
                    _ = try? await transport.recoverLatestTurn(
                        beforeSpeech: nil,
                        onTurnCommitted: { [weak self] number, text in
                            if let number { self?.lastCommittedTurnNumber = max(self?.lastCommittedTurnNumber ?? 0, number) }
                            if !text.isEmpty { self?.latestTutorText = text }
                        },
                        onTutorSpeechStarted: { [weak self] text in
                            guard let self else { return }
                            self.latestTutorText = text.isEmpty ? self.latestTutorText : text
                            self.isTutorTextRevealed = false
                            self.clearReplyHint()
                            self.clearTutorTranslation()
                            self.phase = .tutorSpeaking
                        }
                    )
                    lastPlayedTurnNumber = max(lastPlayedTurnNumber, status.turnNumber)
                } else if let text = status.latestTutorText, !text.isEmpty {
                    latestTutorText = text
                }
                pendingLearnerTurn = nil
                await completePractice()
                return
            }

            if status.status == "turn_in_progress" || (status.turnNumber > lastPlayedTurnNumber && status.hasLatestAudio) {
                phase = .waitingForTutor
                let shouldCountDown = status.turnNumber <= 1 && lastPlayedTurnNumber == 0
                var beforeSpeech: (() async -> Void)?
                if shouldCountDown {
                    beforeSpeech = { [weak self] in await self?.countDownToOpening() }
                }
                if let recovered = try await transport.recoverLatestTurn(
                    beforeSpeech: beforeSpeech,
                    onTurnCommitted: { [weak self] number, text in
                        guard let self else { return }
                        if let number {
                            self.lastCommittedTurnNumber = max(self.lastCommittedTurnNumber, number)
                        }
                        if !text.isEmpty {
                            self.latestTutorText = text
                        }
                        self.pendingLearnerTurn = nil
                    },
                    onTutorSpeechStarted: { [weak self] text in
                        guard let self else { return }
                        self.clearOpeningState()
                        self.latestTutorText = text.isEmpty ? self.latestTutorText : text
                        self.isTutorTextRevealed = false
                        self.clearReplyHint()
                        self.clearTutorTranslation()
                        self.phase = .tutorSpeaking
                    }
                ) {
                    clearOpeningState()
                    pendingLearnerTurn = nil
                    let played = recovered.turnNumber ?? status.turnNumber
                    lastCommittedTurnNumber = max(lastCommittedTurnNumber, played)
                    lastPlayedTurnNumber = max(lastPlayedTurnNumber, played)
                    savePersistedSession()
                    if recovered.practiceComplete {
                        await completePractice()
                    } else {
                        phase = .learnerTurn
                        if isInBackground {
                            transport.suspendForBackgroundIdle()
                        }
                    }
                    return
                }
            }

            if status.status == "preparing_plan" || (status.turnNumber == 0 && status.status == "awaiting_learner") {
                if openingWaitStartedAt == nil {
                    openingWaitStartedAt = Date()
                }
                runTurn(audio: nil, clientTurnID: "opening")
                return
            }

            // `awaiting_learner`: if an unsent learner recording failed before reaching the server, resend it once.
            if let pending = pendingLearnerTurn, status.latestClientTurnID != pending.clientTurnID {
                runTurn(audio: pending.wavData, clientTurnID: pending.clientTurnID)
                return
            }

            pendingLearnerTurn = nil
            clearOpeningState()
            if let text = status.latestTutorText, !text.isEmpty {
                latestTutorText = text
            }
            lastCommittedTurnNumber = max(lastCommittedTurnNumber, status.turnNumber)
            lastPlayedTurnNumber = max(lastPlayedTurnNumber, status.turnNumber)
            savePersistedSession()
            phase = .learnerTurn
            if isInBackground {
                transport.suspendForBackgroundIdle()
            }
        } catch BackendError.apiError(let code, _) where code == 404 {
            clearPersistedSession()
            if isInitialJetsamResume {
                cancelTimers()
                await stopTransport(notifyServer: false)
                clearOpeningState()
                connectionState = .idle
            } else {
                await failPractice(
                    "Talövningen pausades för länge och avslutades. Starta en ny för att fortsätta.",
                    notifyServer: false
                )
            }
        } catch {
            if isInBackground {
                needsForegroundReconciliation = true
                transport.suspendForBackgroundIdle()
            } else if isInitialJetsamResume {
                cancelTimers()
                await stopTransport(notifyServer: false)
                clearOpeningState()
                connectionState = .idle
            } else if lastPlayedTurnNumber > 0 {
                clearOpeningState()
                notice = error.localizedDescription
                phase = .learnerTurn
            } else {
                clearPersistedSession()
                await failPractice(error.localizedDescription, notifyServer: true)
            }
        }
    }

    private func completePractice() async {
        // Straight to completed: an `.ending` step in between would turn the
        // operator away and back and blink the tutor-text keys while the
        // server session closes.
        connectionState = .completed
        cancelTimers()
        clearPersistedSession()
        let bgToken = BackgroundTaskGuard.begin(named: "CompleteSpeakingPractice")
        defer { bgToken.end() }
        // The tutor's final line stays on screen with its translate key, but the
        // server session closes below; fetch its translation first (the server
        // has usually finished it while the line played).
        await fetchFinalTutorTranslation()
        await stopTransport(notifyServer: true)
    }

    private func fetchFinalTutorTranslation() async {
        guard tutorTranslation == nil, let transport, let line = latestTutorText else { return }
        tutorTranslationTask?.cancel()
        tutorTranslationTask = nil
        let result = await withTaskGroup(of: SpeakingTutorTranslation?.self) { group in
            group.addTask { try? await transport.translateTutorLine() }
            group.addTask {
                try? await Task.sleep(for: .seconds(Self.finalTranslationTimeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        let translation = result?.translation.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let result,
           result.text.trimmingCharacters(in: .whitespacesAndNewlines)
               == line.trimmingCharacters(in: .whitespacesAndNewlines),
           !translation.isEmpty {
            tutorTranslation = translation
            if isWaitingForTutorTranslation {
                isTutorTranslationRevealed = true
            }
        }
        isWaitingForTutorTranslation = false
    }

    private func failPractice(_ message: String, notifyServer: Bool = true) async {
        connectionState = .ending
        cancelTimers()
        clearPersistedSession()
        await stopTransport(notifyServer: notifyServer)
        clearOpeningState()
        phase = .waitingForTutor
        connectionState = .failed(message)
    }

    private func scheduleTimeout(until expiresAt: Date) {
        timeoutWorkItem?.cancel()
        let remaining = max(1, min(expiresAt.timeIntervalSinceNow, 600))
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let deadline = self.sessionExpiresAt, Date() < deadline.addingTimeInterval(-0.5) {
                    self.scheduleTimeout(until: deadline)
                    return
                }
                await self.failPractice("This Speaking practice reached the 10-minute safety limit.")
            }
        }
        timeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: workItem)
    }

    private func scheduleRecordingLimit() {
        recordingLimitWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.phase == .recording else { return }
                self.finishRecording()
            }
        }
        recordingLimitWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.maximumRecordingSeconds, execute: workItem)
    }

    private func cancelTimers() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        recordingLimitWorkItem?.cancel()
        recordingLimitWorkItem = nil
    }

    private func stopTransport(notifyServer: Bool) async {
        let activeTransport = transport
        transport = nil
        await activeTransport?.stop(notifyServer: notifyServer)
    }

    // MARK: - Lightweight active-session persistence across iOS jetsam

    private var persistenceKey: String {
        "jaha.speaking.activeSession.\(lessonID)"
    }

    private func savePersistedSession() {
        guard let sessionID = transport?.currentSessionID,
              let expiresAt = sessionExpiresAt else { return }
        let value = PersistedSpeakingSession(
            lessonID: lessonID,
            sessionID: sessionID,
            expiresAt: expiresAt,
            lastPlayedTurnNumber: lastPlayedTurnNumber,
            latestTutorText: latestTutorText
        )
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: persistenceKey)
        }
    }

    private func loadPersistedSession() -> PersistedSpeakingSession? {
        guard let data = UserDefaults.standard.data(forKey: persistenceKey) else { return nil }
        return try? JSONDecoder().decode(PersistedSpeakingSession.self, from: data)
    }

    private func clearPersistedSession() {
        UserDefaults.standard.removeObject(forKey: persistenceKey)
    }
}

private enum BackendTaskHelper {
    static func run<T>(named name: String, operation: () async throws -> T) async rethrows -> T {
        try await BackgroundTaskGuard.run(named: name, operation: operation)
    }
}

enum SpeakingMicrophonePermission {
    static func request() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }
}
