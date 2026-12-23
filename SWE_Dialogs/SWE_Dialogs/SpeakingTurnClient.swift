import AVFoundation
import Foundation
import OSLog

struct SpeakingRecording {
    let wavData: Data
    let duration: TimeInterval
}

struct SpeakingTurnResult: Equatable {
    let turnNumber: Int?
    let tutorText: String
    let practiceComplete: Bool

    init(turnNumber: Int? = nil, tutorText: String = "", practiceComplete: Bool) {
        self.turnNumber = turnNumber
        self.tutorText = tutorText
        self.practiceComplete = practiceComplete
    }
}

enum SpeakingTurnClientError: LocalizedError {
    case notStarted
    case recordingFailed
    case interrupted(String)

    var errorDescription: String? {
        switch self {
        case .notStarted:
            return "Speaking practice has not started."
        case .recordingFailed:
            return "The microphone recording could not be started."
        case .interrupted(let message):
            return message
        }
    }
}

struct SpeakingStartInfo: Equatable {
    let sessionID: String?
    /// The session's hard time limit.
    let timeLimit: TimeInterval
    /// How long the tutor's opening is expected to take, when the server knows.
    let expectedWait: TimeInterval?

    init(sessionID: String? = nil, timeLimit: TimeInterval, expectedWait: TimeInterval?) {
        self.sessionID = sessionID
        self.timeLimit = timeLimit
        self.expectedWait = expectedWait
    }
}

protocol SpeakingTurnTransport: AnyObject {
    var currentSessionID: String? { get }
    var onRecordingInterrupted: (() -> Void)? { get set }

