import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Откуда брать звук песен YouTube: с домашнего ПК, если телефон с ним в одной сети,
/// иначе с VPS.
///
/// Перед песней ПК коротко спрашивают «живой?» (полсекунды). Ответ помнится 30 секунд,
/// чтобы не спрашивать перед каждой песней. Не ответил — звук сразу берётся с VPS. Ответил,
/// но песня с него не пошла — ПК на две минуты не используется, всё идёт через VPS.
@MainActor
final class YouTubeAudioRouter {
    static let probeTimeoutSeconds: TimeInterval = 0.5
    static let probeMemorySeconds: TimeInterval = 30
    static let helperPauseSeconds: TimeInterval = 120

    private let server: MusicAPI
    private let helper: MusicAPI
    private let isHelperConfigured: @MainActor () -> Bool
    private let probe: @MainActor () async -> Bool
    private let now: @MainActor () -> Date

    private var lastProbe: (date: Date, isReachable: Bool)?
    private var runningProbe: Task<Bool, Never>?
    private var pausedUntil: Date?
    /// Песни, ссылку на которые выдал ПК: если такая не заиграла, виноват ПК.
    private var servedByHelper: Set<String> = []

    init(
        server: MusicAPI,
        helper: MusicAPI,
        isHelperConfigured: @escaping @MainActor () -> Bool,
        probe: @escaping @MainActor () async -> Bool,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.server = server
        self.helper = helper
        self.isHelperConfigured = isHelperConfigured
        self.probe = probe
        self.now = now
    }

    func audioLink(videoID: String) async throws -> StreamLink {
        if await shouldUseHelper() {
            do {
                let link = try await helper.youtubeAudioLink(videoID: videoID)
                servedByHelper.insert(videoID)
                return link
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pauseHelper()
            }
        }
        servedByHelper.remove(videoID)
        return try await server.youtubeAudioLink(videoID: videoID)
    }

    func prefetch(videoIDs: [String]) async throws {
        if await shouldUseHelper() {
            do {
                try await helper.prefetchYouTubeAudio(videoIDs: videoIDs)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                pauseHelper()
            }
        }
        try await server.prefetchYouTubeAudio(videoIDs: videoIDs)
    }

    /// Поток песни оборвался или не начался. Если её отдавал ПК — на время забываем ПК.
    func streamFailed(videoID: String) {
        guard servedByHelper.remove(videoID) != nil else { return }
        pauseHelper()
    }

    /// Адрес или токен ПК поменялись: прошлые ответы ПК больше не значат ничего.
    func helperDidChange() {
        lastProbe = nil
        pausedUntil = nil
        servedByHelper = []
    }

    /// Можно ли сейчас брать звук с ПК (для экрана настроек и тестов).
    func shouldUseHelper() async -> Bool {
        guard isHelperConfigured() else { return false }
        let current = now()
        if let pausedUntil, current < pausedUntil {
            return false
        }
        if let lastProbe, current.timeIntervalSince(lastProbe.date) < Self.probeMemorySeconds {
            return lastProbe.isReachable
        }
        // Несколько песен подряд не должны спрашивать ПК одновременно: ждут одну проверку.
        if let runningProbe {
            return await runningProbe.value
        }
        let task = Task { await probe() }
        runningProbe = task
        let isReachable = await task.value
        runningProbe = nil
        lastProbe = (now(), isReachable)
        return isReachable
    }

    private func pauseHelper() {
        pausedUntil = now().addingTimeInterval(Self.helperPauseSeconds)
        lastProbe = nil
    }
}

/// Короткая проверка «ПК живой и токен верный»: пустая просьба подготовить звук.
///
/// `/health` не подходит: на ПК он лезет в базу, а для звука база не нужна и может
/// быть не запущена.
enum HelperProbe {
    static func isReachable(_ connection: ServerConnection?) async -> Bool {
        guard let connection,
              let url = connection.endpointURL(path: APIPath.youtubeAudioPrefetch)
        else {
            return false
        }
        var request = connection.authorizedRequest(for: url)
        request.httpMethod = "POST"
        request.timeoutInterval = YouTubeAudioRouter.probeTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"video_ids": []}"#.utf8)
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 202
        } catch {
            // Не ответил за полсекунды, нет в сети или чужой сертификат — значит, не дома.
            return false
        }
    }
}
