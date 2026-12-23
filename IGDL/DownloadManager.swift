import Foundation
import Photos

enum JobState {
    case queued, downloading, saving, done, skipped, failed
}

struct DownloadJob: Identifiable {
    let id = UUID()
    var item: MediaItem
    var stem: String
    var state: JobState = .queued
    var progress: Double = -1
    var fileURL: URL?

    var title: String {
        if !item.shortcode.isEmpty { return item.shortcode }
        if !item.username.isEmpty { return "@\(item.username)" }
        return stem
    }
    var isActive: Bool {
        state == .queued || state == .downloading || state == .saving
    }
    /// Done only counts when the file is verified on disk.
    var savedVerified: Bool {
        (state == .done || state == .skipped)
            && fileURL.map(verifiedOnDisk) == true
    }
}

/// Parallel download queue (3 at a time) with progress.
/// Files land in Documents/IGDL/<category>/<username>/ via a
/// .part file + move, are verified on disk, and only then is
/// the job done and the library signalled. Photos saving happens
/// only when the user turned it on in Settings (default off).
@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var jobs: [DownloadJob] = []

    private let maxParallel = 3
    private var activeBatches = 0
    private var session: URLSession!
    private var continuations: [Int: CheckedContinuation<URL, Error>] = [:]
    private var jobByTask: [Int: UUID] = [:]

    var activeCount: Int { jobs.filter { $0.isActive }.count }
    var busy: Bool { activeCount > 0 }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config, delegate: self,
                             delegateQueue: nil)
    }

    /// Enqueue and wait for this batch. Returns the finished jobs;
    /// callers must check `savedVerified` before saying "Saved".
    @discardableResult
    func downloadAll(_ items: [MediaItem],
                     stemFor: (MediaItem, Int) -> String) async -> [DownloadJob] {
        if activeBatches == 0 { clearFinished() }
        activeBatches += 1
        defer { activeBatches -= 1 }
        var batchIds: [UUID] = []
        for (index, item) in items.enumerated() {
            let job = DownloadJob(item: item, stem: stemFor(item, index))
            jobs.append(job)
            batchIds.append(job.id)
        }
        pump()
        while jobs.contains(where: { batchIds.contains($0.id) && $0.isActive }) {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return jobs.filter { batchIds.contains($0.id) }
    }

    func clearFinished() {
        jobs.removeAll { !$0.isActive }
    }

    private func pump() {
        let running = jobs.filter { $0.state == .downloading }.count
        var slots = maxParallel - running
        guard slots > 0 else { return }
        for index in jobs.indices where jobs[index].state == .queued {
            if slots <= 0 { break }
            slots -= 1
            let id = jobs[index].id
            jobs[index].state = .downloading
            Task { await run(id) }
        }
    }

    private func update(_ id: UUID, _ mutate: (inout DownloadJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[index])
    }

    private func destination(for job: DownloadJob) -> URL {
        func safe(_ s: String) -> String {
            let cleaned = s.replacingOccurrences(
                of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            return cleaned.isEmpty ? "igdl" : cleaned
        }
        let username = job.item.username.isEmpty ? "posts" : job.item.username
        let dir = libraryRoot()
            .appendingPathComponent(job.item.category.rawValue, isDirectory: true)
            .appendingPathComponent(safe(username), isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(safe(job.stem)).\(job.item.ext)")
    }

    private func run(_ id: UUID) async {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let file = destination(for: job)
        update(id) { $0.fileURL = file }

        // Same file already downloaded under a weaker category
        // (a reel saved as a post before the fix): move it into
        // the right folder instead of downloading a duplicate
        // and leaving the misclassified copy behind.
        if !verifiedOnDisk(file) {
            for other in MediaCategory.allCases
            where other.rank < job.item.category.rank {
                let old = libraryRoot()
                    .appendingPathComponent(other.rawValue, isDirectory: true)
                    .appendingPathComponent(
                        job.item.username.isEmpty ? "posts" : job.item.username,
                        isDirectory: true)
                    .appendingPathComponent(file.lastPathComponent)
                if verifiedOnDisk(old) {
                    try? FileManager.default.moveItem(at: old, to: file)
                    break
                }
            }
        }

        // Skip existing only when it really is on disk.
        if verifiedOnDisk(file) && Self.isMedia(file, video: job.item.isVideo) {
            recordInIndex(file: file, item: job.item, source: "download")
            update(id) { $0.state = .skipped; $0.progress = 1 }
            Store.shared.downloadsChanged()
            pump()
            return
        }

        do {
            guard let url = URL(string: job.item.url) else {
                throw IgdlError("Bad link.")
            }
            var request = URLRequest(url: url)
            request.setValue(igUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.instagram.com/",
                             forHTTPHeaderField: "Referer")
            let temp = try await download(request: request, jobId: id)

            let part = file.appendingPathExtension("part")
            let fm = FileManager.default
            try? fm.removeItem(at: part)
            try fm.moveItem(at: temp, to: part)
            if !Self.isMedia(part, video: job.item.isVideo) {
                try? fm.removeItem(at: part)
                throw IgdlError("Not a valid media file.")
            }
            try? fm.removeItem(at: file)
            try fm.moveItem(at: part, to: file)

            // Never claim saved without proof on disk.
            guard verifiedOnDisk(file) else {
                throw IgdlError("Could not save the file.")
            }

            if Store.shared.saveToPhotos {
                update(id) { $0.state = .saving }
                _ = await Self.saveToPhotos(file, isVideo: job.item.isVideo)
            }
            recordInIndex(file: file, item: job.item, source: "download")
            update(id) { $0.state = .done; $0.progress = 1 }
            Store.shared.downloadsChanged()
        } catch {
            update(id) { $0.state = .failed }
        }
        pump()
    }

    private func download(request: URLRequest, jobId: UUID) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let task = session.downloadTask(with: request)
            continuations[task.taskIdentifier] = cont
            jobByTask[task.taskIdentifier] = jobId
            task.resume()
        }
    }

    /// Magic-byte check, so an HTML error page is never "Saved".
    nonisolated static func isMedia(_ url: URL, video: Bool) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let b = [UInt8]((try? handle.read(upToCount: 12)) ?? Data())
        guard b.count == 12 else { return false }
        func tag(_ at: Int) -> String { String(decoding: b[at..<at + 4], as: UTF8.self) }
        if video { return ["ftyp", "moov", "mdat", "wide", "free"].contains(tag(4)) }
        return (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF)
            || b.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || (tag(0) == "RIFF" && tag(8) == "WEBP") || tag(4) == "ftyp"
    }

    // MARK: - Photos (only when the toggle is on)

    static func saveToPhotos(_ file: URL, isVideo: Bool) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            // Fall back to add-only without an album.
            let addStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard addStatus == .authorized || addStatus == .limited else {
                return false
            }
            return await performSave(file, isVideo: isVideo, album: nil)
        }
        let album = await fetchOrCreateAlbum(named: "IGDL")
        return await performSave(file, isVideo: isVideo, album: album)
    }

    /// Async: the old version blocked on a semaphore, and its
    /// caller runs on the main actor — a frozen UI on first save.
    private static func fetchOrCreateAlbum(
        named name: String) async -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        if let existing = PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: options).firstObject {
            return existing
        }
        let created = await withCheckedContinuation { cont in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCollectionChangeRequest
                    .creationRequestForAssetCollection(withTitle: name)
                _ = request.placeholderForCreatedAssetCollection
            }) { success, _ in
                cont.resume(returning: success)
            }
        }
        guard created else { return nil }
        return PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: options).firstObject
    }

    private static func performSave(_ file: URL, isVideo: Bool,
                                    album: PHAssetCollection?) async -> Bool {
        await withCheckedContinuation { cont in
            PHPhotoLibrary.shared().performChanges({
                let request: PHAssetChangeRequest? = isVideo
                    ? PHAssetChangeRequest.creationRequestForAssetFromVideo(
                        atFileURL: file)
                    : PHAssetChangeRequest.creationRequestForAssetFromImage(
                        atFileURL: file)
                if let album, let placeholder = request?.placeholderForCreatedAsset,
                   let albumRequest = PHAssetCollectionChangeRequest(for: album) {
                    albumRequest.addAssets([placeholder] as NSArray)
                }
            }) { success, _ in
                cont.resume(returning: success)
            }
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession,
                                downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let taskId = downloadTask.taskIdentifier
        Task { @MainActor in
            guard let jobId = jobByTask[taskId],
                  let current = jobs.first(where: { $0.id == jobId })?.progress,
                  // Throttle: URLSession reports every chunk; each
                  // update re-renders observers. 2% steps are
                  // plenty for a progress bar and keep taps instant.
                  progress >= 1 || abs(progress - current) >= 0.02
            else { return }
            update(jobId) { $0.progress = progress }
        }
    }

    nonisolated func urlSession(_ session: URLSession,
                                downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // Move out of the temp location before this returns.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("igdl-\(UUID().uuidString).tmp")
        try? FileManager.default.moveItem(at: location, to: kept)
        let taskId = downloadTask.taskIdentifier
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        Task { @MainActor in
            guard let cont = continuations.removeValue(forKey: taskId) else { return }
            jobByTask.removeValue(forKey: taskId)
            if status >= 400 {
                try? FileManager.default.removeItem(at: kept)
                cont.resume(throwing: IgdlError("Could not download."))
            } else {
                cont.resume(returning: kept)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession,
                                task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error else { return }
        let taskId = task.taskIdentifier
        Task { @MainActor in
            guard let cont = continuations.removeValue(forKey: taskId) else { return }
            jobByTask.removeValue(forKey: taskId)
            cont.resume(throwing: error)
        }
    }
}
