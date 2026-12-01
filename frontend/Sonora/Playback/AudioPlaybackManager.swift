import AVFoundation
import Foundation
import Observation
import OSLog
import UIKit

/// Позиция воспроизведения. Отдельный объект, чтобы два раза в секунду перерисовывались
/// только шкала и время, а не все экраны, которые читают плеер.
@MainActor
@Observable
final class PlaybackProgress {
    var elapsedSeconds: Double = 0
    var durationSeconds: Double = 0

    var fraction: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(elapsedSeconds / durationSeconds, 0), 1)
    }
}

enum SleepTimerOption: Hashable, Identifiable {
    case minutes(Int)
    case endOfTrack

    static let presets: [SleepTimerOption] = [
        .minutes(5), .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfTrack,
    ]

    var id: String {
        switch self {
        case .minutes(let minutes): "minutes-\(minutes)"
        case .endOfTrack: "end-of-track"
        }
    }

    var title: String {
        switch self {
        case .minutes(let minutes): "\(minutes) мин"
        case .endOfTrack: "До конца трека"
        }
    }
}

/// Сервисы, с которыми работает плеер.
struct PlaybackDependencies {
    let api: MusicAPI
    /// Звук YouTube: с домашнего ПК, если он рядом, иначе с VPS.
    let youtubeAudio: YouTubeAudioRouter
    let offline: OfflineStorageManager
    /// Песни с главной, скачанные заранее.
    let homeAudio: HomeAudioCache
    /// Карты подсветки скачанных песен.
    let glowTimelines: GlowTimelineStore
    let stateStore: PlaybackStateStore
    let nowPlaying: NowPlayingManager
    let audioSession: AudioSessionManager
    let artworkCache: ArtworkCache
}

/// Единственный аудиодвижок приложения: один `AVPlayer` на всё время работы.
///
/// Экраны только читают состояние и вызывают команды; очередь, позиция и «Сейчас играет»
/// живут здесь. Объект создаётся один раз в `AppDependencies` и живёт до конца процесса.
@MainActor
@Observable
final class AudioPlaybackManager {
    static let availableRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    static let seekStepSeconds: Double = 10
    /// Позже этого «Назад» перематывает трек в начало, а не переключает на предыдущий.
    static let restartThresholdSeconds: Double = 3
    /// Сколько нужно послушать, чтобы трек попал в историю (или половину короткого трека).
    static let historyMinimumSeconds: Double = 30
    static let progressIntervalSeconds: Double = 0.5
    /// Сколько раз подряд запрашивать новую ссылку, если поток оборвался или ссылка истекла.
    static let maxStreamRecoveryAttempts = 2
    static let nowPlayingArtworkPixels: CGFloat = 600

    private(set) var queue = QueueManager()
    /// Намерение пользователя: играть или пауза. Буферизация показывается отдельно.
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var playbackRate: Float = 1
    private(set) var sleepTimer: SleepTimerOption?
    private(set) var sleepTimerEndDate: Date?
    var errorMessage: String?
    let progress = PlaybackProgress()
    /// Громкость играющего звука для подсветки за обложкой; читается интерфейсом каждый кадр.
    @ObservationIgnored private let levelMeter = AudioLevelMeter()

    var currentTrack: Track? { queue.currentTrack }

    /// Вызывается после записи прослушивания в историю на сервере.
    @ObservationIgnored var onHistoryRecorded: (@MainActor () -> Void)?
    /// Вызывается, когда пользователь запустил трек (не при восстановлении после сбоя).
    @ObservationIgnored var onTrackStarted: (@MainActor (Track) -> Void)?
    @ObservationIgnored var onMeaningfulPlay: (@MainActor (Track) -> Void)?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let sessionAudioCache = SessionAudioCache()
    @ObservationIgnored private let dependencies: PlaybackDependencies
    @ObservationIgnored private let logger = Logger(subsystem: "Sonora", category: "Playback")
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var recoveryAttempts = 0
    @ObservationIgnored private var hasFailedItem = false
    @ObservationIgnored private var wasPlayingWhenFailed = false
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    @ObservationIgnored private var listening: ListeningSession?
    @ObservationIgnored private var lastPeriodicSave = Date.distantPast

