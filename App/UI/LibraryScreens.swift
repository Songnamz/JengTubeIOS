import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

// MARK: - You

struct LibraryView: View {
    @ObservedObject private var library = Library.shared
    @ObservedObject private var downloads = Downloads.shared
    @ObservedObject private var watchTime = WatchTime.shared
    @ObservedObject private var account = GoogleAccount.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let current = account.current { profile(current) }
                row("chart.bar", tr("Watch time"), tr("Today: %@", Format.watchTime(watchTime.today))) { Router.shared.open(.watchTime) }
                history
                if account.isSignedIn {
                    playlists
                } else {
                    row("person.crop.circle.badge.plus", tr("Sign in with Google"), account.working ? tr("Signing in…") : tr("See your liked videos and playlists here")) {
                        Task { await account.signIn() }
                    }
                    .disabled(account.working)
                    .padding(.top, 8)
                }
                header(tr("Downloads"))
                let videos = downloads.items.filter { !$0.audioOnly }, audio = downloads.items.filter(\.audioOnly)
                let busy = downloads.active.count
                row("film", tr("Videos"), summary(videos.count, busy, tr("Watch videos without internet"))) { Router.shared.open(.downloads) }
                row("headphones", tr("Audio"), summary(audio.count, 0, tr("Saved in Files > On My iPhone > JengTube"))) { Router.shared.open(.audioDownloads) }
                header(tr("More"))
                row("eye.slash", tr("Blocked and hidden"), nil) { Router.shared.open(.hidden) }
                row("gearshape", tr("Settings"), nil) { Router.shared.open(.settings) }
            }
            .padding(.bottom, 16)
        }
        .background(Color.base)
        .navigationTitle(tr("You"))
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { Router.shared.open(.search) } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel(tr("Search"))
                Button { Router.shared.open(.settings) } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel(tr("Settings"))
            }
        }
        .refreshable { await account.loadPlaylists(fresh: true) }
        .task(id: account.current?.id) { await account.loadPlaylists() }
    }

    // MARK: Profile

    private func profile(_ current: GoogleAccount.Account) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Avatar(url: current.avatar, name: current.name, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.name).font(.title2.bold()).lineLimit(1)
                    Text(current.handle ?? tr("Signed in with Google")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if account.working { ProgressView() }
            }
            HStack(spacing: 8) {
                Menu {
                    ForEach(account.accounts) { a in
                        Button { account.switchTo(a.id) } label: {
                            if a.id == current.id { Label(name(a), systemImage: "checkmark") } else { Text(name(a)) }
                        }
                    }
                    Button(tr("Add account"), icon: "person.badge.plus") { Task { await account.signIn() } }
                    Button(tr("Sign out of %@", current.name), icon: "rectangle.portrait.and.arrow.right", role: .destructive) { account.signOut() }
                } label: { chip(tr("Switch account")) }
                if !current.id.hasPrefix("google-") {
                    Button { Router.shared.open(.channel(ChannelRef(id: current.id, name: current.name, avatar: current.avatar))) } label: { chip(tr("View channel")) }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func name(_ a: GoogleAccount.Account) -> String { a.name + (a.handle.map { " (\($0))" } ?? "") }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.surface2, in: Capsule())
    }

    // MARK: History

    private var history: some View {
        VStack(alignment: .leading, spacing: 0) {
            header(tr("History"), showAll: library.history.isEmpty ? nil : { Router.shared.open(.history) })
            if library.history.isEmpty {
                Text(tr("Videos you watch show up here, and continue where you left off."))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.vertical, 12)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(library.history.prefix(20)) { entry in
                            Button { PlayerController.shared.play(entry.video) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Thumbnail(video: entry.video).clipShape(RoundedRectangle(cornerRadius: 10))
                                    Text(entry.video.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(entry.video.channelName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(width: 168, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(tr("Remove from history"), role: .destructive) { library.removeHistory(entry.id) }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: Playlists

    private var playlists: some View {
        VStack(alignment: .leading, spacing: 0) {
            header(tr("Playlists"), showAll: { Router.shared.open(.playlists) })
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    playlistCard(PlaylistRef(id: DataAPI.liked, title: tr("Liked videos"), mine: true), subtitle: tr("Videos you liked"), liked: true)
                    ForEach((account.playlists ?? []).prefix(20)) { p in
                        playlistCard(p, subtitle: p.countText ?? "", liked: false)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
        }
    }

    private func playlistCard(_ p: PlaylistRef, subtitle: String, liked: Bool) -> some View {
        Button { Router.shared.open(.playlist(p)) } label: {
            VStack(alignment: .leading, spacing: 4) {
                PlaylistCover(playlist: p, liked: liked).clipShape(RoundedRectangle(cornerRadius: 10))
                Text(p.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 168, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    // MARK: Parts

    private func header(_ title: String, showAll: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            if let showAll { Button(tr("Show all"), action: showAll).font(.subheadline).tint(.jengRed) }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }

    private func row(_ icon: String, _ title: String, _ subtitle: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.title3).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func summary(_ saved: Int, _ downloading: Int, _ empty: String) -> String {
        switch (saved, downloading) {
        case (0, 0): return empty
        case (_, 0): return tr("%@ saved", String(saved))
        case (0, _): return tr("%@ downloading", String(downloading))
        default: return tr("%@ saved", String(saved)) + " · " + tr("%@ downloading", String(downloading))
        }
    }
}

/// A playlist's picture, or the red "Liked videos" one.
struct PlaylistCover: View {
    let playlist: PlaylistRef
    var liked = false

    var body: some View {
        Group {
            if liked {
                LinearGradient(colors: [Color(hex: 0xE53935), Color(hex: 0x8E24AA)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay { Image(systemName: "hand.thumbsup.fill").font(.system(size: 32)).foregroundStyle(.white) }
            } else {
                Color.surface2.overlay {
                    if let url = playlist.thumbnailURL.flatMap({ URL(string: $0) }) {
                        RemoteImage(url: url, points: 300) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    } else {
                        Image(systemName: "list.triangle").font(.title)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let count = playlist.countText {
                        Label(count, systemImage: "list.triangle")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipped()
    }
}

/// All your playlists, from "Show all".
struct MyPlaylistsView: View {
    @ObservedObject private var account = GoogleAccount.shared

    var body: some View {
        List {
            item(PlaylistRef(id: DataAPI.liked, title: tr("Liked videos"), mine: true), tr("Videos you liked"), liked: true)
            if let list = account.playlists {
                ForEach(list) { item($0, $0.countText ?? "", liked: false) }
            } else {
                ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle(tr("Playlists"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await account.loadPlaylists(fresh: true) }
        .task { await account.loadPlaylists() }
    }

    private func item(_ p: PlaylistRef, _ subtitle: String, liked: Bool) -> some View {
        RouteRow(route: .playlist(p)) {
            HStack(spacing: 12) {
                PlaylistCover(playlist: p, liked: liked).frame(width: 140).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct HistoryView: View {
    @ObservedObject private var library = Library.shared
    @State private var text = ""
    @State private var confirming = false

    var body: some View {
        let found = text.isEmpty ? library.history : library.history.filter {
            $0.video.title.localizedCaseInsensitiveContains(text) || $0.video.channelName.localizedCaseInsensitiveContains(text)
        }
        List {
            if found.isEmpty { EmptyNote(text: tr("Nothing here yet")).listRowSeparator(.hidden) }
            ForEach(found) { entry in
                VideoRow(video: entry.video)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .swipeActions { Button(tr("Delete"), role: .destructive) { library.removeHistory(entry.id) } }
            }
        }
        .listStyle(.plain)
        .searchable(text: $text)
        .navigationTitle(tr("History"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button(tr("Clear")) { confirming = true }.disabled(library.history.isEmpty) }
        .confirmationDialog(tr("Clear all watch history?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(tr("Clear"), role: .destructive) { library.clearHistory() }
        }
    }
}

struct DownloadsView: View {
    /// Sound files only, or videos only.
    var audio = false
    @ObservedObject private var downloads = Downloads.shared
    @AppStorage(Downloads.photosKey) private var toPhotos = false

    var body: some View {
        List {
            ForEach(downloads.active) { p in
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.video.title).font(.subheadline).lineLimit(2)
                    if let error = p.error {
                        Text(error).font(.caption).foregroundStyle(Color.jengRed)
                        Button(tr("Try again")) {
                            downloads.cancel(p.id)
                            downloads.start(p.video, height: SettingsStore.shared.value.downloadQuality)
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    } else {
                        ProgressView(value: p.fraction).tint(.jengRed)
                    }
                }
                .swipeActions { Button(tr("Cancel"), role: .destructive) { downloads.cancel(p.id) } }
            }
            ForEach(downloads.items.filter { $0.audioOnly == audio }) { item in
                VStack(alignment: .leading, spacing: 2) {
                    VideoRow(video: item.video)
                    Text([item.audioOnly ? tr("Audio only") : nil, item.bytes.formatted(.byteCount(style: .file))].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                }
                .listRowInsets(EdgeInsets())
                .swipeActions {
                    Button(tr("Delete"), role: .destructive) { downloads.delete(item) }
                    ShareButton(item: downloads.url(item)) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                }
                .contextMenu {
                    if !item.audioOnly {
                        Button { Task { await downloads.saveToPhotos(item) } } label: { Label(tr("Save to Photos"), systemImage: "photo.on.rectangle") }
                    }
                    ShareButton(item: downloads.url(item)) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                    Button { openFiles() } label: { Label(tr("Show in Files"), systemImage: "folder") }
                    Button(role: .destructive) { downloads.delete(item) } label: { Label(tr("Delete"), systemImage: "trash") }
                }
            }
            if downloads.active.isEmpty, !downloads.items.contains(where: { $0.audioOnly == audio }) { EmptyNote(text: tr("Nothing here yet")).listRowSeparator(.hidden) }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) { whereSaved }
        .navigationTitle(audio ? tr("Audio") : tr("Videos"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { openFiles() } label: { Image(systemName: "folder") }
                .accessibilityLabel(tr("Show in Files"))
        }
    }

    private var whereSaved: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(tr("Saved in Files > On My iPhone > JengTube"), systemImage: "folder.fill")
                .font(.subheadline.weight(.medium))
            if !audio { Toggle(tr("Also save videos to Photos"), isOn: $toPhotos).font(.subheadline).tint(.jengRed) }
            Text(tr("Keep JengTube open while it downloads. Press and hold a download to save it to Photos or share it."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color.surface2)
    }

    private func openFiles() {
        if let url = Downloads.filesAppURL { UIApplication.shared.open(url) }
    }
}

struct WatchTimeView: View {
    @ObservedObject private var watchTime = WatchTime.shared

    var body: some View {
        let week = watchTime.lastDays(7)
        let most = max(1, week.map(\.day.s).max() ?? 1)
        let top = Array(watchTime.topChannels(7).prefix(15))
        List {
            Section {
                Text(Format.watchTime(watchTime.today)).font(.largeTitle.bold())
            } header: {
                Text(tr("Today"))
            }
            Section {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(Array(week.enumerated()), id: \.offset) { i, entry in
                        VStack(spacing: 4) {
                            Text(entry.day.s >= 60 ? "\(entry.day.s / 60)" : "").font(.caption2).foregroundStyle(.secondary)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(i == week.count - 1 ? Color.jengRed : Color.surface3)
                                .frame(height: max(2, 110 * Double(entry.day.s) / Double(most)))
                            Text(entry.date.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: I18n.shared.thai ? "th" : "en")))).font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(entry.date.formatted(date: .complete, time: .omitted))
                        .accessibilityValue(Format.watchTime(entry.day.s))
                    }
                }
                .frame(height: 160, alignment: .bottom)
            } header: {
                Text(tr("Last 7 days (minutes)"))
            }
            if !top.isEmpty {
                Section {
                    ForEach(top, id: \.name) { c in
                        HStack {
                            Text(c.name).lineLimit(1)
                            Spacer()
                            Text(Format.watchTime(c.seconds)).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(tr("Channels"))
                }
            }
            Section {
                Picker(tr("Daily limit"), selection: $watchTime.limitMinutes) {
                    Text(tr("Off")).tag(0)
                    ForEach([15, 30, 60, 90, 120, 180, 240], id: \.self) { Text(Format.watchTime($0 * 60)).tag($0) }
                    if ![0, 15, 30, 60, 90, 120, 180, 240].contains(watchTime.limitMinutes) {
                        Text(Format.watchTime(watchTime.limitMinutes * 60)).tag(watchTime.limitMinutes)
                    }
                }
            } footer: {
                Text(tr("One reminder on the day you go over it."))
            }
        }
        .navigationTitle(tr("Watch time"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: watchTime.limitMinutes) { new in
            if new > 0 { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        }
    }
}

struct HiddenView: View {
    @ObservedObject private var filter = FeedFilter.shared
    @State private var word = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField(tr("Add a word"), text: $word).onSubmit(add)
                    Button(tr("Add"), action: add).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(filter.hidden.keywords, id: \.self) { Text($0) }
                    .onDelete { rows in filter.update { $0.keywords.remove(atOffsets: rows) } }
            } header: {
                Text(tr("Hidden words"))
            } footer: {
                Text(tr("Videos with one of these words in the title are hidden everywhere."))
            }
            channels(tr("Blocked channels"), filter.hidden.blocked) { rows in filter.update { $0.blocked.remove(atOffsets: rows) } }
            channels(tr("Not recommended channels"), filter.hidden.notRecommended) { rows in filter.update { $0.notRecommended.remove(atOffsets: rows) } }
            if !filter.hidden.videos.isEmpty {
                Section {
                    ForEach(filter.hidden.videos) { Text($0.title.isEmpty ? $0.id : $0.title).lineLimit(2) }
                        .onDelete { rows in filter.update { $0.videos.remove(atOffsets: rows) } }
                } header: {
                    Text(tr("Hidden videos"))
                }
            }
        }
        .navigationTitle(tr("Blocked and hidden"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    @ViewBuilder
    private func channels(_ title: String, _ list: [Hidden.Channel], _ delete: @escaping (IndexSet) -> Void) -> some View {
        if !list.isEmpty {
            Section {
                ForEach(list) { c in
                    HStack {
                        Avatar(url: c.avatar, name: c.name, size: 30)
                        Text(c.name.isEmpty ? (c.channelId ?? "") : c.name)
                    }
                }
                .onDelete(perform: delete)
            } header: {
                Text(title)
            }
        }
    }

    private func add() {
        filter.addKeyword(word)
        word = ""
    }
}

// MARK: - Settings

struct BackupFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var updater = Updater.shared
    @State private var exporting = false
    @State private var importing = false
    @State private var backup: BackupFile?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Picker(tr("Language"), selection: Binding(get: { I18n.shared.choice }, set: { I18n.shared.set($0) })) {
                    Text(tr("System default")).tag("system")
                    Text("English").tag("en")
                    Text("ไทย").tag("th")
                }
            }
            Section(tr("Account")) { AccountRow() }
            Section {
                Picker(tr("Default quality"), selection: $settings.value.quality) {
                    ForEach(AppSettings.qualities, id: \.self) { Text("\($0)p").tag($0) }
                }
                Toggle(tr("Background play"), isOn: $settings.value.backgroundPlay)
                Toggle(tr("Picture-in-picture when leaving the app"), isOn: $settings.value.autoPip)
                Toggle(tr("Autoplay"), isOn: $settings.value.autoplay)
            } header: {
                Text(tr("Playback"))
            }
            Section {
                Toggle("SponsorBlock", isOn: $settings.value.sponsorBlock)
                if settings.value.sponsorBlock {
                    ForEach(SponsorBlock.categories) { c in
                        Toggle(isOn: Binding(
                            get: { settings.value.sponsorSkip.contains(c.id) },
                            set: { on in
                                if on { settings.value.sponsorSkip.insert(c.id) } else { settings.value.sponsorSkip.remove(c.id) }
                            }
                        )) {
                            HStack {
                                Circle().fill(c.color).frame(width: 10, height: 10)
                                Text(tr(c.label)).font(.subheadline)
                            }
                        }
                    }
                }
            } footer: {
                Text(tr("Parts that are switched off are only marked on the seek bar."))
            }
            Section {
                Button(tr("Back up")) {
                    do {
                        backup = BackupFile(data: try Backup.export())
                        exporting = true
                    } catch { message = error.localizedDescription }
                }
                Button(tr("Restore")) { importing = true }
            } header: {
                Text(tr("Backup"))
            } footer: {
                Text(tr("Backups from the Android app work here too, and the other way around."))
            }
            Section {
                RouteRow(tr("Blocked and hidden"), route: .hidden)
                RouteRow(tr("Error log"), route: .errorLog)
            }
            Section {
                HStack {
                    Text(tr("Version"))
                    Spacer()
                    Text(updater.current).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                if let release = updater.available {
                    Button(updater.downloading ? tr("Downloading…") : tr("Update to %@", release.version)) { updater.install(release) }.disabled(updater.downloading)
                } else {
                    Button(updater.checking ? tr("Checking…") : tr("Check for updates")) { Task { await updater.check() } }.disabled(updater.checking)
                }
            } footer: {
                Text(tr("Updates open in the app you install with (TrollStore, KSign, Scarlet…). Install over this app, with the same certificate and bundle ID, to keep your data."))
            }
        }
        .tint(.jengRed)
        .navigationTitle(tr("Settings"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.value) { _ in PlayerController.shared.applySettings() }
        .fileExporter(isPresented: $exporting, document: backup, contentType: .json, defaultFilename: Backup.fileName) { result in
            switch result {
            case .success: message = tr("Backup saved")
            case .failure(let error): message = error.localizedDescription
            }
        }
        .background(
            // A second file sheet on the same view would replace the first.
            Color.clear.fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
                do { message = try Backup.restore(readPicked(result.get())) } catch { message = error.localizedDescription }
            }
        )
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct ErrorLogView: View {
    @ObservedObject private var log = ErrorLog.shared

    var body: some View {
        List {
            if log.entries.isEmpty { EmptyNote(text: tr("No errors")).listRowSeparator(.hidden) }
            ForEach(log.entries) { e in
                Button {
                    UIPasteboard.general.string = "\(e.date.formatted(.iso8601))\n\(e.what)\n\(e.detail)"
                    PlayerController.shared.show(tr("Copied"))
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(e.what).font(.subheadline.weight(.medium))
                        Text(e.date.formatted()).font(.caption2).foregroundStyle(.secondary)
                        Text(e.detail).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                    }
                }
            }
        }
        .navigationTitle(tr("Error log"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button(tr("Clear")) { log.clear() }.disabled(log.entries.isEmpty) }
    }
}
