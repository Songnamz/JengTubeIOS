import UIKit
import SwiftUI

enum AppTab: Hashable, CaseIterable {
    case home, subscriptions, notifications, library
}

enum Route: Hashable {
    case channel(ChannelRef)
    case playlist(PlaylistRef)
    case group(String)
    case search, history, downloads, audioDownloads, playlists, watchTime, settings, hidden, errorLog
}

@MainActor
final class Router: ObservableObject {
    static let shared = Router()
    @Published var tab = AppTab.home
    @Published var paths: [AppTab: [Route]] = [:]
    /// A channel waiting for "Add to group".
    @Published var grouping: ChannelRef?
    /// A video waiting for "Save to playlist".
    @Published var saving: VideoItem?

    func open(_ route: Route) {
        PlayerController.shared.expanded = false
        paths[tab, default: []].append(route)
    }

    /// A YouTube link, from outside or inside the app.
    func open(_ link: YouTubeLink.Target) {
        let player = PlayerController.shared
        switch link {
        case .video(let id, let playlist):
            let video = VideoItem(id: id, title: "")
            if let playlist { player.play(video, in: PlaylistRef(id: playlist, title: "", seedId: id)) } else { player.play(video) }
        case .playlist(let id):
            PlaylistRef(id: id, title: "").open()
        case .channel(let address):
            Task {
                do {
                    guard let channel = try await YouTubeService.resolveChannel(address) else { throw URLError(.badURL) }
                    open(.channel(channel))
                } catch {
                    player.show(tr("Couldn't find this channel"))
                }
            }
        }
    }
}

struct RootView: View {
    @ObservedObject private var router = Router.shared
    @ObservedObject private var player = PlayerController.shared
    @ObservedObject private var uploads = Uploads.shared
    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var account = GoogleAccount.shared
    @Environment(\.scenePhase) private var phase
    /// Your Google profile picture, round, for the You tab.
    @State private var profilePicture: UIImage?

    var body: some View {
        ZStack {
            TabView(selection: $router.tab) {
                page(.home, "Home", "house.fill") { HomeView() }
                // "play.square.stack" is new in iOS 16: older phones showed no icon at all.
                page(.subscriptions, "Subscriptions", symbol("play.square.stack.fill", "rectangle.stack.badge.play.fill", "play.rectangle.fill")) { SubscriptionsView() }
                page(.notifications, "Notifications", "bell.fill", badge: uploads.unread) { NotificationsView() }
                page(.library, "You", "person.crop.circle.fill", picture: profilePicture) { LibraryView() }
            }
            .accessibilityHidden(player.expanded)
            if player.expanded, player.current != nil {
                VideoScreen()
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            }
            if let toast = player.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.surface3, in: Capsule())
                        .padding(.bottom, 130)
                }
                .transition(.opacity)
                .zIndex(2)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: player.expanded)
        .animation(.easeInOut(duration: 0.2), value: player.toast)
        .sheet(item: $router.grouping) { GroupPicker(channel: $0) }
        .sheet(item: $router.saving) { SaveToPlaylistSheet(video: $0) }
        .background(
            // Its own view: two alerts on one view can get in each other's way.
            Color.clear.alert("Google", isPresented: Binding(get: { account.problem != nil }, set: { if !$0 { account.problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(account.problem ?? "")
            }
        )
        .alert(tr("Update available"), isPresented: Binding(get: { updater.offered != nil }, set: { if !$0 { updater.offered = nil } }), presenting: updater.offered) { release in
            Button(tr("Update")) { updater.install(release) }
            Button(tr("Later"), role: .cancel) { updater.later() }
        } message: { release in
            Text(tr("JengTube %@ is ready.", release.version) + " " + tr("Choose the app that installs it, such as TrollStore, KSign or Scarlet.") + "\n\n" + String(release.notes.prefix(600)))
        }
        .task(id: account.current?.avatar) { profilePicture = await Self.round(account.current?.avatar) }
        .onOpenURL { url in
            if let link = YouTubeLink.of(url.absoluteString) { router.open(link) }
        }
        .task(id: phase) {
            if phase == .active {
                await updater.checkIfDue()
                await account.sync()
                await uploads.checkIfDue()
            }
            if phase == .background {
                uploads.schedule()
                Storage.flush()
            }
        }
    }

    /// Tab bar pictures must be plain images: this one is drawn round, at the size of the other icons.
    private static func round(_ address: String?) async -> UIImage? {
        guard let url = address.flatMap({ URL(string: $0) }),
              let loaded = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: loaded.0) else { return nil }
        let side: CGFloat = 26
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).addClip()
            let scale = max(side / image.size.width, side / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }.withRenderingMode(.alwaysOriginal)
    }

    private func page<Content: View>(_ tab: AppTab, _ title: String, _ icon: String, badge: Int = 0, picture: UIImage? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        let path = Binding(get: { router.paths[tab] ?? [] }, set: { router.paths[tab] = $0 })
        return RouteStack(path: path, root: content)
        // Only the tab in view holds the mini player: there is one picture to show.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if router.tab == tab, !player.expanded, player.current != nil { MiniPlayer() }
        }
        .tabItem {
            if let picture {
                Label { Text(tr(title)) } icon: { Image(uiImage: picture).renderingMode(.original) }
            } else {
                Label(tr(title), systemImage: icon)
            }
        }
        .badge(badge)
        .tag(tab)
    }
}

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .channel(let ref): ChannelView(ref: ref)
        case .playlist(let ref): PlaylistView(ref: ref)
        case .group(let id): GroupView(groupId: id)
        case .search: SearchView()
        case .history: HistoryView()
        case .downloads: DownloadsView()
        case .audioDownloads: DownloadsView(audio: true)
        case .playlists: MyPlaylistsView()
        case .watchTime: WatchTimeView()
        case .settings: SettingsView()
        case .hidden: HiddenView()
        case .errorLog: ErrorLogView()
        }
    }
}

struct MiniPlayer: View {
    @ObservedObject private var player = PlayerController.shared

    var body: some View {
        if let video = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    PlayerSurface()
                        .frame(width: 107, height: 60)
                        .allowsHitTesting(false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).font(.subheadline).lineLimit(1)
                        Text(video.channelName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 44)
                    }
                    .accessibilityLabel(player.isPlaying ? tr("Pause") : tr("Play"))
                    Button { player.close() } label: {
                        Image(systemName: "xmark").font(.title3).frame(width: 40, height: 44)
                    }
                    .accessibilityLabel(tr("Close"))
                }
                MiniProgress(clock: player.clock)
            }
            .background(Color.surface2)
            .contentShape(Rectangle())
            .onTapGesture { player.expanded = true }
            .gesture(DragGesture(minimumDistance: 20).onEnded { g in
                if g.translation.height < -20 { player.expanded = true } else if g.translation.height > 30 { player.close() }
            })
        }
    }
}

private struct MiniProgress: View {
    @ObservedObject var clock: PlayerClock

    var body: some View {
        ProgressView(value: clock.duration > 0 ? min(1, clock.position / clock.duration) : 0)
            .progressViewStyle(.linear)
            .tint(.jengRed)
            .scaleEffect(y: 0.5)
    }
}