    init(dependencies: PlaybackDependencies) {
        self.dependencies = dependencies
        sessionAudioCache.onFileReady = { [glowTimelines = dependencies.glowTimelines] id, url in
            // Докачивается только играющая песня, поэтому её разбор — без очереди.
            glowTimelines.prepare(
                key: GlowTimelineStore.key(videoID: id), fileURL: url, isPlayingNow: true
            )
        }
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
    }

    // MARK: - Запуск

    func play(_ tracks: [Track], startingAt index: Int, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        finishListeningSession(completed: false)
        queue.replace(with: tracks, startAt: index, shuffled: shuffled)
        loadCurrentTrack(LoadRequest(autoplay: true, startPosition: 0, isRecovery: false))
    }

    func shufflePlay(_ tracks: [Track]) {
        guard let randomIndex = tracks.indices.randomElement() else { return }
        play(tracks, startingAt: randomIndex, shuffled: true)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard currentTrack != nil else { return }
        // После запуска приложения или сбоя потока элемента нет — ссылка запрашивается сейчас.
        guard player.currentItem != nil, !hasFailedItem else {
            loadCurrentTrack(
                LoadRequest(
                    autoplay: true,
                    startPosition: progress.elapsedSeconds,
                    isRecovery: false
                )
            )
            return
        }
        activateAudioSession()
        player.defaultRate = playbackRate
        player.play()
        isPlaying = true
        errorMessage = nil
        publishNowPlaying()
        persist(force: true)
    }

    func pause() {
        player.pause()
        isPlaying = false
        publishNowPlaying()
        persist(force: true)
    }

    func skipToNext() {
        finishListeningSession(completed: false)
        guard queue.advance(userInitiated: true) != nil else {
            stopAtEndOfQueue()
            return
        }
        loadCurrentTrack(LoadRequest(autoplay: isPlaying, startPosition: 0, isRecovery: false))
    }

    func skipToPrevious() {
        if progress.elapsedSeconds > Self.restartThresholdSeconds {
            seek(to: 0)
            return
        }
        goToPreviousTrack()
    }

    /// Предыдущая песня очереди, даже если текущая играет давно. Нужна свайпу в мини-плеере:
    /// там человек листает песни, а не перематывает текущую в начало.
    func goToPreviousTrack() {
        let indexBefore = queue.currentIndex
        _ = queue.goBack()
        guard queue.currentIndex != indexBefore else {
            seek(to: 0)
            return
        }
        finishListeningSession(completed: false)
        loadCurrentTrack(LoadRequest(autoplay: isPlaying, startPosition: 0, isRecovery: false))
    }

