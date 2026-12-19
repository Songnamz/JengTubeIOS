import SwiftUI
import UIKit

struct VideoScreen: View {
    @ObservedObject private var player = PlayerController.shared
    @State private var sheet: Sheet?

    enum Sheet: String, Identifiable {
        case settings, find, comments, playlist
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { geo in
            let fullscreen = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                PlayerView(fullscreen: fullscreen, sheet: $sheet)
                    .frame(height: fullscreen ? nil : geo.size.width * 9 / 16)
                if !fullscreen {
                    ScrollView { VideoDetailsView(sheet: $sheet) }
                        // A new video starts at the top again.
                        .id(player.current?.id)
                    PlaylistBar { sheet = .playlist }
                }
            }
            .statusBarHidden(fullscreen)
            .systemOverlaysHidden(fullscreen)
        }
        .background(Color.base.ignoresSafeArea())
        .sheet(item: $sheet) { which in
            switch which {
            case .settings: PlayerSettingsSheet()
            case .find: FindInVideoSheet()
            case .playlist: PlayingPlaylistSheet()
            case .comments: CommentsSheet(token: player.details?.commentsToken)
            }
        }
        .onDisappear { if AppDelegate.orientations == .landscape { AppDelegate.setFullscreen(false) } }
    }
}

// MARK: - The player

struct PlayerView: View {
    let fullscreen: Bool
    @Binding var sheet: VideoScreen.Sheet?
    @ObservedObject private var player = PlayerController.shared
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    /// Lets taps through to YouTube's page (a consent or sign-in question, for example).
    @State private var touchPage = false
    @State private var adjusting: Adjusting?

    struct Adjusting {
        var brightness: Bool
        var start: Double
        var value: Double
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface().ignoresSafeArea(edges: fullscreen ? .all : [])
            // Only here: while it's on screen, iOS doesn't show its own volume bar.
            if fullscreen { HiddenVolumeView().frame(width: 1, height: 1).allowsHitTesting(false) }
            if !touchPage || !player.isWeb {
                HStack(spacing: 0) {
                    tapZone(-10)
                    tapZone(10)
                }
                .background(Color.black.opacity(showControls ? 0.45 : 0.001))
                .ignoresSafeArea(edges: fullscreen ? .all : [])
                .simultaneousGesture(drag)
                Subtitles(clock: player.clock, fullscreen: fullscreen, raised: showControls)
                if showControls { controls } else if player.isLoading { ProgressView().controlSize(.large) }
            } else {
                Button(tr("Done")) { touchPage = false }
                    .buttonStyle(.borderedProminent)
                    .tint(.jengRed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(8)
            }
            if let error = player.error { failure(error) }
            notices
            if let a = adjusting {
                Label("\(Int(a.value * 100))%", systemImage: a.brightness ? "sun.max.fill" : "speaker.wave.2.fill")
                    .padding(12)
                    .background(.black.opacity(0.7), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .onAppear { touched() }
        .onChange(of: player.isPlaying) { _ in touched() }
        .onChange(of: player.current?.id) { _ in touchPage = false }
    }

    // MARK: Gestures

    /// Double tap on a side jumps 10 seconds; one tap shows or hides the controls.
    private func tapZone(_ seconds: Double) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(taps(seconds))
    }

    private func taps(_ seconds: Double) -> some Gesture {
        TapGesture(count: 2).onEnded {
            player.skip(by: seconds)
        }
        .exclusively(before: TapGesture().onEnded {
            if showControls {
                hideTask?.cancel()
                showControls = false
            } else {
                showControls = true
                touched()
            }
        })
    }

    /// Fullscreen: brightness on the left, volume on the right. Otherwise a swipe down minimizes.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { g in
                guard fullscreen, abs(g.translation.height) > abs(g.translation.width) || adjusting != nil else { return }
                let height = UIScreen.main.bounds.height
                if adjusting == nil {
                    // The top and bottom edges belong to iOS.
                    guard g.startLocation.y > 40, g.startLocation.y < height - 50 else { return }
                    let left = g.startLocation.x < UIScreen.main.bounds.width / 2
                    let now = left ? Double(UIScreen.main.brightness) : Double(SystemVolume.shared.value)
                    adjusting = Adjusting(brightness: left, start: now, value: now)
                }
                guard var a = adjusting else { return }
                a.value = min(1, max(0, a.start - g.translation.height / (height * 0.7)))
                adjusting = a
                if a.brightness { UIScreen.main.brightness = a.value } else { SystemVolume.shared.value = Float(a.value) }
            }
            .onEnded { g in
                if adjusting != nil {
                    adjusting = nil
                } else if !fullscreen, g.translation.height > 60 {
                    player.expanded = false
                }
            }
    }

