import AVFoundation
import MediaToolbox
import OSLog

/// Громкость звука, который сейчас играет, — по ней разгорается подсветка за обложкой.
///
/// Звук перехватывается `MTAudioProcessingTap`: AVFoundation отдаёт каждую порцию
/// сэмплов перед выводом, звук при этом не меняется. Работает для файлов и обычных
/// потоков; при выводе через AirPlay перехват не срабатывает — подсветка горит ровно.
///
/// `@unchecked Sendable`: уровень пишет аудиопоток, а читает интерфейс — оба под `lock`.
final class AudioLevelMeter: @unchecked Sendable {
    /// Насколько уровень сдвигается к новой громкости за порцию звука (~20 раз в секунду).
    /// Маленький шаг — подсветка плавно дышит под музыку, а не мигает на каждом ударе.
    static let smoothing: Float = 0.12

    private let lock = NSLock()
    private var smoothedLevel: Float = 0
    private var samplesAreFloat = false
    private let logger = Logger(subsystem: "Sonora", category: "AudioLevel")

    /// Среднеквадратичная громкость последних порций звука, примерно от 0 до 0,5.
    var level: Float {
        lock.withLock { smoothedLevel }
    }

    func reset() {
        lock.withLock { smoothedLevel = 0 }
    }

    /// Подключает измерение к новому элементу плеера.
    @MainActor
    func attach(to item: AVPlayerItem) async {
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

    fileprivate func setSampleFormat(isFloat: Bool) {
        lock.withLock { samplesAreFloat = isFloat }
    }

    fileprivate func measure(_ buffers: UnsafeMutableAudioBufferListPointer) {
        guard lock.withLock({ samplesAreFloat }) else { return }
        var sumOfSquares: Float = 0
        var sampleCount = 0
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            for index in 0..<count {
                sumOfSquares += samples[index] * samples[index]
            }
            sampleCount += count
        }
        guard sampleCount > 0 else { return }
        let rms = (sumOfSquares / Float(sampleCount)).squareRoot()
        lock.withLock {
            smoothedLevel += (rms - smoothedLevel) * Self.smoothing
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
    meter.setSampleFormat(isFloat: format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0)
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
