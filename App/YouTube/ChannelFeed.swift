import Foundation

/// A channel's newest videos from YouTube's public RSS feed: light enough to load for many channels
/// at once, with exact dates. It has no lengths, but Shorts are recognisable by their links.
enum ChannelFeed {
    static func latest(_ channelId: String) async throws -> [VideoItem] {
        guard let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelId)") else { return [] }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return parse(data, channelId: channelId)
    }

    /// Newest first. Channels that fail are left out; throws only when every one failed.
    static func merged(_ channels: [ChannelRef]) async throws -> [VideoItem] {
        var items: [VideoItem] = []
        var lastError: Error?
        var succeeded = channels.isEmpty
        for start in stride(from: 0, to: channels.count, by: 8) {
            try Task.checkCancellation()
            let batch = channels[start..<min(start + 8, channels.count)]
            await withTaskGroup(of: Result<[VideoItem], Error>.self) { group in
                for c in batch {
                    group.addTask {
                        do {
                            return .success(try await latest(c.id).map { v in var v = v; v.channelAvatar = c.avatar; return v })
                        } catch {
                            return .failure(error)
                        }
                    }
                }
                for await result in group {
                    switch result {
                    case .success(let list): succeeded = true; items += list
                    case .failure(let error): lastError = error
                    }
                }
            }
        }
        if !succeeded, let lastError { throw lastError }
        return items.sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
    }

    static func parse(_ data: Data, channelId: String) -> [VideoItem] {
        let reader = Reader(channelId: channelId)
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        return reader.items
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let channelId: String
        var items: [VideoItem] = []
        private var entry: VideoItem?
        private var isShort = false
        private var text = ""
        private let dates = ISO8601DateFormatter()

        init(channelId: String) { self.channelId = channelId }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            text = ""
            switch name {
            case "entry":
                entry = VideoItem(id: "", title: "", channelId: channelId)
                isShort = false
            case "link":
                if attributes["href"]?.contains("/shorts/") == true { isShort = true }
            case "media:thumbnail":
                entry?.thumbnailURL = attributes["url"]
            case "media:statistics":
                if let views = attributes["views"].flatMap({ Int($0) }), views > 0 {
                    entry?.viewsText = tr("%@ views", Format.count(views))
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard entry != nil else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "yt:videoId": entry?.id = value
            case "title": entry?.title = value
            case "name": entry?.channelName = value
            case "published":
                if let date = dates.date(from: value) {
                    entry?.publishedAt = date
                    entry?.uploadedText = Format.ago(date)
                }
            case "entry":
                if let e = entry, !e.id.isEmpty, !isShort { items.append(e) }
                entry = nil
            default: break
            }
        }
    }
}
