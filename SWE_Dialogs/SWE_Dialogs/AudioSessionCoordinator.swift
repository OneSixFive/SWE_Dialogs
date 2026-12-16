import Foundation
import MediaPlayer
import UIKit

struct NowPlayingMetadata: Equatable, Sendable {
    let title: String
    let artist: String

    static let appArtist = "Jaha"

    static func lessonDialogue(lessonNumber: Int?) -> NowPlayingMetadata {
        let title = lessonNumber.map { "Lektion \($0) · Dialog" } ?? "Dialog"
        return NowPlayingMetadata(title: title, artist: appArtist)
    }

    static func speakingPractice(lessonNumber: Int?) -> NowPlayingMetadata {
        let title = lessonNumber.map { "Lektion \($0) · Talövning" } ?? "Talövning"
        return NowPlayingMetadata(title: title, artist: appArtist)
    }
}

/// Coordinates `AVAudioSession` ownership, `MPRemoteCommandCenter`, and `MPNowPlayingInfoCenter`
/// so Lesson Dialogue playback and Speaking Practice never flip each other's audio category.
@MainActor
final class AudioSessionCoordinator {
    enum Owner: Equatable {
        case none
        case lessonPlayer
        case speaking
    }

    static let shared = AudioSessionCoordinator()

    private(set) var owner: Owner = .none
    private weak var registeredLessonPlayer: AudioPlayerController?

    lazy var artwork: MPMediaItemArtwork? = {
        guard let image = UIImage(named: "NowPlayingArtwork") else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }()

    private init() {}

    var isSpeakingActive: Bool {
        owner == .speaking
    }

    func registerLessonPlayer(_ controller: AudioPlayerController) {
        registeredLessonPlayer = controller
    }

    func acquireLessonPlayer(_ controller: AudioPlayerController) -> Bool {
        guard owner != .speaking else { return false }
        registeredLessonPlayer = controller
        owner = .lessonPlayer
        setLessonRemoteCommandsEnabled(true)
        return true
    }

    func acquireSpeaking() {
        registeredLessonPlayer?.stopPlayback()
        owner = .speaking
        setLessonRemoteCommandsEnabled(false)
    }

    func releaseSpeaking() {
        guard owner == .speaking else { return }
        if let player = registeredLessonPlayer, player.currentURL != nil {
            owner = .lessonPlayer
            setLessonRemoteCommandsEnabled(true)
            player.refreshNowPlayingIfPermitted()
        } else {
            owner = .none
            setLessonRemoteCommandsEnabled(true)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    func updateSpeakingNowPlaying(
        metadata: NowPlayingMetadata,
        isPlaying: Bool,
        isLiveStream: Bool = true,
        duration: TimeInterval? = nil,
        elapsed: TimeInterval = 0
    ) {
        guard owner == .speaking else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPMediaItemPropertyArtist: metadata.artist,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if isLiveStream && duration == nil {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        } else if let duration, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if #available(iOS 16.0, *) {
            info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func buildNowPlayingInfo(
        metadata: NowPlayingMetadata,
        duration: TimeInterval,
        currentTime: TimeInterval,
        isPlaying: Bool
    ) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPMediaItemPropertyArtist: metadata.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if #available(iOS 16.0, *) {
            info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        }
        return info
    }

    private func setLessonRemoteCommandsEnabled(_ enabled: Bool) {
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.isEnabled = enabled
        commandCenter.pauseCommand.isEnabled = enabled
        commandCenter.togglePlayPauseCommand.isEnabled = enabled
        commandCenter.changePlaybackPositionCommand.isEnabled = enabled
    }
}
