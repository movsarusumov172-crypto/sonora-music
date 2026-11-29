import Foundation

enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

/// Элемент очереди. Свой идентификатор нужен, потому что один трек может стоять в очереди
/// несколько раз.
struct QueueEntry: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let track: Track

    init(track: Track, id: UUID = UUID()) {
        self.id = id
        self.track = track
    }
}

/// Очередь воспроизведения: порядок, текущая позиция, shuffle и repeat.
///
/// Чистая логика без AVFoundation — её проверяют unit-тесты. Состоянием владеет
/// `AudioPlaybackManager`, экраны только читают его.
struct QueueManager: Codable, Equatable, Sendable {
    /// Порядок воспроизведения (с учётом shuffle).
    private(set) var entries: [QueueEntry] = []
    private(set) var currentIndex: Int?
    private(set) var isShuffled = false
    var repeatMode: RepeatMode = .off
    /// Исходный порядок, к которому очередь возвращается после выключения shuffle.
    private var originalEntries: [QueueEntry] = []

    var currentEntry: QueueEntry? {
        guard let currentIndex, entries.indices.contains(currentIndex) else { return nil }
        return entries[currentIndex]
    }

    var currentTrack: Track? { currentEntry?.track }

    /// Треки после текущего.
    var upcomingEntries: ArraySlice<QueueEntry> {
        guard let currentIndex, currentIndex + 1 < entries.count else { return [] }
        return entries[(currentIndex + 1)...]
    }

    var isEmpty: Bool { entries.isEmpty }

    var hasNext: Bool {
        guard let currentIndex else { return false }
        return currentIndex + 1 < entries.count || (repeatMode == .all && !entries.isEmpty)
    }

    // MARK: - Замена очереди

    mutating func replace(with tracks: [Track], startAt index: Int, shuffled: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        replace(with: tracks, startAt: index, shuffled: shuffled, using: &generator)
    }

    mutating func replace<Generator: RandomNumberGenerator>(
        with tracks: [Track],
        startAt index: Int,
        shuffled: Bool,
        using generator: inout Generator
    ) {
        let newEntries = tracks.map { QueueEntry(track: $0) }
        entries = newEntries
        originalEntries = newEntries
        isShuffled = false
        currentIndex = newEntries.isEmpty ? nil : min(max(index, 0), newEntries.count - 1)
        if shuffled {
            setShuffle(true, using: &generator)
        }
    }

    mutating func clear() {
        entries = []
        originalEntries = []
        currentIndex = nil
        isShuffled = false
    }

    // MARK: - Переходы

    /// Переход к следующему треку.
    ///
    /// - Parameter userInitiated: `true`, если пользователь нажал «Далее»; тогда repeat one
    ///   не удерживает текущий трек.
    /// - Returns: трек, который нужно играть, или `nil`, если очередь закончилась.
    mutating func advance(userInitiated: Bool) -> Track? {
        guard let currentIndex, !entries.isEmpty else { return nil }
        if repeatMode == .one && !userInitiated {
            return currentTrack
        }
        let nextIndex = currentIndex + 1
        if nextIndex < entries.count {
            self.currentIndex = nextIndex
            return currentTrack
        }
        // С начала очередь идёт только в режиме «повтор всей очереди» — как и в `hasNext`.
        guard repeatMode == .all else { return nil }
        self.currentIndex = 0
        return currentTrack
    }

    /// Переход к предыдущему треку. В начале очереди без repeat остаётся на первом.
    mutating func goBack() -> Track? {
        guard let currentIndex, !entries.isEmpty else { return nil }
        if currentIndex > 0 {
            self.currentIndex = currentIndex - 1
        } else if repeatMode == .all {
            self.currentIndex = entries.count - 1
        }
        return currentTrack
    }