    func seek(to seconds: Double) {
        let upperBound = max(progress.durationSeconds, 0)
        let target = min(max(seconds, 0), upperBound)
        progress.elapsedSeconds = target
        listening?.lastPosition = target
        if player.currentItem != nil {
            let time = CMTime(seconds: target, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        publishNowPlaying()
        persist(force: false)
    }

    func skip(by deltaSeconds: Double) {
        seek(to: progress.elapsedSeconds + deltaSeconds)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        player.defaultRate = rate
        if isPlaying {
            player.rate = rate
        }
        publishNowPlaying()
        persist(force: false)
    }

    // MARK: - Очередь

    func toggleShuffle() {
        queue.setShuffle(!queue.isShuffled)
        persist(force: true)
    }

    func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
        persist(force: true)
    }

    func playNext(_ track: Track) {
        guard !queue.isEmpty else {
            play([track], startingAt: 0)
            return
        }
        queue.insertNext(track)
        persist(force: true)
    }

    func addToQueue(_ track: Track) {
        guard !queue.isEmpty else {
            play([track], startingAt: 0)
            return
        }
        queue.append(track)
        persist(force: true)
    }

    func jump(to entry: QueueEntry) {
        finishListeningSession(completed: false)
        guard queue.jump(toEntry: entry.id) != nil else { return }
        loadCurrentTrack(LoadRequest(autoplay: true, startPosition: 0, isRecovery: false))
    }

    func removeFromQueue(_ entry: QueueEntry) {
        queue.remove(entryID: entry.id)
        persist(force: true)
    }

    /// Перемещение в списке «Далее»: индексы считаются от трека после текущего.
    func moveUpcoming(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard let source = offsets.first else { return }
        let firstUpcomingIndex = (queue.currentIndex ?? -1) + 1
        queue.move(from: firstUpcomingIndex + source, to: firstUpcomingIndex + destination)
        persist(force: true)
    }

    /// Трек удалён с сервера: убираем все его вхождения из очереди, а если он играет —
    /// переходим к следующему другому треку. Сервер не примет очередь с удалённым треком.
    func removeTrackEverywhere(_ trackID: UUID) {
        guard currentTrack?.id == trackID else {
            queue.removeEntries(withTrackID: trackID)
            persist(force: true)
            return
        }
        // Удалённый трек нельзя записать в историю: сервер его уже не знает.
        listening = nil
        let remainingEntries = queue.entries.filter { $0.track.id != trackID }
        let nextEntry = queue.upcomingEntries.first { $0.track.id != trackID }
        guard let nextEntry,
              let startIndex = remainingEntries.firstIndex(where: { $0.id == nextEntry.id })
        else {
            clearQueue()
            return
        }
        let repeatMode = queue.repeatMode
        let wasShuffled = queue.isShuffled
        queue.replace(with: remainingEntries.map(\.track), startAt: startIndex)
        queue.repeatMode = repeatMode
        if wasShuffled {
            queue.markShuffledKeepingOrder()
        }
        loadCurrentTrack(LoadRequest(autoplay: isPlaying, startPosition: 0, isRecovery: false))
    }

    /// Убирает из очереди треки, которых больше нет на сервере (например, восстановленную
    /// с устройства очередь после удаления трека с другого устройства).
    func removeTracks(missingFrom isAvailable: (UUID) -> Bool) {
        // Песни YouTube, играющие звуком с сервера, в медиатеке и не должны быть.
        let libraryIDs = queue.entries.map(\.track).filter { !$0.isRemoteYouTube }.map(\.id)
        let missingIDs = Set(libraryIDs.filter { !isAvailable($0) })
        for trackID in missingIDs {
            removeTrackEverywhere(trackID)
        }
    }

    func clearQueue() {
        finishListeningSession(completed: false)
        loadTask?.cancel()
        settleTask?.cancel()
        removeItemObservers()
        player.replaceCurrentItem(with: nil)
        queue.clear()
        isPlaying = false
        isBuffering = false
        progress.elapsedSeconds = 0
        progress.durationSeconds = 0
        dependencies.nowPlaying.clear()
        dependencies.stateStore.clearLocal()
        persist(force: true)
    }

    // MARK: - Таймер сна

    func setSleepTimer(_ option: SleepTimerOption?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = option
        sleepTimerEndDate = nil
        guard case .minutes(let minutes) = option else { return }

        let seconds = minutes * 60
        sleepTimerEndDate = Date().addingTimeInterval(TimeInterval(seconds))
        sleepTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
            self?.fireSleepTimer()
        }
    }

    private func fireSleepTimer() {
        setSleepTimer(nil)
        pause()
    }

    // MARK: - Восстановление сеанса

    /// Восстанавливает очередь с устройства на паузе: без сети и без неожиданного звука.
    func restoreLocalSession() {
        guard queue.isEmpty, let saved = dependencies.stateStore.loadLocal() else { return }
        guard !saved.queue.isEmpty else { return }
        applyRestored(saved.queue, position: saved.positionSeconds, rate: saved.playbackRate)
    }

    /// Если на устройстве очереди нет, берёт её с сервера (после загрузки медиатеки).
    func restoreServerSession(resolveTrack: (UUID) -> Track?) async {
        guard queue.isEmpty else { return }
        do {
            let session = try await dependencies.stateStore.fetchServerSession()
            guard queue.isEmpty else { return }
            let restored = QueueManager.restored(from: session.queue, resolveTrack: resolveTrack)
            guard !restored.isEmpty else { return }
            let isSameTrack = restored.currentTrack?.id == session.state.trackID
            let position = isSameTrack ? session.state.positionSeconds : 0
            applyRestored(restored, position: position, rate: playbackRate)
        } catch {
            let reason = error.localizedDescription
            logger.error("Не удалось получить очередь с сервера: \(reason, privacy: .public)")
        }
    }

