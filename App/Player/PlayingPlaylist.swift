import Foundation

/// The playlist, album or mix being played, and where in it we are. Like on YouTube, next and
/// previous move through it, and tapping a video outside it leaves it.
struct PlayingPlaylist {
    var id: String
    var title: String
    /// In playing order (mixed up when `shuffled`).
    private(set) var items: [VideoItem]
    private(set) var index = 0
    /// In the playlist's own order, to go back to when shuffle is turned off.
    private var ordered: [VideoItem]
    private(set) var shuffled = false
    /// Start again from the top after the last video.
    var loop = false
    /// Where the rest of the list is, if it isn't all here yet. Mixes never end.
    var more: PlaylistPage.More?
    /// Only the first video is known; the list is on its way.
    private(set) var loading: Bool
    /// YouTube has no mix for this video.
    private(set) var failed = false

    /// `start`: the video to begin with; the first one, or any when shuffled, if nil.
    init?(id: String, title: String, videos: [VideoItem], start: String? = nil, shuffle: Bool = false, more: PlaylistPage.More? = nil, loading: Bool = false) {
        let list = YouTubeService.unique(videos)
        guard let first = shuffle ? list.randomElement() : list.first else { return nil }
        self.id = id
        self.title = title
        items = list
        ordered = list
        self.more = more
        self.loading = loading
        move(to: start ?? first.id)
        if shuffle { setShuffle(true) }
    }

    var isMix: Bool { PlaylistRef.isMix(id) }
    var current: VideoItem? { items.indices.contains(index) ? items[index] : nil }

    var next: VideoItem? {
        if items.indices.contains(index + 1) { return items[index + 1] }
        return loop && items.count > 1 ? items.first : nil
    }

    var previous: VideoItem? { index > 0 && items.indices.contains(index - 1) ? items[index - 1] : nil }

    /// Close enough to the end to fetch more.
    var runningOut: Bool { more != nil && index >= items.count - 5 }

    func has(_ videoId: String) -> Bool { items.contains { $0.id == videoId } }

    /// Stays where it is for a video from outside the list (one from the queue).
    mutating func move(to videoId: String) {
        if let to = items.firstIndex(where: { $0.id == videoId }) { index = to }
    }

    /// Shuffling keeps the current video and mixes up the others behind it.
    mutating func setShuffle(_ on: Bool) {
        shuffled = on
        guard let now = current else { return }
        items = on ? [now] + ordered.filter { $0.id != now.id }.shuffled() : ordered
        move(to: now.id)
    }

    /// The list has arrived: it takes the place of the single video shown so far.
    mutating func load(_ page: PlaylistPage) {
        let now = current
        let known = YouTubeService.unique(page.videos)
        ordered = known
        if let now, !known.contains(where: { $0.id == now.id }) { ordered = [now] + known }
        items = ordered
        index = 0
        if let now { move(to: now.id) }
        if !page.title.isEmpty { title = page.title }
        more = page.more
        loading = false
        failed = false
        if shuffled { setShuffle(true) }
    }

    mutating func fail() {
        loading = false
        failed = true
    }

    /// More of the list, put at the end. Nothing new means the end was reached.
    mutating func extend(_ videos: [VideoItem], more next: PlaylistPage.More?) {
        var known = Set(items.map(\.id))
        let fresh = videos.filter { known.insert($0.id).inserted }
        items += shuffled ? fresh.shuffled() : fresh
        ordered += fresh
        more = fresh.isEmpty ? nil : next
    }
}
