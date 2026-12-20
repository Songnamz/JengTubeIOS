import AVFoundation
import AVKit
import MediaPlayer
import UIKit

/// The one player for the whole app. For each video it tries, in order: the downloaded file, YouTube's
/// HLS manifest, separate streams, and finally YouTube's own page in the web player.
@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()

    enum Stage: Equatable {
        case file(URL), hls, streams, web
    }

    // MARK: What the screens show

    @Published private(set) var current: VideoItem?
    @Published private(set) var details: VideoDetails?
    @Published private(set) var stage: Stage?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// Changes four times a second, so it has its own object: only the views showing the time redraw.
    let clock = PlayerClock()
    private(set) var position: Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    private(set) var duration: Double {
        get { clock.duration }
        set { if clock.duration != newValue { clock.duration = newValue } }
    }
    @Published private(set) var error: String?
    @Published private(set) var queue: [VideoItem] = []
    @Published private(set) var playlist: PlayingPlaylist?
    @Published private(set) var storyboard: Storyboard?
    @Published private(set) var segments: [SkipSegment] = []
    /// A part that was just skipped ("Undo").
    @Published private(set) var skipNotice: SkipSegment?
    /// A part you're in that isn't skipped automatically ("Skip").
    @Published private(set) var offeredSegment: SkipSegment?
    @Published private(set) var captionTracks: [CaptionTrack] = []
    @Published private(set) var lines1: [CaptionLine] = []
    @Published private(set) var lines2: [CaptionLine] = []
    @Published private(set) var captionError: String?
    @Published private(set) var speed = 1.0
    @Published private(set) var loop = false
    @Published var expanded = false
    @Published var toast: String?

    var isWeb: Bool { stage == .web }
    var caption1: String? { Captions.line(at: position, in: lines1)?.text }
    var caption2: String? { Captions.line(at: position, in: lines2)?.text }

    /// Up next: your queue first, then YouTube's suggestions.
    var upNext: [VideoItem] {
        let hidden = FeedFilter.shared.hidden
        return YouTubeService.unique(queue + (details?.related ?? []).filter { hidden.allows($0) })
    }

    /// Your queue, then the playlist, then YouTube's suggestions (not the ones just played).
    private var nextVideo: VideoItem? {
        if let queued = queue.first { return queued }
        if let listed = playlist?.next { return listed }
        let recent = Set(played.suffix(50).map(\.id))
        return upNext.first { !recent.contains($0.id) } ?? upNext.first
    }

    // MARK: Internals

    let surface = PlayerSurfaceView()
    private let av = AVPlayer()
    private var web: WebPlayer?
    private var pip: AVPictureInPictureController?
    private var resolver: StreamResolver?
    private var stages: [Stage] = []
    private var loadTask: Task<Void, Never>?
    private var sideTasks: [Task<Void, Never>] = []
    private var watchdog: Task<Void, Never>?
    private var captionTask: Task<Void, Never>?
    private var playlistTask: Task<Void, Never>?
    private var statusObserver: NSKeyValueObservation?
    private var playObserver: NSKeyValueObservation?
    private var tokens: [NSObjectProtocol] = []
    private var resumeAt = 0.0
    private var wantsToPlay = false
    private var recoveries = 0
    private var skipped = Set<String>()
    private var noticeTask: Task<Void, Never>?
    private var played: [VideoItem] = []
    private var lastSaved = Date.distantPast
    private var lastTick = Date()
    private var watched = 0.0
    private var finishedCurrent = false
    private var triedNormalPlayer = false
    private var resumeAfterInterruption = false
    private var extending = false
    /// The caption list for this video has arrived (it can be empty).
    private var captionsLoaded = false
    /// The last video's item, kept paused while the next one loads so the PiP window stays open.
    private var heldItem: AVPlayerItem?
    private var holding: Bool { heldItem != nil && av.currentItem === heldItem }

    private init() {
        surface.playerLayer.player = av
        surface.playerLayer.videoGravity = .resizeAspect
        av.allowsExternalPlayback = true
        applySettings()

        if AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: surface.playerLayer)
            pip?.canStartPictureInPictureAutomaticallyFromInline = SettingsStore.shared.value.autoPip
        }
        av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.nativeTick(time.seconds) }
        }
        playObserver = av.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.syncNativeState() }
        }
        observeSystem()
        setUpRemoteCommands()
    }

    /// After a change in Settings.
    func applySettings() {
        let s = SettingsStore.shared.value
        av.audiovisualBackgroundPlaybackPolicy = s.backgroundPlay ? .continuesIfPossible : .pauses
        pip?.canStartPictureInPictureAutomaticallyFromInline = s.autoPip
        av.currentItem?.preferredMaximumResolution = StreamResolver.size(s.quality)
    }

    // MARK: Opening videos

    /// `keepPlaylist`: stay in the playlist being played. Otherwise this video leaves it.
    func play(_ video: VideoItem, expand: Bool = true, keepPlaylist: Bool = false) {
        if expand { expanded = true }
        if !keepPlaylist { leavePlaylist() }
        if current?.id == video.id, stage != nil, error == nil {
            resume()
            return
        }
        if let current {
            savePosition()
            played.append(current)
        }
        start(video)
    }

    // MARK: Playlists and mixes

    /// Plays a list that's already loaded, from `start` (else its first video, or any when shuffled).
    func playPlaylist(_ page: PlaylistPage, videos: [VideoItem], start: VideoItem? = nil, shuffle: Bool = false) {
        guard let list = PlayingPlaylist(id: page.id, title: page.title, videos: videos, start: start?.id, shuffle: shuffle, more: page.more) else { return }
        enter(list)
    }

    /// Plays `first` at once and fetches the list it's in.
    func play(_ first: VideoItem, in list: PlaylistRef) {
        guard let waiting = PlayingPlaylist(id: list.id, title: list.title, videos: [first], loading: true) else { return }
        enter(waiting)
        playlistTask = Task { [weak self] in
            do {
                var page = try await YouTubeService.playlist(list.id, seed: first.id)
                // The video can be further down a long playlist.
                while !page.videos.contains(where: { $0.id == first.id }), case .token = page.more, let next = page.more, page.videos.count < 500 {
                    let part = try await YouTubeService.more(next)
                    page.videos = YouTubeService.unique(page.videos + part.videos)
                    page.more = part.more
                }
                guard let self, !Task.isCancelled, self.playlist?.id == list.id else { return }
                // A mix holds only what you'd want to see; a playlist is shown as it is.
                if PlaylistRef.isMix(list.id) { page.videos = page.videos.filter { FeedFilter.shared.hidden.allows($0) } }
                if page.videos.isEmpty { self.playlist?.fail() } else { self.playlist?.load(page) }
            } catch {
                guard let self, !Task.isCancelled, self.playlist?.id == list.id else { return }
                // Not every video has a mix, and a linked playlist can be private: the video plays on.
                self.playlist?.fail()
            }
        }
    }

    func startMix(_ video: VideoItem) { play(video, in: .mix(of: video)) }

    /// A mix from a list: it has no page, it just plays.
    func openMix(_ mix: PlaylistRef) {
        guard let seed = mix.seedId ?? PlaylistRef.seed(mix.id) else {
            show(tr("YouTube has no mix for this video"))
            return
        }
        play(VideoItem(id: seed, title: ""), in: mix)
    }

    private func enter(_ list: PlayingPlaylist) {
        guard let first = list.current else { return }
        playlistTask?.cancel()
        playlistTask = nil
        queue = []
        playlist = list
        play(first, keepPlaylist: true)
    }

    /// Fetches the next part of the playlist. A mix always has one.
    func extendPlaylist() {
        guard !extending, let list = playlist, let more = list.more else { return }
        extending = true
        playlistTask = Task { [weak self] in
            let part = try? await YouTubeService.more(more)
            guard let self else { return }
            self.extending = false
            guard let part, !Task.isCancelled, self.playlist?.id == list.id, self.playlist?.more == more else { return }
            let hidden = FeedFilter.shared.hidden
            self.playlist?.extend(list.isMix ? part.videos.filter { hidden.allows($0) } : part.videos, more: part.more)
        }
    }

    func setPlaylistLoop(_ on: Bool) { playlist?.loop = on }
    func setPlaylistShuffle(_ on: Bool) { playlist?.setShuffle(on) }

    /// Keeps the video playing, without the rest of its playlist.
    func leavePlaylist() {
        playlistTask?.cancel()
        playlistTask = nil
        playlist = nil
    }

    private func start(_ video: VideoItem) {
        tearDown()
        current = video
        queue.removeAll { $0.id == video.id }
        playlist?.move(to: video.id)
        if playlist?.runningOut == true { extendPlaylist() }
        details = nil
        storyboard = nil
        segments = []
        skipped = []
        skipNotice = nil
        offeredSegment = nil
        captionTracks = []
        captionsLoaded = false
        lines1 = []
        lines2 = []
        captionError = nil
        error = nil
        position = 0
        duration = Double(video.durationSeconds)
        recoveries = 0
        finishedCurrent = false
        triedNormalPlayer = false
        wantsToPlay = true
        resumeAt = 0
        if let entry = Library.shared.entry(video.id), entry.position > 10, (entry.fraction ?? 0) < 0.95 { resumeAt = entry.position }
        Library.shared.record(merged(video, with: Library.shared.entry(video.id)?.video), position: resumeAt)

        activateAudio()
        stages = plan(video)
        nextStage()
        loadExtras(video)
        updateNowPlaying(artwork: true)
    }

    private func plan(_ video: VideoItem) -> [Stage] {
        if let file = Downloads.shared.file(for: video.id) { return [.file(file), .hls, .streams, .web] }
        return Library.shared.needsWebPlayer(video.id) ? [.web] : [.hls, .streams, .web]
    }

    /// Keep what an earlier visit knew when this link came without it.
    private func merged(_ v: VideoItem, with old: VideoItem?) -> VideoItem {
        guard let old else { return v }
        var v = v
        if v.title.isEmpty { v.title = old.title }
        if v.channelName.isEmpty { v.channelName = old.channelName }
        v.channelId = v.channelId ?? old.channelId
        v.channelAvatar = v.channelAvatar ?? old.channelAvatar
        v.thumbnailURL = v.thumbnailURL ?? old.thumbnailURL
        if v.durationSeconds == 0 { v.durationSeconds = old.durationSeconds }
        return v
    }

    private func nextStage() {
        guard let video = current else { return }
        watchdog?.cancel()
        statusObserver = nil
        guard !stages.isEmpty else {
            dropHeldItem()
            stage = nil
            isLoading = false
            isPlaying = false
            error = tr("This video can't be played right now.")
            return
        }
        let next = stages.removeFirst()
        stage = next
        isLoading = true
        surface.showWeb(next == .web ? webPlayer().view : nil)
        if next == .web {
            av.replaceCurrentItem(with: nil)
            heldItem = nil
            webPlayer().load(video.id, at: resumeAt)
            startWatchdog(seconds: 40)
            return
        }
        loadTask = Task { [weak self] in
            do {
                guard let self else { return }
                let item = try await self.makeItem(next, video)
                try Task.checkCancellation()
                self.install(item)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                if next != .hls { ErrorLog.shared.add("Playback (\(next)) \(video.id)", error) }
                self.nextStage()
            }
        }
    }

    private func makeItem(_ stage: Stage, _ video: VideoItem) async throws -> AVPlayerItem {
        let height = SettingsStore.shared.value.quality
        let resolver = self.resolver ?? StreamResolver.shared(video.id)
        self.resolver = resolver
        switch stage {
        case .file(let url): return AVPlayerItem(url: url)
        case .hls:
            triedNormalPlayer = true
            return try await resolver.hls(maxHeight: height)
        case .streams:
            triedNormalPlayer = true
            return try await resolver.streams(maxHeight: height)
        case .web: throw StreamResolver.Failure.noStreams
        }
    }

    private func install(_ item: AVPlayerItem) {
        item.audioTimePitchAlgorithm = .timeDomain
        statusObserver = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        }
        av.replaceCurrentItem(with: item)
        heldItem = nil
        if resumeAt > 0 { av.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600)) }
        if wantsToPlay { av.playImmediately(atRate: Float(speed)) }
        startWatchdog(seconds: 25)
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item === av.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            watchdog?.cancel()
            if item.duration.isNumeric { duration = item.duration.seconds }
            // A video opened from a link doesn't say it's live.
            if item.duration.isIndefinite, current?.isLive == false { current?.isLive = true }
            syncNativeState()
            updateNowPlaying()
            prefetchNext()
        case .failed:
            if let e = item.error { ErrorLog.shared.add("Player \(current?.id ?? "")", e) }
            if position > resumeAt + 5 { recover() } else { nextStage() }
        default:
            break
        }
    }

    /// Nothing started in time: try the next way.
    private func startWatchdog(seconds: Double) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(seconds: seconds)
            guard let self, !Task.isCancelled, self.isLoading else { return }
            ErrorLog.shared.add("Playback \(self.current?.id ?? "")", detail: "Nothing played within \(Int(seconds)) s (\(String(describing: self.stage)))")
            self.nextStage()
        }
    }

    /// Playback broke part-way (an expired link, a network change): start again from the same place.
    private func recover() {
        guard let video = current else { return }
        guard recoveries < 3 else {
            nextStage()
            return
        }
        recoveries += 1
        resumeAt = position
        resolver = nil
        StreamResolver.forget(video.id)
        stages = plan(video)
        nextStage()
    }

    func retry() {
        guard let video = current else { return }
        Library.shared.forgetWebPlayer(video.id)
        // Leaving the web player: it would play on behind the normal one.
        if stage == .web { web?.stop() }
        resumeAt = position
        error = nil
        recoveries = 0
        wantsToPlay = true
        loadTask?.cancel()
        resolver = nil
        StreamResolver.forget(video.id)
        stages = plan(video)
        nextStage()
        // Details made up only of the channel row (see findChannel) are looked up again too.
        if details?.title == nil { loadExtras(video) }
    }

    /// Settings sheet: play this video in YouTube's own page instead.
    func switchToWeb() {
        loadTask?.cancel()
        resumeAt = position
        wantsToPlay = true
        triedNormalPlayer = false
        stages = [.web]
        nextStage()
    }

    private func tearDown() {
        loadTask?.cancel()
        watchdog?.cancel()
        captionTask?.cancel()
        noticeTask?.cancel()
        sideTasks.forEach { $0.cancel() }
        sideTasks = []
        statusObserver = nil
        resolver = nil
        if pip?.isPictureInPictureActive == true, stage != .web, av.currentItem != nil {
            // Without an item the PiP window closes: keep the old picture until the next is ready.
            heldItem = av.currentItem
            av.pause()
        } else {
            dropHeldItem()
            av.replaceCurrentItem(with: nil)
        }
        if stage == .web { web?.stop() }
        stage = nil
        isPlaying = false
    }

    private func dropHeldItem() {
        guard heldItem != nil else { return }
        if holding { av.replaceCurrentItem(with: nil) }
        heldItem = nil
    }

    func close() {
        savePosition()
        WatchTime.shared.save()
        tearDown()
        dropHeldItem()
        surface.showWeb(nil)
        current = nil
        queue = []
        leavePlaylist()
        expanded = false
        isLoading = false
        wantsToPlay = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Details, SponsorBlock, captions

    private func loadExtras(_ video: VideoItem) {
        sideTasks.append(Task { [weak self] in
            var found: VideoDetails?
            do {
                let d = try await YouTubeService.details(video.id)
                guard let self, !Task.isCancelled, self.current?.id == video.id else { return }
                self.details = d
                self.fillIn(d)
                if !self.isLoading { self.prefetchNext() }
                found = d
            } catch {
                if !Task.isCancelled { ErrorLog.shared.add("Video details \(video.id)", error) }
            }
            guard found?.channel?.avatar == nil || found?.subscribers == nil else { return }
            await self?.findChannel(video, details: found)
        })
        if SettingsStore.shared.value.sponsorBlock {
            sideTasks.append(Task { [weak self] in
                let found = (try? await SponsorBlock.segments(video.id)) ?? []
                guard let self, !Task.isCancelled, self.current?.id == video.id else { return }
                self.segments = found
            })
        }
        sideTasks.append(Task { [weak self] in
            // Captions and the seek-bar pictures wait until the video plays (up to 4 s): on older
            // phones these lookups slow the start of the video itself.
            for _ in 0..<8 {
                guard let self, !Task.isCancelled else { return }
                if !self.isLoading { break }
                try? await Task.sleep(seconds: 0.5)
            }
            do {
                let extras = try await YouTubeService.playerExtras(video.id)
                guard let self, !Task.isCancelled, self.current?.id == video.id else { return }
                self.captionTracks = extras.captions
                self.captionsLoaded = true
                self.storyboard = extras.storyboard
                self.reloadCaptions()
            } catch {
                if !Task.isCancelled { ErrorLog.shared.add("Captions \(video.id)", error) }
            }
        })
    }

    /// The channel row's picture, subscribers and button, from the channel's own page, when the
    /// details didn't load or came without them.
    private func findChannel(_ video: VideoItem, details found: VideoDetails?) async {
        var ref = found?.channel ?? current?.channel
        if ref == nil { ref = await YouTubeService.owner(video.id) }
        guard var channel = ref, !Task.isCancelled, current?.id == video.id else { return }
        let page = try? await YouTubeService.channel(channel.id)
        guard !Task.isCancelled, current?.id == video.id else { return }
        if channel.name.isEmpty { channel.name = page?.ref.name ?? "" }
        channel.avatar = channel.avatar ?? page?.ref.avatar
        var d = details ?? VideoDetails()
        d.channel = channel
        if d.subscribers == nil, let facts = page?.facts {
            let parts = facts.components(separatedBy: " · ")
            d.subscribers = parts.first { $0.localizedCaseInsensitiveContains("subscri") || $0.contains("ผู้ติดตาม") }
                ?? parts.first { !$0.hasPrefix("@") && $0.rangeOfCharacter(from: .decimalDigits) != nil }
        }
        details = d
        fillIn(d)
    }

    /// Looks up the video that plays next, so it starts at once.
    private func prefetchNext() {
        guard let next = nextVideo, next.id != current?.id, Downloads.shared.file(for: next.id) == nil,
              !Library.shared.needsWebPlayer(next.id) else { return }
        StreamResolver.prefetch(next.id)
    }

    /// Videos opened from a link only have an id until now.
    private func fillIn(_ d: VideoDetails) {
        guard var v = current else { return }
        if v.title.isEmpty, let title = d.title { v.title = title }
        if let c = d.channel {
            if v.channelName.isEmpty { v.channelName = c.name }
            v.channelId = v.channelId ?? c.id
            v.channelAvatar = v.channelAvatar ?? c.avatar
        }
        current = v
        savePosition()
        updateNowPlaying()
    }

    func setCaptions(first: String, second: String) {
        SettingsStore.shared.value.subtitle1 = first
        SettingsStore.shared.value.subtitle2 = second
        reloadCaptions()
    }

    private func reloadCaptions() {
        captionTask?.cancel()
        captionError = nil
        let s = SettingsStore.shared.value
        let first = Captions.track(s.subtitle1, in: captionTracks)
        let second = Captions.track(s.subtitle2, in: captionTracks)
        if first == nil { lines1 = [] }
        if second == nil { lines2 = [] }
        let id = current?.id
        captionTask = Task { [weak self] in
            do {
                if let first {
                    let lines = try await Captions.load(first)
                    guard let self, !Task.isCancelled, self.current?.id == id else { return }
                    self.lines1 = lines
                }
                if let second {
                    let lines = try await Captions.load(second)
                    guard let self, !Task.isCancelled, self.current?.id == id else { return }
                    self.lines2 = lines
                }
            } catch {
                guard let self, !Task.isCancelled, self.current?.id == id else { return }
                self.captionError = error.localizedDescription
            }
        }
    }

    /// All lines for "Search in this video": what's on screen, or the best track there is.
    func transcript() async throws -> [CaptionLine] {
        if !lines1.isEmpty { return lines1 }
        if !lines2.isEmpty { return lines2 }
        guard let id = current?.id else { return [] }
        // Opened before the caption list arrived, or that lookup failed: ask for it now.
        if !captionsLoaded {
            let extras = try await YouTubeService.playerExtras(id)
            guard current?.id == id else { return [] }
            captionTracks = extras.captions
            if storyboard == nil { storyboard = extras.storyboard }
            captionsLoaded = true
        }
        // The video's own captions, then automatic ones, then a translation: the first that has lines.
        let own = captionTracks.filter { !$0.translated }
        let translated = Captions.track(I18n.shared.thai ? "th" : "en", in: captionTracks).map { [$0] } ?? []
        var failure: Error?
        for track in own.filter({ !$0.automatic }) + own.filter(\.automatic) + translated {
            do {
                let lines = try await Captions.load(track)
                if !lines.isEmpty { return lines }
            } catch let limited as Captions.RateLimited {
                throw limited
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        return []
    }

    // MARK: Controls

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        wantsToPlay = true
        activateAudio()
        if finishedCurrent {
            finishedCurrent = false
            seek(to: 0)
        }
        // While the last video is held, the next one starts by itself when it's ready.
        if isWeb { web?.play() } else if !holding { av.playImmediately(atRate: Float(speed)) }
    }

    func pause() {
        wantsToPlay = false
        if isWeb { web?.pause() } else { av.pause() }
        savePosition()
    }

    func seek(to seconds: Double) {
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        position = target
        finishedCurrent = false
        if isWeb {
            web?.seek(target)
        } else if !holding, av.currentItem?.status == .readyToPlay {
            let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
            av.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
        } else {
            resumeAt = target
        }
        updateNowPlaying()
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func setSpeed(_ value: Double) {
        speed = value
        if isWeb { web?.speed(value) } else if isPlaying { av.rate = Float(value) }
        updateNowPlaying()
    }

    func setLoop(_ on: Bool) {
        loop = on
        if isWeb { web?.loop(on) }
    }

    func setQuality(_ height: Int) {
        SettingsStore.shared.value.quality = height
        applySettings()
        // HLS adapts by itself; separate streams have to be opened again.
        guard stage == .streams else { return }
        loadTask?.cancel()
        resumeAt = position
        stages = [.streams, .web]
        nextStage()
    }

    func next() {
        guard let video = nextVideo else { return }
        // After the last video of a playlist come suggestions, which aren't part of it.
        let keep = queue.first?.id == video.id || playlist?.has(video.id) == true
        play(video, expand: false, keepPlaylist: keep)
    }

    func previous() {
        if position <= 5, let listed = playlist?.previous, playlist?.current?.id == current?.id {
            savePosition()
            start(listed)
            return
        }
        if position > 5 || played.isEmpty {
            seek(to: 0)
            return
        }
        savePosition()
        if let last = played.last, playlist?.has(last.id) == false { leavePlaylist() }
        start(played.removeLast())
    }

    func enqueue(_ video: VideoItem, first: Bool) {
        queue.removeAll { $0.id == video.id }
        if first { queue.insert(video, at: 0) } else { queue.append(video) }
        show(tr("Added to queue"))
    }

    func removeFromQueue(_ id: String) { queue.removeAll { $0.id == id } }

    /// One place earlier (-1) or later (+1) in your queue.
    func moveInQueue(_ id: String, by step: Int) {
        guard let i = queue.firstIndex(where: { $0.id == id }), queue.indices.contains(i + step) else { return }
        queue.swapAt(i, i + step)
    }

    var canPictureInPicture: Bool { !isWeb && pip != nil }

    func togglePictureInPicture() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    func show(_ message: String) {
        toast = message
        Task { [weak self] in
            try? await Task.sleep(seconds: 3)
            if self?.toast == message { self?.toast = nil }
        }
    }

    // MARK: Time passing

    private func syncNativeState() {
        guard let stage, stage != .web, av.currentItem != nil else { return }
        if holding {
            // The PiP window's play button would start the last video again.
            if av.timeControlStatus != .paused { av.pause() }
            return
        }
        isPlaying = av.timeControlStatus == .playing
        isLoading = av.timeControlStatus == .waitingToPlayAtSpecifiedRate || av.currentItem?.status == .unknown
        updateNowPlaying()
    }

    private func nativeTick(_ seconds: Double) {
        guard !isWeb, !holding, seconds.isFinite, av.currentItem?.status == .readyToPlay else { return }
        if let d = av.currentItem?.duration, d.isNumeric { duration = d.seconds }
        tick(seconds)
    }

    private func webPlayer() -> WebPlayer {
        if let web { return web }
        let w = WebPlayer()
        w.onState = { [weak self] in self?.webTick($0) }
        w.onFailure = { [weak self] e in
            guard let self, self.isWeb else { return }
            ErrorLog.shared.add("Web player", e)
            self.nextStage()
        }
        w.onTitle = { [weak self] title in
            guard let self, self.isWeb, self.current?.title.isEmpty == true else { return }
            self.current?.title = title
        }
        web = w
        return w
    }

    private func webTick(_ s: WebPlayer.State) {
        guard isWeb, let id = current?.id else { return }
        // The page moved on to another video by itself: that means this one ended.
        if let other = s.videoId, other != id {
            if position > 5 { finished() }
            return
        }
        guard s.videoId == id else { return }
        isPlaying = !s.paused && !s.ad
        isLoading = s.buffering || s.ad
        guard !s.ad else { return }
        if s.duration > 0 { duration = s.duration }
        if !s.buffering, s.position > 0 { watchdog?.cancel() }
        if speed != 1, position == 0 { web?.speed(speed) }
        if s.ended {
            finished()
            return
        }
        // Remember it only when the normal player really failed for this video.
        if s.position > resumeAt + 10, triedNormalPlayer, !Library.shared.needsWebPlayer(id) { Library.shared.rememberWebPlayer(id) }
        tick(s.position)
    }

    private func tick(_ seconds: Double) {
        position = seconds
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTick)
        lastTick = now
        if isPlaying, elapsed > 0, elapsed < 3 {
            watched += elapsed
            if watched >= 1 {
                let whole = Int(watched)
                watched -= Double(whole)
                if let message = WatchTime.shared.add(seconds: whole, channel: current?.channelName ?? "") { show(message) }
            }
        }
        checkSegments()
        if isPlaying, now.timeIntervalSince(lastSaved) > 10 { savePosition() }
    }

    private func savePosition() {
        guard var video = current else { return }
        lastSaved = Date()
        if duration > 0 { video.durationSeconds = Int(duration) }
        if video.isLive { video.durationSeconds = 0 }
        // Before anything has played, keep the place it's about to resume from.
        let place = position > 0 ? position : resumeAt
        Library.shared.record(video, position: finishedCurrent ? duration : place)
    }

    private func finished() {
        guard !finishedCurrent else { return }
        if loop {
            seek(to: 0)
            resume()
            return
        }
        finishedCurrent = true
        isPlaying = false
        savePosition()
        // The queue and playlists play on even with autoplay off.
        let inLine = !queue.isEmpty || playlist?.next != nil
        if inLine || SettingsStore.shared.value.autoplay, nextVideo != nil { next() } else { wantsToPlay = false }
    }

    // MARK: SponsorBlock

    private func checkSegments() {
        let s = SettingsStore.shared.value
        guard s.sponsorBlock, !segments.isEmpty else {
            if offeredSegment != nil { offeredSegment = nil }
            return
        }
        let inside = segments.first { position >= $0.start && position < $0.end - 0.3 }
        if let inside, isPlaying, s.sponsorSkip.contains(inside.category), !skipped.contains(inside.id) {
            skipped.insert(inside.id)
            seek(to: inside.end)
            offeredSegment = nil
            skipNotice = inside
            noticeTask?.cancel()
            noticeTask = Task { [weak self] in
                try? await Task.sleep(seconds: 5)
                if !Task.isCancelled { self?.skipNotice = nil }
            }
            return
        }
        if offeredSegment != inside { offeredSegment = inside }
    }

    func skipOffered() {
        guard let s = offeredSegment else { return }
        skipped.insert(s.id)
        offeredSegment = nil
        seek(to: s.end)
    }

    /// Back to where the skipped part starts; it isn't skipped again.
    func undoSkip() {
        guard let s = skipNotice else { return }
        noticeTask?.cancel()
        skipNotice = nil
        seek(to: s.start)
    }

    // MARK: System

    private func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            ErrorLog.shared.add("Audio session", error)
        }
    }

    private func observeSystem() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (Notification) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated { action(note) }
            })
        }
        on(.AVPlayerItemDidPlayToEndTime) { [weak self] note in
            guard let self, (note.object as? AVPlayerItem) === self.av.currentItem else { return }
            self.finished()
        }
        on(.AVPlayerItemFailedToPlayToEndTime) { [weak self] note in
            guard let self, (note.object as? AVPlayerItem) === self.av.currentItem else { return }
            self.recover()
        }
        on(AVAudioSession.interruptionNotification) { [weak self] note in
            guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            if AVAudioSession.InterruptionType(rawValue: raw) == .began {
                self.resumeAfterInterruption = self.wantsToPlay
            } else {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if options.contains(.shouldResume), self.resumeAfterInterruption { self.resume() }
            }
        }
        on(UIApplication.didEnterBackgroundNotification) { [weak self] _ in
            guard let self else { return }
            self.savePosition()
            WatchTime.shared.save()
            guard self.isWeb, self.wantsToPlay else { return }
            if SettingsStore.shared.value.backgroundPlay {
                self.web?.hold(8000)
                self.web?.play()
            } else {
                self.web?.pause()
            }
        }
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            command.addTarget { event in
                MainActor.assumeIsolated { action(event) }
                return .success
            }
        }
        on(c.playCommand) { [weak self] _ in self?.resume() }
        on(c.pauseCommand) { [weak self] _ in self?.pause() }
        on(c.togglePlayPauseCommand) { [weak self] _ in self?.toggle() }
        on(c.nextTrackCommand) { [weak self] _ in self?.next() }
        on(c.previousTrackCommand) { [weak self] _ in self?.previous() }
        on(c.changePlaybackPositionCommand) { [weak self] event in
            if let e = event as? MPChangePlaybackPositionCommandEvent { self?.seek(to: e.positionTime) }
        }
    }

    private func updateNowPlaying(artwork: Bool = false) {
        guard let video = current else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        if artwork { info[MPMediaItemPropertyArtwork] = nil }
        info[MPMediaItemPropertyTitle] = video.title
        info[MPMediaItemPropertyArtist] = video.channelName
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? speed : 0
        info[MPNowPlayingInfoPropertyIsLiveStream] = video.isLive
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        guard artwork, let url = video.thumbnail else { return }
        sideTasks.append(Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data),
                  let self, self.current?.id == video.id else { return }
            let art = Self.artwork(image)
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = art
        })
    }

    /// Outside the main actor: the system asks for the picture on its own queue.
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

/// Where the video is. Watch it only in small views: it changes four times a second.
@MainActor
final class PlayerClock: ObservableObject {
    @Published var position = 0.0
    @Published var duration = 0.0
}
