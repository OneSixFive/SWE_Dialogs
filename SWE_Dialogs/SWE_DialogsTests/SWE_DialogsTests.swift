import MediaPlayer
import XCTest
@testable import SWE_Dialogs

final class SWE_DialogsTests: XCTestCase {
    func testInteractorCannotMarkLessonCompletedDirectly() throws {
        let response = InteractorResponse(
            assistantText: "Bra jobbat.",
            statePatch: LessonStatePatch(
                phase: .completed,
                currentQuestionID: nil,
                mistakeNotesAdd: []
            ),
            translationQuiz: nil
        )

        XCTAssertThrowsError(try LessonValidator.validate(response: response, generatedLesson: Self.sampleGeneratedLesson())) { error in
            guard case LessonValidationError.invalidPhasePatch(.completed) = error else {
                return XCTFail("Expected invalidPhasePatch(.completed), got \(error).")
            }
        }
    }

    @MainActor
    func testInteractorProgressionPatchDoesNotChangeQuestionState() throws {
        let generatedLesson = Self.sampleGeneratedLesson()
        var state = LessonState.fresh(lessonID: generatedLesson.lessonID)
        state.phase = .comprehension
        state.currentQuestionID = "q1"

        let response = InteractorResponse(
            assistantText: "Bra svar.",
            statePatch: LessonStatePatch(
                phase: .comprehension,
                currentQuestionID: "q2",
                mistakeNotesAdd: []
            ),
            translationQuiz: nil
        )

        try state.apply(response: response, generatedLesson: generatedLesson)

        XCTAssertEqual(state.currentQuestionID, "q1")
    }

    func testInteractorPhasePatchDoesNotStartDiscussion() throws {
        let generatedLesson = Self.sampleGeneratedLesson()
        var state = LessonState.fresh(lessonID: generatedLesson.lessonID)
        state.phase = .listening

        let response = InteractorResponse(
            assistantText: "Bra svar.",
            statePatch: LessonStatePatch(
                phase: .discussion,
                currentQuestionID: "q1",
                mistakeNotesAdd: []
            ),
            translationQuiz: nil
        )

        try state.apply(response: response, generatedLesson: generatedLesson)

        XCTAssertEqual(state.phase, .listening)
        XCTAssertNil(state.currentQuestionID)
    }

    func testInteractorPhasePatchDoesNotStartTranslationWithoutQuiz() throws {
        let generatedLesson = Self.sampleGeneratedLesson()
        var state = LessonState.fresh(lessonID: generatedLesson.lessonID)
        state.phase = .discussion

        let response = InteractorResponse(
            assistantText: "Vi fortsätter.",
            statePatch: LessonStatePatch(
                phase: .translation,
                currentQuestionID: nil,
                mistakeNotesAdd: []
            ),
            translationQuiz: nil
        )

        try state.apply(response: response, generatedLesson: generatedLesson)

        XCTAssertEqual(state.phase, .discussion)
        XCTAssertNil(state.translationQuiz)
    }

    func testTranslationQuizStartsAtFirstSentence() throws {
        let generatedLesson = Self.sampleGeneratedLesson()
        var state = LessonState.fresh(lessonID: generatedLesson.lessonID)
        state.phase = .discussion

        let response = InteractorResponse(
            assistantText: "Nu börjar övningen.",
            statePatch: LessonStatePatch(
                phase: nil,
                currentQuestionID: nil,
                mistakeNotesAdd: []
            ),
            translationQuiz: TranslationQuiz(
                sentencesEN: [
                    "They leave the package first.",
                    "Then they go to the pharmacy.",
                    "The store is on the other side.",
                    "She changes the order on the way.",
                    "He asks why it matters."
                ]
            )
        )

        try state.apply(response: response, generatedLesson: generatedLesson)

        XCTAssertEqual(state.phase, .translation)
        XCTAssertEqual(state.currentTranslationIndex, 0)
        XCTAssertEqual(state.translationQuiz?.sentencesEN.count, 5)
    }

