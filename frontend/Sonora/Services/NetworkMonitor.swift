import Foundation
import Network
import Observation

/// Следит за доступностью сети, чтобы показать «нет связи» и повторить запросы после неё.
@MainActor
@Observable
final class NetworkMonitor {
    private(set) var isConnected = true

    /// Вызывается, когда связь вернулась после обрыва.
    @ObservationIgnored var onReconnect: (@MainActor () -> Void)?

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let monitorQueue = DispatchQueue(label: "sonora.network-monitor")

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isSatisfied = path.status == .satisfied
            Task { @MainActor in
                self?.updateConnection(isSatisfied)
            }
        }
        monitor.start(queue: monitorQueue)
    }

    func stop() {
        monitor.cancel()
    }

    private func updateConnection(_ isSatisfied: Bool) {
        let wasConnected = isConnected
        isConnected = isSatisfied
        if isSatisfied && !wasConnected {
            onReconnect?()
        }
    }
}