    /// Opens a server practice session and prepares audio.
    func start(lessonID: String) async throws -> SpeakingStartInfo
    /// Reattaches audio transport to an existing live server session ID.
    func resumeSession(lessonID: String, sessionID: String) throws
    func startRecording() throws
    func finishRecording() -> SpeakingRecording?
    func cancelRecording()
    /// Pauses the idle audio engine while waiting on the learner in the background so iOS can suspend cleanly.
    func suspendForBackgroundIdle()
    /// Wakes the audio engine after returning to the foreground.
    func resumeFromBackgroundIdle() throws
    /// Sends a recording (nil for the tutor's opening) and returns after the tutor's reply has finished playing.
    /// `beforeSpeech` runs once the reply's first audio arrives and holds playback until it returns.
    /// `onTurnCommitted` runs as soon as the turn metadata arrives from the server.
    /// `onTutorSpeechStarted` receives the written reply as buffered playback starts.
    func performTurn(
        audio: Data?,
        clientTurnID: String?,
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult
    /// Queries the server session snapshot for foreground reconciliation.
    func sessionStatus() async throws -> SpeakingSessionStatus
    /// Attaches to an active turn or replays the latest committed turn from the server (`nil` on 204).
    func recoverLatestTurn(
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult?
    /// Plays the last tutor reply again from the cached audio; returns when it has finished playing.
    func replayLastTutorSpeech() async
    /// Asks the server's Replier for a reply the learner could give to the tutor's latest line.
    func suggestReply() async throws -> String
    /// English translation of the tutor's latest line (the server prepares it while the line is spoken).
    func translateTutorLine() async throws -> SpeakingTutorTranslation
    /// English translation of the Replier's suggested reply.
    func translateReplyHint() async throws -> SpeakingTutorTranslation
    func stop(notifyServer: Bool) async
}

extension SpeakingTurnTransport {
    func translateReplyHint() async throws -> SpeakingTutorTranslation {
        throw SpeakingTurnClientError.notStarted
    }
    var currentSessionID: String? { nil }
    var onRecordingInterrupted: (() -> Void)? {
        get { nil }
        set {}
    }

    func resumeSession(lessonID: String, sessionID: String) throws {}
    func cancelRecording() {}
    func suspendForBackgroundIdle() {}
    func resumeFromBackgroundIdle() throws {}

    func sessionStatus() async throws -> SpeakingSessionStatus {
        throw SpeakingTurnClientError.notStarted
    }

    func recoverLatestTurn(
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult? {
        nil
    }

    func stop() async {
        await stop(notifyServer: true)
    }
}

final class SpeakingTurnClient: SpeakingTurnTransport {
    private static let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )!
    private static let startupBufferMilliseconds = 250
    private static let startupBufferBytes = Int(playbackFormat.sampleRate) * startupBufferMilliseconds / 1_000
        * MemoryLayout<Int16>.size
    private static let logger = Logger(subsystem: "dima.SWE-Dialogs", category: "SpeakingPlayback")

    private let nowPlayingMetadata: NowPlayingMetadata
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var lessonID: String?
    private var sessionID: String?
    private var pendingBuffers = 0
    private var turnGeneration = 0
    private var streamFinished = false
    private var isSuspendedForIdle = false
    private var didRegisterNotifications = false
    private var playbackContinuation: CheckedContinuation<Void, Never>?
    private var tutorStartupTask: Task<Void, Never>?
    private var lastTutorAudio: [Data] = []

    var onRecordingInterrupted: (() -> Void)?

    var currentSessionID: String? {
        sessionID
    }

    init(lessonNumber: Int? = nil) {
        self.nowPlayingMetadata = .speakingPractice(lessonNumber: lessonNumber)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playbackFormat)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func start(lessonID: String) async throws -> SpeakingStartInfo {
        AudioSessionCoordinator.shared.acquireSpeaking()
        registerNotificationsIfNeeded()
        do {
            try activateAudioEngine()
            let session = try await BackendClient.shared.startSpeakingSession(lessonID: lessonID)
            self.lessonID = lessonID
            self.sessionID = session.sessionID
            self.isSuspendedForIdle = false
            AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                metadata: nowPlayingMetadata,
                isPlaying: false
            )
            return SpeakingStartInfo(
                sessionID: session.sessionID,
                timeLimit: TimeInterval(max(session.timeoutSeconds, 1)),
                expectedWait: session.expectedWaitSeconds.map { TimeInterval(max($0, 1)) }
            )
        } catch {
            unregisterNotifications()
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            AudioSessionCoordinator.shared.releaseSpeaking()
            throw error
        }
    }

    func resumeSession(lessonID: String, sessionID: String) throws {
        AudioSessionCoordinator.shared.acquireSpeaking()
        registerNotificationsIfNeeded()
        do {
            try activateAudioEngine()
            self.lessonID = lessonID
            self.sessionID = sessionID
            self.isSuspendedForIdle = false
            AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                metadata: nowPlayingMetadata,
                isPlaying: false
            )
        } catch {
            unregisterNotifications()
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            AudioSessionCoordinator.shared.releaseSpeaking()
            throw error
        }
    }

    func startRecording() throws {
        try resumeFromBackgroundIdle()
        let url = FileManager.default.temporaryDirectory.appending(path: "speaking-turn-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        guard recorder.record() else {
            throw SpeakingTurnClientError.recordingFailed
        }
        self.recorder = recorder
        recordingURL = url
    }

    func finishRecording() -> SpeakingRecording? {
        guard let recorder, let recordingURL else { return nil }
        let duration = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        self.recordingURL = nil
        defer { try? FileManager.default.removeItem(at: recordingURL) }
        guard let data = try? Data(contentsOf: recordingURL) else { return nil }
        return SpeakingRecording(wavData: data, duration: duration)
    }

    func cancelRecording() {
        recorder?.stop()
        recorder = nil
        if let recordingURL {
            try? FileManager.default.removeItem(at: recordingURL)
        }
        recordingURL = nil
    }

    func suspendForBackgroundIdle() {
        guard sessionID != nil, !isSuspendedForIdle else { return }
        isSuspendedForIdle = true
        tutorStartupTask?.cancel()
        tutorStartupTask = nil
        player.stop()
        pendingBuffers = 0
        resumePlaybackWaiter()
        engine.pause()
        AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
            metadata: nowPlayingMetadata,
            isPlaying: false
        )
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func resumeFromBackgroundIdle() throws {
        guard sessionID != nil else { return }
        if isSuspendedForIdle || !engine.isRunning {
            isSuspendedForIdle = false
            try activateAudioEngine()
        }
    }

