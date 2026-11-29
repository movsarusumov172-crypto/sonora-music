import Foundation
import MediaPlayer
import UIKit

/// Действия, которые приходят с экрана блокировки, из Пункта управления и от наушников.
struct RemoteCommandHandlers {
    let play: @MainActor () -> Void
    let pause: @MainActor () -> Void
    let togglePlayPause: @MainActor () -> Void
    let next: @MainActor () -> Void
    let previous: @MainActor () -> Void
    let seek: @MainActor (Double) -> Void
    let changeRate: @MainActor (Float) -> Void
}

/// Информация «Сейчас играет» и удалённые команды (`MPNowPlayingInfoCenter`,
/// `MPRemoteCommandCenter`).
@MainActor
final class NowPlayingManager {
    private let infoCenter = MPNowPlayingInfoCenter.default()
    private let commandCenter = MPRemoteCommandCenter.shared()
    private var artworkTrackID: UUID?
    private var artwork: MPMediaItemArtwork?

    func configureRemoteCommands(
        _ handlers: RemoteCommandHandlers,
        supportedRates: [Float]
    ) {
        // Команды могут прийти не с главного потока: всё уходит на главный актор.
        addHandler(commandCenter.playCommand, handlers.play)
        addHandler(commandCenter.pauseCommand, handlers.pause)
        addHandler(commandCenter.togglePlayPauseCommand, handlers.togglePlayPause)
        addHandler(commandCenter.nextTrackCommand, handlers.next)
        addHandler(commandCenter.previousTrackCommand, handlers.previous)

        commandCenter.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in handlers.seek(position) }
            return .success
        }

        commandCenter.changePlaybackRateCommand.supportedPlaybackRates = supportedRates.map {
            NSNumber(value: $0)
        }
        commandCenter.changePlaybackRateCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else {
                return .commandFailed
            }
            let rate = event.playbackRate
            Task { @MainActor in handlers.changeRate(rate) }
            return .success
        }

        // Перемотка ±15 с на экране блокировки заменила бы кнопки треков — оставляем треки.
        commandCenter.skipForwardCommand.isEnabled = false
        commandCenter.skipBackwardCommand.isEnabled = false
    }

    struct Snapshot {
        let track: Track
        let elapsedSeconds: Double
        let durationSeconds: Double
        let rate: Float
        let isPlaying: Bool
    }

    /// Обновляет карточку на экране блокировки. Вызывается при смене трека, паузе, перемотке
    /// и смене скорости — между ними система сама двигает время по скорости воспроизведения.
    func update(_ snapshot: Snapshot) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: snapshot.track.title,
            MPMediaItemPropertyArtist: snapshot.track.artist,
            MPMediaItemPropertyPlaybackDuration: snapshot.durationSeconds,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.elapsedSeconds,
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.isPlaying ? snapshot.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: snapshot.rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = snapshot.track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if artworkTrackID == snapshot.track.id, let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        infoCenter.nowPlayingInfo = info
    }

    func updateArtwork(_ image: UIImage, for trackID: UUID) {
        artworkTrackID = trackID
        let artwork = Self.makeArtwork(image)
        self.artwork = artwork
        guard var info = infoCenter.nowPlayingInfo else { return }
        info[MPMediaItemPropertyArtwork] = artwork
        infoCenter.nowPlayingInfo = info
    }

    func clear() {
        artworkTrackID = nil
        artwork = nil
        infoCenter.nowPlayingInfo = nil
    }

    private func addHandler(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
        command.isEnabled = true
        command.addTarget { _ in
            Task { @MainActor in action() }
            return .success
        }
    }

    /// Обработчик обложки система вызывает с фонового потока, поэтому он создаётся вне
    /// главного актора и захватывает только готовое изображение.
    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
