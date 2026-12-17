import SwiftUI

/// Who's signed in, with a menu to switch; or the button to sign in.
struct AccountRow: View {
    @State private var account = GoogleAccount.shared

    var body: some View {
        if let current = account.current {
            Menu {
                if account.accounts.count > 1 {
                    Section(tr("Switch account")) {
                        ForEach(account.accounts) { a in
                            Button { account.switchTo(a.id) } label: {
                                if a.id == current.id { Label(name(a), systemImage: "checkmark") } else { Text(name(a)) }
                            }
                        }
                    }
                }
                Button(tr("Add account"), systemImage: "person.badge.plus") { signIn() }
                Button(tr("Sign out of %@", current.name), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { account.signOut() }
            } label: {
                HStack(spacing: 12) {
                    Avatar(url: current.avatar, name: current.name, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.name).font(.headline)
                        Text(current.handle ?? tr("Signed in with Google")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if account.working { ProgressView() } else { Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if account.working {
            HStack(spacing: 12) {
                ProgressView()
                Text(tr("Signing in…"))
            }
        } else {
            Button { signIn() } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label(tr("Sign in with Google"), systemImage: "person.crop.circle.badge.plus")
                    Text(tr("For your subscriptions, likes and playlists")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func name(_ a: GoogleAccount.Account) -> String { a.name + (a.handle.map { " (\($0))" } ?? "") }

    private func signIn() { Task { await account.signIn() } }
}

/// Subscribe on YouTube when signed in, else follow on this phone. Nothing for your own channel.
struct FollowChip: View {
    let channel: ChannelRef
    @State private var channels = Channels.shared
    @State private var account = GoogleAccount.shared
    @State private var busy = false

    var body: some View {
        if account.current?.id != channel.id {
            let on = channels.isFollowed(channel.id)
            Chip(label: label(on), selected: !on) {
                busy = true
                Task {
                    await account.setFollowing(channel, !on)
                    busy = false
                }
            }
            .disabled(busy)
            .opacity(busy ? 0.5 : 1)
        }
    }

    private func label(_ on: Bool) -> String {
        if channels.subscription(channel.id) != nil { return tr("Subscribed") }
        if on { return tr("Following") }
        return account.isSignedIn ? tr("Subscribe") : tr("Follow")
    }
}

/// Like and dislike, for the signed-in account.
struct RatingButtons: View {
    let videoId: String
    @State private var account = GoogleAccount.shared
    @State private var rating = Rating.none
    @State private var busy = false

    private struct Wanted: Equatable {
        var video: String
        var account: String?
    }

    var body: some View {
        HStack(spacing: 14) {
            button(.like, "hand.thumbsup", tr("Like"))
            button(.dislike, "hand.thumbsdown", tr("Dislike"))
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.surface3, in: Capsule())
        .disabled(busy)
        .task(id: Wanted(video: videoId, account: account.current?.id)) {
            rating = Rating.none
            guard account.isSignedIn, let found = try? await DataAPI.rating(videoId), !Task.isCancelled, !busy else { return }
            rating = found
        }
    }

    private func button(_ kind: Rating, _ icon: String, _ label: String) -> some View {
        Button { rate(kind) } label: { Image(systemName: rating == kind ? icon + ".fill" : icon) }
            .accessibilityLabel(label)
            .accessibilityAddTraits(rating == kind ? .isSelected : [])
    }

    private func rate(_ kind: Rating) {
        guard account.isSignedIn else {
            PlayerController.shared.show(tr("Sign in on the You tab to like videos and save them to playlists"))
            return
        }
        let old = rating
        let new = rating == kind ? Rating.none : kind
        rating = new
        busy = true
        Task {
            do {
                try await DataAPI.rate(videoId, new)
            } catch {
                rating = old
                account.report("Like", error)
            }
            busy = false
        }
    }
}

/// Pick one of your playlists for a video, or make a new one.
struct SaveToPlaylistSheet: View {
    let video: VideoItem
    @State private var account = GoogleAccount.shared
    @State private var name = ""
    @State private var busy = false
    @State private var loaded = false
    /// The app's own alerts can't show above this sheet.
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).font(.subheadline).foregroundStyle(Color.jengRed) }
                HStack {
                    TextField(tr("New playlist"), text: $name).onSubmit(create)
                    Button(tr("Create (private)"), action: create).disabled(trimmed.isEmpty)
                }
                if let playlists = account.playlists {
                    ForEach(playlists) { p in
                        Button { save(to: p) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.title)
                                Text(p.countText ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if loaded {
                    Text(tr("Couldn't load your playlists")).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .disabled(busy)
            .navigationTitle(tr("Save to playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Cancel")) { dismiss() } }
            .task {
                await account.loadPlaylists()
                loaded = true
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create() {
        let title = trimmed
        guard !title.isEmpty, !busy else { return }
        perform {
            guard let new = try await DataAPI.createPlaylist(title) else { return }
            account.created(new)
            name = ""
            try await add(to: new)
        }
    }

    private func save(to playlist: PlaylistRef) {
        perform { try await add(to: playlist) }
    }

    @MainActor
    private func add(to playlist: PlaylistRef) async throws {
        try await DataAPI.add(video.id, to: playlist.id)
        account.playlistsChanged()
        PlayerController.shared.show(tr("Saved to %@", playlist.title))
        dismiss()
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = nil
        Task { @MainActor in
            do {
                try await work()
            } catch let failure {
                ErrorLog.shared.add("Save to playlist", failure)
                error = failure.localizedDescription
            }
            busy = false
        }
    }
}
