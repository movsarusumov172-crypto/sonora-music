import Foundation

/// Тело multipart/form-data с одним файлом, записанное во временный файл.
///
/// Аудио бывает в сотни мегабайт, поэтому тело не собирается в памяти: файл копируется
/// кусками, а URLSession отправляет его с диска.
struct MultipartFormFile {
    static let copyChunkBytes = 1024 * 1024

    let bodyFileURL: URL
    let contentType: String

    static func make(
        fieldName: String,
        fileURL: URL,
        directory: URL = FileManager.default.temporaryDirectory
    ) throws -> MultipartFormFile {
        let boundary = "Sonora-\(UUID().uuidString)"
        let bodyURL = directory.appendingPathComponent("upload-\(UUID().uuidString).multipart")
        guard FileManager.default.createFile(atPath: bodyURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            try writeBody(
                to: bodyURL,
                boundary: boundary,
                fieldName: fieldName,
                fileURL: fileURL
            )
        } catch {
            try? FileManager.default.removeItem(at: bodyURL)
            throw error
        }
        return MultipartFormFile(
            bodyFileURL: bodyURL,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
    }

    private static func writeBody(
        to bodyURL: URL,
        boundary: String,
        fieldName: String,
        fileURL: URL
    ) throws {
        let output = try FileHandle(forWritingTo: bodyURL)
        defer { try? output.close() }
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }

        let fileName = fileURL.lastPathComponent.replacingOccurrences(of: "\"", with: "'")
        let mimeType = AudioMimeType.forFileExtension(fileURL.pathExtension)
        let header = "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(fileName)\"\r\n"
            + "Content-Type: \(mimeType)\r\n\r\n"
        try output.write(contentsOf: Data(header.utf8))

        while let chunk = try input.read(upToCount: copyChunkBytes), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }
}

enum AudioMimeType {
    static func forFileExtension(_ fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "mp3": "audio/mpeg"
        case "m4a", "mp4", "alac": "audio/mp4"
        case "aac": "audio/aac"
        case "flac": "audio/flac"
        case "wav": "audio/wav"
        case "aif", "aiff": "audio/aiff"
        case "ogg", "oga": "audio/ogg"
        case "opus": "audio/opus"
        default: "application/octet-stream"
        }
    }

    /// Расширение для сохранённого файла: AVPlayer определяет формат локального файла по нему.
    static func fileExtension(forMimeType mimeType: String?) -> String? {
        guard let mimeType else { return nil }
        return switch mimeType.lowercased() {
        case "audio/mpeg", "audio/mp3": "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": "m4a"
        case "audio/aac", "audio/aacp": "aac"
        case "audio/flac", "audio/x-flac": "flac"
        case "audio/wav", "audio/x-wav", "audio/wave": "wav"
        case "audio/aiff", "audio/x-aiff": "aiff"
        default: nil
        }
    }
}
