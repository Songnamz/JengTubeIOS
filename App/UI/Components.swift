import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static let jengRed = Color(hex: 0xFF2D3F)
    static let base = Color(hex: 0x0F0F0F)
    static let surface2 = Color(hex: 0x212121)
    static let surface3 = Color(hex: 0x2E2E2E)
}

struct Avatar: View {
    let url: String?
    let name: String
    var size: CGFloat = 36

    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0) }) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Color.surface3
                Text(String(name.prefix(1)).uppercased()).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct Thumbnail: View {
    let video: VideoItem
    @State private var library = Library.shared

    var body: some View {
        Color.surface2
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: video.thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if let label = badge {
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(video.isLive ? Color.jengRed : Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let fraction = library.entry(video.id)?.fraction {
                    GeometryReader { geo in
                        Rectangle().fill(Color.jengRed).frame(width: geo.size.width * fraction)
                    }
                    .frame(height: 3)
                }
            }
    }

    private var badge: String? {
        if video.isLive { return tr("LIVE") }
        return video.durationSeconds > 0 ? Format.clock(Double(video.durationSeconds)) : nil
    }
}

/// A full-width card, as on Home.
struct VideoCard: View {
    let video: VideoItem
    var onPlay: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { open() } label: { Thumbnail(video: video) }
                .buttonStyle(.plain)
                .accessibilityLabel(video.title)
            HStack(alignment: .top, spacing: 12) {
                if let id = video.channelId {
                    Button { Router.shared.open(.channel(ChannelRef(id: id, name: video.channelName, avatar: video.channelAvatar))) } label: {
                        Avatar(url: video.channelAvatar, name: video.channelName)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(video.channelName)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(video.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { open() }
                VideoMenu(video: video)
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 18)
    }

    private func open() {
        if let onPlay { onPlay() } else { PlayerController.shared.play(video) }
    }
}

/// A small row, as in Up next and History.
struct VideoRow: View {
    let video: VideoItem
    var onPlay: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Thumbnail(video: video)
                .frame(width: 150)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title).font(.subheadline).lineLimit(2)
                Text(video.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VideoMenu(video: video)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let onPlay { onPlay() } else { PlayerController.shared.play(video) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

extension VideoItem {
    /// "Channel · 1.2M views · 3 days ago"
    var subtitle: String {
        var seen: [String] = []
        for part in [channelName, viewsText ?? "", uploadedText ?? ""] where !part.isEmpty && !seen.contains(part) { seen.append(part) }
        return seen.joined(separator: " · ")
    }

    var channel: ChannelRef? {
        channelId.map { ChannelRef(id: $0, name: channelName, avatar: channelAvatar) }
    }
}

struct VideoMenu: View {
    let video: VideoItem

    var body: some View {
        Menu {
            VideoMenuItems(video: video)
        } label: {
            Image(systemName: "ellipsis").rotationEffect(.degrees(90)).frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("More"))
    }
}

/// What's in a video's menu, also for pictures you press and hold.
struct VideoMenuItems: View {
    let video: VideoItem

    var body: some View {
        Group {
            Button(tr("Play next"), systemImage: "text.insert") { PlayerController.shared.enqueue(video, first: true) }
            Button(tr("Add to queue"), systemImage: "text.append") { PlayerController.shared.enqueue(video, first: false) }
            if !video.isLive {
                Button(tr("Start mix"), systemImage: "dot.radiowaves.left.and.right") { PlayerController.shared.startMix(video) }
            }
            Menu {
                DownloadChoices(video: video)
            } label: {
                Label(tr("Download"), systemImage: "arrow.down.circle")
            }
            if let url = URL(string: video.url) {
                ShareLink(item: url) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
            }
            if GoogleAccount.shared.isSignedIn {
                Button(tr("Save to playlist"), systemImage: "text.badge.plus") { Router.shared.saving = video }
            }
            if let channel = video.channel {
                Button(tr("Add to group"), systemImage: "folder.badge.plus") { Router.shared.grouping = channel }
            }
            Divider()
            Button(tr("Not interested"), systemImage: "eye.slash") { FeedFilter.shared.hideVideo(video) }
            if !video.channelName.isEmpty {
                Button(tr("Don't recommend channel"), systemImage: "minus.circle") { FeedFilter.shared.dontRecommend(video) }
                Button(tr("Block channel"), systemImage: "hand.raised", role: .destructive) {
                    FeedFilter.shared.block(id: video.channelId, name: video.channelName, avatar: video.channelAvatar)
                }
            }
        }
    }
}

struct DownloadChoices: View {
    let video: VideoItem

    var body: some View {
        Button(tr("Audio only")) { start(0) }
        ForEach([360, 480, 720, 1080], id: \.self) { height in
            Button("\(height)p") { start(height) }
        }
    }

    private func start(_ height: Int) {
        SettingsStore.shared.value.downloadQuality = height
        Downloads.shared.start(video, height: height)
        PlayerController.shared.show(tr("Downloading"))
    }
}

/// Loading, failed, empty, or the content.
struct LoadState<Value, Content: View>: View {
    let value: Value?
    let error: String?
    let retry: () -> Void
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        if let value {
            content(value)
        } else if let error {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                Text(error).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(tr("Try again"), action: retry).buttonStyle(.bordered)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(48)
        }
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding(32).frame(maxWidth: .infinity)
    }
}

struct Chip: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(selected ? Color.black : Color.white)
                .background(selected ? Color.white : Color.surface3, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GroupPicker: View {
    let channel: ChannelRef
    @State private var channels = Channels.shared
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(channels.groups) { group in
                    Toggle(group.name, isOn: Binding(
                        get: { group.channels.contains { $0.id == channel.id } },
                        set: { channels.setMember(group.id, channel, $0) }
                    ))
                    .tint(.jengRed)
                }
                HStack {
                    TextField(tr("New group"), text: $name).onSubmit(create)
                    Button(tr("Create"), action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle(channel.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Done")) { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func create() {
        channels.createGroup(name, first: channel)
        name = ""
    }
}

/// The red play button and the name, as at the top of Home.
struct BrandTitle: View {
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.jengRed)
                .frame(width: 30, height: 21)
                .overlay { Image(systemName: "play.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
            Text("JengTube").font(.system(size: 20, weight: .bold)).kerning(-0.5)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("JengTube")
        .accessibilityAddTraits(.isHeader)
    }
}