    func testCompletingComprehensionWaitsForDiscussionStep() throws {
        let generatedLesson = Self.sampleGeneratedLesson()
        var state = LessonState.fresh(lessonID: generatedLesson.lessonID)
        state.phase = .comprehension
        state.currentQuestionID = "q3"

        let response = InteractorResponse(
            assistantText: "Bra svar.",
            statePatch: LessonStatePatch(
                phase: .discussion,
                currentQuestionID: "q3",
                mistakeNotesAdd: []
            ),
            translationQuiz: nil
        )

        try state.apply(response: response, generatedLesson: generatedLesson)

        XCTAssertEqual(state.phase, .comprehension)
        XCTAssertEqual(state.currentQuestionID, "q3")
    }

    func testVocabularyPracticeNextRequiresActiveQuestionAssessment() {
        let unanswered = Self.sampleVocabularyPractice(answeredQuestionIDs: [])
        let answered = Self.sampleVocabularyPractice(answeredQuestionIDs: ["q1"])

        XCTAssertFalse(unanswered.canAdvance)
        XCTAssertTrue(answered.canAdvance)
        XCTAssertEqual(answered.activeQuestion?.sentenceEN, "Sentence 1")
    }

    func testCompletedVocabularyPracticeIsReadOnlyForProgression() {
        let completed = Self.sampleVocabularyPractice(
            status: .completed,
            answeredQuestionIDs: ["q1", "q2", "q3", "q4", "q5"]
        )

        XCTAssertFalse(completed.canAdvance)
        XCTAssertEqual(completed.summary.status, .completed)
        XCTAssertEqual(completed.summary.answeredCount, 5)
    }

    @MainActor
    func testSpeakingViewModelWaitsForExplicitStart() {
        let synchronizer = FakeLessonSynchronizer()
        let transport = FakeSpeakingTurnTransport()
        let viewModel = SpeakingPracticeViewModel(
            lessonID: Self.sampleGeneratedLesson().lessonID,
            generatedLesson: Self.sampleGeneratedLesson(),
            lessonSynchronizer: synchronizer,
            transportFactory: { transport },
            microphonePermissionProvider: { true }
        )

        XCTAssertEqual(viewModel.connectionState, .idle)
        XCTAssertEqual(synchronizer.ensureCallCount, 0)
        XCTAssertEqual(transport.startCallCount, 0)
    }

    @MainActor
    func testSpeakingViewModelDoesNotSyncOrConnectWhenMicrophoneIsDenied() async {
        let synchronizer = FakeLessonSynchronizer()
        let transport = FakeSpeakingTurnTransport()
        let viewModel = SpeakingPracticeViewModel(
            lessonID: Self.sampleGeneratedLesson().lessonID,
            generatedLesson: Self.sampleGeneratedLesson(),
            lessonSynchronizer: synchronizer,
            transportFactory: { transport },
            microphonePermissionProvider: { false }
        )

        await viewModel.start()

        XCTAssertEqual(synchronizer.ensureCallCount, 0)
        XCTAssertEqual(transport.startCallCount, 0)
        XCTAssertTrue(viewModel.microphoneDenied)
        guard case .failed = viewModel.connectionState else {
            return XCTFail("Expected microphone denial to fail startup.")
        }
    }

    func testNowPlayingMetadataUsesCleanSwedishLabelsWithoutFilenames() {
        let dialogue = NowPlayingMetadata.lessonDialogue(lessonNumber: 12)
        XCTAssertEqual(dialogue.title, "Lektion 12 · Dialog")
        XCTAssertEqual(dialogue.artist, "Jaha")

        let speaking = NowPlayingMetadata.speakingPractice(lessonNumber: 7)
        XCTAssertEqual(speaking.title, "Lektion 7 · Talövning")
        XCTAssertEqual(speaking.artist, "Jaha")

        XCTAssertEqual(NowPlayingMetadata.lessonDialogue(lessonNumber: nil).title, "Dialog")
        XCTAssertEqual(NowPlayingMetadata.speakingPractice(lessonNumber: nil).title, "Talövning")
    }

