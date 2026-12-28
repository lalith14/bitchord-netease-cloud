import Foundation

/// Puts the likeliest of NetEase's songs first, and leaves out the ones in another language.
///
/// "Hukum" comes in Tamil, Telugu, Hindi and Kannada: same title, same composer, same length to the
/// millisecond. ``TrackMatcher`` can only tell them apart when the row says which it is, and often
/// it doesn't. Everything kept here is still checked by it afterwards.
enum NetEaseMatch {

    /// The song asked for.
    struct Wanted {
        var title: String
        /// The first part of the title, which is what BitChord compares.
        var head: String
        /// The rest of it after a dash: Hukum - Thalaivar Alappara.
        var subtitle: String
        var people: [String]

        init(title: String, artist: String) {
            self.title = title
            people = names(artist)
            let pieces = dash.split(title)
            // "Artist - Title" uploads name the artist first.
            if pieces.count > 1, let first = names(pieces[0]).first, people.contains(first) {
                head = core(pieces[1])
            } else {
                head = NetEaseMatch.head(of: title)
            }
            subtitle = NetEaseMatch.subtitle(of: title)
        }

        func sameTitle(_ song: NetEaseSong) -> Bool { NetEaseMatch.head(of: song.name) == head }

        func shared(_ song: NetEaseSong) -> Int {
            let have = credits(song)
            return people.filter { w in have.contains { $0 == w || $0.contains(w) || w.contains($0) } }.count
        }

        /// The title asked for, by somebody asked for.
        func isGood(_ song: NetEaseSong) -> Bool { sameTitle(song) && (people.isEmpty || shared(song) > 0) }

        func points(_ song: NetEaseSong) -> Int {
            (sameTitle(song) ? 100 : 0) + min(shared(song), 5) * 10
                + (!subtitle.isEmpty && plain(song.name).contains(subtitle) ? 30 : 0)
        }
    }

    static func ranked(_ songs: [NetEaseSong], _ wanted: Wanted) -> [NetEaseSong] {
        songs.enumerated()
            .map { (at: $0.offset, song: $0.element, points: wanted.points($0.element)) }
            .sorted {
                if $0.points != $1.points { return $0.points > $1.points }
                if $0.song.lossless != $1.song.lossless { return $0.song.lossless }
                return $0.at < $1.at
            }
            .map(\.song)
    }

    // MARK: One film song, several languages

    /// Leaves out rows that are, or may well be, the song in another language; YouTube then plays it.
    /// Each language has its own singers and lyricist, so rows are taken as groups of people, and
    /// the group is chosen by the rest of the title, by a second singer, or by being the one with no
    /// language on it.
    static func rightLanguage(_ songs: [NetEaseSong], _ wanted: Wanted) -> [NetEaseSong] {
        // Only the artist's own rows: anybody else's song of the same name isn't a translation.
        let same = songs.filter { wanted.isGood($0) && !take.contains(in: $0.name) }.sorted { $0.milliseconds < $1.milliseconds }
        var out = Set<String>()
        // Translations run to the same length, so each length is settled by itself.
        var from = 0
        while from < same.count {
            var to = from + 1
            while to < same.count, same[to].milliseconds - same[to - 1].milliseconds <= 3_000 { to += 1 }
            out.formUnion(otherLanguages(in: Array(same[from..<to]), wanted))
            from = to
        }
        guard !out.isEmpty else { return songs }
        // With a language left out, a row that doesn't name the artist at all may be that one too.
        let mine = Set(same.map(\.id))
        return songs.filter { song in
            if out.contains(song.id) { return false }
            return !(wanted.sameTitle(song) && !mine.contains(song.id) && !take.contains(in: song.name))
        }
    }

    private final class Group {
        let people: [String]
        var rows: [NetEaseSong]
        var languages: Set<String>
        /// How many of the rows have a language on them.
        var marked: Int

        init(_ song: NetEaseSong) {
            people = credits(song)
            rows = [song]
            languages = NetEaseMatch.languages(song.name, song.album)
            marked = languages.isEmpty ? 0 : 1
        }
    }