    /// Controls hide by themselves after 3 seconds of playing.
    private func touched() {
        hideTask?.cancel()
        guard player.isPlaying else {
            showControls = true
            return
        }
        hideTask = Task {
            try? await Task.sleep(seconds: 3)
            if !Task.isCancelled { showControls = false }
        }
    }

    // MARK: Pieces

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                icon("chevron.down", "Minimize") {
                    if fullscreen { AppDelegate.setFullscreen(false) } else { player.expanded = false }
                }
                if fullscreen { Text(player.current?.title ?? "").font(.subheadline.weight(.medium)).lineLimit(1) }
                Spacer()
                if player.isWeb { icon("hand.tap", "Touch YouTube's page") { touchPage = true } }
                if player.canPictureInPicture { icon("pip.enter", "Picture-in-picture") { player.togglePictureInPicture() } }
                icon("gearshape.fill", "Settings") { sheet = .settings }
            }
            Spacer()
            HStack(spacing: 34) {
                icon("backward.end.fill", "Previous") { player.previous() }
                if player.isLoading {
                    ProgressView().controlSize(.large).frame(width: 60, height: 60)
                } else {
                    Button { player.toggle(); touched() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 40)).frame(width: 60, height: 60)
                    }
                    .accessibilityLabel(player.isPlaying ? tr("Pause") : tr("Play"))
                }
                icon("forward.end.fill", "Next") { player.next() }
            }
            Spacer()
            HStack(spacing: 10) {
                if player.current?.isLive == true {
                    Label(tr("LIVE"), systemImage: "circle.fill").font(.caption.bold()).foregroundStyle(Color.jengRed)
                    Spacer()
                } else {
                    TimeLabel(clock: player.clock, total: false)
                    SeekBar(onTouch: touched)
                    TimeLabel(clock: player.clock, total: true)
                }
                icon(fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "Fullscreen") {
                    AppDelegate.setFullscreen(!fullscreen)
                }
            }
            .padding(.leading, 12)
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            touched()
        } label: {
            Image(systemName: name).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(tr(label))
    }

    private var notices: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if let s = player.skipNotice {
                    HStack(spacing: 10) {
                        Text(tr("Skipped: %@", tr(SponsorBlock.category(s.category)?.label ?? s.category))).font(.caption)
                        Button(tr("Undo")) { player.undoSkip() }.font(.caption.bold()).tint(.jengRed)
                    }
                    .padding(10)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
                } else if let s = player.offeredSegment {
                    Button { player.skipOffered() } label: {
                        Text(tr("Skip: %@", tr(SponsorBlock.category(s.category)?.label ?? s.category))).font(.caption.bold()).padding(10)
                            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.trailing, 12)
            .padding(.bottom, 52)
        }
    }

    private func failure(_ text: String) -> some View {
        VStack(spacing: 10) {
            Text(text).font(.subheadline).multilineTextAlignment(.center)
            HStack {
                Button(tr("Try again")) { player.retry() }
                Button(tr("Web player")) { player.retry(); player.switchToWeb() }
                Button(tr("Close")) { player.close() }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.85))
    }
}

/// The time, on its own: it changes four times a second.
private struct TimeLabel: View {
    @ObservedObject var clock: PlayerClock
    let total: Bool

