import SwiftUI

/// New videos from the channels you follow. Opening the tab marks them read.
struct NotificationsView: View {
    @ObservedObject private var uploads = Uploads.shared
    @ObservedObject private var channels = Channels.shared
    @ObservedObject private var filter = FeedFilter.shared
    /// Unread when the tab was opened: their dots stay while you look.
    @State private var fresh: Set<String> = []

    var body: some View {
        let shown = uploads.entries.filter { filter.hidden.visible($0.video) }
        List {
            Toggle(tr("Notify me about new videos"), isOn: Binding(get: { uploads.notify }, set: { on in
                Task {
                    if await !uploads.setNotify(on) { PlayerController.shared.show(tr("Allow notifications for JengTube in iOS Settings first.")) }
                }
            }))
            .tint(.jengRed)
            if shown.isEmpty {
                EmptyNote(text: uploads.checking ? tr("Checking your channels…")
                    : channels.following.isEmpty ? tr("Follow channels to see their new videos here.")
                    : tr("No new videos. Pull down to check now."))
                    .listRowSeparator(.hidden)
            }
            ForEach(shown) { entry in
                Button { PlayerController.shared.play(entry.video) } label: { row(entry) }
                    .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle(tr("Notifications"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await check() }
        .onAppear(perform: look)
        .onChange(of: uploads.unread) { _ in look() }
        .task { await uploads.checkIfDue() }
    }

    private func row(_ entry: Uploads.Entry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(fresh.contains(entry.id) ? Color.blue : Color.clear).frame(width: 6, height: 6).padding(.top, 16)
            Avatar(url: entry.video.channelAvatar, name: entry.video.channelName, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.video.channelName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(entry.video.title).font(.subheadline).lineLimit(3)
                Text(Format.ago(entry.publishedAt)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Thumbnail(video: entry.video).frame(width: 120).clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .contentShape(Rectangle())
    }

    /// Tabs stay alive out of sight; only the one being looked at counts as read.
    private func look() {
        guard Router.shared.tab == .notifications else { return }
        fresh.formUnion(uploads.entries.filter { !$0.read }.map(\.id))
        uploads.markAllRead()
    }

    private func check() async {
        do { try await uploads.check() } catch {
            ErrorLog.shared.add("New videos", error)
            PlayerController.shared.show(error.localizedDescription)
        }
    }
}
