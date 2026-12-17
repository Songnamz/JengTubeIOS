import Foundation

/// A playlist, album, podcast or mix in a list.
struct PlaylistRef: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var thumbnailURL: String?
    var channelName: String?
    /// "12 videos", as YouTube writes it.
    var countText: String?
    /// The video a mix starts with.
    var seedId: String?
    /// Yours, and perhaps private: read with your account.
    var mine = false

    /// YouTube's endless automatic playlists. They have no page of their own: they just play.
    var isMix: Bool { Self.isMix(id) }

    /// "RDCLAK…" are YouTube Music's own playlists, with a page like any other.
    static func isMix(_ id: String) -> Bool { id.hasPrefix("RD") && !id.hasPrefix("RDCLAK") }

    /// The video a mix is made from, when its id says so ("RD" + the video's id).
    static func seed(_ id: String) -> String? {
        for prefix in ["RDAMVM", "RDMM", "RDEM", "RD"] where id.hasPrefix(prefix) {
            let rest = String(id.dropFirst(prefix.count))
            if rest.count == 11 { return rest }
        }
        return nil
    }

    /// The mix YouTube makes from a video.
    static func mix(of video: VideoItem) -> PlaylistRef {
        PlaylistRef(id: "RD" + video.id, title: tr("Mix - %@", video.title), thumbnailURL: video.thumbnailURL,
                    channelName: video.channelName.isEmpty ? nil : video.channelName, seedId: video.id)
    }
}

/// One thing in a list from YouTube.
enum PageItem {
    case video(VideoItem)
    case short(VideoItem)
    case playlist(PlaylistRef)
    case channel(ChannelRef)

    var video: VideoItem? { if case .video(let v) = self { return v } else { return nil } }
    var short: VideoItem? { if case .short(let v) = self { return v } else { return nil } }
    var playlist: PlaylistRef? { if case .playlist(let p) = self { return p } else { return nil } }

    /// Also Shorts, for places that show exactly what's there (playlists, the Shorts tab).
    var anyVideo: VideoItem? { video ?? short }
}

/// Reads list items in every shape YouTube uses. Anything it doesn't recognise is skipped: YouTube
/// adds new kinds all the time.
enum PageReader {
    /// What's in a list, and the token for the rest of it.
    struct Found {
        var items: [PageItem] = []
        var next: String?
    }

    static func collect(_ node: Node) -> Found {
        var found = Found()
        walk(node, &found)
        return found
    }

    private static func walk(_ node: Node, _ found: inout Found) {
        if node.raw is NSDictionary {
            if let read = item(node) { found.items.append(read) } else { node.values.forEach { walk($0, &found) } }
            return
        }
        var direct = false
        var token: String?
        for child in node.list {
            if let read = item(child) {
                found.items.append(read)
                direct = true
            } else if let more = continuation(child) {
                token = more
            } else {
                walk(child, &found)
            }
        }
        // Only a token next to items continues them; others load something else (suggestions, say).
        if direct, let token { found.next = token }
    }

    static func continuation(_ node: Node) -> String? {
        node["continuationItemRenderer"]["continuationEndpoint"]["continuationCommand"]["token"].string
            ?? node["continuationItemViewModel"]["continuationCommand"]["innertubeCommand"]["continuationCommand"]["token"].string
    }

    static func item(_ node: Node) -> PageItem? {
        guard let dict = node.raw as? NSDictionary else { return nil }
        for case let key as String in dict.allKeys {
            let value = node[key]
            switch key {
            case "richItemRenderer": return item(value["content"])
            case "lockupViewModel": return lockup(value)
            case "shortsLockupViewModel": return shortLockup(value)
            case "videoRenderer", "gridVideoRenderer", "compactVideoRenderer", "playlistVideoRenderer", "playlistPanelVideoRenderer":
                return video(value)
            case "reelItemRenderer":
                guard let found = video(value)?.anyVideo else { return nil }
                return .short(found)
            case "playlistRenderer", "gridPlaylistRenderer", "compactPlaylistRenderer": return playlist(value)
            case "channelRenderer", "gridChannelRenderer":
                guard let id = value["channelId"].string else { return nil }
                return .channel(ChannelRef(id: id, name: value["title"].text ?? "", avatar: value["thumbnail"]["thumbnails"].picture(240)))
            default: continue
            }
        }
        return nil
    }

    // MARK: Older shapes

    private static func video(_ v: Node) -> PageItem? {
        guard let id = v["videoId"].string, id.count == 11 else { return nil }
        let owner = ["ownerText", "longBylineText", "shortBylineText"].map { v[$0] }.first { $0.text != nil } ?? Node(nil)
        let overlays = v["thumbnailOverlays"].list.map { $0["thumbnailOverlayTimeStatusRenderer"] }
        let styles = overlays.compactMap { $0["style"].string } + v["badges"].list.compactMap { $0["metadataBadgeRenderer"]["style"].string }
        let length = v["lengthText"].text ?? overlays.compactMap { $0["text"].text }.first { Format.seconds($0) > 0 }
        let avatar = v["channelThumbnailSupportedRenderers"]["channelThumbnailWithLinkRenderer"]["thumbnail"]["thumbnails"].picture(240)
        var item = VideoItem(id: id, title: v["title"].text ?? v["headline"].text ?? "")
        item.thumbnailURL = v["thumbnail"]["thumbnails"].picture(720)
        item.channelName = owner.text ?? ""
        item.channelId = channelId(owner["runs"][0]["navigationEndpoint"])
        item.channelAvatar = avatar
        item.viewsText = v["shortViewCountText"].text ?? v["viewCountText"].text
        item.durationSeconds = Format.seconds(length)
        item.uploadedText = v["publishedTimeText"].text
        item.isLive = styles.contains("LIVE") || styles.contains("BADGE_STYLE_TYPE_LIVE_NOW")
        let short = styles.contains("SHORTS") || v["navigationEndpoint"]["reelWatchEndpoint"].exists
        return sorted(item, short: short)
    }

