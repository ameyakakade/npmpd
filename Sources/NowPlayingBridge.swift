import Combine
import Foundation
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
            .combineLatest(connection.$isPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] title, isPlaying in
                self?.publish(title: title, isPlaying: isPlaying)
            }
    }

    private func configureCommands() {
        commands.playCommand.isEnabled = true
        commands.pauseCommand.isEnabled = true
        commands.togglePlayPauseCommand.isEnabled = false
        commands.playCommand.addTarget { [weak self] _ in
            self?.connection.play()
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            self?.connection.pause()
            return .success
        }
    }

    private func publish(title: String?, isPlaying: Bool) {
        guard let title, !title.isEmpty else {
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            return
        }
        infoCenter.nowPlayingInfo = [MPMediaItemPropertyTitle: title]
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }
}