    private static func otherLanguages(in rows: [NetEaseSong], _ wanted: Wanted) -> Set<String> {
        let asked = languages(wanted.title)
        func others(_ people: [String]) -> [String] { people.filter { !wanted.people.contains($0) } }
        // The same people, bar a spelling or one more name.
        func alike(_ a: [String], _ b: [String]) -> Bool {
            let (mine, theirs) = (others(a), others(b))
            let shared = mine.filter { theirs.contains($0) }.count
            return shared > 1 && shared * 3 >= min(mine.count, theirs.count) * 2
        }

        var groups: [Group] = []
        var bare: [Group] = []
        let fullest = rows.enumerated().sorted {
            let (a, b) = (credits($0.element).count, credits($1.element).count)
            return a != b ? a > b : $0.offset < $1.offset
        }.map(\.element)
        for song in fullest {
            let found = Group(song)
            // Nobody named but the artist asked for, which every language shares.
            if within(found.people, wanted.people), found.people.count < 2 || wanted.people.count < 2 {
                bare.append(found)
            } else if let home = groups.first(where: { within(found.people, $0.people) || alike(found.people, $0.people) }) {
                home.rows.append(song)
                home.marked += found.marked
                home.languages.formUnion(found.languages)
            } else {
                groups.append(found)
            }
        }
        guard groups.count > 1 else { return [] }

        func named(_ group: Group) -> Bool {
            !wanted.subtitle.isEmpty && group.rows.contains { plain($0.name).contains(wanted.subtitle) }
        }
        // An original goes mostly unlabelled; one "Top Hits (Tamil)" among its albums doesn't make
        // it a translation.
        func unlabelledOrAsked(_ group: Group) -> Bool {
            group.marked * 2 < group.rows.count || !group.languages.isDisjoint(with: asked)
        }

        var keep = groups.filter(named)
        if keep.isEmpty, !asked.isEmpty { keep = groups.filter { !$0.languages.isDisjoint(with: asked) } }
        if keep.isEmpty, wanted.people.count > 1 {
            keep = groups.filter { within(wanted.people, $0.people) || within($0.people, wanted.people) }
        }
        let sure = !keep.isEmpty
        if !sure {
            keep = groups.filter(unlabelledOrAsked)
            let several = (groups + bare).contains { !unlabelledOrAsked($0) }
            // Two sets of singers with nobody in common are two languages, whatever the rows say.
            let apart = keep.contains { a in
                keep.contains { b in a !== b && Set(others(a.people)).isDisjoint(with: others(b.people)) }
            }
            if !several, !apart { return [] }
            // Better not to guess: only one that is filed more than once, as an original is, stands.
            if keep.count > 1 || (keep.first?.rows.count ?? 0) < 2 { keep = [] }
        }
        var out = groups.filter { group in !keep.contains { $0 === group } }
        if sure || keep.isEmpty { out += bare.filter { !named($0) } }
        return Set(out.flatMap { $0.rows.map(\.id) })
    }

    // MARK: Words

    static func plain(_ text: String) -> String {
        var text = text.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "&", with: " and ")
        text = quotes.replacing(in: text, with: "")
        return notWords.replacing(in: text, with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func core(_ title: String) -> String {
        let bare = featuring.replacing(in: bracketed.replacing(in: title, with: " "), with: "")
        let words = plain(bare)
        return words.isEmpty ? plain(title) : words
    }

    static func head(of title: String) -> String { core(dash.split(title).first ?? title) }

    static func subtitle(of title: String) -> String {
        let tails = dash.split(bracketed.replacing(in: title, with: " ")).dropFirst()
        let tail = tails.first {
            let text = $0.trimmingCharacters(in: .whitespaces)
            return !text.isEmpty && !packaging.contains(in: text) && languages("(\(text)").isEmpty
        }
        return tail.map(plain) ?? ""
    }

    /// The film a title names: Aeroplane (From "Scene").
    static func film(in title: String) -> String? {
        from.firstGroup(in: title)?.trimmingCharacters(in: .whitespaces).nonBlank
    }

    /// The people in a credit. "A.R. Rahman", "A. R. Rahman" and "AR Rahman" are one person.
    static func names(_ credit: String) -> [String] {
        separators.split(credit).compactMap { name in
            let whole = plain(name)
            return whole.split(separator: " ").filter { $0.count > 2 }.joined(separator: " ").nonBlank ?? whole.nonBlank
        }
    }

    static func credits(_ song: NetEaseSong) -> [String] {
        var seen = Set<String>()
        return song.artists.flatMap(names).filter { seen.insert($0).inserted }
    }

    static func languages(_ texts: String...) -> Set<String> {
        Set(texts.flatMap { text in
            label.regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                (Range(match.range(at: 1), in: text) ?? Range(match.range(at: 2), in: text)).map { text[$0].lowercased() }
            }
        })
    }

    private static func within(_ few: [String], _ many: [String]) -> Bool { few.allSatisfy { many.contains($0) } }

    private static let tongues = "tamil|telugu|kannada|malayalam|hindi|punjabi|marathi|bengali|bhojpuri|gujarati|odia|"
        + "english|spanish|korean|japanese|mandarin|chinese"
    private static let label = Pattern(
        #"(?:[(\[|–—]\s*|\s-\s*)("# + tongues + #")\b|\b("# + tongues + #")\s+(?:version|dubbed|audio|song)\b"#, caseInsensitive: true)
    private static let packaging = Pattern(
        #"\b(?:official|video|audio|lyrics?|lyrical|visuali[sz]er|full|song|remaster(?:ed)?|version|edit|mix|remix|live|acoustic|feat|ft|from)\b"#,
        caseInsensitive: true)
    /// Another take of the song, not another language.
    private static let take = Pattern(
        #"[(\[\-–—|][^)\]]*\b(?:instrumental|karaoke|live|remix|unplugged|acoustic|cover|reprise|lo-?fi|slowed|sped|version)\b"#,
        caseInsensitive: true)
    private static let dash = Pattern(#"\s+[-–—|]+\s+"#)
    private static let bracketed = Pattern(#"\s*[(\[][^)\]]*[)\]]"#)
    private static let featuring = Pattern(#"\s+(?:feat|ft)\.?\s.*$"#, caseInsensitive: true)
    private static let from = Pattern(#"\bfrom\s+["'“‘]*([^"'”’)\]]+)"#, caseInsensitive: true)
    private static let quotes = Pattern(#"['’`]"#)
    private static let notWords = Pattern(#"[^\p{L}\p{M}\p{N}]+"#)
    private static let separators = Pattern(
        #"\s*(?:[,&/;·|]|\band\b|\bfeat\b\.?|\bft\b\.?|\bwith\b)\s*"#, caseInsensitive: true)
}
