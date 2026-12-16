import Observation
import SwiftUI

enum AppTab: Hashable, CaseIterable {
    case home, subscriptions, search, library
}

enum Route: Hashable {
    case channel(ChannelRef)
    case group(String)
    case history, downloads, watchTime, settings, hidden, errorLog
}

@MainActor @Observable
final class Router {
    static let shared = Router()
    var tab = AppTab.home
    var paths: [AppTab: [Route]] = [:]
    /// A channel waiting for "Add to group".
    var grouping: ChannelRef?

    func open(_ route: Route) {
        PlayerController.shared.expanded = false
        paths[tab, default: []].append(route)
    }
}

struct RootView: View {
    @State private var router = Router.shared
    @State private var player = PlayerController.shared

    var body: some View {
        ZStack {
            TabView(selection: $router.tab) {
                page(.home, "Home", "house.fill") { HomeView() }
                page(.subscriptions, "Subscriptions", "play.square.stack.fill") { SubscriptionsView() }
                page(.search, "Search", "magnifyingglass") { SearchView() }
                page(.library, "You", "person.crop.circle.fill") { LibraryView() }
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
        .onOpenURL { url in
            if let id = YouTubeLink.videoId(in: url.absoluteString) { player.play(VideoItem(id: id, title: "")) }
        }
    }

    private func page<Content: View>(_ tab: AppTab, _ title: String, _ icon: String, @ViewBuilder content: () -> Content) -> some View {
        let path = Binding(get: { router.paths[tab] ?? [] }, set: { router.paths[tab] = $0 })
        return NavigationStack(path: path) {
            content()
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        // Only the tab in view holds the mini player: there is one picture to show.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if router.tab == tab, !player.expanded, player.current != nil { MiniPlayer() }
        }
        .tabItem { Label(tr(title), systemImage: icon) }
        .tag(tab)
    }
}

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .channel(let ref): ChannelView(ref: ref)
        case .group(let id): GroupView(groupId: id)
        case .history: HistoryView()
        case .downloads: DownloadsView()
        case .watchTime: WatchTimeView()
        case .settings: SettingsView()
        case .hidden: HiddenView()
        case .errorLog: ErrorLogView()
        }
    }
}

struct MiniPlayer: View {
    @State private var player = PlayerController.shared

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
                ProgressView(value: player.duration > 0 ? min(1, player.position / player.duration) : 0)
                    .progressViewStyle(.linear)
                    .tint(.jengRed)
                    .scaleEffect(y: 0.5)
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
