import Combine
import Foundation
import AppKit
import MediaPlayer

/// Adapts the MPD client state and controls to macOS's system Now Playing interface.
@MainActor
final class NowPlayingBridge {
    private let connection: MPDConnection
    private var observation: AnyCancellable?
    private let infoCenter = MPNowPlayingInfoCenter.default()
    private let commands = MPRemoteCommandCenter.shared()

    init(connection: MPDConnection) {
        self.connection = connection
        configureCommands()
        observation = connection.$trackTitle
            .combineLatest(connection.$isPlaying, connection.$albumArtwork)
            .combineLatest(connection.$elapsedTime, connection.$trackDuration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] current, elapsedTime, duration in
                self?.publish(
                    title: current.0,
                    isPlaying: current.1,
                    artworkData: current.2,
                    elapsedTime: elapsedTime,
                    duration: duration
                )
            }
    }

    private func configureCommands() {
        commands.playCommand.isEnabled = true
        commands.pauseCommand.isEnabled = true
        commands.previousTrackCommand.isEnabled = true
        commands.nextTrackCommand.isEnabled = true
        commands.togglePlayPauseCommand.isEnabled = true
        commands.changePlaybackPositionCommand.isEnabled = true
        commands.playCommand.addTarget { [weak self] _ in
            self?.connection.play()
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            self?.connection.pause()
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.connection.isPlaying {
                self.connection.pause()
            } else {
                self.connection.play()
            }
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            self?.connection.previous()
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            self?.connection.next()
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            self.connection.seek(to: event.positionTime)
            return .success
        }
    }

    private func publish(title: String?, isPlaying: Bool, artworkData: Data?, elapsedTime: TimeInterval, duration: TimeInterval?) {
        guard let title, !title.isEmpty else {
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }
        var nowPlayingInfo: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let duration {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artworkData, let image = NSImage(data: artworkData) {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        infoCenter.nowPlayingInfo = nowPlayingInfo
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }
}