    mutating func jump(toEntry entryID: QueueEntry.ID) -> Track? {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return nil }
        currentIndex = index
        return currentTrack
    }

    // MARK: - Редактирование

    /// Ставит трек сразу после текущего.
    mutating func insertNext(_ track: Track) {
        let entry = QueueEntry(track: track)
        guard let currentIndex else {
            entries = [entry]
            originalEntries = [entry]
            self.currentIndex = 0
            return
        }
        entries.insert(entry, at: currentIndex + 1)
        let originalPosition = originalEntries.firstIndex { $0.id == entries[currentIndex].id }
        if let originalPosition {
            originalEntries.insert(entry, at: originalPosition + 1)
        } else {
            originalEntries.append(entry)
        }
    }

    /// Добавляет трек в конец очереди.
    mutating func append(_ track: Track) {
        let entry = QueueEntry(track: track)
        entries.append(entry)
        originalEntries.append(entry)
        if currentIndex == nil {
            currentIndex = 0
        }
    }

    /// Убирает элемент из очереди. Текущий трек убрать нельзя: он играет.
    mutating func remove(entryID: QueueEntry.ID) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }),
              index != currentIndex
        else {
            return
        }
        entries.remove(at: index)
        originalEntries.removeAll { $0.id == entryID }
        if let currentIndex, index < currentIndex {
            self.currentIndex = currentIndex - 1
        }
    }

    /// Убирает все вхождения трека, кроме текущего (например, после удаления с сервера).
    mutating func removeEntries(withTrackID trackID: UUID) {
        let currentID = currentEntry?.id
        entries.removeAll { $0.track.id == trackID && $0.id != currentID }
        originalEntries.removeAll { $0.track.id == trackID && $0.id != currentID }
        if let currentID {
            currentIndex = entries.firstIndex { $0.id == currentID }
        }
    }

    /// Перемещает элемент. `destination` — индекс, перед которым он окажется (как в `onMove`).
    mutating func move(from source: Int, to destination: Int) {
        guard entries.indices.contains(source),
              (0...entries.count).contains(destination),
              destination != source,
              destination != source + 1
        else {
            return
        }
        let currentID = currentEntry?.id
        let entry = entries.remove(at: source)
        let insertionIndex = destination > source ? destination - 1 : destination
        entries.insert(entry, at: insertionIndex)
        if !isShuffled {
            originalEntries = entries
        }
        if let currentID {
            currentIndex = entries.firstIndex { $0.id == currentID }
        }
    }

    /// Обновляет метаданные трека во всех местах очереди (например, после переименования).
    mutating func updateTrack(_ track: Track) {
        entries = entries.map { $0.track.id == track.id ? QueueEntry(track: track, id: $0.id) : $0 }
        originalEntries = originalEntries.map {
            $0.track.id == track.id ? QueueEntry(track: track, id: $0.id) : $0
        }
    }

    // MARK: - Shuffle

    /// Помечает очередь перемешанной, не меняя порядок: так восстанавливается очередь,
    /// перемешанная раньше. Исходный порядок неизвестен, им становится текущий.
    mutating func markShuffledKeepingOrder() {
        originalEntries = entries
        isShuffled = true
    }

    mutating func setShuffle(_ enabled: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffle(enabled, using: &generator)
    }

    /// Включает или выключает shuffle. Текущий трек продолжает играть: при включении он
    /// становится первым, а остальные перемешиваются.
    mutating func setShuffle<Generator: RandomNumberGenerator>(
        _ enabled: Bool,
        using generator: inout Generator
    ) {
        guard enabled != isShuffled else { return }
        let currentID = currentEntry?.id
        if enabled {
            originalEntries = entries
            var rest = entries.filter { $0.id != currentID }
            rest.shuffle(using: &generator)
            entries = (currentEntry.map { [$0] } ?? []) + rest
            currentIndex = entries.isEmpty ? nil : 0
        } else {
            entries = originalEntries
            currentIndex = currentID.flatMap { id in entries.firstIndex { $0.id == id } }
                ?? (entries.isEmpty ? nil : 0)
        }
        isShuffled = enabled
    }
}
