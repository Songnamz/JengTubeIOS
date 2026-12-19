import AVFoundation
import YouTubeKit

/// Finds addresses AVPlayer can play for one video. When YouTube changes something and videos stop
/// playing, bump YouTubeKit in project.yml first (like NewPipeExtractor on Android).
final class StreamResolver {
    enum Failure: LocalizedError {
        case noHLS, noStreams
        var errorDescription: String? {
            switch self {
            case .noHLS: return "No HLS manifest for this video"
            case .noStreams: return "No stream that iOS can play"
            }
        }
    }

    private let youtube: YouTube
    private let lock = NSLock()
    private var hlsLookup: Task<URL?, Error>?
    private var streamsLookup: Task<[YouTubeKit.Stream], Error>?

    init(_ videoId: String) { youtube = YouTube(videoID: videoId) }

    // MARK: Reuse

    /// Recent videos' resolvers: what they found is reused, so opening a video again (or the next one,
    /// looked up while this one plays) skips asking YouTube. Links last about 6 hours; these an hour.
    private static var recent: [String: (resolver: StreamResolver, made: Date)] = [:]
    private static let recentLock = NSLock()

    static func shared(_ videoId: String) -> StreamResolver {
        recentLock.lock()
        defer { recentLock.unlock() }
        let now = Date()
        if let hit = recent[videoId], now.timeIntervalSince(hit.made) < 3600 { return hit.resolver }
        recent = recent.filter { now.timeIntervalSince($0.value.made) < 3600 }
        if recent.count > 30, let oldest = recent.min(by: { $0.value.made < $1.value.made }) { recent[oldest.key] = nil }
        let made = StreamResolver(videoId)
        recent[videoId] = (made, now)
        return made
    }

    /// Links that stopped working: the next call asks YouTube again.
    static func forget(_ videoId: String) {
        recentLock.lock()
        recent[videoId] = nil
        recentLock.unlock()
    }

    /// Looks up a video that's probably next, in the background.
    static func prefetch(_ videoId: String) {
        let resolver = shared(videoId)
        Task.detached(priority: .utility) { _ = try? await resolver.hlsURL() }
    }

    /// Runs `body` holding the lock (not from async code directly: Swift doesn't allow that).
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// One lookup for everyone asking; a failed one is tried again next time.
    private func hlsURL() async throws -> URL? {
        let task = locked { () -> Task<URL?, Error> in
            if let running = hlsLookup { return running }
            let made = Task { [youtube] in try await youtube.livestreams.first?.url }
            hlsLookup = made
            return made
        }
        do { return try await task.value } catch {
            locked { hlsLookup = nil }
            throw error
        }
    }

    private func allStreams() async throws -> [YouTubeKit.Stream] {
        let task = locked { () -> Task<[YouTubeKit.Stream], Error> in
            if let running = streamsLookup { return running }
            let made = Task { [youtube] in try await youtube.streams }
            streamsLookup = made
            return made
        }
        do { return try await task.value } catch {
            locked { streamsLookup = nil }
            throw error
        }
    }

    // MARK: Items

    /// One manifest with every quality; AVPlayer adapts. The only way to play live videos.
    func hls(maxHeight: Int) async throws -> AVPlayerItem {
        guard let url = try await hlsURL() else { throw Failure.noHLS }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]))
        item.preferredMaximumResolution = Self.size(maxHeight)
        return item
    }

    /// Separate picture and sound joined on the fly, or a single file when that's all there is.
    func streams(maxHeight: Int) async throws -> AVPlayerItem {
        let picked = try await pick(maxHeight: maxHeight)
        guard let audio = picked.audio else {
            try await picked.video.waitUntilAvailable()
            return AVPlayerItem(url: picked.video.url)
        }
        try await picked.video.waitUntilAvailable()
        try await audio.waitUntilAvailable()
        return AVPlayerItem(asset: try await Self.join(video: picked.video.url, audio: audio.url))
    }

    func pick(maxHeight: Int) async throws -> (video: YouTubeKit.Stream, audio: YouTubeKit.Stream?) {
        let playable = try await allStreams().filter(\.isNativelyPlayable)
        func best(_ list: [YouTubeKit.Stream]) -> YouTubeKit.Stream? {
            let fitting = list.filter { ($0.videoResolution ?? 0) <= maxHeight }
            return fitting.max { ($0.videoResolution ?? 0, $0.bitrate ?? 0) < ($1.videoResolution ?? 0, $1.bitrate ?? 0) }
                ?? list.min { ($0.videoResolution ?? 0) < ($1.videoResolution ?? 0) }
        }
        let single = best(playable.filterVideoAndAudio())
        if let video = best(playable.filterVideoOnly().filter { $0.fileExtension == .mp4 }), let audio = Self.bestAudio(playable),
           (video.videoResolution ?? 0) > (single?.videoResolution ?? 0) {
            return (video, audio)
        }
        guard let single else { throw Failure.noStreams }
        return (single, nil)
    }

    func audio() async throws -> YouTubeKit.Stream {
        guard let audio = Self.bestAudio(try await allStreams().filter(\.isNativelyPlayable)) else { throw Failure.noStreams }
        return audio
    }

    private static func bestAudio(_ list: [YouTubeKit.Stream]) -> YouTubeKit.Stream? {
        list.filterAudioOnly().filter { $0.fileExtension == .m4a || $0.fileExtension == .mp4 }.max { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) }
    }

    static func join(video: URL, audio: URL) async throws -> AVMutableComposition {
        let videoAsset = AVURLAsset(url: video), audioAsset = AVURLAsset(url: audio)
        async let videoTracks = videoAsset.loadTracks(withMediaType: .video)
        async let audioTracks = audioAsset.loadTracks(withMediaType: .audio)
        guard let v = try await videoTracks.first, let a = try await audioTracks.first else { throw Failure.noStreams }
        let composition = AVMutableComposition()
        let videoRange = try await v.load(.timeRange), audioRange = try await a.load(.timeRange)
        let transform = try await v.load(.preferredTransform)
        guard let outV = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let outA = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failure.noStreams }
        try outV.insertTimeRange(videoRange, of: v, at: .zero)
        try outA.insertTimeRange(CMTimeRange(start: audioRange.start, duration: min(audioRange.duration, videoRange.duration)), of: a, at: .zero)
        outV.preferredTransform = transform
        return composition
    }

    static func size(_ height: Int) -> CGSize { CGSize(width: Double(height) * 16 / 9 + 1, height: Double(height)) }
}
