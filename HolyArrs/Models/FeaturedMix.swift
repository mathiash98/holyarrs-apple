import Foundation

/// Picks and orders Home's Featured row: what you are watching, what is new and what is popular.
///
/// 1. Every title gets a score from 0 to about 1 for each reason it could be there. Watching and new fade with time,
///    popular with its place on the list.
/// 2. A title with several reasons (a new episode of a show you are watching) counts them together.
/// 3. The row is filled one by one with the best title left, after taking points off for repeating the reason or kind of
///    the titles just before it. That mixes the row without a fixed pattern.
/// 4. Genres are matched too ("calibrated recommendations"): what is in the library to the viewing history, what is not
///    to the whole library. A title loses points when it takes the row's genres away from that mix.
/// 5. A small nudge that changes every day keeps near-equal titles from always coming in the same order.
nonisolated enum FeaturedMix {
    enum Reason: Hashable { case watching, new, popular, forYou }

    struct Candidate: Identifiable {
        var id: String
        /// Everything that names this title ("show:123", "id:7"); two candidates that share one are the same title.
        var keys: Set<String>
        var kind: String?
        var scores: [Reason: Double]
        var genres: [String] = []
        /// In the library.
        var have = false

        /// The strongest reason counts in full, the others a quarter. News about a show you watch counts half on top.
        var score: Double {
            let best = scores.values.max() ?? 0
            let rest = scores.values.reduce(0, +) - best
            let news = scores[.watching] != nil && (scores[.new] ?? 0) > 0.3 ? 0.25 : 0
            return best + rest * 0.25 + news
        }

        /// What the card says. Fresh news about a show you watch says so instead of "Keep watching".
        var reason: Reason {
            if (scores[.new] ?? 0) > 0.3, scores[.watching] != nil { return .new }
            return scores.max { ($0.value, order($0.key)) < ($1.value, order($1.key)) }?.key ?? .popular
        }

        private func order(_ r: Reason) -> Int { r == .watching ? 3 : r == .new ? 2 : r == .popular ? 1 : 0 }
    }

    /// Something half watched: full score today, half after a week. Nearly finished (only the credits left) hardly counts.
    static func watching(daysAgo: Double, progress: Double) -> Double {
        fade(daysAgo, half: 7) * (progress > 0.93 ? 0.3 : 1)
    }

    /// The next episode of a show, by its place in Next Up (most recently watched show first).
    static func nextUp(place: Int) -> Double { 0.8 * pow(0.85, Double(place)) }

    /// Arrived in the library: half after five days.
    static func new(daysAgo: Double) -> Double { 0.95 * fade(daysAgo, half: 5) }

    /// By place on the popular list.
    static func popular(place: Int) -> Double { 0.9 / (1 + 0.07 * Double(place)) }

    /// A rating out of 10 (IMDb's when known, else TMDB's), pulled towards the usual 6.6 while few people have voted, so
    /// a 9.5 from ten votes does not beat an 8.2 from a hundred thousand.
    static func rating(_ r: Double?, votes: Int?) -> Double? {
        guard let r, r > 0 else { return nil }
        let v = Double(votes ?? 150)
        return (v * r + 150 * 6.6) / (v + 150)
    }

    /// What the rating does to a score: 0.75 for 5 and below, about 1 for the usual, 1.25 for 8.5 and up.
    static func liked(_ rating: Double?) -> Double {
        rating.map { 0.75 + 0.5 * min(1, max(0, ($0 - 5) / 3.5)) } ?? 1
    }

    /// In the library, never watched: by rating, how well its genres fit and how new it is.
    static func forYou(rating: Double?, fit: Double, year: Int?, now: Int) -> Double {
        let good = rating.map { min(1, max(0, ($0 - 5.5) / 3)) } ?? 0.4
        return (0.3 + 0.5 * good) * newness(year, now: now, floor: 0.35) + 0.15 * fit
    }

    /// 1 for this year's titles, down to `floor` for old ones (half way after four years): you have probably seen those.
    static func newness(_ year: Int?, now: Int, floor: Double) -> Double {
        floor + (1 - floor) * fade(Double(max(0, now - (year ?? now - 8))), half: 4)
    }

    private static func fade(_ days: Double, half: Double) -> Double { pow(0.5, max(0, days) / half) }

    static func pick(_ all: [Candidate], limit: Int, day: Int, watched: GenreMix = GenreMix(), library: GenreMix = GenreMix()) -> [Candidate] {
        var left = merge(all)
        var out: [Candidate] = []
        while out.count < limit, !left.isEmpty {
            let off = genrePenalty(left, picked: out, watched: watched, library: library)
            func value(_ c: Candidate) -> Double {
                var v = c.score + nudge(c.id, day: day) - (off[c.id] ?? 0)
                if let last = out.last {
                    if last.reason == c.reason { v -= 0.3 }
                    if last.kind == c.kind { v -= 0.08 }
                }
                v -= 0.12 * Double(out.suffix(3).filter { $0.reason == c.reason }.count)
                return v
            }
            let i = left.indices.max { value(left[$0]) < value(left[$1]) }!
            out.append(left.remove(at: i))
        }
        return out
    }

    /// Points off for how far each title would take the row's genres from the mix it is matched to, compared with the best
    /// title of its group. In and outside the library are two groups with a mix each. What you are watching loses nothing.
    static func genrePenalty(_ left: [Candidate], picked: [Candidate], watched: GenreMix, library: GenreMix) -> [String: Double] {
        var out: [String: Double] = [:]
        for have in [true, false] {
            let target = have ? watched : library
            guard !target.isEmpty else { continue }
            let row = picked.filter { $0.have == have && !$0.genres.isEmpty }.map { (genres: $0.genres, weight: 1.0) }
            var d: [String: Double] = [:]
            for c in left where c.have == have && !GenreMix.canonical(c.genres).isEmpty {
                d[c.id] = target.distance(to: GenreMix(row + [(c.genres, 1)]))
            }
            guard let best = d.values.min(), let worst = d.values.max() else { continue }
            for c in left where c.have == have && c.scores[.watching] == nil {
                // One title moves a long row less than a short one: the row's length evens that out.
                out[c.id] = min(0.3, 0.5 * Double(row.count + 1) * ((d[c.id] ?? (best + worst) / 2) - best))
            }
        }
        return out
    }

    /// The first one of the same title stays and takes over the other's reasons.
    static func merge(_ all: [Candidate]) -> [Candidate] {
        var out: [Candidate] = []
        for c in all {
            if let i = out.firstIndex(where: { !$0.keys.isDisjoint(with: c.keys) }) {
                out[i].keys.formUnion(c.keys)
                out[i].scores.merge(c.scores) { max($0, $1) }
                if out[i].genres.isEmpty { out[i].genres = c.genres }
                out[i].have = out[i].have || c.have
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// -0.05 to 0.05, the same all day for a title.
    private static func nudge(_ id: String, day: Int) -> Double {
        var h: UInt64 = 14_695_981_039_346_656_037
        for b in "\(day)/\(id)".utf8 { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        return Double((h >> 20) % 1000) / 10_000 - 0.05
    }
}