    /// Связь вернулась: повторяем поток, который оборвался из-за сети.
    func retryAfterReconnect() {
        guard hasFailedItem, currentTrack != nil else { return }
        recoveryAttempts = 0
        loadCurrentTrack(
            LoadRequest(
                autoplay: wasPlayingWhenFailed,
                startPosition: progress.elapsedSeconds,
                isRecovery: true
            )
        )
    }

    func handleAppDidEnterBackground() {
        persist(force: true)
    }

    private func applyRestored(_ restored: QueueManager, position: Double, rate: Float) {
        queue = restored
        playbackRate = rate
        player.defaultRate = rate
        progress.elapsedSeconds = position
        progress.durationSeconds = restored.currentTrack?.durationSeconds ?? 0
        isPlaying = false
        if let track = restored.currentTrack {
            beginListeningSession(for: track, at: position)
            loadNowPlayingArtwork(for: track)
        }
        publishNowPlaying()
    }

    // MARK: - Загрузка трека

    private struct LoadRequest {
        let autoplay: Bool
        let startPosition: Double
        /// Повторная загрузка того же трека после сбоя: история и счётчик попыток сохраняются.
        let isRecovery: Bool
    }

    private func loadCurrentTrack(_ request: LoadRequest) {
        loadTask?.cancel()
        settleTask?.cancel()
        removeItemObservers()
        player.replaceCurrentItem(with: nil)
        hasFailedItem = false
        guard let track = queue.currentTrack else {
            clearQueue()
            return
        }
        if !request.isRecovery {
            recoveryAttempts = 0
            beginListeningSession(for: track, at: request.startPosition)
            loadNowPlayingArtwork(for: track)
            onTrackStarted?(track)
        }

        loadGeneration += 1
        let generation = loadGeneration
        progress.elapsedSeconds = request.startPosition
        progress.durationSeconds = track.durationSeconds
        isPlaying = request.autoplay
        isBuffering = true
        errorMessage = nil
        if request.autoplay {
            activateAudioSession()
        }
        publishNowPlaying()
        persist(force: true)

        loadTask = Task { [weak self] in
            await self?.prepareItem(for: track, generation: generation, request: request)
        }
    }

    private func prepareItem(for track: Track, generation: Int, request: LoadRequest) async {
        let url: URL
        do {
            url = try await playableURL(for: track)
        } catch is CancellationError {
            return
        } catch {
            guard generation == loadGeneration else { return }
            let reason = error.localizedDescription
            failPlayback("Не удалось получить ссылку на «\(track.title)»: \(reason)")
            return
        }
        guard generation == loadGeneration, !Task.isCancelled else { return }
        install(AVPlayerItem(url: url), request: request)
        // Готовая карта подсветки подхватывается сразу: это только чтение из кеша.
        dependencies.glowTimelines.loadStored(key: GlowTimelineStore.key(for: track))
        scheduleSettledWork(for: track, url: url, generation: generation)
    }

    /// Сколько песня должна играть, прежде чем для неё начнётся фоновая работа.
    /// Пока человек быстро листает, лишние загрузки и разборы не запускаются.
    static let settleSeconds: Double = 1.5

