import BitChordCore
import BitChordTestSupport
import XCTest
@testable import Sources

/// The built-in NetEase, from the song BitChord asks for to the link it plays, on NetEase's own
/// answers recorded on 2026-12-28 (`netease_searches.json`: id, title, people, album, milliseconds,
/// has a FLAC, status). The songs' own details are Deezer's, so neither side was fitted to the other.
final class NetEaseTests: XCTestCase {
    private struct Recorded {
        var id: String
        var people: [String]
        var lossless: Bool
        var json: [String: Any]
    }

    private var stub: URLProtocolStub!
    private var recorded: [String: [Recorded]] = [:]

    override func setUpWithError() throws {
        NetEaseCatalogue.shared.forget()
        let data = try FixtureLoader(bundle: .module).data("netease_searches.json")
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[Any]]])
        recorded = raw.mapValues { rows in
            rows.compactMap { row in
                guard row.count == 7, let id = row[0] as? Int, let name = row[1] as? String, let people = row[2] as? [String],
                      let album = row[3] as? String, let length = row[4] as? Int, let lossless = row[5] as? Bool,
                      let status = row[6] as? Int else { return nil }
                return Recorded(id: String(id), people: people, lossless: lossless, json: [
                    "id": id, "name": name, "ar": people.map { ["name": $0] }, "al": ["name": album], "dt": length,
                    "sq": lossless ? ["br": 900_000] as Any : NSNull(), "privilege": ["st": status],
                ])
            }
        }
        // Read here, not in the closure, so it captures plain data.
        var searches: [String: Data] = [:]
        for (query, rows) in recorded {
            searches[query] = try JSONSerialization.data(withJSONObject: ["code": 200, "result": ["songs": rows.map(\.json)]])
        }
        let lossless = Set(recorded.values.joined().filter(\.lossless).map(\.id))
        let answers = searches
        stub = URLProtocolStub()
        stub.register(matching: { $0.url?.host() == "ncm.squid.wtf" }) { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
            if request.url!.path().hasSuffix("/song/url") {
                let id = value("id")
                let flac = lossless.contains(id) && value("br") == "999000"
                return .json("""
                {"code":200,"data":[{"id":\(id),"url":"http://m801.music.126.net/x/\(id).\(flac ? "flac" : "mp3")?vuutv=a",
                "br":\(flac ? 934_470 : 320_000),"type":"\(flac ? "flac" : "mp3")","sr":44100,"freeTrialInfo":null}]}
                """)
            }
            return answers[value("keywords").lowercased()].map { .data($0) } ?? .json(#"{"code":200,"result":{}}"#)
        }
    }

    private func environment() -> SourceEnvironment {
        SourceEnvironment(session: stub.makeSession(), dolbyAtmosEnabled: { false })
    }

    private func source() -> AddonSource { AddonSource(config: NetEaseCatalogue.config, environment: environment()) }

    /// What BitChord would play for a song: the people on it, and whether it is lossless.
    @MainActor
    private func played(_ title: String, _ artist: String, _ seconds: Int, album: String? = nil) async throws -> (people: [String], lossless: Bool)? {
        NetEaseCatalogue.shared.forget()
        let resolver = SourceResolver(registry: SourceRegistry(store: nil, environment: environment()))
        let target = TrackMatcher.Target(title, artist, durationSec: seconds, album: album)
        guard let stream = try await resolver.matchAndStream(source(), target, .lossless) else { return nil }
        let id = stream.url.deletingPathExtension().lastPathComponent
        let row = try XCTUnwrap(recorded.values.joined().first { $0.id == id }, "\(stream.url)")
        return (row.people, stream.format.isLossless == true)
    }

    /// Who must be heard in each case; nil where YouTube should play rather than a guess.
    @MainActor
    func testPlaysTheRightRecordingInTheRightLanguage() async throws {
        let cases: [(String, String, Int, String?, heard: String?)] = [
            ("Aeroplane (From \"Scene\")", "Sushin Shyam & Gana Bala", 147, nil, "Gana Bala"),
            ("Aeroplane (From \"Scene\")", "Sushin Shyam", 147, nil, "Gana Bala"),
            ("Aeroplane (From \"Scene (Telugu)\")", "Sushin Shyam & Mukesh Mohamed", 148, nil, "Mukesh Mohamed"),
            ("Aeroplane (From \"Think Indie\")", "Paal Dabba", 168, nil, "Paal Dabba"),
            ("Hukum - Thalaivar Alappara", "Anirudh Ravichander", 207, "Jailer (Original Motion Picture Soundtrack)", "Super Subu"),
            ("Hukum - Thalaivar Alappara", "Anirudh Ravichander & Super Subu", 207, nil, "Super Subu"),
            ("Hukum", "Anirudh Ravichander & Dinker Kalvala", 207, nil, "Dinker Kalvala"),
            ("Hukum", "Anirudh Ravichander", 207, nil, nil),
            ("Hukum - Hindi (From \"Rajini The Jailer\")", "Anirudh Ravichander", 207, nil, "Raqueeb Alam"),
            ("Rowdy Baby", "Yuvan Shankar Raja, Dhanush & Dhee", 281, "Maari 2 (Original Motion Picture Soundtrack)", "Dhee"),
            ("Rowdy Baby (From \"Maari 2\")", "Yuvan Shankar Raja", 281, nil, nil),
            ("Munbe Vaa", "A.R. Rahman, Naresh Iyer & Shreya Ghoshal", 357, "Sillunu Oru Kaadhal", "Shreya Ghoshal"),
            ("Kannaana Kanney", "D. Imman & Sid Sriram", 270, "Viswasam", "Sid Sriram"),
            ("Thenpandi Cheemayile", "Ilaiyaraaja", 277, "Nayakan", "Kamal Haasan"),
            ("Vaathi Coming", "Anirudh Ravichander", 228, "Master (Original Motion Picture Soundtrack)", "Gana Balachandar"),
            ("Nenjukkul Peidhidum", "Harris Jayaraj", 369, "Vaaranam Aayiram (Original Motion Picture Soundtrack)", "Hariharan"),
            ("Manasilaayo (From \"Vettaiyan\")", "Anirudh Ravichander", 235, nil, "Malaysia Vasudevan"),
            ("Arabic Kuthu - Halamithi Habibo (From \"Beast\")", "Anirudh Ravichander", 279, nil, "Jonita Gandhi"),
            ("Why This Kolaveri Di? (The Soup of Love)", "Anirudh Ravichander", 259, nil, "Anirudh Ravichander"),
            ("Enjoy Enjaami", "Dhee", 279, nil, "Arivu"),
            ("Blinding Lights", "The Weeknd", 200, "After Hours", "The Weeknd"),
            ("Levitating", "Dua Lipa", 203, "Future Nostalgia", "Dua Lipa"),
            ("Perfect", "Ed Sheeran", 263, "÷ (Deluxe)", "Ed Sheeran"),
        ]
        for (title, artist, seconds, album, heard) in cases {
            let got = try await played(title, artist, seconds, album: album)
            if let heard {
                XCTAssertTrue(got?.people.contains(heard) == true, "\(title) by \(artist): wanted \(heard), got \(got?.people ?? [])")
            } else {
                XCTAssertNil(got, "\(title) by \(artist)")
            }
        }
    }

    @MainActor
    func testPlaysLosslessWhereNetEaseHasItAndTheMP3WhereItDoesNot() async throws {
        let lossless = try await played("Vaathi Coming", "Anirudh Ravichander", 228)
        XCTAssertEqual(lossless?.lossless, true)
        let mp3 = try await played("Aeroplane (From \"Scene\")", "Sushin Shyam & Gana Bala", 147)
        XCTAssertEqual(mp3?.lossless, false)
    }

    func testGivesTheSecureLinkFirstAndThePlainOneAsASpare() async throws {
        let found = try await source().stream(trackId: "1431394419", tier: .lossless)
        let stream = try XCTUnwrap(found)
        XCTAssertEqual(stream.url.absoluteString, "https://m801.music.126.net/x/1431394419.flac?vuutv=a")
        XCTAssertEqual(stream.spareURLs?.map(\.scheme), ["http"])
        XCTAssertEqual(stream.format.isLossless, true)
        XCTAssertEqual(stream.format.sampleRateHz, 44_100)
    }

    func testAYouTubeIdIsNotAskedAbout() async throws {
        let first = try await source().stream(trackId: "dQw4w9WgXcQ", tier: .lossless)
        let second = try await source().stream(trackId: "12345678901", tier: .lossless)
        XCTAssertNil(first)
        XCTAssertNil(second)
        XCTAssertTrue(stub.requests.isEmpty)
    }

    /// The search box in the Add-ons tab: NetEase's own rows in its own order, nothing left out.
    func testTheSearchBoxKeepsNetEasesOrder() async throws {
        let songs = try await source().search("hukum anirudh ravichander", limit: 5)
        XCTAssertEqual(songs.map(\.videoId), recorded["hukum anirudh ravichander"]!.prefix(5).map { "src:netease::\($0.id)" })
    }

    func testTrialsMissingLinksAndTroubleAreNotSongs() async throws {
        let answers: [(URLProtocolStub.Response, restsOrFails: Bool)] = [
            (.json(#"{"code":200,"data":[{"url":"http://a.test/1.mp3","type":"mp3","br":320000,"freeTrialInfo":{"start":0,"end":30}}]}"#), false),
            (.json(#"{"code":200,"data":[{"url":null}]}"#), false),
            (.json("<html>"), true),
            (.json(#"{"code":-460}"#), true),
            (.status(500), true),
            (.failure(.timedOut), true),
        ]
        for (answer, fails) in answers {
            stub = URLProtocolStub()
            stub.register(matching: { _ in true }) { _ in answer }
            let source = source()
            let stream = try await source.stream(trackId: "5", tier: .lossless)
            XCTAssertNil(stream)
            XCTAssertEqual(source.lastFailure != nil, fails)
        }
    }

    // MARK: Among the sources

    @MainActor
    func testShipsAsTheFirstSourceAndStays() throws {
        var environment = environment()
        environment.includesNetEase = true
        let registry = SourceRegistry(store: nil, environment: environment)
        XCTAssertEqual(registry.configs.first?.isBuiltInNetEase, true)
        XCTAssertEqual(registry.active().map(\.displayName), ["NetEase", "YouTube Music"])
        registry.remove(NetEaseCatalogue.sourceID)
        XCTAssertEqual(registry.configs.filter(\.isBuiltInNetEase).count, 1)
        registry.setEnabled(NetEaseCatalogue.sourceID, false)
        XCTAssertEqual(registry.active().map(\.kind), [.youtube])
    }

    // MARK: Words

    func testReadsTitlesAndCredits() {
        XCTAssertEqual(NetEaseMatch.names("A.R. Rahman, Naresh Iyer & Shreya Ghoshal"), ["rahman", "naresh iyer", "shreya ghoshal"])
        XCTAssertEqual(NetEaseMatch.head(of: "Hukum - Thalaivar Alappara (From \"Jailer\")"), "hukum")
        XCTAssertEqual(NetEaseMatch.subtitle(of: "Hukum - Thalaivar Alappara (From \"Jailer\")"), "thalaivar alappara")
        XCTAssertEqual(NetEaseMatch.subtitle(of: "Kesariya | Official Video"), "")
        XCTAssertEqual(NetEaseMatch.film(in: "Aeroplane (From \"Scene\")"), "Scene")
        XCTAssertEqual(NetEaseMatch.languages("Hukum - Telugu", "Tamil on Repeat 2026"), ["telugu"])
        XCTAssertEqual(NetEaseMatch.languages("Aeroplane", "Scene (Telugu) (Original Motion Picture Soundtrack)"), ["telugu"])
    }
}
