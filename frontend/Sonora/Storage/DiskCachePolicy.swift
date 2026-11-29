import Foundation

struct CachedFile: Equatable, Sendable {
    let url: URL
    let sizeBytes: Int
    let lastAccess: Date
}

/// Правило вытеснения для дисковых кешей (обложки): сначала удаляются давно не открытые файлы.
enum DiskCachePolicy {
    /// После превышения лимита кеш чистится с запасом, чтобы не чистить его на каждой записи.
    static let trimTargetRatio = 0.8

    static func filesToEvict(_ files: [CachedFile], limitBytes: Int) -> [CachedFile] {
        let totalBytes = files.reduce(0) { $0 + $1.sizeBytes }
        guard totalBytes > limitBytes else { return [] }

        let targetBytes = Int(Double(limitBytes) * trimTargetRatio)
        var remainingBytes = totalBytes
        var evicted: [CachedFile] = []
        for file in files.sorted(by: { $0.lastAccess < $1.lastAccess }) {
            guard remainingBytes > targetBytes else { break }
            evicted.append(file)
            remainingBytes -= file.sizeBytes
        }
        return evicted
    }
}
