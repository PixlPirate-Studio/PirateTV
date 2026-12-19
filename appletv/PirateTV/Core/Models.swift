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
    var party: String?           // a Watch Party going on another Apple TV (Home's "Join" row)
    var partyHost: String?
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
    var role: String?            // on a person's page: "as Vance", "Director"
    var inLibrary: Bool?         // a person's credit you already have on your server
    var catchup: Bool?           // live channel offers Start Over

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
    var page: String? // "addons" from servers that have the Add-ons page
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
    var catchup: Bool?
    var source: String?       // which channel list it's from
    var sourceName: String?

    var asItem: MediaItem {
        MediaItem(id: id, source: "live", type: "live", title: now?.title ?? name, overview: now?.desc,
                  poster: logo, thumb: now?.icon ?? logo, backdrop: now?.icon, logo: logo,
                  channel: ChannelRef(id: id, num: num, name: name, logo: logo), now: now, next: next, catchup: catchup)
    }
}

struct GuideResponse: Codable {
    var start: Double
    var end: Double
    var channels: [Channel]
    var sources: [GuideSource]?
}

/// One of your channel lists (M3U or Xtream), by its name.
struct GuideSource: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var channels: Int?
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

struct Ratings: Codable, Hashable {
    var imdb: String?
    var imdbVotes: String?
    var rottenTomatoes: String?
    var metacritic: String?
    var audience: Double?
    var awards: String?
}

struct CollectionInfo: Codable, Hashable {
    var id: String
    var name: String
    var items: [MediaItem]
}

/// A collection page (like all the Marvel movies), opened from the Collections row.
struct CollectionRoute: Hashable {
    let id: String
    let name: String
    var kind = "all"      // "music": an artist's albums
}

struct DetailResponse: Codable {
    var ratings: Ratings?
    var collection: CollectionInfo?
    var crew: [Person]?
    var inLibrary: MediaItem?    // a TMDB title you already have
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

    /// "English", "English (Forced)", "English (SDH)" — the forced kind only shows during foreign-language parts.
    var friendlyName: String {
        let lang = SubtitleTrack.languageName(language) ?? title ?? "Subtitles"
        let t = (title ?? "").lowercased()
        var tags: [String] = []
        if isForced == true || t.contains("forced") || t.contains("foreign") { tags.append("Forced") }
        if t.contains("sdh") || t.contains("hearing") || t.contains("cc") { tags.append("SDH") }
        if isText == false { tags.append("burned in") }
        if url?.contains("/api/subs/") == true || external == true { tags.append("downloaded") }
        return tags.isEmpty ? lang : "\(lang) (\(tags.joined(separator: ", ")))"
    }

    /// Is this track in the language you picked in Settings (English unless you changed it)?
    func matches(_ wanted: String) -> Bool {
        let codes = SubtitleTrack.codes(for: wanted)
        let l = (language ?? "").lowercased()
        if codes.contains(l) { return true }
        if l.isEmpty || l == "und" {
            // No language set: go by the track's name.
            let name = (SubtitleTrack.languageName(wanted) ?? wanted).lowercased()
            return (title ?? "").lowercased().contains(name)
        }
        return false
    }

    private static let table: [[String]] = [
        ["eng", "en", "English"], ["spa", "es", "Spanish"], ["fre", "fra", "fr", "French"], ["ger", "deu", "de", "German"],
        ["ita", "it", "Italian"], ["por", "pt", "Portuguese"], ["jpn", "ja", "Japanese"], ["kor", "ko", "Korean"],
        ["chi", "zho", "zh", "Chinese"], ["dut", "nld", "nl", "Dutch"], ["rus", "ru", "Russian"], ["ara", "ar", "Arabic"], ["hin", "hi", "Hindi"],
    ]
    static func codes(for lang: String) -> Set<String> {
        let l = lang.lowercased()
        let row = table.first { $0.dropLast().contains(l) || $0.last?.lowercased() == l }
        return Set((row?.dropLast() ?? [l]).map { $0.lowercased() })
    }
    static func languageName(_ code: String?) -> String? {
        guard let c = code?.lowercased(), !c.isEmpty else { return nil }
        return table.first { $0.dropLast().contains(c) }?.last ?? Locale.current.localizedString(forLanguageCode: c)
    }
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

/// A video for VLC's player: the address and any headers the site needs.
struct VLCSource: Codable, Hashable {
    var url: String
    var headers: [String: String]?
    var why: String?
}

struct PlayInfo: Codable {
    var url: String
    var vlc: VLCSource?
    var volume: Double?          // songs: how loud to play them for an even level (1 = as is)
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
    var offset: Double?          // the video starts this many seconds into the title (night mode)
    var nightMode: Bool?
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
    var channelLogo: String?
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
    var channelLogo: String?
}

struct RecordRule: Codable, Identifiable, Hashable {
    var id: String
    var kind: String
    var channelId: String?
    var channelName: String?
    var title: String?
    var startTime: String?
    var keep: Int?
    var channelLogo: String?
}

struct DVRResponse: Codable {
    var schedules: [Schedule]
    var rules: [RecordRule]
    var recordings: [Recording]
    var storage: DVRStorage?
}

/// How full the recordings drive is.
struct DVRStorage: Codable {
    var path: String?
    var total: Double
    var used: Double
}

struct SearchResponse: Codable {
    var channels: [MediaItem]
    var library: [MediaItem]
    var addons: [MediaItem]
    var addonGroups: [AddonGroup]? // the same results, one group per add-on (newer servers)
}

struct AddonGroup: Codable, Identifiable {
    var id: String
    var name: String
    var items: [MediaItem]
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
    var died: String?
    var birthplace: String?
    var departments: [String]?
    var credits: Int?
    var since: Int?
    var knownFor: [MediaItem]?
    var items: [MediaItem]
    var photos: [String]?
    var inLibraryCount: Int?
}

/// Opens an actor's page.
struct PersonRoute: Hashable {
    let id: String
    let name: String
    var role: String? = nil      // the part they played in the title you came from
}

// MARK: - Kodi add-ons (run by the server)

struct KodiAddon: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var summary: String?
    var version: String?
    var icon: String?
    var fanart: String?
}

struct KodiAddonList: Codable {
    var installed: [KodiAddon]
}

struct KodiItem: Codable, Identifiable, Hashable {
    var label: String
    var label2: String?
    var url: String
    var folder: Bool
    var playable: Bool
    var thumb: String?
    var fanart: String?
    var plot: String?
    var duration: String?
    var hidden: Bool?
    var favorite: Bool?
    var id: String { url }
}

struct KodiAsk: Codable, Hashable {
    var kind: String          // select | multiselect | keyboard
    var heading: String?
    var options: [String]?
    var `default`: String?
}

struct KodiResolved: Codable, Hashable {
    var url: String
    var headers: [String: String]?
    var title: String?
}

struct KodiResult: Codable {
    var items: [KodiItem]
    var resolved: KodiResolved?
    var redirect: String?
    var refresh: Bool?
    var ask: KodiAsk?
    var notes: [String]?
    var error: String?
    var title: String?
    var hiddenCount: Int?
}

/// A page inside a Kodi add-on (its address, like plugin://plugin.video.cumination/?mode=…).
struct KodiRoute: Hashable {
    let addon: String
    let url: String
    let title: String
    var fanart: String?
}