    var body: some View {
        Text(Format.clock(total ? clock.duration : clock.position)).font(.caption.monospacedDigit())
    }
}

private struct Subtitles: View {
    @ObservedObject var clock: PlayerClock
    let fullscreen: Bool
    let raised: Bool
    @ObservedObject private var player = PlayerController.shared

    var body: some View {
        VStack(spacing: 2) {
            Spacer()
            if let line = player.caption1 { caption(line, .white) }
            if let line = player.caption2 { caption(line, Color(hex: 0xFFE082)) }
        }
        .padding(.bottom, raised ? 46 : 10)
        .padding(.horizontal, 20)
        .allowsHitTesting(false)
    }

    private func caption(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: fullscreen ? 20 : 14, weight: .medium))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct SeekBar: View {
    let onTouch: () -> Void
    @ObservedObject private var player = PlayerController.shared
    @ObservedObject private var clock = PlayerController.shared.clock
    @State private var dragging: Double?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let length = max(1, clock.duration)
            let fraction = min(1, max(0, (dragging ?? clock.position) / length))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.35)).frame(height: 4)
                ForEach(player.segments) { s in
                    Rectangle().fill(SponsorBlock.category(s.category)?.color ?? .gray)
                        .frame(width: max(2, (min(s.end, length) - s.start) / length * width), height: 4)
                        .offset(x: s.start / length * width)
                }
                Capsule().fill(Color.jengRed).frame(width: width * fraction, height: 4)
                ForEach(player.details?.chapters.filter { $0.start > 0 } ?? []) { c in
                    Rectangle().fill(.black).frame(width: 2, height: 4).offset(x: c.start / length * width)
                }
                Circle().fill(Color.jengRed).frame(width: 14, height: 14).offset(x: width * fraction - 7)
                if let dragging {
                    VStack(spacing: 4) {
                        if let board = player.storyboard { SeekPicture(board: board, time: dragging, duration: length) }
                        Text(preview(dragging)).font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
                            .padding(6)
                            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .frame(height: 130, alignment: .bottom)
                    .position(x: min(width - 70, max(70, width * fraction)), y: -62)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    dragging = min(1, max(0, g.location.x / width)) * length
                    onTouch()
                }
                .onEnded { _ in
                    if let dragging { player.seek(to: dragging) }
                    dragging = nil
                })
        }
        .frame(height: 36)
        .accessibilityElement()
        .accessibilityLabel(tr("Position"))
        .accessibilityValue(Format.clock(clock.position))
        .accessibilityAdjustableAction { direction in player.skip(by: direction == .increment ? 10 : -10) }
    }

    private func preview(_ time: Double) -> String {
        let chapter = player.details?.chapters.last { $0.start <= time }
        return Format.clock(time) + (chapter.map { " · " + String($0.title.prefix(30)) } ?? "")
    }
}

/// The frame you're dragging to, cut out of a sheet of many.
struct SeekPicture: View {
    let board: Storyboard
    let time: Double
    let duration: Double
    /// The sheet last shown, and its address. One holds many frames, so few are loaded per drag.
    @State private var sheet: CGImage?
    @State private var loaded: URL?

    var body: some View {
        let frame = board.frame(at: time, duration: duration)
        ZStack {
            Color.black
            if let frame, loaded == frame.sheet, let picture = sheet?.cropping(to: frame.area) {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
            }
        }
        .frame(width: 140, height: 79)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: 1))
        .accessibilityHidden(true)
        .task(id: frame?.sheet) {
            guard let url = frame?.sheet, url != loaded, let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data)?.cgImage, !Task.isCancelled else { return }
            sheet = image
            loaded = url
        }
    }
}

// MARK: - Below the player

struct VideoDetailsView: View {
    @Binding var sheet: VideoScreen.Sheet?
    @ObservedObject private var player = PlayerController.shared
    @ObservedObject private var account = GoogleAccount.shared
    @ObservedObject private var downloads = Downloads.shared
    @State private var showDescription = false

