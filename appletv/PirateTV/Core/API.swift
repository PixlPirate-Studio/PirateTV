import Foundation
import SwiftUI

enum APIError: LocalizedError {
    case notSetUp
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "Add your PirateTV server address in Settings."
        case .server(let m): return m
        }
    }
}

/// Talks to the PirateTV server on Unraid.
final class API {
    static let shared = API()

    var serverURL: String { UserDefaults.standard.string(forKey: "serverURL") ?? "" }
    var accessKey: String { UserDefaults.standard.string(forKey: "accessKey") ?? "" }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 40
        c.urlCache = URLCache(memoryCapacity: 80 * 1024 * 1024, diskCapacity: 400 * 1024 * 1024)
        return URLSession(configuration: c)
    }()
    /// For starting playback, which can take a couple of minutes for a torrent.
    private let slowSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 150
        return URLSession(configuration: c)
    }()

    var base: String { serverURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    var isSetUp: Bool { !base.isEmpty }

    /// Turns a server path like /api/jf/image/... into a full address (with the access key).
    /// The profile watching ("main" = the original one).
    static var profile: String { UserDefaults.standard.string(forKey: "profileId") ?? "main" }

    func url(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        guard isSetUp else { return nil }
        var s = base + (path.hasPrefix("/") ? path : "/" + path)
        if !accessKey.isEmpty, !s.contains("key=") {
            s += (s.contains("?") ? "&" : "?") + "key=" + (accessKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? accessKey)
        }
        if API.profile != "main", path.hasPrefix("/api/"), !path.hasPrefix("/api/jf/image"), !s.contains("profile=") {
            s += (s.contains("?") ? "&" : "?") + "profile=" + API.profile
        }
        return URL(string: s)
    }

    func imageURL(_ path: String?, width: Int = 600) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("/api/jf/image") {
            return url(path + (path.contains("?") ? "&" : "?") + "maxWidth=\(width)&quality=90")
        }
        return url(path)
    }

    private func request(_ path: String, method: String = "GET", body: Encodable? = nil, timeout: TimeInterval? = nil) async throws -> Data {
        guard isSetUp, let u = URL(string: base + path) else { throw APIError.notSetUp }
        var req = URLRequest(url: u)
        if let timeout { req.timeoutInterval = timeout }
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !accessKey.isEmpty { req.setValue(accessKey, forHTTPHeaderField: "X-PirateTV-Key") }
        // Who's watching (each profile has its own Continue Watching, My List and history).
        req.setValue(API.profile, forHTTPHeaderField: "X-Profile")
        if let body { req.httpBody = try JSONEncoder().encode(AnyEncodable(body)) }
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await (timeout != nil ? slowSession : session).data(for: req)
        } catch let e as URLError {
            throw APIError.server("Couldn't reach PirateTV at \(base) (\(e.code.rawValue)): \(e.localizedDescription)")
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if let err = try? JSONDecoder().decode([String: String].self, from: data), let m = err["error"] {
                throw APIError.server(m)
            }
            throw APIError.server("Server said \(http.statusCode)")
        }
        return data
    }

    func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request(path))
    }

    func post<T: Decodable>(_ path: String, _ body: Encodable = [String: String](), as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request(path, method: "POST", body: body))
    }

    /// For calls where the answer doesn't matter.
    func send(_ path: String, method: String = "POST", _ body: Encodable = [String: String]()) async throws {
        _ = try await request(path, method: method, body: method == "DELETE" ? nil : body)
    }

    func put<T: Decodable>(_ path: String, _ body: Encodable, as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request(path, method: "PUT", body: body))
    }

    static func esc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?&=#"))) ?? s
    }

    // MARK: - Shortcuts used around the app

    func home() async throws -> HomeResponse { try await get("/api/home") }
    func guide(hours: Int = 6, start: Double? = nil, all: Bool = false) async throws -> GuideResponse {
        var p = "/api/guide?hours=\(hours)"
        if let start { p += "&start=\(Int(start))" }
        if all { p += "&all=1" }
        return try await get(p)
    }
    func detail(_ item: MediaItem) async throws -> DetailResponse {
        if item.source == "addon" {
            return try await get("/api/item/addon/\(item.type ?? "movie")/\(API.esc(item.id))")
        }
        if item.source == "music" {
            return try await get("/api/item/music/\(item.id)")
        }
        if item.source == "tmdb" {
            return try await get("/api/item/tmdb/\(API.esc(item.id))")
        }
        let id = (item.type == "episode" ? item.seriesId : nil) ?? item.id
        return try await get("/api/item/jellyfin/\(id)")
    }
    // Starting a torrent can take a while (the server has to find people sharing it), so wait longer.
    func play(_ body: [String: AnyCodable]) async throws -> PlayInfo {
        do {
            return try JSONDecoder().decode(PlayInfo.self, from: try await request("/api/play", method: "POST", body: body, timeout: 150))
        } catch APIError.server(let m) where m.contains("(-1001)") {
            throw APIError.server("This took too long to start. For torrents it usually means few people are sharing it right now. Try another stream from the list.")
        }
    }
    func streams(type: String, id: String) async throws -> [StreamOption] { try await get("/api/streams/\(type)/\(API.esc(id))") }
    func setFavoriteChannel(_ id: String, _ on: Bool) async throws { try await send("/api/channels/\(id)/favorite", ["on": on]) }
    func setHiddenChannel(_ id: String, _ on: Bool) async throws { try await send("/api/channels/\(id)/hidden", ["on": on]) }
    func hide(_ item: MediaItem, _ on: Bool = true) async throws {
        try await send("/api/hide", ["id": AnyCodable(item.seriesId ?? item.id), "title": AnyCodable(item.seriesTitle ?? item.displayTitle), "source": AnyCodable(item.source ?? ""), "on": AnyCodable(on)])
    }
    func recordNow(channelId: String) async throws { try await send("/api/dvr/record", ["channelId": channelId]) }
    func stopRecording(channelId: String) async throws { try await send("/api/dvr/stop", ["channelId": channelId]) }
    func record(channelId: String, start: Double) async throws { try await send("/api/dvr/record", ["channelId": AnyCodable(channelId), "start": AnyCodable(start)]) }
    func recordSeries(title: String, channelId: String?) async throws {
        var b: [String: AnyCodable] = ["kind": "series", "title": AnyCodable(title)]
        if let channelId { b["channelId"] = AnyCodable(channelId) }
        try await send("/api/dvr/rules", b)
    }
    func download(_ item: MediaItem) async throws -> DownloadResult {
        let kind = (item.type == "series" || item.type == "episode") ? "series" : "movie"
        let ids = item.providerIds ?? ProviderIds()
        let title = item.type == "episode" ? (item.seriesTitle ?? item.displayTitle) : item.displayTitle
        return try await post("/api/download", [
            "kind": AnyCodable(kind), "title": AnyCodable(title),
            "providerIds": AnyCodable(["imdb": ids.imdb ?? "", "tmdb": ids.tmdb ?? "", "tvdb": ids.tvdb ?? ""]),
        ])
    }
    func keepTorrent(_ s: StreamOption, title: String) async throws -> DownloadResult {
        try await post("/api/download", ["kind": AnyCodable("torrent"), "infoHash": AnyCodable(s.infoHash ?? ""), "sources": AnyCodable(s.sources ?? []), "title": AnyCodable(title)])
    }
}

