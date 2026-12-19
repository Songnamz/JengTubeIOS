import SwiftUI

// MARK: - Home

struct HomeView: View {
    @State private var category = Recommendations.categories[0]
    /// The category whose new list has arrived.
    @State private var loaded: String?
    @State private var videos: [VideoItem]?
    @State private var error: String?
    @ObservedObject private var filter = FeedFilter.shared
    @ObservedObject private var library = Library.shared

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
        .navigationTitle(tr("Home"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
            ToolbarItem(placement: .navigationBarLeading) { BrandTitle() }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { Router.shared.open(.search) } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel(tr("Search"))
                Button { Router.shared.open(.settings) } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel(tr("Settings"))
            }
        }
        .refreshable { await load() }
        .task(id: category.id) {
            // Coming back to the tab keeps what's there.
            guard loaded != category.id else { return }
            // The last list shows at once, while a new one loads.
            if videos == nil { videos = Storage.load([VideoItem].self, "home_" + category.id) }
            await load()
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
            // The first pictures download while the list is drawn.
            ImageStore.shared.prefetch(list.prefix(8).compactMap(\.thumbnail), pixels: ImageStore.pixels(ImageStore.thumbnailPoints))
            videos = list
            error = nil
            loaded = wanted.id
            Storage.save(Array(list.prefix(60)), "home_" + wanted.id)
        } catch {
            guard wanted == category, !Task.isCancelled else { return }
            ErrorLog.shared.add("Home \(wanted.id)", error)
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Subscriptions

struct SubscriptionsView: View {
    @ObservedObject private var channels = Channels.shared
    @State private var importing = false

    var body: some View {
        FeedList(channels: channels.all, empty: tr("Follow channels to see their new videos here. Open a channel and tap Follow, import your YouTube subscriptions, or sign in with Google on the You tab.")) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(channels.groups) { group in
                        Chip(label: group.name, selected: false) { Router.shared.open(.group(group.id)) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, channels.groups.isEmpty ? 0 : 12)
            }
            if !channels.following.isEmpty { avatars }
        }
        .navigationTitle(tr("Subscriptions"))
        .task { await GoogleAccount.shared.sync(olderThan: 10 * 60) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(tr("Import subscriptions"), icon: "square.and.arrow.down") { importing = true }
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
                ForEach(channels.following) { c in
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
    @ObservedObject private var channels = Channels.shared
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
                        if #available(iOS 16, *) {
                            renaming = true
                        } else {
                            askForText(tr("Rename"), text: name, placeholder: tr("Name")) { channels.renameGroup(groupId, $0) }
                        }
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
    @ObservedObject private var filter = FeedFilter.shared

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
    @State private var filters = SearchFilters()
    @State private var choosingFilters = false
    @State private var listening = false
    /// Typing can start right away, but not again when coming back from a channel.
    @State private var searching = false
    @State private var opened = false
    @State private var suggestions: [String] = []
    @ObservedObject private var library = Library.shared
    @ObservedObject private var filter = FeedFilter.shared

    var body: some View {
        Group {
            if submitted == nil { suggestionList } else { results }
        }
        .background(Color.base)
        .navigationTitle(tr("Search"))
        .navigationBarTitleDisplayMode(.inline)
        .searchField($text, focused: $searching, prompt: tr("Search YouTube or paste a link"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onAppear {
            guard !opened else { return }
            opened = true
            searching = true
        }
        .onSubmit(of: .search) { search(text) }
        .onChange(of: text) { new in
            if new != submitted { submitted = nil }
        }
        .task(id: text) {
            guard submitted == nil else { return }
            let query = text.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else {
                suggestions = []
                return
            }
            try? await Task.sleep(seconds: 0.25)
            guard !Task.isCancelled else { return }
            let found = await YouTubeService.suggestions(query)
            if !Task.isCancelled { suggestions = found }
        }
        .task(id: Wanted(query: submitted, filters: filters)) { await load() }
        .toolbar {
            Button {
                PlayerController.shared.pause()
                listening = true
            } label: { Image(systemName: "mic") }
            .accessibilityLabel(tr("Voice search"))
            Button { choosingFilters = true } label: {
                Image(systemName: filters.activeCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .accessibilityLabel(tr("Filters"))
            .accessibilityValue(String(filters.activeCount))
        }
        .sheet(isPresented: $listening) { VoiceSearchSheet { search($0) } }
        .sheet(isPresented: $choosingFilters) {
            SearchFilterSheet(filters: filters) { new in
                guard new != filters else { return }
                page = nil
                error = nil
                filters = new
            }
        }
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
                    ForEach(page.results) { result($0) }
                    if page.hasMore {
                        ProgressView().padding(24).onAppear { more() }
                    } else if page.results.isEmpty {
                        EmptyNote(text: tr("No results"))
                    }
                }
            }
        }
    }

    private struct Wanted: Equatable {
        var query: String?
        var filters: SearchFilters
    }

    @ViewBuilder
    private func result(_ r: SearchResult) -> some View {
        switch r {
        case .video(let v):
            if filter.hidden.visible(v) { VideoCard(video: v) }
        case .playlist(let p):
            PlaylistRow(playlist: p)
        case .channel(let c):
            if !filter.hidden.isBlocked(c.id, c.name) {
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
        }
    }

    private func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let link = YouTubeLink.of(q) {
            Router.shared.open(link)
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
            let found = try await YouTubeService.search(query, filters: filters)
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
        let wanted = Wanted(query: submitted, filters: filters)
        Task {
            defer { loadingMore = false }
            let next = try? await YouTubeService.more(current)
            guard wanted == Wanted(query: submitted, filters: filters) else { return }
            page = current.adding(next)
        }
    }
}

struct SearchFilterSheet: View {
    @State var filters: SearchFilters
    let apply: (SearchFilters) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let videosOnly = filters.kind == .channels || filters.kind == .playlists
        NavStack {
            Form {
                Section {
                    Picker(tr("Type"), selection: $filters.kind) {
                        Text(tr("Everything")).tag(SearchFilters.Kind.all)
                        Text(tr("Videos")).tag(SearchFilters.Kind.videos)
                        Text(tr("Channels")).tag(SearchFilters.Kind.channels)
                        Text(tr("Playlists")).tag(SearchFilters.Kind.playlists)
                    }
                    Picker(tr("Sort by"), selection: $filters.sort) {
                        Text(tr("Relevance")).tag(SearchFilters.Sort.relevance)
                        Text(tr("Upload date")).tag(SearchFilters.Sort.date)
                        Text(tr("View count")).tag(SearchFilters.Sort.views)
                        Text(tr("Rating")).tag(SearchFilters.Sort.rating)
                    }
                }
                Section {
                    Picker(tr("Duration"), selection: $filters.length) {
                        Text(tr("Any length")).tag(SearchFilters.Length.any)
                        Text(tr("Under 4 minutes")).tag(SearchFilters.Length.under4)
                        Text(tr("4–20 minutes")).tag(SearchFilters.Length.from4To20)
                        Text(tr("Over 20 minutes")).tag(SearchFilters.Length.over20)
                    }
                    Picker(tr("Upload date"), selection: $filters.uploaded) {
                        Text(tr("Any time")).tag(SearchFilters.Uploaded.any)
                        Text(tr("Last hour")).tag(SearchFilters.Uploaded.hour)
                        Text(tr("Today")).tag(SearchFilters.Uploaded.today)
                        Text(tr("This week")).tag(SearchFilters.Uploaded.week)
                        Text(tr("This month")).tag(SearchFilters.Uploaded.month)
                        Text(tr("This year")).tag(SearchFilters.Uploaded.year)
                    }
                } footer: {
                    Text(tr("Duration and upload date apply to videos only."))
                }
                .disabled(videosOnly)
            }
            .navigationTitle(tr("Filters"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button(tr("Reset")) { filters = SearchFilters() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(tr("Apply")) {
                        apply(filters)
                        dismiss()
                    }
                }
            }
        }
        .halfSheet()
    }
}
