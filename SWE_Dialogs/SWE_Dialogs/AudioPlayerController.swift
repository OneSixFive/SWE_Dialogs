import AVFoundation
import Combine
import Foundation
import MediaPlayer

final class AudioPlayerController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var isPlaying = false
    @Published private(set) var isScrubbing = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var currentURL: URL?
    @Published private(set) var metadata: NowPlayingMetadata = .lessonDialogue(lessonNumber: nil)

    private static weak var activeController: AudioPlayerController?
    private static var didConfigureRemoteCommands = false

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var shouldResumeAfterScrub = false

    override init() {
        super.init()
        configureRemoteCommandsIfNeeded()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionInterruption),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func load(url: URL, metadata: NowPlayingMetadata? = nil) {
        let resolvedMetadata = metadata ?? .lessonDialogue(lessonNumber: nil)
        self.metadata = resolvedMetadata
        AudioSessionCoordinator.shared.registerLessonPlayer(self)

        // Reloading the exact same file (for example after foreground audio reconciliation)
        // must not reset playback position or pause active background playback.
        if currentURL == url, player != nil {
            updateNowPlayingInfo()
            return
        }

        do {
            if !AudioSessionCoordinator.shared.isSpeakingActive {
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.playback, mode: .default)
                try audioSession.setActive(true)
            }

            player = try AVAudioPlayer(contentsOf: url)
            player?.delegate = self
            if !AudioSessionCoordinator.shared.isSpeakingActive {
                player?.prepareToPlay()
            }

            currentURL = url
            currentTime = 0
            duration = player?.duration ?? 0
            isPlaying = false
            isScrubbing = false
            shouldResumeAfterScrub = false
            stopTimer()
            updateNowPlayingInfo()
        } catch {
            player = nil
            currentURL = nil
            currentTime = 0
            duration = 0
            isPlaying = false
            isScrubbing = false
            shouldResumeAfterScrub = false
            stopTimer()
            if !AudioSessionCoordinator.shared.isSpeakingActive {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
        }
    }

    func togglePlayback() {
        guard let player else { return }

        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
            updateNowPlayingInfo()
        } else {
            guard AudioSessionCoordinator.shared.acquireLessonPlayer(self) else { return }
            Self.activeController = self
            activateAudioSessionIfNeeded()
            player.play()
            isPlaying = true
            startTimer()
            updateNowPlayingInfo()
        }
    }

    func stopPlayback() {
        pause()
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = max(0, min(time, player.duration))
        player.currentTime = clamped
        currentTime = clamped
        updateNowPlayingInfo()
    }

    func beginScrubbing() {
        guard let player else { return }
        guard !isScrubbing else { return }

        shouldResumeAfterScrub = player.isPlaying
        isScrubbing = true

        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
            updateNowPlayingInfo()
        }
    }

    func scrub(to time: TimeInterval) {
        seek(to: time)
    }

    func endScrubbing() {
        guard let player else { return }
        guard isScrubbing else { return }

        isScrubbing = false

        if shouldResumeAfterScrub, AudioSessionCoordinator.shared.acquireLessonPlayer(self) {
            Self.activeController = self
            activateAudioSessionIfNeeded()
            player.play()
            isPlaying = true
            startTimer()
        }

        shouldResumeAfterScrub = false
        updateNowPlayingInfo()
    }

    func refreshNowPlayingIfPermitted() {
        updateNowPlayingInfo()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                finishPlayback(player)
            }
        } else {
            DispatchQueue.main.async { [weak self, weak player] in
                guard let player else { return }
                self?.finishPlayback(player)
            }
        }
    }

    private func finishPlayback(_ player: AVAudioPlayer) {
        isPlaying = false
        stopTimer()
        currentTime = player.currentTime
        updateNowPlayingInfo()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                self.duration = player.duration
                self.updateNowPlayingInfo()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func play() {
        guard let player else { return }
        guard AudioSessionCoordinator.shared.acquireLessonPlayer(self) else { return }
        Self.activeController = self
        if !player.isPlaying {
            activateAudioSessionIfNeeded()
            player.play()
            isPlaying = true
            startTimer()
            updateNowPlayingInfo()
        }
    }

    private func pause() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
            updateNowPlayingInfo()
        }
    }

    private func configureRemoteCommandsIfNeeded() {
        guard !Self.didConfigureRemoteCommands else { return }
        Self.didConfigureRemoteCommands = true

        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.isEnabled = true

        commandCenter.playCommand.addTarget { _ in
            guard !AudioSessionCoordinator.shared.isSpeakingActive,
                  Self.activeController != nil else { return .commandFailed }
            DispatchQueue.main.async {
                Self.activeController?.play()
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in
            guard !AudioSessionCoordinator.shared.isSpeakingActive,
                  Self.activeController != nil else { return .commandFailed }
            DispatchQueue.main.async {
                Self.activeController?.pause()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { _ in
            guard !AudioSessionCoordinator.shared.isSpeakingActive,
                  Self.activeController != nil else { return .commandFailed }
            DispatchQueue.main.async {
                Self.activeController?.togglePlayback()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.addTarget { event in
            guard !AudioSessionCoordinator.shared.isSpeakingActive,
                  Self.activeController != nil,
                  let positionEvent = event as? MPChangePlaybackPositionCommandEvent
            else {
                return .commandFailed
            }
            DispatchQueue.main.async {
                Self.activeController?.seek(to: positionEvent.positionTime)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard currentURL != nil, !AudioSessionCoordinator.shared.isSpeakingActive else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = AudioSessionCoordinator.shared.buildNowPlayingInfo(
            metadata: metadata,
            duration: duration,
            currentTime: currentTime,
            isPlaying: isPlaying
        )
    }

    private func activateAudioSessionIfNeeded() {
        guard !AudioSessionCoordinator.shared.isSpeakingActive else { return }
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default)
            try audioSession.setActive(true)
        } catch {
            // Leave playback attempt to AVAudioPlayer even if activation fails.
        }
    }

    @objc
    private func handleAudioSessionInterruption(_ notification: Notification) {
        guard !AudioSessionCoordinator.shared.isSpeakingActive else { return }
        guard
            let userInfo = notification.userInfo,
            let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: typeValue)
        else {
            return
        }

        switch type {
        case .began:
            if isPlaying {
                pause()
            }
        case .ended:
            let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if options.contains(.shouldResume) {
                play()
            }
        @unknown default:
            break
        }
    }

    @objc
    private func handleAudioSessionRouteChange(_ notification: Notification) {
        guard !AudioSessionCoordinator.shared.isSpeakingActive else { return }
        guard
            let userInfo = notification.userInfo,
            let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
        else {
            return
        }
        if reason == .oldDeviceUnavailable, let player, !player.isPlaying, isPlaying {
            isPlaying = false
            stopTimer()
            currentTime = player.currentTime
            updateNowPlayingInfo()
        }
    }
}