    var body: some View {
        if let video = player.current {
            let d = player.details
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title).font(.headline)
                    Text(facts(video, d))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)

                if let channel = video.channel ?? d?.channel {
                    HStack(spacing: 12) {
                        Button { Router.shared.open(.channel(channel)) } label: {
                            HStack(spacing: 12) {
                                Avatar(url: channel.avatar, name: channel.name, size: 40)
                                VStack(alignment: .leading) {
                                    Text(channel.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if let s = d?.subscribers { Text(s).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        FollowChip(channel: channel)
                    }
                    .padding(.horizontal, 12)
                }

                actions(video)

                if let d {
                    if !d.description.isEmpty { description(d.description) }
                    if !d.chapters.isEmpty { ChapterStrip(list: d.chapters) }
                    if d.commentsToken != nil {
                        Button { sheet = .comments } label: {
                            HStack {
                                Text(tr("Comments")).font(.subheadline.weight(.semibold))
                                Text(d.commentsCount ?? "").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .background(Color.surface2, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                    }
                }
                if video.isLive { LiveChatPanel(videoId: video.id).id(video.id) }
                upNext
            }
            .padding(.vertical, 12)
        }
    }

    private func facts(_ video: VideoItem, _ d: VideoDetails?) -> String {
        var parts: [String] = []
        if let views = d?.views ?? video.viewsText { parts.append(views) }
        if let date = d?.published ?? video.uploadedText { parts.append(date) }
        if let likes = d?.likes { parts.append("👍 " + likes) }
        return parts.joined(separator: " · ")
    }

    private func actions(_ video: VideoItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                RatingButtons(videoId: video.id)
                if account.isSignedIn {
                    Button { Router.shared.saving = video } label: { pill("text.badge.plus", tr("Save")) }
                }
                if let url = URL(string: video.url) { ShareButton(item: url) { pill("square.and.arrow.up", tr("Share")) } }
                if downloads.file(for: video.id) != nil {
                    pill("checkmark.circle.fill", tr("Downloaded"))
                } else if let p = downloads.active.first(where: { $0.id == video.id && $0.error == nil }) {
                    pill("arrow.down.circle", "\(Int(p.fraction * 100))%")
                } else {
                    Menu { DownloadChoices(video: video) } label: { pill("arrow.down.circle", tr("Download")) }
                }
                if !video.isLive {
                    Button { player.startMix(video) } label: { pill("dot.radiowaves.left.and.right", tr("Start mix")) }
                }
                Button { sheet = .find } label: { pill("text.magnifyingglass", tr("Search in video")) }
                if let channel = video.channel {
                    Button { Router.shared.grouping = channel } label: { pill("folder.badge.plus", tr("Add to group")) }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
        }
    }

    private func pill(_ icon: String, _ label: String) -> some View {
        Label(label, systemImage: icon).font(.caption.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.surface3, in: Capsule())
    }

    private func description(_ text: String) -> some View {
        Text(linked(text))
            .font(.caption)
            .lineLimit(showDescription ? nil : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.surface2, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
            .onTapGesture { showDescription.toggle() }
            .tint(.blue)
            .openingLinks { url in
                // YouTube links open here, everything else in Safari.
                guard let link = YouTubeLink.of(url.absoluteString) else { return false }
                Router.shared.open(link)
                return true
            }
    }

    private func linked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard var url = match.url, let range = Range(match.range, in: text), let place = Range(range, in: out) else { continue }
            // iOS 15 can't catch a tapped link: YouTube ones go through the app's own address instead.
            if #unavailable(iOS 16) {
                if YouTubeLink.of(url.absoluteString) != nil, var comps = URLComponents(string: "jengtube://open") {
                    comps.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
                    if let own = comps.url { url = own }
                }
            }
            out[place].link = url
        }
        return out
    }

    @ViewBuilder private var upNext: some View {
        if !player.queue.isEmpty {
            Text(tr("Queue")).font(.headline).padding(.horizontal, 12)
            ForEach(player.queue) { v in
                VideoRow(video: v)
                    .contextMenu {
                        if v.id != player.queue.first?.id {
                            Button { player.moveInQueue(v.id, by: -1) } label: { Label(tr("Move up"), systemImage: "arrow.up") }
                        }
                        if v.id != player.queue.last?.id {
                            Button { player.moveInQueue(v.id, by: 1) } label: { Label(tr("Move down"), systemImage: "arrow.down") }
                        }
                        Button(tr("Remove"), role: .destructive) { player.removeFromQueue(v.id) }
                    }
            }
        }
        let queued = Set(player.queue.map(\.id))
        let suggested = player.upNext.filter { !queued.contains($0.id) }
        if !suggested.isEmpty {
            Text(tr("Up next")).font(.headline).padding(.horizontal, 12)
            LazyVStack(spacing: 0) { ForEach(suggested) { VideoRow(video: $0) } }
        }
    }
}

/// The video's chapters, the one playing marked.
private struct ChapterStrip: View {
    let list: [Chapter]
    @ObservedObject private var clock = PlayerController.shared.clock

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(list) { c in
                    let next = list.first { $0.start > c.start }?.start ?? .infinity
                    let now = clock.position >= c.start && clock.position < next
                    Button { PlayerController.shared.seek(to: c.start) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Format.clock(c.start)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(c.title).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .frame(width: 130, height: 46, alignment: .topLeading)
                        .padding(8)
                        .background(now ? Color.jengRed.opacity(0.35) : Color.surface2, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 64)
    }
}

// MARK: - Sheets

struct PlayerSettingsSheet: View {
    @ObservedObject private var player = PlayerController.shared
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavStack {
            Form {
                Section {
                    Picker(tr("Quality"), selection: Binding(get: { settings.value.quality }, set: { player.setQuality($0) })) {
                        ForEach(AppSettings.qualities, id: \.self) { Text("\($0)p").tag($0) }
                    }
                    .disabled(player.isWeb)
                    Picker(tr("Speed"), selection: Binding(get: { player.speed }, set: { player.setSpeed($0) })) {
                        ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { Text($0.formatted() + "×").tag($0) }
                    }
                    Toggle(tr("Loop"), isOn: Binding(get: { player.loop }, set: { player.setLoop($0) }))
                    Toggle(tr("Autoplay"), isOn: $settings.value.autoplay)
                }
                Section {
                    captions(tr("Subtitles"), settings.value.subtitle1) { player.setCaptions(first: $0, second: settings.value.subtitle2) }
                    captions(tr("Second subtitles"), settings.value.subtitle2) { player.setCaptions(first: settings.value.subtitle1, second: $0) }
                } footer: {
                    if let error = player.captionError {
                        Text(error)
                    } else if player.captionTracks.isEmpty {
                        Text(tr("This video has no subtitles"))
                    }
                }
                Section {
                    if player.isWeb {
                        Button(tr("Play this video with JengTube's own player again")) {
                            player.retry()
                            dismiss()
                        }
                    } else {
                        Button(tr("Play in the web player")) {
                            player.switchToWeb()
                            dismiss()
                        }
                    }
                }
            }
            .tint(.jengRed)
            .navigationTitle(tr("Player settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Done")) { dismiss() } }
        }
        .halfSheet()
    }

    private func captions(_ title: String, _ current: String, _ set: @escaping (String) -> Void) -> some View {
        // One entry per language, the video's own captions first.
        var seen = Set<String>()
        let ordered = player.captionTracks.filter { !$0.translated } + player.captionTracks.filter(\.translated)
        let unique = ordered.filter { seen.insert($0.language).inserted }
        // Thai and English first, whatever else the video has.
        func favourite(_ t: CaptionTrack) -> Bool { t.language == "th" || t.language == "en" || t.language.hasPrefix("en-") }
        let tracks = unique.filter(favourite) + unique.filter { !favourite($0) }
        return Picker(title, selection: Binding(get: { current }, set: set)) {
            Text(tr("Off")).tag("")
            if !current.isEmpty, !tracks.contains(where: { $0.language == current }) { Text(current).tag(current) }
            ForEach(tracks) { t in
                Text(t.translated ? tr("%@ (translated)", t.name) : t.name).tag(t.language)
            }
        }
        .pickerOnItsOwnPage()
    }
}

/// Every moment a word is said, from the captions.
struct FindInVideoSheet: View {
    @ObservedObject private var player = PlayerController.shared
    @State private var lines: [CaptionLine]?
    @State private var error: String?
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LoadState(value: lines, error: error, retry: { Task { await load() } }) { all in
                        let found = text.isEmpty ? all : all.filter { $0.text.localizedCaseInsensitiveContains(text) }
                        if all.isEmpty {
                            EmptyNote(text: tr("This video has no subtitles"))
                        } else if found.isEmpty {
                            EmptyNote(text: tr("No results"))
                        }
                        ForEach(Array(found.enumerated()), id: \.offset) { _, line in
                            Button {
                                player.seek(to: line.start)
                                dismiss()
                            } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Text(Format.clock(line.start)).font(.caption.monospacedDigit()).foregroundStyle(Color.jengRed)
                                    Text(line.text).font(.subheadline).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("A word said in the video"))
            .navigationTitle(tr("Search in video"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Done")) { dismiss() } }
        }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do { lines = try await player.transcript() } catch { self.error = error.localizedDescription }
    }
}

struct CommentsSheet: View {
    let token: String?
    @State private var items: [CommentItem]?
    @State private var next: String?
    @State private var error: String?
    @State private var loading = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LoadState(value: items, error: error, retry: { Task { await load(token) } }) { list in
                        ForEach(list) { CommentRow(comment: $0) }
                        if next != nil { ProgressView().padding(24).frame(maxWidth: .infinity).onAppear { Task { await load(next) } } }
                    }
                }
            }
            .navigationTitle(tr("Comments"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Done")) { dismiss() } }
        }
        .halfSheet()
        .task { if items == nil { await load(token) } }
    }

    private func load(_ from: String?) async {
        guard let from, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await YouTubeService.comments(from)
            var seen = Set((items ?? []).map(\.id))
            items = (items ?? []) + page.items.filter { seen.insert($0.id).inserted }
            next = page.next
        } catch {
            next = nil
            if items == nil { self.error = error.localizedDescription }
        }
    }
}

