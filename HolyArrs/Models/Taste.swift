import Foundation

/// How much of each genre: shares that add up to 1 (empty when nothing is known).
nonisolated struct GenreMix: Codable, Equatable {
    private(set) var share: [String: Double] = [:]
    var isEmpty: Bool { share.isEmpty }

    init() {}

    /// Titles with a weight each; a title spreads its weight evenly over its genres.
    init(_ titles: [(genres: [String], weight: Double)]) {
        for t in titles {
            let g = Self.canonical(t.genres)
            for x in g { share[x, default: 0] += t.weight / Double(g.count) }
        }
        let sum = share.values.reduce(0, +)
        share = sum > 0 ? share.mapValues { $0 / sum } : [:]
    }

    /// 0 when the mixes are the same, 1 when they share nothing (Jensen-Shannon divergence).
    func distance(to o: GenreMix) -> Double {
        var d = 0.0
        for g in Set(share.keys).union(o.share.keys) {
            let p = share[g] ?? 0, q = o.share[g] ?? 0, m = (p + q) / 2
            if p > 0 { d += p / 2 * log2(p / m) }
            if q > 0 { d += q / 2 * log2(q / m) }
        }
        return min(1, max(0, d))
    }

    /// 0 to 1: how well a single title's genres fit this mix.
    func fit(_ genres: [String]) -> Double {
        let g = Self.canonical(genres)
        guard !isEmpty, !g.isEmpty else { return 0 }
        let size = share.values.map { $0 * $0 }.reduce(0, +).squareRoot()
        return g.reduce(0) { $0 + (share[$1] ?? 0) } / (size * Double(g.count).squareRoot())
    }

    /// TMDB names genres differently for films and series ("Science Fiction", "Sci-Fi & Fantasy"): one set of names.
    static func canonical(_ names: [String]) -> Set<String> {
        var out = Set<String>()
        for n in names {
            let k = n.lowercased().trimmingCharacters(in: .whitespaces)
            switch k {
            case "": break
            case "action & adventure", "action/adventure": out.formUnion(["action", "adventure"])
            case "sci-fi & fantasy": out.formUnion(["science fiction", "fantasy"])
            case "war & politics": out.insert("war")
            case "sci-fi", "scifi", "science-fiction": out.insert("science fiction")
            case "kids", "children": out.insert("family")
            case "anime": out.insert("animation")
            case "suspense": out.insert("thriller")
            case "tv movie": break
            default: out.insert(k)
            }
        }
        return out
    }
}

/// What one Jellyfin user has watched and has: the two genre mixes the Featured row is matched to, and the titles not
/// watched yet to choose from.
nonisolated struct Taste: Codable {
    nonisolated struct Title: Codable, Identifiable {
        var id: String // Jellyfin's
        var key: String? // "movie:350"
        var kind: String
        var genres: [String]
        var year: Int?
        var rating: Double?
        var hasArt: Bool
        var played: Bool
        var started: Bool
    }
    var at: Date
    var titles: [Title]
    /// Ratings of library titles from HolyArrs ("movie:350"), few votes already taken into account.
    var ratings: [String: Double]?
    /// From the viewing history: what is in the library is matched to it.
    var watched: GenreMix
    /// From everything in the library: what is not in it yet is matched to it.
    var library: GenreMix

    /// `items`: every film and series. `episodes`: every watched episode. `seen`: genres of titles marked as seen in
    /// the app that Jellyfin does not have.
    init(items: [JFItem], episodes: [JFItem], seen: [[String]] = [], now: Date = .now) {
        at = now
        var perSeries: [String: (count: Int, last: Date?)] = [:]
        for e in episodes {
            guard let s = e.SeriesId else { continue }
            let was = perSeries[s] ?? (0, nil)
            perSeries[s] = (was.count + 1, [was.last, HADate.parse(e.UserData?.LastPlayedDate)].compactMap { $0 }.max())
        }
        var history: [(genres: [String], weight: Double)] = seen.map { ($0, 0.65) }
        titles = items.map { i in
            let show = i.Type == "Series"
            let genres = i.Genres ?? []
            let played = i.UserData?.Played == true
            if show, let p = perSeries[i.Id] {
                history.append((genres, Self.episodes(p.count) * Self.recency(p.last, now: now)))
            } else if !show, played || (i.progress ?? 0) > 0.5 {
                history.append((genres, (played ? 1 : 0.5) * Self.recency(HADate.parse(i.UserData?.LastPlayedDate), now: now)))
            }
            let kind = show ? "show" : "movie"
            return Title(id: i.Id, key: i.ProviderIds?["Tmdb"].map { "\(kind):\($0)" }, kind: kind, genres: genres, year: i.ProductionYear,
                         rating: i.CommunityRating, hasArt: !(i.BackdropImageTags ?? []).isEmpty, played: played,
                         started: show ? perSeries[i.Id] != nil : i.resumeSeconds != nil)
        }
        library = GenreMix(items.map { ($0.Genres ?? [], 1) })
        // Too little history says nothing about taste: the library does.
        watched = history.count >= 5 ? GenreMix(history) : library
    }

    /// A long series counts more than a film, but never as every one of its episodes: 1 to 3.
    static func episodes(_ n: Int) -> Double { min(3, 1 + log2(Double(max(1, n))) / 2) }

    /// Everything ever watched counts; what was watched lately up to three times as much.
    static func recency(_ d: Date?, now: Date) -> Double {
        guard let d else { return 0.3 }
        return 0.3 + 0.7 * pow(0.5, max(0, now.timeIntervalSince(d) / 86400) / 240)
    }
}

/// The saved taste, one file per Jellyfin user, so Home does not wait for the whole library to be read.
enum TasteStore {
    private static func url(_ user: String) -> URL { URL.cachesDirectory.appending(path: "taste-\(user).json") }

    static func load(_ user: String) -> Taste? {
        (try? Data(contentsOf: url(user))).flatMap { try? JSONDecoder().decode(Taste.self, from: $0) }
    }
    static func save(_ t: Taste, _ user: String) {
        if let d = try? JSONEncoder().encode(t) { try? d.write(to: url(user), options: .atomic) }
    }
    static func clear(_ user: String) { try? FileManager.default.removeItem(at: url(user)) }
}

/// Titles marked as seen that Jellyfin does not have, with their genres. Kept on this device.
enum SeenStore {
    private static let key = "seenElsewhere"
    static func load() -> [String: [String]] { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }
    static func save(_ s: [String: [String]]) { UserDefaults.standard.set(s, forKey: key) }
}
