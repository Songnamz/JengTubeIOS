import SwiftUI

/// A live stream's chat, updating by itself while it's on screen.
@MainActor
final class LiveChatState: ObservableObject {
    enum Status { case loading, open, off, failed }

    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var status = Status.loading
    private var token: String?

    /// Keeps fetching new messages until cancelled (the chat left the screen).
    func run(_ videoId: String) async {
        var failures = 0
        while !Task.isCancelled {
            var wait = 3.0
            do {
                if token == nil { token = try await YouTubeService.liveChatStart(videoId) }
                if let from = token {
                    let part = try await YouTubeService.liveChat(from)
                    add(part.messages)
                    token = part.next
                    status = .open
                    // No next page: the chat closed. Open it again, less often.
                    failures = part.next == nil ? failures + 1 : 0
                } else {
                    // Switched off, or not started yet: look again later.
                    status = .off
                    wait = 60
                }
            } catch {
                if Task.isCancelled { return }
                token = nil
                status = .failed
                failures += 1
            }
            if failures > 0 { wait = min(30, 3 * pow(2, Double(min(failures, 4)))) }
            try? await Task.sleep(seconds: wait)
        }
    }

    private func add(_ new: [ChatMessage]) {
        var known = Set(messages.map(\.id))
        messages += new.filter { known.insert($0.id).inserted }
        // More than YouTube repeats when the chat is opened again (about 70).
        if messages.count > 200 { messages.removeFirst(messages.count - 200) }
    }
}

struct LiveChatPanel: View {
    let videoId: String
    @StateObject private var chat = LiveChatState()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(Color.jengRed).frame(width: 8, height: 8)
                Text(tr("Live chat")).font(.subheadline.weight(.semibold))
            }
            .padding(12)
            if chat.messages.isEmpty {
                Text(note).font(.caption).foregroundStyle(.secondary).padding([.horizontal, .bottom], 12)
            } else {
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(chat.messages) { row($0).id($0.id) }
                        }
                        .padding(12)
                    }
                    // Stays at the newest message, unless you scroll up to read older ones.
                    .scrollAnchoredToBottom()
                    .onChange(of: chat.messages.last?.id) { last in
                        // Before iOS 17: always to the newest.
                        if #unavailable(iOS 17) {
                            if let last { scroll.scrollTo(last, anchor: .bottom) }
                        }
                    }
                }
                .frame(height: 380)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface2, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .task(id: phase == .background) {
            if phase != .background { await chat.run(videoId) }
        }
    }

    private var note: String {
        switch chat.status {
        case .loading: return tr("Loading…")
        case .open: return tr("No messages yet")
        case .off: return tr("Live chat is turned off")
        case .failed: return tr("Couldn't load the live chat. Trying again…")
        }
    }

    private func row(_ m: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Avatar(url: m.avatar, name: m.author, size: 24)
            (Text(m.author).fontWeight(.semibold).foregroundColor(m.byOwner ? Color(hex: 0xFFD600) : Color.secondary) + Text("  " + m.text))
                .font(.caption)
        }
    }
}