    @MainActor
    func testAudioSessionCoordinatorLocksOutLessonPlayerWhileSpeakingIsActive() {
        let coordinator = AudioSessionCoordinator.shared
        defer { coordinator.releaseSpeaking() }

        let player = AudioPlayerController()
        XCTAssertTrue(coordinator.acquireLessonPlayer(player))
        XCTAssertEqual(coordinator.owner, .lessonPlayer)

        coordinator.acquireSpeaking()
        XCTAssertTrue(coordinator.isSpeakingActive)
        XCTAssertFalse(coordinator.acquireLessonPlayer(player))
        XCTAssertFalse(MPRemoteCommandCenter.shared().playCommand.isEnabled)

        coordinator.updateSpeakingNowPlaying(
            metadata: .speakingPractice(lessonNumber: 3),
            isPlaying: true
        )
        let nowPlayingTitle = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
        let nowPlayingArtist = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtist] as? String
        XCTAssertEqual(nowPlayingTitle, "Lektion 3 · Talövning")
        XCTAssertEqual(nowPlayingArtist, "Jaha")

        coordinator.releaseSpeaking()
        XCTAssertFalse(coordinator.isSpeakingActive)
        XCTAssertTrue(MPRemoteCommandCenter.shared().playCommand.isEnabled)
    }

    @MainActor
    func testSpeakingViewModelPreservesSessionAndPausesIdleEngineInBackground() async {
        let synchronizer = FakeLessonSynchronizer()
        let transport = FakeSpeakingTurnTransport()
        transport.turnHandler = { _, _, _, onCommitted, onSpeechStarted in
            onCommitted?(1, "Hej! Hur mår du?")
            onSpeechStarted("Hej! Hur mår du?")
            return SpeakingTurnResult(turnNumber: 1, tutorText: "Hej! Hur mår du?", practiceComplete: false)
        }
        let viewModel = SpeakingPracticeViewModel(
            lessonID: Self.sampleGeneratedLesson().lessonID,
            lessonNumber: 4,
            generatedLesson: Self.sampleGeneratedLesson(),
            lessonSynchronizer: synchronizer,
            transportFactory: { transport },
            microphonePermissionProvider: { true },
            planStatusProvider: { _ in SpeakingPlanStatus(exists: true, generating: false) }
        )

        await viewModel.start()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(viewModel.connectionState, .active)
        XCTAssertEqual(viewModel.phase, .learnerTurn)

        // Backgrounding on learnerTurn pauses idle engine without ending session.
        viewModel.didEnterBackground()
        XCTAssertEqual(viewModel.connectionState, .active)
        XCTAssertEqual(transport.stopCallCount, 0)
        XCTAssertEqual(transport.suspendCount, 1)

        viewModel.didBecomeActive()
        XCTAssertEqual(transport.resumeCount, 1)

        // Backgrounding while recording cancels only the recording and keeps the session alive.
        viewModel.talkButtonTapped()
        XCTAssertEqual(viewModel.phase, .recording)
        viewModel.didEnterBackground()
        XCTAssertEqual(viewModel.connectionState, .active)
        XCTAssertEqual(viewModel.phase, .learnerTurn)
        XCTAssertEqual(transport.cancelRecordingCount, 1)
        XCTAssertEqual(transport.stopCallCount, 0)
        XCTAssertEqual(transport.suspendCount, 2)

        await viewModel.end()
        XCTAssertEqual(transport.stopCallCount, 1)
    }

    @MainActor
    func testSpeakingViewModelFinishesTutorSpeechInBackgroundThenSuspendsEngine() async {
        let synchronizer = FakeLessonSynchronizer()
        let transport = FakeSpeakingTurnTransport()
        var finishSpeechContinuation: CheckedContinuation<Void, Never>?
        transport.turnHandler = { _, _, _, onCommitted, onSpeechStarted in
            onCommitted?(1, "Läraren pratar klart i bakgrunden.")
            onSpeechStarted("Läraren pratar klart i bakgrunden.")
            await withCheckedContinuation { continuation in
                finishSpeechContinuation = continuation
            }
            return SpeakingTurnResult(
                turnNumber: 1,
                tutorText: "Läraren pratar klart i bakgrunden.",
                practiceComplete: false
            )
        }
        let viewModel = SpeakingPracticeViewModel(
            lessonID: Self.sampleGeneratedLesson().lessonID,
            generatedLesson: Self.sampleGeneratedLesson(),
            lessonSynchronizer: synchronizer,
            transportFactory: { transport },
            microphonePermissionProvider: { true },
            planStatusProvider: { _ in SpeakingPlanStatus(exists: true, generating: false) }
        )

        await viewModel.start()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(viewModel.phase, .tutorSpeaking)

        // User backgrounds while tutor is speaking: engine stays active!
        viewModel.didEnterBackground()
        XCTAssertEqual(transport.suspendCount, 0)
        XCTAssertEqual(transport.stopCallCount, 0)

        // Tutor finishes speaking while still in background -> transitions to learnerTurn & suspends idle engine!
        finishSpeechContinuation?.resume()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(viewModel.phase, .learnerTurn)
        XCTAssertEqual(transport.suspendCount, 1)

        await viewModel.end()
    }

    @MainActor
    func testSpeakingViewModelReconcilesDroppedBackgroundTurnOnForegroundReturn() async {
        let synchronizer = FakeLessonSynchronizer()
        let transport = FakeSpeakingTurnTransport()
        var attempt = 0
        transport.turnHandler = { _, _, _, onCommitted, onSpeechStarted in
            attempt += 1
            if attempt == 1 {
                onCommitted?(1, "Hej!")
                onSpeechStarted("Hej!")
                return SpeakingTurnResult(turnNumber: 1, tutorText: "Hej!", practiceComplete: false)
            }
            throw URLError(.networkConnectionLost)
        }
        transport.statusHandler = {
            SpeakingSessionStatus(
                sessionID: "session-test-1",
                status: "awaiting_learner",
                turnNumber: 2,
                latestClientTurnID: "turn-2",
                latestTutorText: "Svaret som kom i bakgrunden.",
                hasLatestAudio: true,
                practiceComplete: false,
                remainingSeconds: 540
            )
        }
        transport.recoverHandler = { _, onCommitted, onSpeechStarted in
            onCommitted?(2, "Svaret som kom i bakgrunden.")
            onSpeechStarted("Svaret som kom i bakgrunden.")
            return SpeakingTurnResult(
                turnNumber: 2,
                tutorText: "Svaret som kom i bakgrunden.",
                practiceComplete: false
            )
        }
        transport.nextRecording = SpeakingRecording(wavData: Data([0, 1, 2, 3]), duration: 1.2)

        let viewModel = SpeakingPracticeViewModel(
            lessonID: Self.sampleGeneratedLesson().lessonID,
            generatedLesson: Self.sampleGeneratedLesson(),
            lessonSynchronizer: synchronizer,
            transportFactory: { transport },
            microphonePermissionProvider: { true },
            planStatusProvider: { _ in SpeakingPlanStatus(exists: true, generating: false) }
        )

        await viewModel.start()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(viewModel.phase, .learnerTurn)

        // Learner records & sends, then backgrounds right before network connection drops.
        viewModel.talkButtonTapped()
        viewModel.talkButtonTapped()
        viewModel.didEnterBackground()
        try? await Task.sleep(for: .milliseconds(40))

        // Foreground return triggers server reconciliation and plays the recovered turn 2!
        viewModel.didBecomeActive()
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(transport.recoverCount, 1)
        XCTAssertEqual(viewModel.latestTutorText, "Svaret som kom i bakgrunden.")
        XCTAssertEqual(viewModel.phase, .learnerTurn)
        XCTAssertEqual(viewModel.connectionState, .active)

        await viewModel.end()
    }

    private static func sampleGeneratedLesson() -> GeneratedLesson {
        GeneratedLesson(
            lessonID: "b1_stage_1_week_1_day_1",
            dialogue: (1...20).map { index in
                DialogueLine(speaker: index.isMultiple(of: 2) ? .Erik : .Anna, text: "Rad \(index)")
            },
            comprehensionQuestions: [
                GeneratedQuestion(id: "q1", questionSV: "Vad händer?"),
                GeneratedQuestion(id: "q2", questionSV: "Varför är det viktigt?"),
                GeneratedQuestion(id: "q3", questionSV: "Vad blir resultatet?")
            ],
            generatedAt: Date(timeIntervalSince1970: 0),
            model: "test",
            schemaVersion: 1,
            artifactID: nil,
            artifactScope: nil,
            recipeFingerprint: nil
        )
    }

    private static func sampleVocabularyPractice(
        status: VocabularyPracticeStatus = .active,
        answeredQuestionIDs: [String]
    ) -> VocabularyPractice {
        let questions = (1...5).map { index in
            VocabularyPracticeQuestion(id: "q\(index)", sentenceEN: "Sentence \(index)")
        }
        return VocabularyPractice(
            id: "practice-1",
            courseLevel: "B1",
            stageNumber: 1,
            status: status,
            currentQuestionIndex: 0,
            answeredCount: answeredQuestionIDs.count,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            completedAt: status == .completed ? Date(timeIntervalSince1970: 1) : nil,
            progressCutoffAbsoluteDay: 1,
            quiz: VocabularyPracticeQuiz(openingText: "Start", questions: questions),
            state: VocabularyPracticeState(
                currentQuestionIndex: 0,
                answeredQuestionIDs: answeredQuestionIDs,
                completed: status == .completed
            ),
            messages: []
        )
    }
}

