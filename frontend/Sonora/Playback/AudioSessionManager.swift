import AVFoundation
import Foundation

/// Аудиосессия приложения: категория playback, прерывания (звонки) и смена маршрута.
@MainActor
final class AudioSessionManager {
    var onInterruptionBegan: (() -> Void)?
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    /// Наушники или Bluetooth-устройство отключились — музыка должна встать на паузу.
    var onOutputDeviceLost: (() -> Void)?
    /// Медиасервисы перезапустились: сессию и плеер нужно настроить заново.
    var onMediaServicesReset: (() -> Void)?

    private let session = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []

    /// `.longFormAudio` — маршрут для длинного аудио: AirPlay и выбор устройства как в «Музыке».
    func configure() throws {
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    func activate() throws {
        try session.setActive(true)
    }

    func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                let info = InterruptionInfo(notification)
                MainActor.assumeIsolated { self?.handleInterruption(info) }
            },
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                let reason = Self.routeChangeReason(from: notification)
                MainActor.assumeIsolated { self?.handleRouteChange(reason) }
            },
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onMediaServicesReset?() }
            },
        ]
    }

    func stopObserving() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func handleInterruption(_ info: InterruptionInfo) {
        guard let type = info.type else { return }
        switch type {
        case .began:
            onInterruptionBegan?()
        case .ended:
            onInterruptionEnded?(info.shouldResume)
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ reason: AVAudioSession.RouteChangeReason?) {
        if reason == .oldDeviceUnavailable {
            onOutputDeviceLost?()
        }
    }

    private nonisolated static func routeChangeReason(
        from notification: Notification
    ) -> AVAudioSession.RouteChangeReason? {
        guard let rawValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        else {
            return nil
        }
        return AVAudioSession.RouteChangeReason(rawValue: rawValue)
    }
}

/// Данные уведомления о прерывании, разобранные до перехода на главный актор.
private struct InterruptionInfo: Sendable {
    let type: AVAudioSession.InterruptionType?
    let shouldResume: Bool

    init(_ notification: Notification) {
        let info = notification.userInfo
        let rawType = info?[AVAudioSessionInterruptionTypeKey] as? UInt
        type = rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        let rawOptions = info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            .contains(.shouldResume)
    }
}
