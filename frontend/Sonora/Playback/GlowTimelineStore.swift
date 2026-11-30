import AVFoundation
import Foundation
import OSLog

/// Карты подсветки скачанных песен: считаются в фоне по файлу на телефоне.
///
/// «Комбо» с волнами света есть только у песен с картой: чтобы заранее подвести свет
/// к мощному месту, нужна вся песня. Карты лежат в кеше и переживают перезапуск.
@MainActor
final class GlowTimelineStore {
    /// Частота, до которой звук ужимается для разбора: удары и громкость она сохраняет,
    /// а разбор идёт вдвое быстрее, чем на 44,1 кГц.
    static let analysisSampleRate: Double = 22_050
    /// Больше 15 минут — это микс, а не песня: такие не разбираем.
    static let maxDurationSeconds: Double = 15 * 60

    private let directory: URL
    private var timelines: [String: GlowTimeline] = [:]
    /// Песни ждут разбора по одной: разбор нагружает процессор, а при быстром листании
    /// и автозагрузке с главной их набирается много сразу.
    private var pending: [(key: String, fileURL: URL)] = []
    private var currentKey: String?
    private let logger = Logger(subsystem: "Sonora", category: "GlowTimeline")

    init(directory: URL) {
        self.directory = directory
    }

    /// Ключ карты: у песни YouTube — её видео (так карта общая для всех очередей).
    static func key(for track: Track) -> String {
        if let videoID = track.youtubeVideoID {
            return key(videoID: videoID)
        }
        return "track-\(track.id.apiString)"
    }

    static func key(videoID: String) -> String {
        "yt-\(videoID)"
    }

    /// Только из памяти: подсветка спрашивает каждый кадр, диск здесь не читается.
    func timeline(for key: String) -> GlowTimeline? {
        timelines[key]
    }

    /// Карта, построенная раньше (в прошлый запуск): поднимаем с диска в память.
    func loadStored(key: String) {
        guard timelines[key] == nil, let timeline = readFromDisk(key) else { return }
        timelines[key] = timeline
    }

    /// Ставит песню в очередь на разбор, если карты ещё нет.
    /// `isPlayingNow` — песня играет: её разбор идёт раньше песен, скачанных заранее.
    func prepare(key: String, fileURL: URL, isPlayingNow: Bool = false) {
        guard fileURL.isFileURL, currentKey != key else { return }
        loadStored(key: key)
        guard timelines[key] == nil else { return }
        pending.removeAll { $0.key == key }
        if isPlayingNow {
            pending.insert((key, fileURL), at: 0)
        } else {
            pending.append((key, fileURL))
        }
        buildNext()
    }

    private func buildNext() {
        guard currentKey == nil, !pending.isEmpty else { return }
        let next = pending.removeFirst()
        currentKey = next.key
        Task {
            defer {
                currentKey = nil
                buildNext()
            }
            do {
                let timeline = try await Self.buildTimeline(from: next.fileURL)
                timelines[next.key] = timeline
                saveToDisk(timeline, key: next.key)
            } catch {
                // Без карты песня всё равно светится — только без «комбо».
                logger.info("Карта подсветки не построена: \(error.localizedDescription)")
            }
        }
    }

    func removeAll() {
        timelines = [:]
        pending = []
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            logger.error("Не удалось удалить карты подсветки: \(error.localizedDescription)")
        }
    }

    // MARK: - Разбор

    /// Декодирование и разбор — тяжёлая работа: идут вне главного потока.
    private nonisolated static func buildTimeline(from fileURL: URL) async throws -> GlowTimeline {
        let samples = try await decodeMono(fileURL)
        return GlowTimeline.build(samples: samples, sampleRate: Float(analysisSampleRate))
    }

    private nonisolated static func decodeMono(_ fileURL: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: fileURL)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration <= maxDurationSeconds else {
            throw GlowTimelineError.tooLong
        }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw GlowTimelineError.noAudio
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: analysisSampleRate,
            AVNumberOfChannelsKey: 1,
        ])
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? GlowTimelineError.unreadable
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(duration * analysisSampleRate))
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let sampleCount = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard sampleCount > 0 else { continue }
            var chunk = [Float](repeating: 0, count: sampleCount)
            let status = chunk.withUnsafeMutableBytes { bytes -> OSStatus in
                guard let destination = bytes.baseAddress else {
                    return kCMBlockBufferBadPointerParameterErr
                }
                return CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: bytes.count, destination: destination
                )
            }
            guard status == kCMBlockBufferNoErr else { throw GlowTimelineError.unreadable }
            samples.append(contentsOf: chunk)
        }
        guard reader.status == .completed else {
            throw reader.error ?? GlowTimelineError.unreadable
        }
        return samples
    }

    // MARK: - Диск

    private func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(key).appendingPathExtension("json")
    }

    private func readFromDisk(_ key: String) -> GlowTimeline? {
        let url = fileURL(for: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(GlowTimeline.self, from: Data(contentsOf: url))
        } catch {
            // Испорченную карту проще построить заново, чем чинить.
            logger.info("Карта подсветки повреждена и будет построена заново")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    private func saveToDisk(_ timeline: GlowTimeline, key: String) {
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try JSONEncoder().encode(timeline).write(to: fileURL(for: key), options: .atomic)
        } catch {
            logger.info("Карта подсветки не сохранилась: \(error.localizedDescription)")
        }
    }
}

enum GlowTimelineError: LocalizedError {
    case tooLong
    case noAudio
    case unreadable

    var errorDescription: String? {
        switch self {
        case .tooLong: "Запись длиннее 15 минут — это микс, его не разбираем."
        case .noAudio: "В файле нет звуковой дорожки."
        case .unreadable: "Файл не удалось прочитать."
        }
    }
}
