import Foundation

// Everything the server sends back. Fields are optional because movies, live channels,
// recordings and add-on titles each fill in different ones.

struct Programme: Codable, Hashable {
    var start: Double
    var stop: Double
    var title: String?
    var desc: String?
    var category: String?
    var episode: String?
    var icon: String?
    var subtitle: String?

    var startDate: Date { Date(timeIntervalSince1970: start / 1000) }
    var stopDate: Date { Date(timeIntervalSince1970: stop / 1000) }
    var isOnNow: Bool { let n = Date(); return startDate <= n && stopDate > n }
    var progress: Double {
        let total = stop - start
        guard total > 0 else { return 0 }
        return min(1, max(0, (Date().timeIntervalSince1970 * 1000 - start) / total))
    }
}

struct ChannelRef: Codable, Hashable {
    var id: String
    var num: String?
    var name: String?
    var logo: String?
}

struct ProviderIds: Codable, Hashable {
    var imdb: String?
    var tmdb: String?
    var tvdb: String?
}

struct MediaItem: Codable, Hashable, Identifiable {
    var id: String
    var source: String?          // jellyfin, live, recording, addon, download
    var type: String?            // movie, series, episode, album, track, live, recording...
    var title: String?
    var seriesTitle: String?
    var seriesId: String?
    var season: Int?
    var episode: Int?
    var overview: String?
    var tagline: String?
    var year: Int?
    var rating: String?
    var score: Double?
    var genres: [String]?
    var runtimeMin: Int?
    var childCount: Int?
    var progress: Double?
    var positionTicks: Double?
    var played: Bool?
    var favorite: Bool?
    var artist: String?
    var providerIds: ProviderIds?
    var poster: String?
    var thumb: String?
    var backdrop: String?
    var logo: String?
    var hasTrailer: Bool?
    var trailerYt: String?
    var addon: String?
    var channel: ChannelRef?
    var now: Programme?
    var next: Programme?
    var recording: Bool?
    var watched: Bool?
    var badges: [String]?        // "Recently Added", "New Episodes", "#3 in Movies"

    var isLive: Bool { source == "live" }
    var displayTitle: String { title ?? "Untitled" }

    var episodeLabel: String? {
        guard let s = season, let e = episode else { return nil }
        return "S\(s):E\(e)"
    }

    var metaLine: String {
        var parts: [String] = []
        if let y = year { parts.append(String(y)) }
        if let r = runtimeMin, r > 0 { parts.append(r >= 60 ? "\(r / 60)h \(r % 60)m" : "\(r)m") }
        if let g = genres?.first { parts.append(g) }
        return parts.joined(separator: " · ")
    }
}

struct Row: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String?
    var style: String?           // poster, wide, live, square, download
    var libraryId: String?
    var genre: String?
    var items: [MediaItem]
}

struct HomeResponse: Codable {
    var billboard: [MediaItem]
    var rows: [Row]
}

struct Channel: Codable, Identifiable, Hashable {
    var id: String
    var num: String
    var name: String
    var logo: String?
    var group: String?
    var favorite: Bool
    var hidden: Bool
    var now: Programme?
    var next: Programme?
    var programmes: [Programme]?

    var asItem: MediaItem {
        MediaItem(id: id, source: "live", type: "live", title: now?.title ?? name, overview: now?.desc,
                  poster: logo, thumb: now?.icon ?? logo, backdrop: now?.icon, logo: logo,
                  channel: ChannelRef(id: id, num: num, name: name, logo: logo), now: now, next: next)
    }
}

struct GuideResponse: Codable {
    var start: Double
    var end: Double
    var channels: [Channel]
}

struct Person: Codable, Hashable {
    var id: String?
    var name: String
    var role: String?
    var photo: String?
}

struct Season: Codable, Hashable, Identifiable {
    var id: String
    var title: String?
    var number: Int?
    var episodes: [MediaItem]
}

struct DetailResponse: Codable {
    var item: MediaItem
    var seasons: [Season]?
    var tracks: [MediaItem]?
    var similar: [MediaItem]?
    var cast: [Person]?
    var directors: [String]?
    var studios: [String]?
}

