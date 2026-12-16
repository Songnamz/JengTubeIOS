import SwiftUI

// MARK: - Home

struct HomeView: View {
    @State private var category = Recommendations.categories[0]
    @State private var videos: [VideoItem]?
    @State private var error: String?
    @State private var filter = FeedFilter.shared
    @State private var library = Library.shared

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                chips
                if category.id == Recommendations.forYou, !library.unfinished.isEmpty { continueWatching }
                LoadState(value: videos, error: error, retry: { Task { await load() } }) { list in
                    let shown = list.filter { filter.hidden.allows($0) }
                    if shown.isEmpty { EmptyNote(text: tr("Nothing here right now")) }
                    ForEach(shown) { VideoCard(video: $0) }
                }
            }
        }
        .background(Color.base)
        .navigationTitle("JengTube")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: category.id) {
            // Coming back to the tab keeps what's there.
            if videos == nil { await load() }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Recommendations.categories) { c in
                    Chip(label: tr(c.label), selected: c == category) {
                        guard c != category else { return }
                        videos = nil
                        error = nil
                        category = c
                    }
                }
            }
            .padding(12)
        }
    }

    private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Continue watching")).font(.headline).padding(.horizontal, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(library.unfinished) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Thumbnail(video: entry.video).clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(entry.video.title).font(.caption).lineLimit(2)
                        }
                        .frame(width: 170)
                        .onTapGesture { PlayerController.shared.play(entry.video) }
                        .contextMenu {
                            Button(tr("Remove from history"), role: .destructive) { library.removeHistory(entry.id) }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 18)
    }

    private func load() async {
        let wanted = category
        do {
            let list = try await Recommendations.load(wanted)
            guard wanted == category, !Task.isCancelled else { return }
            videos = list
            error = nil
        } catch {
            guard wanted == category, !Task.isCancelled else { return }
            ErrorLog.shared.add("Home \(wanted.id)", error)
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Subscriptions

struct SubscriptionsView: View {
    @State private var channels = Channels.shared
    @State private var importing = false

    var body: some View {
        FeedList(channels: channels.all, empty: tr("Follow channels to see their new videos here. Open a channel and tap Follow, or import your YouTube subscriptions.")) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(channels.groups) { group in
                        Chip(label: group.name, selected: false) { Router.shared.open(.group(group.id)) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, channels.groups.isEmpty ? 0 : 12)
            }
            if !channels.followed.isEmpty { avatars }
        }
        .navigationTitle(tr("Subscriptions"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(tr("Import subscriptions"), systemImage: "square.and.arrow.down") { importing = true }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            do {
                let data = try readPicked(result.get())
                let found = Channels.parseTakeout(String(decoding: data, as: UTF8.self))
                let added = channels.follow(found)
                PlayerController.shared.show(tr("%@ channels added", String(added)))
            } catch {
                PlayerController.shared.show(error.localizedDescription)
            }
        }
    }

    private var avatars: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(channels.followed) { c in
                    Button { Router.shared.open(.channel(c)) } label: {
                        VStack(spacing: 4) {
                            Avatar(url: c.avatar, name: c.name, size: 54)
                            Text(c.name).font(.caption2).lineLimit(1).frame(width: 62)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .frame(height: 90)
    }
}

/// Reads a file picked in the Files app.
func readPicked(_ url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try Data(contentsOf: url)
}

struct GroupView: View {
    let groupId: String
    @State private var channels = Channels.shared
    @State private var renaming = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    private var group: ChannelGroup? { channels.groups.first { $0.id == groupId } }

    var body: some View {
        FeedList(channels: group?.channels ?? [], empty: tr("This group has no channels yet. Use Add to group on any video or channel.")) { EmptyView() }
            .navigationTitle(group?.name ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button(tr("Rename")) {
                        name = group?.name ?? ""
                        renaming = true
                    }
                    Menu(tr("Remove channel")) {
                        ForEach(group?.channels ?? []) { c in
                            Button(c.name) { channels.setMember(groupId, c, false) }
                        }
                    }
                    Button(tr("Delete group"), role: .destructive) {
                        channels.deleteGroup(groupId)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(tr("More"))
            }
            .alert(tr("Rename"), isPresented: $renaming) {
                TextField(tr("Name"), text: $name)
                Button(tr("Cancel"), role: .cancel) {}
                Button(tr("Save")) { channels.renameGroup(groupId, name) }
            }
    }
}

/// The newest videos of some channels, newest first.
struct FeedList<Header: View>: View {
    let channels: [ChannelRef]
    let empty: String
    @ViewBuilder let header: () -> Header
    @State private var videos: [VideoItem]?
    @State private var loaded: [String] = []
    @State private var error: String?
    @State private var filter = FeedFilter.shared

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                header()
                if channels.isEmpty {
                    EmptyNote(text: empty)
                } else {
                    LoadState(value: videos, error: error, retry: { Task { await load() } }) { list in
                        ForEach(list.filter { filter.hidden.visible($0) }.prefix(200)) { VideoCard(video: $0) }
                    }
                }
            }
        }
        .background(Color.base)
        .refreshable { await load() }
        .task(id: channels.map(\.id)) {
            if loaded != channels.map(\.id) { await load() }
        }
    }

    private func load() async {
        let wanted = channels
        guard !wanted.isEmpty else { return }
        do {
            let list = try await ChannelFeed.merged(wanted)
            guard !Task.isCancelled else { return }
            videos = YouTubeService.unique(list)
            loaded = wanted.map(\.id)
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.shared.add("Subscriptions", error)
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Search

struct SearchView: View {
    @State private var text = ""
    @State private var submitted: String?
    @State private var page: SearchPage?
    @State private var error: String?
    @State private var loadingMore = false
    @State private var suggestions: [String] = []
    @State private var library = Library.shared
    @State private var filter = FeedFilter.shared

    var body: some View {
        Group {
            if submitted == nil { suggestionList } else { results }
        }
        .background(Color.base)
        .navigationTitle(tr("Search"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("Search YouTube or paste a link"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onSubmit(of: .search) { search(text) }
        .onChange(of: text) { _, new in
            if new != submitted { submitted = nil }
        }
        .task(id: text) {
            guard submitted == nil else { return }
            let query = text.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else {
                suggestions = []
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await YouTubeService.suggestions(query)
            if !Task.isCancelled { suggestions = found }
        }
        .task(id: submitted) { await load() }
    }

    private var suggestionList: some View {
        List {
            if text.isEmpty {
                ForEach(library.searches.prefix(30), id: \.query) { entry in
                    Button { search(entry.query) } label: { Label(entry.query, systemImage: "clock.arrow.circlepath") }
                        .swipeActions { Button(tr("Delete"), role: .destructive) { library.removeSearch(entry.query) } }
                }
            } else {
                ForEach(suggestions, id: \.self) { s in
                    Button { search(s) } label: { Label(s, systemImage: "magnifyingglass") }
                }
            }
        }
        .listStyle(.plain)
    }

    private var results: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                LoadState(value: page, error: error, retry: { Task { await load() } }) { page in
                    ForEach(page.channels.filter { !filter.hidden.isBlocked($0.id, $0.name) }) { c in
                        Button { Router.shared.open(.channel(c)) } label: {
                            HStack(spacing: 14) {
                                Avatar(url: c.avatar, name: c.name, size: 56)
                                Text(c.name).font(.headline)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(page.videos.filter { filter.hidden.visible($0) }) { VideoCard(video: $0) }
                    if page.hasMore {
                        ProgressView().padding(24).onAppear { more() }
                    } else if page.videos.isEmpty, page.channels.isEmpty {
                        EmptyNote(text: tr("No results"))
                    }
                }
            }
        }
    }

    private func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let id = YouTubeLink.videoId(in: q) {
            PlayerController.shared.play(VideoItem(id: id, title: ""))
            return
        }
        library.addSearch(q)
        page = nil
        error = nil
        submitted = q
        text = q
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func load() async {
        guard let query = submitted, page == nil else { return }
        do {
            let found = try await YouTubeService.search(query)
            if query == submitted, !Task.isCancelled { page = found }
        } catch {
            guard query == submitted, !Task.isCancelled else { return }
            ErrorLog.shared.add("Search", error)
            self.error = error.localizedDescription
        }
    }

    private func more() {
        guard let current = page, current.hasMore, !loadingMore else { return }
        loadingMore = true
        let query = submitted
        Task {
            defer { loadingMore = false }
            let next = try? await YouTubeService.more(current)
            guard query == submitted else { return }
            page = current.adding(next)
        }
    }
}

// MARK: - Channel

struct ChannelView: View {
    let ref: ChannelRef
    @State private var page: ChannelPage?
    @State private var error: String?
    @State private var loadingMore = false
    @State private var channels = Channels.shared
    @State private var filter = FeedFilter.shared

    private var channel: ChannelRef {
        guard let found = page?.ref else { return ref }
        return ChannelRef(id: ref.id, name: found.name.isEmpty ? ref.name : found.name, avatar: found.avatar ?? ref.avatar)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                header
                if filter.hidden.isBlocked(ref.id, channel.name) {
                    EmptyNote(text: tr("You blocked this channel"))
                } else {
                    LoadState(value: page, error: error, retry: { Task { await load() } }) { page in
                        ForEach(page.videos) { VideoCard(video: $0) }
                        if page.hasMore {
                            ProgressView().padding(24).onAppear { more() }
                        } else if page.videos.isEmpty {
                            EmptyNote(text: tr("This channel has no videos"))
                        }
                    }
                }
            }
        }
        .background(Color.base)
        .navigationTitle(channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let banner = page?.banner, let url = URL(string: banner) {
                AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { Color.clear.frame(height: 60) }
            }
            HStack(spacing: 14) {
                Avatar(url: channel.avatar, name: channel.name, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.title3.bold())
                    if let subscribers = page?.subscribers { Text(subscribers).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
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
            .padding(.bottom, 14)
        }
    }

    private func load() async {
        do {
            page = try await YouTubeService.channel(ref.id)
            error = nil
            // Imported channels come without a picture.
            if channels.isFollowed(ref.id), ref.avatar == nil, channel.avatar != nil { channels.setFollowed(channel, true) }
        } catch {
            guard !Task.isCancelled else { return }
            ErrorLog.shared.add("Channel \(ref.id)", error)
            self.error = error.localizedDescription
        }
    }

    private func more() {
        guard let current = page, current.hasMore, !loadingMore else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            if let next = try? await YouTubeService.more(current) { page = next } else { page?.hasMore = false }
        }
    }
}