    func performTurn(
        audio: Data?,
        clientTurnID: String?,
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult {
        guard let lessonID, let sessionID else {
            throw SpeakingTurnClientError.notStarted
        }
        let events = BackendClient.shared.speakingTurnEvents(
            lessonID: lessonID,
            sessionID: sessionID,
            audio: audio,
            clientTurnID: clientTurnID
        )
        guard let result = try await consumeTurnStream(
            events: events,
            beforeSpeech: beforeSpeech,
            onTurnCommitted: onTurnCommitted,
            onTutorSpeechStarted: onTutorSpeechStarted
        ) else {
            throw BackendError.invalidResponse
        }
        return result
    }

    func sessionStatus() async throws -> SpeakingSessionStatus {
        guard let lessonID, let sessionID else {
            throw SpeakingTurnClientError.notStarted
        }
        return try await BackendClient.shared.speakingSessionStatus(lessonID: lessonID, sessionID: sessionID)
    }

    func recoverLatestTurn(
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult? {
        guard let lessonID, let sessionID else {
            throw SpeakingTurnClientError.notStarted
        }
        let events = BackendClient.shared.speakingLatestTurnEvents(lessonID: lessonID, sessionID: sessionID)
        return try await consumeTurnStream(
            events: events,
            beforeSpeech: beforeSpeech,
            onTurnCommitted: onTurnCommitted,
            onTutorSpeechStarted: onTutorSpeechStarted
        )
    }

    func replayLastTutorSpeech() async {
        guard !lastTutorAudio.isEmpty, (try? preparePlayback()) != nil else { return }
        let totalBytes = lastTutorAudio.reduce(0) { $0 + $1.count }
        let duration = Double(totalBytes) / (Self.playbackFormat.sampleRate * Double(MemoryLayout<Int16>.size))
        for pcm in lastTutorAudio {
            schedule(pcm)
        }
        player.play()
        AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
            metadata: nowPlayingMetadata,
            isPlaying: true,
            isLiveStream: false,
            duration: duration,
            elapsed: 0
        )
        await waitForPlayback()
        AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
            metadata: nowPlayingMetadata,
            isPlaying: false,
            isLiveStream: false,
            duration: duration,
            elapsed: duration
        )
    }

    func suggestReply() async throws -> String {
        guard let lessonID, let sessionID else {
            throw SpeakingTurnClientError.notStarted
        }
        return try await BackendClient.shared.speakingReplyHint(lessonID: lessonID, sessionID: sessionID)
    }

    func translateTutorLine() async throws -> SpeakingTutorTranslation {
        guard let lessonID, let sessionID else {
            throw SpeakingTurnClientError.notStarted
        }
        return try await BackendClient.shared.speakingTutorTranslation(lessonID: lessonID, sessionID: sessionID)
    }

    func translateReplyHint() async throws -> SpeakingTutorTranslation {
        guard let lessonID, let sessionID else {
            throw SpeakingTurnClientError.notStarted
        }
        return try await BackendClient.shared.speakingReplyHintTranslation(lessonID: lessonID, sessionID: sessionID)
    }

    func stop(notifyServer: Bool = true) async {
        unregisterNotifications()
        tutorStartupTask?.cancel()
        tutorStartupTask = nil
        lastTutorAudio = []
        cancelRecording()
        if !isSuspendedForIdle && engine.isRunning {
            await fadeOutOutput()
        }
        player.stop()
        engine.stop()
        engine.mainMixerNode.outputVolume = 1
        isSuspendedForIdle = false
        resumePlaybackWaiter()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        AudioSessionCoordinator.shared.releaseSpeaking()

        if let lessonID, let sessionID {
            self.lessonID = nil
            self.sessionID = nil
            if notifyServer {
                await BackendClient.shared.endSpeakingSession(lessonID: lessonID, sessionID: sessionID)
            }
        }
    }

