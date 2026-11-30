import AVFoundation
import MediaToolbox
import OSLog

/// Слушает играющий звук для подсветки за обложкой: дыхание, удары и «комбо».
///
/// Звук перехватывается `MTAudioProcessingTap`: AVFoundation отдаёт каждую порцию
/// сэмплов перед выводом, звук при этом не меняется. Разбор — в `MusicEnergyAnalyzer`.
/// Работает для файлов и обычных потоков; при выводе через AirPlay перехват
/// не срабатывает — подсветка горит ровно.
///
/// `@unchecked Sendable`: уровни пишет аудиопоток, а читает интерфейс — оба под `lock`.
final class AudioLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var analyzer = MusicEnergyAnalyzer()
    private var samplesAreFloat = false
    private let logger = Logger(subsystem: "Sonora", category: "AudioLevel")

    var levels: GlowLevels {
        lock.withLock { analyzer.levels }
    }

    func reset() {
        lock.withLock { analyzer = MusicEnergyAnalyzer() }
    }

    /// Подключает измерение к новому элементу плеера.
    @MainActor
    func attach(to item: AVPlayerItem) async {
        // Сброс до новой песни: её средняя громкость считается с нуля в `prepare`.
        reset()
        do {
            let tracks = try await item.asset.loadTracks(withMediaType: .audio)
            guard let track = tracks.first, let tap = makeTap() else { return }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [parameters]
            item.audioMix = mix
        } catch {
            // Без измерения музыка играет как обычно, только подсветка не дышит.
            logger.info("Громкость трека не измеряется: \(error.localizedDescription)")
        }
    }

    private func makeTap() -> MTAudioProcessingTap? {
        // Перехват держит измеритель до своего завершения (tapFinalize отпускает).
        let clientInfo = Unmanaged.passRetained(self).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: nil,
            process: tapProcess
        )
        // В текущем SDK перехват приходит как обычный объект под ARC (раньше был Unmanaged).
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard status == noErr, let tap else {
            Unmanaged<AudioLevelMeter>.fromOpaque(clientInfo).release()
            logger.info("Не удалось создать перехват звука: код \(status)")
            return nil
        }
        return tap
    }

    fileprivate func prepare(format: AudioStreamBasicDescription) {
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        lock.withLock {
            samplesAreFloat = isFloat
            analyzer.reset(sampleRate: Float(format.mSampleRate))
        }
    }

    /// Перехват отдаёт по буферу на канал (неперемежающийся формат).
    fileprivate func measure(_ buffers: UnsafeMutableAudioBufferListPointer) {
        let channels: [UnsafeBufferPointer<Float>] = buffers.compactMap { buffer in
            guard let data = buffer.mData else { return nil }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            return UnsafeBufferPointer(start: samples, count: count)
        }
        lock.withLock {
            guard samplesAreFloat else { return }
            analyzer.consume(channels: channels)
        }
    }
}

// Функции перехвата — обычные C-функции: захватывать контекст они не могут, поэтому
// измеритель передаётся через хранилище перехвата (`clientInfo` → `tapStorage`).

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<AudioLevelMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let meter = Unmanaged<AudioLevelMeter>
        .fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeUnretainedValue()
    meter.prepare(format: format.pointee)
}

private let tapProcess: MTAudioProcessingTapProcessCallback = {
    tap, frameCount, _, bufferList, frameCountOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(
        tap, frameCount, bufferList, flagsOut, nil, frameCountOut
    )
    guard status == noErr else { return }
    let meter = Unmanaged<AudioLevelMeter>
        .fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeUnretainedValue()
    meter.measure(UnsafeMutableAudioBufferListPointer(bufferList))
}