@MainActor
private final class FakeLessonSynchronizer: LessonSynchronizing {
    private(set) var ensureCallCount = 0

    func ensureLessonSynced(
        lessonID: String,
        expectedGenerationIdentity: LessonGenerationIdentity
    ) async throws {
        ensureCallCount += 1
    }
}

private final class FakeSpeakingTurnTransport: SpeakingTurnTransport {
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var cancelRecordingCount = 0
    private(set) var suspendCount = 0
    private(set) var resumeCount = 0
    private(set) var recoverCount = 0
    var currentSessionID: String? = "session-test-1"
    var onRecordingInterrupted: (() -> Void)?
    var nextRecording: SpeakingRecording?
    var turnHandler: ((Data?, String?, (() async -> Void)?, ((Int?, String) -> Void)?, @escaping (String) -> Void) async throws -> SpeakingTurnResult)?
    var statusHandler: (() async throws -> SpeakingSessionStatus)?
    var recoverHandler: (((() async -> Void)?, ((Int?, String) -> Void)?, @escaping (String) -> Void) async throws -> SpeakingTurnResult?)?

    func start(lessonID: String) async throws -> SpeakingStartInfo {
        startCallCount += 1
        return SpeakingStartInfo(sessionID: currentSessionID, timeLimit: 600, expectedWait: nil)
    }

