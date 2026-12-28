import Foundation
import BitChordCore

/// NetEase Cloud Music, built in.
///
/// It answers the addon protocol from inside the app: ``AddonClient`` hands it every request meant
/// for ``baseURL``, and it asks NetEase through ncm.squid.wtf. So the ranking, waiting, resting,
/// link checks and log lines written for addons all hold for it, and there is no server to host.
///
/// Adapted from https://github.com/deeeeone/sheem-netease (MIT; see THIRD-PARTY-NOTICES.md).
final class NetEaseCatalogue: @unchecked Sendable {
    static let shared = NetEaseCatalogue()

    static let host = "netease.builtin"
    static let baseURL = "https://netease.builtin"
    static let sourceID = "netease"

    static func owns(_ url: URL?) -> Bool { url?.host(percentEncoded: false)?.lowercased() == host }

    /// How NetEase is stored among the sources.
    static var config: SourceConfig {
        SourceConfig(id: sourceID, kind: .addon, label: "NetEase", baseUrl: baseURL)
    }

    private static let upstream = "https://ncm.squid.wtf/api"
    /// How many rows one search asks for. Translations of a film song crowd the top of the list.
    static let searchRows = 30
    private static let upstreamTimeout: TimeInterval = 8
    /// BitChord asks for a title with and without its artist; the search they share is made once.
    private static let searchKeep: TimeInterval = 5 * 60
    private static let mostSearchesKept = 100

    private let lock = NSLock()
    private var searches: [String: (at: Date, songs: [NetEaseSong])] = [:]

    /// Forgets every kept search (tests).
    func forget() { lock.withLock { searches.removeAll() } }

    // MARK: The addon protocol

