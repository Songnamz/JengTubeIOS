import SwiftUI

extension PlaylistRef {
    /// Mixes play at once; anything else opens its page.
    @MainActor
    func open() {
        if isMix { PlayerController.shared.openMix(self) } else { Router.shared.open(.playlist(self)) }
    }
}

struct PlaylistThumbnail: View {
    let playlist: PlaylistRef

    var body: some View {
        Color.surface2
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                RemoteImage(url: playlist.thumbnailURL.flatMap { URL(string: $0) }, points: 420) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Label(playlist.isMix ? tr("Mix") : (playlist.countText ?? tr("Playlist")),
                      systemImage: playlist.isMix ? "dot.radiowaves.left.and.right" : "list.triangle")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    .padding(6)
            }
    }
}

struct PlaylistRow: View {
    let playlist: PlaylistRef

    var body: some View {
        Button { playlist.open() } label: {
            HStack(alignment: .top, spacing: 10) {
                PlaylistThumbnail(playlist: playlist)
                    .frame(width: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                    Text(playlist.channelName ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// A playlist or album with its videos.
struct PlaylistView: View {
    let ref: PlaylistRef
    @State private var page: PlaylistPage?
    @State private var error: String?
    @State private var loadingMore = false
    @State private var showSummary = false
    @ObservedObject private var filter = FeedFilter.shared

    private var title: String {
        guard let found = page?.title, !found.isEmpty else { return ref.title }
        return found
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                LoadState(value: page, error: error, retry: { Task { await load() } }) { page in
                    let videos = page.videos.filter { filter.hidden.visible($0) }
                    header(page, videos)
                    if videos.isEmpty { EmptyNote(text: tr("No videos here yet")) }
                    ForEach(videos) { v in
                        VideoRow(video: v) { play(videos, start: v, shuffle: false) }
                    }
                    if page.more != nil { ProgressView().padding(24).frame(maxWidth: .infinity).onAppear { more() } }
                }
            }
        }
        .background(Color.base)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Nobody else can open your liked videos.
            if ref.id != DataAPI.liked, let url = URL(string: "https://www.youtube.com/playlist?list=\(ref.id)") { ShareButton(item: url) }
        }
        .task { if page == nil { await load() } }
    }

    private func header(_ page: PlaylistPage, _ videos: [VideoItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold())
            if let owner = page.owner {
                Button(owner.name) { Router.shared.open(.channel(owner)) }.font(.subheadline.weight(.medium)).buttonStyle(.plain)
            }
            if !page.facts.isEmpty { Text(page.facts).font(.caption).foregroundStyle(.secondary) }
            if !page.summary.isEmpty {
                Text(page.summary).font(.caption).foregroundStyle(.secondary).lineLimit(showSummary ? nil : 2)
                    .onTapGesture { showSummary.toggle() }
            }
            if !videos.isEmpty {
                HStack {
                    Button { play(videos, start: nil, shuffle: false) } label: { Label(tr("Play all"), systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .tint(.jengRed)
                    Button { play(videos, start: nil, shuffle: true) } label: { Label(tr("Shuffle"), systemImage: "shuffle") }
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(12)
    }

    private func play(_ videos: [VideoItem], start: VideoItem?, shuffle: Bool) {
        guard var list = page else { return }
        list.title = title
        PlayerController.shared.playPlaylist(list, videos: videos, start: start, shuffle: shuffle)
    }

    private func load() async {
        do {
            if ref.mine {
                let part = try await DataAPI.videos(in: ref.id)
                page = PlaylistPage(id: ref.id, title: ref.title, facts: ref.countText ?? "", videos: part.videos, more: part.more)
            } else {
                page = try await YouTubeService.playlist(ref.id, seed: ref.seedId)
            }
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.shared.add("Playlist \(ref.id)", error)
            self.error = error.localizedDescription
        }
    }

    private func more() {
        guard let next = page?.more, !loadingMore else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            let part = try? await YouTubeService.more(next)
            let before = page?.videos.count ?? 0
            page?.videos = YouTubeService.unique((page?.videos ?? []) + (part?.videos ?? []))
            page?.more = (page?.videos.count ?? 0) > before ? part?.more : nil
        }
    }
}

// MARK: - While one plays

private extension PlayingPlaylist {
    @MainActor var place: String {
        if loading { return tr("Loading…") }
        if failed { return isMix ? tr("YouTube has no mix for this video") : tr("Couldn't open this playlist") }
        // A mix goes on forever: its length says nothing.
        return isMix ? tr("Mix") : "\(index + 1) / \(items.count)" + (more == nil ? "" : "+")
    }
}

/// At the bottom of the video page while a playlist or mix plays: what's next. Tap for the whole list.
struct PlaylistBar: View {
    let open: () -> Void
    @ObservedObject private var player = PlayerController.shared

    var body: some View {
        if let list = player.playlist {
            HStack(spacing: 12) {
                Image(systemName: list.isMix ? "dot.radiowaves.left.and.right" : "list.triangle").foregroundStyle(Color.jengRed)
                VStack(alignment: .leading, spacing: 2) {
                    Text(list.next.map { tr("Next: %@", $0.title) } ?? list.title).font(.subheadline).lineLimit(1)
                    Text(list.next == nil ? list.place : list.title + " · " + list.place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if list.failed {
                    Button { player.leavePlaylist() } label: { Image(systemName: "xmark").frame(width: 40, height: 40) }
                        .accessibilityLabel(tr("Close"))
                } else {
                    Image(systemName: "chevron.up").frame(width: 40, height: 40).accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .background(Color.surface2.ignoresSafeArea(edges: .bottom))
            .contentShape(Rectangle())
            .onTapGesture { if !list.loading, !list.failed { open() } }
        }
    }
}

struct PlayingPlaylistSheet: View {
    @ObservedObject private var player = PlayerController.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavStack {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if let list = player.playlist {
                            ForEach(list.items) { v in
                                VideoRow(video: v) { player.play(v, keepPlaylist: true) }
                                    .background(v.id == player.current?.id ? Color.white.opacity(0.12) : Color.clear)
                                    .id(v.id)
                            }
                            if list.more != nil {
                                // A new identity for each length, so it asks again when still in view.
                                ProgressView().padding(24).id(list.items.count).onAppear { player.extendPlaylist() }
                            }
                        }
                    }
                }
                .onAppear { if let id = player.current?.id { scroll.scrollTo(id, anchor: .center) } }
            }
            .navigationTitle(player.playlist?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // A mix has no end to loop from, and is already mixed. (The check is inside the item:
                // iOS 15 can't leave toolbar items out.)
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if let list = player.playlist, !list.isMix {
                        Button { player.setPlaylistShuffle(!list.shuffled) } label: { Image(systemName: "shuffle") }
                            .tint(list.shuffled ? Color.jengRed : Color.secondary)
                            .accessibilityLabel(tr("Shuffle"))
                        Button { player.setPlaylistLoop(!list.loop) } label: { Image(systemName: "repeat") }
                            .tint(list.loop ? Color.jengRed : Color.secondary)
                            .accessibilityLabel(tr("Loop playlist"))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(tr("Leave playlist"), icon: "xmark") {
                        player.leavePlaylist()
                        dismiss()
                    }
                }
            }
        }
        .halfSheet()
    }
}
