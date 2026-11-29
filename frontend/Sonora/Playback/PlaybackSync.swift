import Foundation

// Перевод локальной очереди в форму, которую принимает сервер.

extension QueueState {
    /// Очередь для `PUT /queue`. Если она длиннее лимита сервера, отправляется окно
    /// вокруг текущего трека, чтобы он точно попал на сервер.
    ///
    /// Песни YouTube, играющие звуком с сервера, в медиатеке нет — сервер их не примет,
    /// поэтому они в серверную очередь не попадают.
    static func serverWindow(of queue: QueueManager, limit: Int) -> QueueState {
        var trackIDs: [UUID] = []
        var serverCurrentIndex: Int?
        for (index, entry) in queue.entries.enumerated() where !entry.track.isRemoteYouTube {
            if index == queue.currentIndex {
                serverCurrentIndex = trackIDs.count
            }
            trackIDs.append(entry.track.id)
        }
        guard trackIDs.count > limit, let current = serverCurrentIndex else {
            return QueueState(
                trackIDs: Array(trackIDs.prefix(limit)),
                currentIndex: serverCurrentIndex.flatMap { $0 < limit ? $0 : nil },
                shuffle: queue.isShuffled,
                repeatMode: queue.repeatMode
            )
        }
        let start = min(current, trackIDs.count - limit)
        return QueueState(
            trackIDs: Array(trackIDs[start..<(start + limit)]),
            currentIndex: current - start,
            shuffle: queue.isShuffled,
            repeatMode: queue.repeatMode
        )
    }
}

extension PlaybackUpdate {
    /// Без трека контракт требует нулевую позицию и `is_playing = false`.
    static func current(
        trackID: UUID?,
        positionSeconds: Double,
        isPlaying: Bool
    ) -> PlaybackUpdate {
        guard let trackID else { return .empty }
        return PlaybackUpdate(
            trackID: trackID,
            positionSeconds: max(positionSeconds, 0),
            isPlaying: isPlaying
        )
    }
}

extension QueueManager {
    /// Восстанавливает очередь с сервера. Треки, которых нет в медиатеке, пропускаются.
    static func restored(
        from state: QueueState,
        resolveTrack: (UUID) -> Track?
    ) -> QueueManager {
        var tracks: [Track] = []
        var currentIndex = 0
        for (index, trackID) in state.trackIDs.enumerated() {
            guard let track = resolveTrack(trackID) else { continue }
            if index == state.currentIndex {
                currentIndex = tracks.count
            }
            tracks.append(track)
        }
        var queue = QueueManager()
        queue.replace(with: tracks, startAt: currentIndex)
        queue.repeatMode = state.repeatMode
        // Порядок с сервера уже перемешан; повторно не перемешиваем, только помечаем.
        if state.shuffle {
            queue.markShuffledKeepingOrder()
        }
        return queue
    }
}