    /// Фоновая работа для песни, на которой человек остановился: докачать её целиком,
    /// подготовить на сервере следующие и построить карту подсветки.
    private func scheduleSettledWork(for track: Track, url: URL, generation: Int) {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.settleSeconds))
            } catch {
                return
            }
            guard let self, generation == self.loadGeneration else { return }
            self.prefetchUpcomingYouTubeAudio()
            if url.isFileURL {
                self.dependencies.glowTimelines.prepare(
                    key: GlowTimelineStore.key(for: track), fileURL: url, isPlayingNow: true
                )
            } else if let videoID = track.youtubeVideoID {
                // Карта построится, когда песня докачается (onFileReady).
                self.sessionAudioCache.cache(videoID: videoID, from: url)
            }
        }
    }

    /// Свет для подсветки за обложкой прямо сейчас. «Комбо» — только по карте скачанной
    /// песни: на лету оно узнаёт о мощном месте с опозданием в секунду-две.
    func currentGlowLevels() -> GlowLevels {
        guard let track = currentTrack else { return .silent }
        let key = GlowTimelineStore.key(for: track)
        if let timeline = dependencies.glowTimelines.timeline(for: key) {
            return timeline.levels(at: player.currentTime().seconds)
        }
        var live = levelMeter.levels
        live.intensity = 0
        return live
    }

    /// Сохранённый на устройство файл или свежая подписанная ссылка на поток.
    private func playableURL(for track: Track) async throws -> URL {
        if let localURL = dependencies.offline.localFileURL(for: track.id) {
            return localURL
        }
        if let videoID = track.youtubeVideoID {
            if let prepared = dependencies.homeAudio.file(for: videoID) {
                dependencies.homeAudio.markUsed(videoID)
                return prepared
            }
            if let cached = sessionAudioCache.file(for: videoID) {
                return cached
            }
            return try await dependencies.youtubeAudio.audioLink(videoID: videoID).streamURL
        }
        return try await dependencies.api.streamLink(trackID: track.id).streamURL
    }

    /// Сколько следующих песен YouTube сервер готовит заранее, чтобы листание было быстрым.
    static let youtubePrefetchCount = 3

    private func prefetchUpcomingYouTubeAudio() {
        let videoIDs = queue.upcomingEntries
            .prefix(Self.youtubePrefetchCount)
            .compactMap(\.track.youtubeVideoID)
        guard !videoIDs.isEmpty else { return }
        let youtubeAudio = dependencies.youtubeAudio
        Task { [weak self] in
            do {
                try await youtubeAudio.prefetch(videoIDs: videoIDs)
            } catch {
                // Только ускорение: без него следующая песня просто начнётся медленнее.
                let reason = error.localizedDescription
                self?.logger.info(
                    "Звук следующих песен не подготовлен: \(reason, privacy: .public)"
                )
            }
        }
    }

    private func install(_ item: AVPlayerItem, request: LoadRequest) {
        item.audioTimePitchAlgorithm = .spectral
        observe(item)
        player.replaceCurrentItem(with: item)
        Task { [levelMeter] in
            await levelMeter.attach(to: item)
        }
        if request.startPosition > 0 {
            let time = CMTime(seconds: request.startPosition, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if request.autoplay {
            player.defaultRate = playbackRate
            player.play()
        } else {
            player.pause()
        }
    }

    // MARK: - События плеера

    private func observePlayer() {
        let interval = CMTime(seconds: Self.progressIntervalSeconds, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
            [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated { self?.handleTick(seconds) }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) {
            [weak self] player, _ in
            let isWaiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in self?.isBuffering = isWaiting }
        }
    }

    private func observe(_ item: AVPlayerItem) {
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor in self?.handleItemStatus(status, errorMessage: message) }
        }
        let center = NotificationCenter.default
        itemObservers = [
            center.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleItemDidEnd() }
            },
            center.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] notification in
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                let message = (error as? Error)?.localizedDescription
                MainActor.assumeIsolated { self?.handleStreamFailure(message) }
            },
        ]
    }

    private func removeItemObservers() {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        itemObservers.forEach { NotificationCenter.default.removeObserver($0) }
        itemObservers = []
    }

    private func handleTick(_ seconds: Double) {
        // Пока новый элемент не готов, плеер сообщает 0 — это не настоящая позиция.
        guard seconds.isFinite, player.currentItem?.status == .readyToPlay else { return }
        progress.elapsedSeconds = seconds
        if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
            progress.durationSeconds = duration
        }
        trackListening(position: seconds)
        let sinceSave = Date().timeIntervalSince(lastPeriodicSave)
        if isPlaying && sinceSave >= PlaybackStateStore.serverSyncIntervalSeconds {
            lastPeriodicSave = Date()
            persist(force: false)
        }
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status, errorMessage message: String?) {
        switch status {
        case .readyToPlay:
            recoveryAttempts = 0
        case .failed:
            handleStreamFailure(message)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleItemDidEnd() {
        finishListeningSession(completed: true)
        let keepPlaying = sleepTimer != .endOfTrack
        if !keepPlaying {
            setSleepTimer(nil)
        }
        if queue.repeatMode == .one {
            restartCurrentTrack(autoplay: keepPlaying)
            return
        }
        guard queue.advance(userInitiated: false) != nil else {
            stopAtEndOfQueue()
            return
        }
        loadCurrentTrack(LoadRequest(autoplay: keepPlaying, startPosition: 0, isRecovery: false))
    }

    /// Поток оборвался или подписанная ссылка истекла: берём новую ссылку и продолжаем
    /// с того же места. Попыток ограниченное число — без бесконечных повторов.
    private func handleStreamFailure(_ message: String?) {
        guard let track = currentTrack else { return }
        if let videoID = track.youtubeVideoID {
            // Если звук отдавал домашний ПК, следующая попытка пойдёт через VPS.
            dependencies.youtubeAudio.streamFailed(videoID: videoID)
        }
        let isLocalFile = dependencies.offline.localFileURL(for: track.id) != nil
        if !isLocalFile && recoveryAttempts < Self.maxStreamRecoveryAttempts {
            recoveryAttempts += 1
            let attempt = recoveryAttempts
            logger.info("Поток прервался, запрашиваю новую ссылку (попытка \(attempt))")
            loadCurrentTrack(
                LoadRequest(
                    autoplay: isPlaying,
                    startPosition: progress.elapsedSeconds,
                    isRecovery: true
                )
            )
            return
        }
        let reason = message ?? "поток недоступен"
        failPlayback("Не удалось воспроизвести «\(track.title)»: \(reason)")
    }

    private func failPlayback(_ message: String) {
        wasPlayingWhenFailed = isPlaying
        hasFailedItem = true
        player.pause()
        isPlaying = false
        isBuffering = false
        errorMessage = message
        publishNowPlaying()
    }

    private func restartCurrentTrack(autoplay: Bool) {
        player.seek(to: .zero)
        progress.elapsedSeconds = 0
        if let track = currentTrack {
            beginListeningSession(for: track, at: 0)
        }
        if autoplay {
            player.play()
        } else {
            pause()
        }
        publishNowPlaying()
    }

    private func stopAtEndOfQueue() {
        player.pause()
        player.seek(to: .zero)
        isPlaying = false
        progress.elapsedSeconds = 0
        // Повторное прослушивание с начала тоже должно попасть в историю.
        if let track = currentTrack {
            beginListeningSession(for: track, at: 0)
        }
        publishNowPlaying()
        persist(force: true)
    }

    // MARK: - История прослушивания

    private struct ListeningSession {
        let trackID: UUID
        let durationSeconds: Double
        /// Песня YouTube звуком с сервера: в историю сервера её не пишем.
        let isRemoteYouTube: Bool
        var listenedSeconds: Double = 0
        var recordedForRecommendations = false
        var lastPosition: Double
    }

    private func beginListeningSession(for track: Track, at position: Double) {
        listening = ListeningSession(
            trackID: track.id,
            durationSeconds: track.durationSeconds,
            isRemoteYouTube: track.isRemoteYouTube,
            lastPosition: position
        )
    }

    private func trackListening(position: Double) {
        guard var session = listening, session.trackID == currentTrack?.id else { return }
        let delta = position - session.lastPosition
        // Перемотка вперёд не считается прослушиванием: учитываем только обычный ход времени.
        if isPlaying && delta > 0 && delta < Self.progressIntervalSeconds * 4 {
            session.listenedSeconds += delta
        }
        let threshold = session.durationSeconds > 0
            ? min(Self.historyMinimumSeconds, session.durationSeconds / 2)
            : Self.historyMinimumSeconds
        if !session.recordedForRecommendations, session.listenedSeconds >= threshold,
           let track = currentTrack {
            session.recordedForRecommendations = true
            onMeaningfulPlay?(track)
        }
        session.lastPosition = position
        listening = session
    }

    /// Записывает трек в историю при смене трека, его окончании или остановке очереди.
    private func finishListeningSession(completed: Bool) {
        guard let session = listening else { return }
        listening = nil
        // Песню YouTube, играющую звуком с сервера, сервер в медиатеке не знает.
        guard !session.isRemoteYouTube else { return }
        // Без известной длительности порог — обычные 30 секунд.
        let threshold = session.durationSeconds > 0
            ? min(Self.historyMinimumSeconds, session.durationSeconds / 2)
            : Self.historyMinimumSeconds
        guard completed || session.listenedSeconds >= threshold else { return }

        let position = completed ? session.durationSeconds : session.lastPosition
        let api = dependencies.api
        Task { [weak self] in
            do {
                try await api.recordHistory(
                    trackID: session.trackID,
                    positionSeconds: max(position, 0),
                    completed: completed
                )
                self?.onHistoryRecorded?()
            } catch {
                let reason = error.localizedDescription
                self?.logger.error(
                    "Прослушивание не записано в историю: \(reason, privacy: .public)"
                )
            }
        }
    }

    // MARK: - Система

    private func configureAudioSession() {
        let session = dependencies.audioSession
        do {
            try session.configure()
        } catch {
            errorMessage = "Не удалось настроить звук: \(error.localizedDescription)"
        }
        session.onInterruptionBegan = { [weak self] in
            self?.handleInterruptionBegan()
        }
        session.onInterruptionEnded = { [weak self] shouldResume in
            self?.handleInterruptionEnded(shouldResume: shouldResume)
        }
        session.onOutputDeviceLost = { [weak self] in
            self?.pause()
        }
        session.onMediaServicesReset = { [weak self] in
            self?.handleMediaServicesReset()
        }
        session.startObserving()
    }

    private func configureRemoteCommands() {
        let handlers = RemoteCommandHandlers(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlayPause() },
            next: { [weak self] in self?.skipToNext() },
            previous: { [weak self] in self?.skipToPrevious() },
            seek: { [weak self] position in self?.seek(to: position) },
            changeRate: { [weak self] rate in self?.setRate(rate) }
        )
        dependencies.nowPlaying.configureRemoteCommands(
            handlers,
            supportedRates: Self.availableRates
        )
    }

    private func activateAudioSession() {
        do {
            try dependencies.audioSession.activate()
        } catch {
            errorMessage = "Не удалось включить звук: \(error.localizedDescription)"
        }
    }

    private func handleInterruptionBegan() {
        wasPlayingBeforeInterruption = isPlaying
        guard isPlaying else { return }
        // Система уже остановила звук (звонок, будильник) — приводим состояние в соответствие.
        player.pause()
        isPlaying = false
        publishNowPlaying()
        persist(force: true)
    }

    private func handleInterruptionEnded(shouldResume: Bool) {
        if wasPlayingBeforeInterruption && shouldResume {
            resume()
        }
        wasPlayingBeforeInterruption = false
    }

    /// После перезапуска медиасервисов старые аудиообъекты недействительны: настраиваем
    /// сессию заново и пересоздаём элемент воспроизведения на той же позиции.
    private func handleMediaServicesReset() {
        do {
            try dependencies.audioSession.configure()
        } catch {
            errorMessage = "Не удалось восстановить звук: \(error.localizedDescription)"
        }
        guard currentTrack != nil else { return }
        loadCurrentTrack(
            LoadRequest(autoplay: false, startPosition: progress.elapsedSeconds, isRecovery: true)
        )
    }

    private func publishNowPlaying() {
        guard let track = currentTrack else {
            dependencies.nowPlaying.clear()
            return
        }
        dependencies.nowPlaying.update(
            NowPlayingManager.Snapshot(
                track: track,
                elapsedSeconds: progress.elapsedSeconds,
                durationSeconds: progress.durationSeconds,
                rate: playbackRate,
                isPlaying: isPlaying
            )
        )
    }

    private func loadNowPlayingArtwork(for track: Track) {
        let url = track.artworkURL.flatMap(URL.init(string:))
        let cache = dependencies.artworkCache
        let pixels = Self.nowPlayingArtworkPixels
        Task { [weak self] in
            let key = ArtworkKey.track(track.id)
            guard let image = await cache.image(for: key, url: url, maxPixelSize: pixels) else {
                return
            }
            guard let self, self.currentTrack?.id == track.id else { return }
            self.dependencies.nowPlaying.updateArtwork(image, for: track.id)
        }
    }

    private func persist(force: Bool) {
        let snapshot = PersistedPlayback(
            queue: queue,
            positionSeconds: progress.elapsedSeconds,
            playbackRate: playbackRate
        )
        dependencies.stateStore.saveLocal(snapshot)
        // Длительность AVPlayer может быть чуть больше посчитанной сервером, а позицию
        // дальше конца трека сервер отклоняет.
        let serverPosition = min(
            progress.elapsedSeconds,
            currentTrack?.durationSeconds ?? progress.elapsedSeconds
        )
        dependencies.stateStore.syncToServer(
            queue: queue,
            positionSeconds: serverPosition,
            isPlaying: isPlaying,
            force: force
        )
    }
}