    private func consumeTurnStream(
        events: AsyncThrowingStream<SpeakingTurnEvent, Error>,
        beforeSpeech: (() async -> Void)?,
        onTurnCommitted: ((Int?, String) -> Void)?,
        onTutorSpeechStarted: @escaping (String) -> Void
    ) async throws -> SpeakingTurnResult? {
        try preparePlayback()

        var sawEvent = false
        var receivedAudio: [Data] = []
        var turnNumber: Int?
        var practiceComplete = false
        var tutorText = ""
        var tutorStarted = false
        var queuedBytes = 0
        let clock = ContinuousClock()

        func startTutorSpeech() {
            guard !tutorStarted, pendingBuffers > 0 else { return }
            tutorStarted = true
            tutorStartupTask?.cancel()
            tutorStartupTask = nil
            if !engine.isRunning {
                try? activateAudioEngine()
            }
            player.play()
            AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                metadata: nowPlayingMetadata,
                isPlaying: true
            )
            onTutorSpeechStarted(tutorText)
        }

        do {
            for try await event in events {
                sawEvent = true
                switch event {
                case .turn(let number, let say, let complete):
                    turnNumber = number
                    tutorText = say
                    practiceComplete = complete
                    onTurnCommitted?(number, say)
                case .audio(let pcm):
                    guard pcm.count >= MemoryLayout<Int16>.size else { continue }
                    let startupDeadline = receivedAudio.isEmpty
                        ? clock.now.advanced(by: .milliseconds(Self.startupBufferMilliseconds))
                        : nil
                    if startupDeadline != nil, let beforeSpeech {
                        // Later audio queues in the event stream meanwhile.
                        await beforeSpeech()
                    }
                    try Task.checkCancellation()
                    receivedAudio.append(pcm)
                    schedule(pcm)
                    guard !tutorStarted else { continue }
                    queuedBytes += pcm.count
                    if queuedBytes >= Self.startupBufferBytes {
                        startTutorSpeech()
                    } else if let startupDeadline {
                        tutorStartupTask = Task {
                            try? await clock.sleep(until: startupDeadline)
                            guard !Task.isCancelled else { return }
                            startTutorSpeech()
                        }
                    }
                case .done:
                    try Task.checkCancellation()
                    startTutorSpeech()
                case .interrupted(let message):
                    throw SpeakingTurnClientError.interrupted(message)
                }
            }
            guard sawEvent else { return nil }
            try Task.checkCancellation()
            lastTutorAudio = receivedAudio
            startTutorSpeech()
        } catch {
            if !receivedAudio.isEmpty {
                lastTutorAudio = receivedAudio
            }
            tutorStartupTask?.cancel()
            tutorStartupTask = nil
            player.stop()
            pendingBuffers = 0
            resumePlaybackWaiter()
            AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                metadata: nowPlayingMetadata,
                isPlaying: false
            )
            throw error
        }
        await waitForPlayback()
        AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
            metadata: nowPlayingMetadata,
            isPlaying: false
        )
        return SpeakingTurnResult(
            turnNumber: turnNumber,
            tutorText: tutorText,
            practiceComplete: practiceComplete
        )
    }

    private func activateAudioEngine() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audioSession.setActive(true)
        engine.mainMixerNode.outputVolume = 1
        if !engine.isRunning {
            try engine.start()
        }
    }

    /// Ramps the output down and lets the hardware play out what it already
    /// holds, so stopping the engine and releasing the session neither cuts
    /// the last word nor clicks.
    private func fadeOutOutput() async {
        guard engine.isRunning else { return }
        let mixer = engine.mainMixerNode
        let steps = 8
        for step in 1...steps {
            mixer.outputVolume = 1 - Float(step) / Float(steps)
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(150))
    }

    private func preparePlayback() throws {
        try resumeFromBackgroundIdle()
        turnGeneration += 1
        player.stop()
        pendingBuffers = 0
        streamFinished = false
        resumePlaybackWaiter()
        if !engine.isRunning {
            try activateAudioEngine()
        }
    }

    private func schedule(_ pcm: Data) {
        let frameCount = pcm.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.playbackFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let samples = buffer.floatChannelData?[0] else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        pcm.withUnsafeBytes { raw in
            let source = raw.bindMemory(to: Int16.self)
            for index in 0..<frameCount {
                samples[index] = Float(Int16(littleEndian: source[index])) / 32_768
            }
        }
        if pendingBuffers == 0, player.isPlaying {
            Self.logger.notice("Speaking audio resumed after the playback queue drained")
        }
        pendingBuffers += 1
        let generation = turnGeneration
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Buffers flushed by stopping an earlier turn must not count against the current one.
                guard let self, self.turnGeneration == generation else { return }
                self.pendingBuffers -= 1
                if self.streamFinished && self.pendingBuffers <= 0 {
                    self.resumePlaybackWaiter()
                }
            }
        }
    }

    private func waitForPlayback() async {
        streamFinished = true
        guard pendingBuffers > 0, player.isPlaying else { return }
        await withCheckedContinuation { continuation in
            playbackContinuation = continuation
        }
    }

    private func resumePlaybackWaiter() {
        let continuation = playbackContinuation
        playbackContinuation = nil
        continuation?.resume()
    }

    private func registerNotificationsIfNeeded() {
        guard !didRegisterNotifications else { return }
        didRegisterNotifications = true
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        center.addObserver(
            self,
            selector: #selector(handleAudioInterruption),
            name: AVAudioSession.interruptionNotification,
            object: session
        )
        center.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: session
        )
        center.addObserver(
            self,
            selector: #selector(handleEngineConfigurationChange),
            name: .AVAudioEngineConfigurationChange,
            object: engine
        )
        center.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: session
        )
    }

    private func unregisterNotifications() {
        guard didRegisterNotifications else { return }
        didRegisterNotifications = false
        NotificationCenter.default.removeObserver(self)
    }

    @objc
    private func handleAudioInterruption(_ notification: Notification) {
        guard
            let userInfo = notification.userInfo,
            let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: typeValue)
        else {
            return
        }

        switch type {
        case .began:
            if recorder != nil {
                cancelRecording()
                onRecordingInterrupted?()
            }
            if player.isPlaying {
                player.pause()
                AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                    metadata: nowPlayingMetadata,
                    isPlaying: false
                )
            }
        case .ended:
            guard sessionID != nil, !isSuspendedForIdle else {
                resumePlaybackWaiter()
                return
            }
            let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            let restarted = (try? activateAudioEngine()) != nil
            if restarted, options.contains(.shouldResume), pendingBuffers > 0 {
                player.play()
                AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                    metadata: nowPlayingMetadata,
                    isPlaying: true
                )
            } else {
                player.stop()
                pendingBuffers = 0
                AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                    metadata: nowPlayingMetadata,
                    isPlaying: false
                )
                resumePlaybackWaiter()
            }
        @unknown default:
            break
        }
    }

    @objc
    private func handleRouteChange(_ notification: Notification) {
        guard sessionID != nil, !isSuspendedForIdle else { return }
        guard
            let userInfo = notification.userInfo,
            let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
        else {
            return
        }
        if !engine.isRunning {
            try? activateAudioEngine()
        }
        if reason == .oldDeviceUnavailable, playbackContinuation != nil, !player.isPlaying {
            player.stop()
            pendingBuffers = 0
            AudioSessionCoordinator.shared.updateSpeakingNowPlaying(
                metadata: nowPlayingMetadata,
                isPlaying: false
            )
            resumePlaybackWaiter()
        }
    }

    @objc
    private func handleEngineConfigurationChange(_ notification: Notification) {
        guard sessionID != nil, !isSuspendedForIdle else { return }
        if !engine.isRunning {
            try? activateAudioEngine()
        }
        if playbackContinuation != nil, !player.isPlaying {
            pendingBuffers = 0
            resumePlaybackWaiter()
        }
    }

    @objc
    private func handleMediaServicesReset(_ notification: Notification) {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playbackFormat)
        pendingBuffers = 0
        resumePlaybackWaiter()
        if sessionID != nil, !isSuspendedForIdle {
            try? activateAudioEngine()
        }
    }
}