    func startRecording() throws {}

    func finishRecording() -> SpeakingRecording? {
        nextRecording
    }

    func cancelRecording() {
        cancelRecordingCount += 1
    }

    func suspendForBackgroundIdle() {
        suspendCount += 1
    }

    func resumeFromBackgroundIdle() throws {
        resumeCount += 1
    }

    func performTurn(
        audio: Data?,
        clientTurnID: String?,
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult {
        if let turnHandler {
            return try await turnHandler(audio, clientTurnID, beforeSpeech, onTurnCommitted, onTutorSpeechStarted)
        }
        return SpeakingTurnResult(practiceComplete: false)
    }

    func sessionStatus() async throws -> SpeakingSessionStatus {
        if let statusHandler {
            return try await statusHandler()
        }
        return SpeakingSessionStatus(
            sessionID: currentSessionID ?? "session-test-1",
            status: "awaiting_learner",
            turnNumber: 1,
            latestClientTurnID: nil,
            latestTutorText: "Hej!",
            hasLatestAudio: true,
            practiceComplete: false,
            remainingSeconds: 590
        )
    }

    func recoverLatestTurn(
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult? {
        recoverCount += 1
        if let recoverHandler {
            return try await recoverHandler(beforeSpeech, onTurnCommitted, onTutorSpeechStarted)
        }
        return nil
    }

    func replayLastTutorSpeech() async {}

    func suggestReply() async throws -> String {
        ""
    }

    func translateTutorLine() async throws -> SpeakingTutorTranslation {
        SpeakingTutorTranslation(text: "", translation: "")
    }

    func stop(notifyServer: Bool) async {
        stopCallCount += 1
    }
}
