import CryptoKit
import Foundation

/// A model file the app downloads from a pinned address and checks against a pinned SHA-256.
protocol DownloadableModel { var name: String { get }; var file: String { get }; var url: String { get }; var sha256: String { get } }

extension Core.WhisperModel: DownloadableModel {}
extension Core.ChaptersModel: DownloadableModel {}

/// The whisper and chapters models on disk and their download: a `.part` file that only takes the model's place when its SHA-256 is
/// the one pinned in the core, because the file is a model that native code is about to parse.
enum ModelStore {
    enum DownloadError: LocalizedError {
        case incomplete(String)
        case hashMismatch(String)
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .incomplete(let name): String(localized: "The download of the model “\(name)” was incomplete.")
            case .hashMismatch(let name): String(localized: "The download of the model “\(name)” is not the file the app expects (its SHA-256 differs).")
            case .failed(let why): String(localized: "The model could not be downloaded: \(why)")
            }
        }
    }

    static var directory: URL {
        AppPaths.applicationSupport.appendingPathComponent("Meeting Recorder/Models", isDirectory: true)
    }

    static func path(of model: some DownloadableModel) -> URL { directory.appendingPathComponent(model.file) }
    static func isInstalled(_ model: some DownloadableModel) -> Bool { FileManager.default.fileExists(atPath: path(of: model).path) }

    /// Downloads the model with progress (0...1). Cancelling the task removes the partial file.
    static func download(_ model: some DownloadableModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        #if DEMO_MODE
        // The demo's model folder links the person's installed model; a download would write into their own folder.
        throw DownloadError.failed("the demo does not download models")
        #else
        guard let url = URL(string: model.url) else { throw DownloadError.failed(model.url) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = path(of: model)
        let part = target.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        let downloader = Downloader(progress: progress)
        let temporary: URL
        do { temporary = try await downloader.download(url) } catch is CancellationError { throw CancellationError() } catch {
            throw DownloadError.failed(error.localizedDescription)
        }
        try FileManager.default.moveItem(at: temporary, to: part)
        let hash = try await Task.detached(priority: .utility) { try sha256(of: part) }.value
        guard hash == model.sha256 else {
            try? FileManager.default.removeItem(at: part)
            throw DownloadError.hashMismatch(model.name)
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: part, to: target)
        #endif
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 22), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A URLSession download with progress, cancelled with its task.
private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var session: URLSession?
    private let lock = NSLock()

    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func download(_ url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                self.continuation = continuation
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: url)
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            lock.lock(); task?.cancel(); lock.unlock()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes `location` when this returns, so the file moves first.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(ModelStore.DownloadError.failed("HTTP \(http.statusCode)")))
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error))
    }
}
