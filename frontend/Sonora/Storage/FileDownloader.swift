import Foundation

/// Загружает файл с отчётом о прогрессе.
///
/// URLSession удаляет временный файл сразу после обработчика завершения, поэтому файл
/// переносится в `stagingDirectory` прямо в нём.
enum FileDownloader {
    struct DownloadedFile: Sendable {
        let fileURL: URL
        let mimeType: String?
    }

    static func download(
        from url: URL,
        stagingDirectory: URL,
        session: URLSession = .shared,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedFile {
        let box = DownloadTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: url) { temporaryURL, response, error in
                    box.invalidateObservation()
                    let result = Result {
                        try stage(
                            temporaryURL: temporaryURL,
                            response: response,
                            error: error,
                            in: stagingDirectory
                        )
                    }
                    continuation.resume(with: result)
                }
                let observation = task.progress.observe(\.fractionCompleted) { progress, _ in
                    onProgress(progress.fractionCompleted)
                }
                box.attach(task: task, observation: observation)
                task.resume()
                if Task.isCancelled {
                    task.cancel()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func stage(
        temporaryURL: URL?,
        response: URLResponse?,
        error: Error?,
        in stagingDirectory: URL
    ) throws -> DownloadedFile {
        if let urlError = error as? URLError, urlError.code == .cancelled {
            throw CancellationError()
        }
        if let urlError = error as? URLError {
            throw APIError.transport(urlError.code)
        }
        if let error {
            throw error
        }
        guard let temporaryURL, let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw APIError.server(status: httpResponse.statusCode, code: nil, message: nil)
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let stagedURL = stagingDirectory.appendingPathComponent(UUID().uuidString)
        try fileManager.moveItem(at: temporaryURL, to: stagedURL)
        return DownloadedFile(fileURL: stagedURL, mimeType: httpResponse.mimeType)
    }
}

/// Задача и наблюдатель прогресса, общие для отмены и обработчика завершения.
private final class DownloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?

    func attach(task: URLSessionDownloadTask, observation: NSKeyValueObservation) {
        lock.lock()
        defer { lock.unlock() }
        self.task = task
        self.observation = observation
    }

    func invalidateObservation() {
        lock.lock()
        defer { lock.unlock() }
        observation?.invalidate()
        observation = nil
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        task?.cancel()
    }
}