    private static func playlist(_ p: Node) -> PageItem? {
        guard let id = p["playlistId"].string else { return nil }
        let byline = ["shortBylineText", "longBylineText"].map { p[$0] }.first { $0.text != nil } ?? Node(nil)
        return .playlist(PlaylistRef(
            id: id, title: p["title"].text ?? "",
            thumbnailURL: p["thumbnails"][0]["thumbnails"].picture(720) ?? p["thumbnail"]["thumbnails"].picture(720),
            channelName: byline["runs"][0]["text"].string ?? byline.text,
            countText: p["videoCountText"].text,
            seedId: PlaylistRef.seed(id) ?? p["navigationEndpoint"]["watchEndpoint"]["videoId"].string
        ))
    }

    // MARK: Newer shapes

    private static func lockup(_ l: Node) -> PageItem? {
        guard let id = l["contentId"].string, !id.isEmpty else { return nil }
        let meta = l["metadata"]["lockupMetadataViewModel"]
        let title = meta["title"].text ?? ""
        let rows = meta["metadata"]["contentMetadataViewModel"]["metadataRows"].list.filter { !$0["metadataParts"].list.isEmpty }
        func parts(_ row: Node) -> [String] { row["metadataParts"].list.compactMap { $0["text"].text ?? $0["avatarStack"]["avatarStackViewModel"]["text"].text } }
        /// The row that names the channel, if there is one.
        let owner = rows.firstIndex { $0.first("browseId")?.string?.hasPrefix("UC") == true }

        switch l["contentType"].string {
        case "LOCKUP_CONTENT_TYPE_VIDEO":
            let image = l["contentImage"]["thumbnailViewModel"]
            let badges = image["overlays"].list
                .flatMap { $0["thumbnailBottomOverlayViewModel"]["badges"].list + $0["thumbnailOverlayBadgeViewModel"]["thumbnailBadges"].list }
                .map { $0["thumbnailBadgeViewModel"] }
            var item = VideoItem(id: id, title: title)
            item.thumbnailURL = image["image"]["sources"].picture(720)
            // On a channel's own page the name is left out, and the first row is the views already.
            let nameRow = owner ?? (rows.count > 1 ? 0 : nil)
            if let nameRow {
                item.channelName = parts(rows[nameRow]).first ?? ""
                item.channelId = rows[nameRow].first("browseId")?.string
            }
            let facts = rows.indices.first { $0 > (nameRow ?? -1) }.map { parts(rows[$0]) } ?? []
            item.viewsText = facts.first
            item.uploadedText = facts.count > 1 ? facts[1] : nil
            item.channelAvatar = meta["image"].first("sources")?.picture(240)
            item.durationSeconds = badges.compactMap { $0["text"].text }.map { Format.seconds($0) }.first { $0 > 0 } ?? 0
            item.isLive = badges.contains { $0["badgeStyle"].string?.hasSuffix("_LIVE") == true }
            return sorted(item, short: false)
        case "LOCKUP_CONTENT_TYPE_PLAYLIST", "LOCKUP_CONTENT_TYPE_PODCAST", "LOCKUP_CONTENT_TYPE_ALBUM", "LOCKUP_CONTENT_TYPE_SHOW":
            let image = l["contentImage"]["collectionThumbnailViewModel"]["primaryThumbnail"]["thumbnailViewModel"]
            let badge = image["overlays"].list.compactMap { $0["thumbnailOverlayBadgeViewModel"]["thumbnailBadges"][0]["thumbnailBadgeViewModel"]["text"].text }.first
            let tapped = l["rendererContext"]["commandContext"]["onTap"]["innertubeCommand"]["watchEndpoint"]["videoId"].string
            return .playlist(PlaylistRef(
                id: id, title: title, thumbnailURL: image["image"]["sources"].picture(720),
                channelName: owner.flatMap { parts(rows[$0]).first } ?? (PlaylistRef.isMix(id) ? rows.first.flatMap { parts($0).first } : nil),
                countText: badge, seedId: PlaylistRef.seed(id) ?? tapped
            ))
        default:
            return nil
        }
    }

    private static func shortLockup(_ s: Node) -> PageItem? {
        guard let id = s["onTap"]["innertubeCommand"]["reelWatchEndpoint"]["videoId"].string else { return nil }
        let overlay = s["overlayMetadata"]
        var item = VideoItem(id: id, title: overlay["primaryText"].text ?? "")
        item.thumbnailURL = s["thumbnailViewModel"]["thumbnailViewModel"]["image"]["sources"].picture(1280)
            ?? s["thumbnail"]["sources"].picture(1280)
        item.viewsText = overlay["secondaryText"].text ?? overlay["secondRow"]["metadataParts"][0]["text"].text
        return .short(item)
    }

    /// Anything up to 60 seconds counts as a Short, like everywhere in the app.
    private static func sorted(_ item: VideoItem, short: Bool) -> PageItem {
        short || (1...60).contains(item.durationSeconds) ? .short(item) : .video(item)
    }

    static func channelId(_ endpoint: Node) -> String? {
        guard let id = endpoint["browseEndpoint"]["browseId"].string, id.hasPrefix("UC") else { return nil }
        return id
    }
}