struct SubtitleTrack: Codable, Hashable, Identifiable {
    var index: Int
    var language: String?
    var title: String?
    var isText: Bool?
    var isDefault: Bool?
    var isForced: Bool?
    var external: Bool?
    var url: String?
    var id: Int { index }
}

struct AudioTrack: Codable, Hashable, Identifiable {
    var index: Int
    var language: String?
    var title: String?
    var isDefault: Bool?
    var id: Int { index }
}

struct Segment: Codable, Hashable {
    var type: String   // intro, outro, recap, preview, commercial
    var start: Double  // seconds
    var end: Double
}

struct PlayInfo: Codable {
    var url: String
    var live: Bool?
    var title: String?
    var session: String?
    var playSession: String?
    var mediaSourceId: String?
    var isAudio: Bool?
    var subtitles: [SubtitleTrack]?
    var audio: [AudioTrack]?
    var segments: [Segment]?
    var nextUp: MediaItem?
    var durationTicks: Double?
    var trailer: Bool?
}

struct StreamOption: Codable, Hashable, Identifiable {
    var addon: String?
    var label: String?
    var kind: String          // url or torrent
    var url: String?
    var headers: [String: String]?
    var infoHash: String?
    var fileIdx: Int?
    var sources: [String]?
    var filename: String?
    var id: String { (infoHash ?? url ?? "") + "|\(fileIdx ?? -1)|" + (label ?? "") }
}

struct Recording: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var channelId: String?
    var channelName: String?
    var start: Double
    var end: Double?
    var status: String
    var size: Double?
    var watched: Bool?
    var error: String?
}

struct Schedule: Codable, Identifiable, Hashable {
    var id: String
    var channelId: String
    var channelName: String?
    var title: String
    var start: Double
    var end: Double
    var status: String
    var ruleId: String?
}

struct RecordRule: Codable, Identifiable, Hashable {
    var id: String
    var kind: String
    var channelId: String?
    var channelName: String?
    var title: String?
    var startTime: String?
    var keep: Int?
}

struct DVRResponse: Codable {
    var schedules: [Schedule]
    var rules: [RecordRule]
    var recordings: [Recording]
}

struct SearchResponse: Codable {
    var channels: [MediaItem]
    var library: [MediaItem]
    var addons: [MediaItem]
}

struct Library: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var type: String
    var hidden: Bool
    var image: String?
}

struct HiddenEntry: Codable, Identifiable, Hashable {
    var id: String
    var title: String?
    var source: String?
}

struct RemoteSubtitle: Codable, Identifiable, Hashable {
    var id: String
    var name: String?
    var provider: String?
    var format: String?
    var downloads: Int?
    var rating: Double?
    var hearingImpaired: Bool?
}

struct DownloadResult: Codable {
    var status: String?
    var title: String?
    var note: String?
}

struct FolderEntry: Codable, Hashable, Identifiable {
    var name: String
    var path: String
    var id: String { path }
}

struct PlaybackPrefs: Codable, Hashable {
    var autoSkipIntro: Bool?
    var autoSkipCredits: Bool?
    var autoPlayNext: Bool?
    var autoPlayTrailers: Bool?
    var subtitleLanguage: String?
    var bannerSource: String?    // mix, movies, shows, mylist, new, genre
    var bannerGenre: String?
    var bannerAddons: Bool?
    var bannerSeconds: Int?      // 0 = only change when you skip
    var resumeMode: String?      // ask, resume, startOver
}

struct ServerSettings: Codable {
    var playback: PlaybackPrefs?
}

struct OK: Codable { var ok: Bool? }

/// An actor's page from /api/person/:id.
struct PersonDetail: Codable {
    var id: String
    var name: String
    var overview: String?
    var photo: String?
    var born: String?
    var birthplace: String?
    var items: [MediaItem]
}

/// Opens an actor's page.
struct PersonRoute: Hashable {
    let id: String
    let name: String
}