// MARK: - Small JSON helpers

struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ v: Encodable) { value = v }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

/// A JSON value that can be a string, number, bool, list or dictionary.
struct AnyCodable: Codable, Hashable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral {
    let value: AnyHashable?

    init(_ v: Any?) {
        switch v {
        case let x as AnyCodable: value = x.value
        case let x as String: value = x
        case let x as Bool: value = x
        case let x as Int: value = x
        case let x as Double: value = x
        case let x as [String]: value = x
        case let x as [String: String]: value = x
        case let x as [String: AnyCodable]: value = x
        case let x as [AnyCodable]: value = x
        case let x as StreamOption: value = x
        case let x as MediaItem: value = x
        default: value = nil
        }
    }
    init(stringLiteral s: String) { value = s }
    init(booleanLiteral b: Bool) { value = b }
    init(integerLiteral i: Int) { value = i }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil }
        else if let b = try? c.decode(Bool.self) { value = b }
        else if let i = try? c.decode(Int.self) { value = i }
        else if let d = try? c.decode(Double.self) { value = d }
        else if let s = try? c.decode(String.self) { value = s }
        else if let a = try? c.decode([AnyCodable].self) { value = a }
        else if let o = try? c.decode([String: AnyCodable].self) { value = o }
        else { value = nil }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        case nil: try c.encodeNil()
        case let x as String: try c.encode(x)
        case let x as Bool: try c.encode(x)
        case let x as Int: try c.encode(x)
        case let x as Double: try c.encode(x)
        case let x as [String]: try c.encode(x)
        case let x as [String: String]: try c.encode(x)
        case let x as [String: AnyCodable]: try c.encode(x)
        case let x as [AnyCodable]: try c.encode(x)
        case let x as StreamOption: try c.encode(x)
        case let x as MediaItem: try c.encode(x)
        default: try c.encodeNil()
        }
    }
}
