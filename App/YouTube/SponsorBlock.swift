import CryptoKit
import Foundation
import SwiftUI

struct SkipSegment: Hashable, Identifiable {
    var id: String
    var category: String
    var start: Double
    var end: Double
}

/// Segments from the SponsorBlock community database. Private lookup: only the first 4 characters
/// of the video id's SHA-256 are sent, never the id itself.
enum SponsorBlock {
    struct Category: Identifiable {
        let id: String
        let label: String
        let color: Color
        let skipByDefault: Bool
    }

    static let categories: [Category] = [
        .init(id: "sponsor", label: "Sponsor", color: Color(hex: 0x00D400), skipByDefault: true),
        .init(id: "selfpromo", label: "Unpaid / self promotion", color: Color(hex: 0xFFFF00), skipByDefault: true),
        .init(id: "interaction", label: "Interaction reminder (subscribe)", color: Color(hex: 0xCC00FF), skipByDefault: true),
        .init(id: "intro", label: "Intro / intermission", color: Color(hex: 0x00FFFF), skipByDefault: false),
        .init(id: "outro", label: "Endcards / credits", color: Color(hex: 0x0202ED), skipByDefault: false),
        .init(id: "preview", label: "Preview / recap", color: Color(hex: 0x008FD6), skipByDefault: false),
        .init(id: "music_offtopic", label: "Non-music part of a music video", color: Color(hex: 0xFF9900), skipByDefault: false),
        .init(id: "filler", label: "Filler tangent / jokes", color: Color(hex: 0x7300FF), skipByDefault: false),
    ]
    static let defaultSkip = Set(categories.filter(\.skipByDefault).map(\.id))
    static func category(_ id: String) -> Category? { categories.first { $0.id == id } }

    static func segments(_ videoId: String) async throws -> [SkipSegment] {
        let hash = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined()
        var comps = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments/\(hash.prefix(4))")!
        let names = "[" + categories.map { "\"\($0.id)\"" }.joined(separator: ",") + "]"
        comps.queryItems = [.init(name: "categories", value: names), .init(name: "actionTypes", value: "[\"skip\"]")]
        let (data, response) = try await URLSession.shared.data(from: comps.url!)
        // 404: no segments for any video with this prefix.
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return try parse(data, videoId: videoId)
    }

    static func parse(_ data: Data, videoId: String) throws -> [SkipSegment] {
        struct Video: Decodable {
            struct Segment: Decodable { let category: String; let segment: [Double]; let UUID: String }
            let videoID: String
            let segments: [Segment]
        }
        let videos = try JSONDecoder().decode([Video].self, from: data)
        return (videos.first { $0.videoID == videoId }?.segments ?? []).compactMap { s in
            guard s.segment.count == 2, s.segment[1] > s.segment[0] else { return nil }
            return SkipSegment(id: s.UUID, category: s.category, start: s.segment[0], end: s.segment[1])
        }.sorted { $0.start < $1.start }
    }
}