    func answer(_ request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let path = parts.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String {
            (parts.queryItems?.first { $0.name == name }?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        do {
            if path == ["manifest.json"] { return try Self.reply(Manifest(), to: url) }
            if path == ["search"] {
                let rows = try await search(query("q"), title: query("title"), artist: query("artist"), session: session)
                return try Self.reply(Tracks(tracks: rows), to: url)
            }
            if path.count == 2, path[0] == "stream", let link = try await link(for: path[1], quality: query("quality"), session: session) {
                return try Self.reply(link, to: url)
            }
            throw Refusal(status: 404, reason: "NetEase does not have this song")
        } catch let refusal as Refusal {
            return try Self.reply(["error": refusal.reason], to: url, status: refusal.status, headers: refusal.headers)
        }
    }

    // MARK: Search

    private func search(_ q: String, title: String, artist: String, session: URLSession) async throws -> [Row] {
        guard !q.isEmpty else { return [] }
        let started = ContinuousClock.now
        // No title: somebody typed this into the search box, so NetEase's own order stands.
        guard !title.isEmpty else {
            let songs = try await find(q, session: session)
            SourcesLog.d("NetEase search box '\(q)': \(songs.count) songs in \(TrackLog.ms(since: started))ms")
            return songs.map(Row.init)
        }
        let wanted = NetEaseMatch.Wanted(title: title, artist: artist)
        // BitChord drops the rest of a title before it searches ("Hukum - Thalaivar Alappara"), and
        // that is what tells the Tamil song from the others, so it is asked for as well.
        async let fuller: [NetEaseSong] = wanted.subtitle.isEmpty
            ? [] : ((try? await find("\(wanted.head) \(wanted.subtitle)", session: session)) ?? [])
        var songs = try await find(q, session: session)
        songs = Self.adding(await fuller, to: songs)
        if !songs.contains(where: wanted.isGood) {
            // Filed under another of its singers, or its film.
            if let hint = NetEaseMatch.film(in: title).map(NetEaseMatch.plain) ?? wanted.people.dropFirst().first {
                let second = "\(wanted.head) \(hint)"
                if second != q.lowercased() {
                    songs = Self.adding((try? await find(second, session: session)) ?? [], to: songs)
                }
            }
        }
        try Task.checkCancellation()
        let kept = NetEaseMatch.rightLanguage(songs, wanted)
        let ranked = NetEaseMatch.ranked(kept, wanted)
        SourcesLog.d("NetEase search '\(title)' by '\(artist)' (asked '\(q)'): \(songs.count) songs, "
            + "\(songs.count - kept.count) left out as another language, first: "
            + (ranked.first.map { "'\($0.name)' by \($0.artists.joined(separator: ", ")) id=\($0.id) \($0.lossless ? "lossless" : "mp3")" } ?? "none")
            + ", in \(TrackLog.ms(since: started))ms")
        return ranked.map(Row.init)
    }

    private static func adding(_ more: [NetEaseSong], to songs: [NetEaseSong]) -> [NetEaseSong] {
        var seen = Set(songs.map(\.id))
        return songs + more.filter { seen.insert($0.id).inserted }
    }

    private func find(_ keywords: String, session: URLSession) async throws -> [NetEaseSong] {
        let key = keywords.lowercased()
        if let kept = lock.withLock({ searches[key] }), Date().timeIntervalSince(kept.at) < Self.searchKeep { return kept.songs }
        let data = try await ask("cloudsearch", [("keywords", keywords), ("type", "1"), ("limit", String(Self.searchRows))], session: session)
        guard let answer = try? JSONDecoder().decode(NetEaseSearch.self, from: data) else {
            throw Refusal(status: 502, reason: "NetEase sent something unreadable")
        }
        try Self.check(answer.code)
        let songs = answer.songs.filter { !$0.id.isEmpty && !$0.name.isEmpty && $0.status >= 0 }
        lock.withLock {
            if searches.count >= Self.mostSearchesKept { searches.removeAll() }
            searches[key] = (Date(), songs)
        }
        return songs
    }

    // MARK: Stream

    private func link(for id: String, quality: String, session: URLSession) async throws -> Link? {
        // NetEase's ids are short numbers. Anything else (a YouTube id) isn't one of its songs.
        guard (1...10).contains(id.count), id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let bits = switch quality.uppercased() {
        case "HIGH": 320_000
        case "LOW": 128_000
        default: 999_000
        }
        let started = ContinuousClock.now
        let data = try await ask("song/url", [("id", id), ("br", String(bits))], session: session)
        guard let answer = try? JSONDecoder().decode(NetEaseLinks.self, from: data) else {
            throw Refusal(status: 502, reason: "NetEase sent something unreadable")
        }
        try Self.check(answer.code)
        guard let found = answer.links.first, let raw = found.url?.nonBlank else {
            SourcesLog.d("NetEase has no link for \(id), in \(TrackLog.ms(since: started))ms")
            return nil
        }
        guard !found.isTrial else {
            SourcesLog.d("NetEase only has a short trial of \(id); not used")
            return nil
        }
        let type = (found.type?.nonBlank ?? (raw.before("?").hasSuffix(".flac") ? "flac" : "mp3")).lowercased()
        let lossless = type == "flac"
        let kbps = found.bitrate.map { Int(($0 / 1_000).rounded()) }.flatMap { $0 > 0 ? $0 : nil }
        SourcesLog.d("NetEase link for \(id): \(type) \(kbps.map(String.init) ?? "?")kbps from \(URL(string: raw)?.host() ?? "?") "
            + "in \(TrackLog.ms(since: started))ms")
        let url = Self.secure(raw)
        return Link(
            url: url,
            // The same file over plain http, for a server whose https doesn't answer.
            urls: url == raw ? [url] : [url, raw],
            format: type,
            codec: type,
            quality: lossless ? "LOSSLESS" : (kbps.map { "\($0)kbps" } ?? "HIGH"),
            bitrate: lossless ? nil : kbps,
            sampleRate: found.sampleRate.map { Int($0) }
        )
    }

    static func secure(_ url: String) -> String {
        url.lowercased().hasPrefix("http://") ? "https://" + url.dropFirst("http://".count) : url
    }

    // MARK: Transport

    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private func ask(_ path: String, _ items: [(String, String)], session: URLSession) async throws -> Data {
        guard var components = URLComponents(string: "\(Self.upstream)/\(path)") else { throw URLError(.badURL) }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        components.percentEncodedQuery = items.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = Self.upstreamTimeout
        // A lost connection is thrown as it is: AddonClient tells the phone's trouble from a server's.
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        if status == 429 {
            throw Refusal(status: 429, reason: "NetEase says too many requests",
                          headers: http?.value(forHTTPHeaderField: "Retry-After").map { ["Retry-After": $0] } ?? [:])
        }
        guard (200..<300).contains(status) else { throw Refusal(status: 502, reason: "NetEase answered \(status)") }
        return data
    }

    private static func check(_ code: Int?) throws {
        guard code == 200 else { throw Refusal(status: 502, reason: "NetEase answered code \(code.map(String.init) ?? "unknown")") }
    }

    private static func reply(_ body: some Encodable, to url: URL, status: Int = 200, headers: [String: String] = [:]) throws -> (Data, URLResponse) {
        var fields = headers
        fields["Content-Type"] = "application/json; charset=utf-8"
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields) else {
            throw URLError(.badServerResponse)
        }
        return (try JSONEncoder().encode(body), response)
    }

    private struct Refusal: Error {
        var status: Int
        var reason: String
        var headers: [String: String] = [:]
    }

    // MARK: What it answers with

    private struct Manifest: Encodable {
        var id = "com.lalith14.bitchord.netease"
        var name = "NetEase"
        var version = "1.0"
        var resources = ["search", "stream"]
    }

    private struct Tracks: Encodable { var tracks: [Row] }

    struct Row: Encodable {
        var id: String
        var title: String
        var artist: String
        var album: String
        var duration: Double?
        var artworkURL: String?
        var format: String
        var audioQuality: String

        init(_ song: NetEaseSong) {
            id = song.id
            title = song.name
            artist = song.artists.joined(separator: ", ")
            album = song.album
            duration = song.milliseconds > 0 ? Double(song.milliseconds) / 1_000 : nil
            artworkURL = song.cover.map { NetEaseCatalogue.secure($0) + "?param=500y500" }
            format = song.lossless ? "flac" : "mp3"
            audioQuality = song.lossless ? "LOSSLESS" : "HIGH"
        }
    }

    private struct Link: Encodable {
        var url: String
        var urls: [String]
        var format: String
        var codec: String
        var quality: String
        var bitrate: Int?
        var sampleRate: Int?
    }
}

extension SourceConfig {
    /// The NetEase that ships with the app: it has a switch, but no address to edit, and stays.
    public var isBuiltInNetEase: Bool { id == NetEaseCatalogue.sourceID }
}

// MARK: What NetEase sends

struct NetEaseSong: Decodable, Hashable, Sendable {
    var id: String
    var name: String
    var artists: [String]
    var album: String
    var cover: String?
    var milliseconds: Int
    /// Whether NetEase holds a FLAC of it.
    var lossless: Bool
    /// Below zero: not to be had.
    var status: Int

