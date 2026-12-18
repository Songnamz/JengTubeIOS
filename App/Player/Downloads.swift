import AVFoundation
import Observation
import Photos
import UIKit
import YouTubeKit

struct DownloadItem: Codable, Hashable, Identifiable {
    var video: VideoItem
    var fileName: String
    var audioOnly: Bool
    var bytes: Int
    var savedAt: Date
    var id: String { video.id }
}

/// Saved videos, in the app's folder in the Files app (On My iPhone > JengTube), so they can be
/// copied or opened in other apps. iOS only lets a download run while the app is open, plus a short
/// time after leaving it.
@MainActor @Observable
final class Downloads {
    static let shared = Downloads()

    struct Progress: Identifiable {
        var video: VideoItem
        var fraction: Double
        var error: String?
        var id: String { video.id }
    }

    private(set) var items: [DownloadItem]
    private(set) var active: [Progress] = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    private static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private init() {
        // Files deleted in the Files app disappear from the list too.
        let saved = Storage.load([DownloadItem].self, "downloads") ?? []
        items = saved.filter { FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent($0.fileName).path) }
    }

    func url(_ item: DownloadItem) -> URL { Self.folder.appendingPathComponent(item.fileName) }

    func file(for id: String) -> URL? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        let file = url(item)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    func delete(_ item: DownloadItem) {
        try? FileManager.default.removeItem(at: url(item))
        items.removeAll { $0.id == item.id }
        Storage.save(items, "downloads")
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        active.removeAll { $0.id == id }
    }

    /// `height` 0 saves only the sound.
    func start(_ video: VideoItem, height: Int) {
        guard tasks[video.id] == nil else { return }
        active.removeAll { $0.id == video.id }
        active.append(Progress(video: video, fraction: 0))
        tasks[video.id] = Task { [weak self] in
            var background = UIBackgroundTaskIdentifier.invalid
            // Out of time: let iOS suspend the app. The request then fails and can be tried again.
            background = UIApplication.shared.beginBackgroundTask(withName: "download") {
                UIApplication.shared.endBackgroundTask(background)
                background = .invalid
            }
            defer { UIApplication.shared.endBackgroundTask(background) }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("download-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: work) }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let ready = try await Self.fetch(video.id, height: height, into: work) { fraction in
                    Task { @MainActor in self?.progress(video.id, fraction) }
                }
                try Task.checkCancellation()
                try self?.finish(video, ready, audioOnly: height == 0)
            } catch {
                if !Task.isCancelled { self?.fail(video.id, error) }
            }
        }
    }

    private func progress(_ id: String, _ fraction: Double) {
        if let i = active.firstIndex(where: { $0.id == id }) { active[i].fraction = fraction }
    }

    private func fail(_ id: String, _ error: Error) {
        tasks[id] = nil
        ErrorLog.shared.add("Download \(id)", error)
        if let i = active.firstIndex(where: { $0.id == id }) { active[i].error = error.localizedDescription }
    }

    private func finish(_ video: VideoItem, _ file: URL, audioOnly: Bool) throws {
        if let old = items.first(where: { $0.id == video.id }) { delete(old) }
        let name = Self.fileName(video, file.pathExtension)
        let target = Self.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.intValue ?? 0
        items.insert(DownloadItem(video: video, fileName: name, audioOnly: audioOnly, bytes: size, savedAt: Date()), at: 0)
        Storage.save(items, "downloads")
        tasks[video.id] = nil
        active.removeAll { $0.id == video.id }
        if !audioOnly, UserDefaults.standard.bool(forKey: Self.photosKey), let item = items.first {
            Task { await saveToPhotos(item) }
        } else {
            PlayerController.shared.show(tr("Saved in Files > On My iPhone > JengTube"))
        }
    }

    /// The setting "Also save videos to Photos".
    static let photosKey = "downloadsToPhotos"

    /// The Files app, open at JengTube's folder.
    static var filesAppURL: URL? { URL(string: "shareddocuments://" + folder.path) }

    /// A copy in the Photos library (videos only: Photos doesn't take sound files).
    func saveToPhotos(_ item: DownloadItem) async {
        let file = url(item)
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            PlayerController.shared.show(tr("Allow JengTube to add to Photos in Settings"))
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: file)
            }
            PlayerController.shared.show(tr("Saved to Photos"))
        } catch {
            ErrorLog.shared.add("Save to Photos \(item.id)", error)
            PlayerController.shared.show(tr("Couldn't save to Photos"))
        }
    }

    nonisolated static func fileName(_ video: VideoItem, _ ext: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let title = video.title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return "\(title.prefix(60)) [\(video.id)].\(ext)"
    }

    // MARK: Fetching

    nonisolated private static func fetch(_ id: String, height: Int, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let resolver = StreamResolver(id)
        if height == 0 {
            let audio = try await resolver.audio()
            let file = folder.appendingPathComponent("audio.m4a")
            try await save(audio, to: file, progress: progress)
            return file
        }
        let picked = try await resolver.pick(maxHeight: height)
        let video = folder.appendingPathComponent("video.mp4")
        guard let sound = picked.audio else {
            try await save(picked.video, to: video, progress: progress)
            return video
        }
        try await save(picked.video, to: video) { progress($0 * 0.85) }
        let audio = folder.appendingPathComponent("audio.m4a")
        try await save(sound, to: audio) { progress(0.85 + $0 * 0.1) }

        // Put picture and sound in one file, without re-encoding.
        let joined = try await StreamResolver.join(video: video, audio: audio)
        guard let export = AVAssetExportSession(asset: joined, presetName: AVAssetExportPresetPassthrough) else {
            throw StreamResolver.Failure.noStreams
        }
        let output = folder.appendingPathComponent("joined.mp4")
        export.outputURL = output
        export.outputFileType = .mp4
        await export.export()
        if export.status != .completed { throw export.error ?? StreamResolver.Failure.noStreams }
        progress(1)
        return output
    }

    /// In 8 MB pieces: YouTube slows down one long request.
    nonisolated private static func save(_ stream: YouTubeKit.Stream, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await stream.waitUntilAvailable()
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let piece = 8 * 1024 * 1024
        var offset = 0
        var total = Int.max
        while offset < total {
            try Task.checkCancellation()
            var request = URLRequest(url: stream.url)
            request.setValue("bytes=\(offset)-\(offset + piece - 1)", forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 206 || (http.statusCode == 200 && offset == 0), !data.isEmpty else {
                throw URLError(.badServerResponse)
            }
            try handle.write(contentsOf: data)
            offset += data.count
            if http.statusCode == 200 {
                total = offset
            } else if let range = http.value(forHTTPHeaderField: "Content-Range"), let size = range.split(separator: "/").last.flatMap({ Int($0) }) {
                total = size
            } else {
                throw URLError(.cannotParseResponse)
            }
            progress(min(1, Double(offset) / Double(max(1, total))))
        }
    }
}
