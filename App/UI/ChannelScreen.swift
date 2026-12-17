import SwiftUI

/// A channel with the same tabs as on YouTube, whichever it has.
struct ChannelView: View {
    let ref: ChannelRef
    @State private var page: ChannelPage?
    @State private var error: String?
    @State private var selected: ChannelTab?
    @State private var contents: [ChannelTab.Kind: ChannelTabContent] = [:]
    @State private var tabErrors: [ChannelTab.Kind: String] = [:]
    @State private var loadingMore = false
    @State private var showSummary = false
    @State private var channels = Channels.shared
    @State private var filter = FeedFilter.shared

    private var channel: ChannelRef {
        guard let found = page?.ref else { return ref }
        return ChannelRef(id: ref.id, name: found.name.isEmpty ? ref.name : found.name, avatar: found.avatar ?? ref.avatar)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                if filter.hidden.isBlocked(ref.id, channel.name) {
                    EmptyNote(text: tr("You blocked this channel"))
                } else if let page {
                    Section {
                        if let selected { tabContent(selected) } else { EmptyNote(text: tr("This channel has no videos")) }
                    } header: {
                        tabRow(page.tabs)
                    }
                } else {
                    LoadState(value: page, error: error, retry: { Task { await load() } }) { _ in EmptyView() }
                }
            }
        }
        .background(Color.base)
        .navigationTitle(channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = URL(string: "https://www.youtube.com/channel/\(ref.id)") { ShareLink(item: url) }
        }
        .task { if page == nil { await load() } }
        .task(id: selected) { if let selected, contents[selected.kind] == nil { await load(selected) } }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let banner = page?.banner, let url = URL(string: banner) {
                AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { Color.clear.frame(height: 60) }
            }
            HStack(spacing: 14) {
                Avatar(url: channel.avatar, name: channel.name, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.title3.bold())
                    if let facts = page?.facts, !facts.isEmpty { Text(facts).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            if let summary = page?.summary, !summary.isEmpty {
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(showSummary ? nil : 2)
                    .padding(.horizontal, 12)
                    .onTapGesture { showSummary.toggle() }
            }
            HStack(spacing: 8) {
                let followed = channels.isFollowed(ref.id)
                Chip(label: followed ? tr("Following") : tr("Follow"), selected: !followed) { channels.setFollowed(channel, !followed) }
                Chip(label: tr("Add to group"), selected: false) { Router.shared.grouping = channel }
                let blocked = filter.hidden.isBlocked(ref.id, channel.name)
                Chip(label: blocked ? tr("Unblock") : tr("Block"), selected: false) {
                    if blocked { filter.unblock(id: ref.id, name: channel.name) } else { filter.block(id: ref.id, name: channel.name, avatar: channel.avatar) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private func tabRow(_ tabs: [ChannelTab]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(tabs) { tab in
                    let on = tab == selected
                    Button { selected = tab } label: {
                        Text(tr(tab.kind.label))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(on ? Color.white : Color.secondary)
                            .padding(12)
                            .overlay(alignment: .bottom) { Rectangle().fill(on ? Color.white : Color.clear).frame(height: 2) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
        }
        .background(Color.base)
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: What's in the tab

    @ViewBuilder
    private func tabContent(_ tab: ChannelTab) -> some View {
        LoadState(value: contents[tab.kind], error: tabErrors[tab.kind], retry: { Task { await load(tab) } }) { content in
            if content.isEmpty { EmptyNote(text: tr("Nothing here yet")) }
            ForEach(content.shelves) { ShelfView(shelf: $0) }
            if tab.kind == .shorts {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(content.videos.filter { filter.hidden.visible($0) }) { ShortCard(video: $0) }
                }
                .padding(4)
            } else {
                ForEach(content.videos) { VideoCard(video: $0) }
            }
            ForEach(content.playlists) { PlaylistRow(playlist: $0) }
            ForEach(content.posts) { PostView(post: $0) }
            if content.next != nil {
                ProgressView().padding(24).frame(maxWidth: .infinity)
                    .id("\(tab.id)-\(content.videos.count + content.playlists.count + content.posts.count)")
                    .onAppear { more(tab) }
            }
        }
    }

    // MARK: Loading

    private func load() async {
        do {
            let found = try await YouTubeService.channel(ref.id)
            page = found
            selected = found.tabs.first
            error = nil
            // Imported channels come without a picture.
            if channels.isFollowed(ref.id), ref.avatar == nil, channel.avatar != nil { channels.setFollowed(channel, true) }
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.shared.add("Channel \(ref.id)", error)
            self.error = error.localizedDescription
        }
    }

    private func load(_ tab: ChannelTab) async {
        tabErrors[tab.kind] = nil
        do {
            let content = try await YouTubeService.tab(tab, of: channel)
            guard !Task.isCancelled else { return }
            // An empty Home says nothing: go on to the videos.
            if tab.kind == .home, content.isEmpty, let tabs = page?.tabs, tabs.count > 1 {
                page?.tabs.removeAll { $0.kind == .home }
                if selected == tab { selected = page?.tabs.first }
                return
            }
            contents[tab.kind] = content
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.shared.add("Channel \(ref.id) \(tab.id)", error)
            tabErrors[tab.kind] = error.localizedDescription
        }
    }

    private func more(_ tab: ChannelTab) {
        guard let current = contents[tab.kind], let next = current.next, !loadingMore else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            if let part = try? await YouTubeService.tab(tab, of: channel, next: next) {
                contents[tab.kind] = current.adding(part)
            } else {
                contents[tab.kind]?.next = nil
            }
        }
    }
}

// MARK: - Pieces

/// One row of a channel's Home tab, scrolling sideways.
private struct ShelfView: View {
    let shelf: ChannelShelf
    @State private var filter = FeedFilter.shared

    var body: some View {
        let videos = shelf.videos.filter { filter.hidden.visible($0) }
        let shorts = shelf.shorts.filter { filter.hidden.visible($0) }
        if shelf.featured, let first = videos.first {
            VideoCard(video: first)
        } else if !videos.isEmpty || !shorts.isEmpty || !shelf.playlists.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                title(videos)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(videos) { SmallVideoCard(video: $0) }
                        ForEach(shorts) { ShortCard(video: $0).frame(width: 130) }
                        ForEach(shelf.playlists) { p in
                            Button { p.open() } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    PlaylistThumbnail(playlist: p).clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text(p.title).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                .frame(width: 190)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func title(_ videos: [VideoItem]) -> some View {
        if let id = shelf.playlistId {
            Button { Router.shared.open(.playlist(PlaylistRef(id: id, title: shelf.title))) } label: {
                HStack {
                    Text(shelf.title).font(.headline).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Text(shelf.title).font(.headline).lineLimit(1).padding(.horizontal, 12)
        }
    }
}

private struct SmallVideoCard: View {
    let video: VideoItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Thumbnail(video: video).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(video.title).font(.caption).lineLimit(2)
            Text([video.viewsText, video.uploadedText].compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 190)
        .contentShape(Rectangle())
        .onTapGesture { PlayerController.shared.play(video) }
        .contextMenu { VideoMenuItems(video: video) }
        .accessibilityAddTraits(.isButton)
    }
}

/// A Short: an upright picture with its title and views on it. Press and hold for the video menu.
private struct ShortCard: View {
    let video: VideoItem

    var body: some View {
        Color.surface2
            .aspectRatio(9 / 16, contentMode: .fit)
            .overlay { AsyncImage(url: video.thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.title).font(.caption.weight(.semibold)).lineLimit(2)
                    if let views = video.viewsText { Text(views).font(.caption2).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onTapGesture { PlayerController.shared.play(video) }
            .contextMenu { VideoMenuItems(video: video) }
            .accessibilityAddTraits(.isButton)
    }
}

/// A channel's post. Polls can be read here; voting needs YouTube itself.
private struct PostView: View {
    let post: ChannelPost

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PostBody(post: post)
            ForEach(post.shared) { shared in
                PostBody(post: shared)
                    .padding(.vertical, 8)
                    .background(Color.surface2, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 12)
            }
            HStack(spacing: 16) {
                if let likes = post.likes { Label(likes, systemImage: "hand.thumbsup") }
                if let comments = post.comments { Label(comments, systemImage: "text.bubble") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            Divider()
        }
        .padding(.top, 12)
    }
}

private struct PostBody: View {
    let post: ChannelPost
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Avatar(url: post.avatar, name: post.author, size: 32)
                Text([post.author, post.published ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            if !post.text.isEmpty {
                Text(post.text).font(.subheadline).lineLimit(open ? nil : 6)
                    .padding(.horizontal, 12)
                    .onTapGesture { open.toggle() }
            }
            if post.images.count == 1 {
                picture(post.images[0]) { $0.resizable().scaledToFit() }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 12)
            } else if !post.images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(post.images, id: \.self) { url in
                            picture(url) { $0.resizable().scaledToFill() }
                                .frame(width: 260, height: 260)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
            if let video = post.video { VideoRow(video: video) }
            if let playlist = post.playlist { PlaylistRow(playlist: playlist) }
            ForEach(Array(post.pollChoices.enumerated()), id: \.offset) { _, choice in
                Text(choice).font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.surface3, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 12)
            }
            if let votes = post.pollVotes { Text(votes).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func picture<V: View>(_ url: String, @ViewBuilder _ content: @escaping (Image) -> V) -> some View {
        AsyncImage(url: URL(string: url)) { content($0) } placeholder: { Color.surface2.frame(minHeight: 180) }
    }
}