    init(id: String, name: String, artists: [String], album: String = "", milliseconds: Int, lossless: Bool = true, status: Int = 0) {
        self.id = id
        self.name = name
        self.artists = artists
        self.album = album
        self.milliseconds = milliseconds
        self.lossless = lossless
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        id = c.lenientString("id") ?? ""
        name = c.lenientString("name") ?? ""
        artists = (c.json("ar")?.arrayValue ?? []).compactMap { $0.objectValue?["name"]?.stringValue?.nonBlank }
        let release = c.json("al")?.objectValue
        album = release?["name"]?.stringValue ?? ""
        cover = release?["picUrl"]?.stringValue?.nonBlank
        milliseconds = c.lenientInt("dt") ?? 0
        lossless = c.json("sq")?.objectValue != nil
        if case .number(let state)? = c.json("privilege")?.objectValue?["st"] { status = Int(state) } else { status = 0 }
    }
}

private struct NetEaseSearch: Decodable {
    var code: Int?
    var songs: [NetEaseSong]

    private struct Result: Decodable {
        var songs: [NetEaseSong]
        init(from decoder: Decoder) throws {
            songs = try decoder.container(keyedBy: AnyCodingKey.self).lenientArray("songs", of: NetEaseSong.self)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        code = c.lenientInt("code")
        songs = c.lenientObject("result", as: Result.self)?.songs ?? []
    }
}

private struct NetEaseLinks: Decodable {
    struct Item: Decodable {
        var url: String?
        var type: String?
        var bitrate: Double?
        var sampleRate: Double?
        var isTrial: Bool

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyCodingKey.self)
            url = c.lenientString("url")
            type = c.lenientString("type")
            bitrate = c.lenientDouble("br")
            sampleRate = c.lenientDouble("sr").flatMap { $0 > 0 ? $0 : nil }
            isTrial = c.json("freeTrialInfo")?.objectValue != nil
        }
    }

    var code: Int?
    var links: [Item]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        code = c.lenientInt("code")
        links = c.lenientArray("data", of: Item.self)
    }
}