struct CommentRow: View {
    let comment: CommentItem
    var isReply = false
    @State private var replies: [CommentItem] = []
    @State private var next: String?
    @State private var opened = false
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Avatar(url: comment.avatar, name: comment.author, size: isReply ? 24 : 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text([comment.author, comment.published ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    Text(comment.text).font(.subheadline).textSelection(.enabled)
                    HStack(spacing: 14) {
                        if let likes = comment.likes, !likes.isEmpty { Label(likes, systemImage: "hand.thumbsup") }
                        if comment.hearted { Image(systemName: "heart.fill").foregroundStyle(Color.jengRed).accessibilityLabel(tr("Liked by the creator")) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if comment.repliesToken != nil, !isReply {
                        Button(opened ? tr("Hide replies") : tr("Replies") + " " + (comment.replyCount ?? "")) {
                            opened.toggle()
                            if opened, replies.isEmpty { more(comment.repliesToken) }
                        }
                        .font(.caption.bold())
                        .tint(.blue)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, isReply ? 54 : 12)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
            if opened {
                ForEach(replies) { CommentRow(comment: $0, isReply: true) }
                if loading {
                    ProgressView().padding(.leading, 54)
                } else if let next {
                    Button(tr("More replies")) { more(next) }.font(.caption.bold()).tint(.blue).padding(.leading, 54)
                }
            }
        }
    }

    private func more(_ token: String?) {
        guard let token, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            guard let page = try? await YouTubeService.comments(token) else { return }
            replies += page.items
            next = page.next
        }
    }
}
