import Foundation

/// Makes the Featured row, for Home and for the Apple TV home screen.
extension AppModel {
    /// The top row: what you are watching, what is new and what is popular, mixed by `FeaturedMix`,
    /// and unwatched library titles that fit your taste.
    func featuredSlides(home h: HomeAnswer, trending: DiscoverAnswer?, explore: ExploreHead?, watching: [JFItem], next: [JFItem], taste: Taste?, client c: APIClient) async -> [HeroSlide] {
        var slides: [String: HeroSlide] = [:]
        var all: [FeaturedMix.Candidate] = []
        func days(since s: String?) -> Double { HADate.parse(s).map { Date().timeIntervalSince($0) / 86400 } ?? 14 }
        let year = Calendar.current.component(.year, from: .now)
        let mine = Dictionary((taste?.titles ?? []).compactMap { t in t.key.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        func add(_ s: HeroSlide, _ reason: FeaturedMix.Reason, _ score: Double, genres: [String], have: Bool = true, extraKeys: [String] = []) {
            let known = s.tmdb.flatMap { mine["\(s.kind ?? ""):\($0)"] }
            // Watched already (a series with a new episode is not), or marked as seen.
            if reason != .watching, known?.played == true || s.tmdb.map({ seenElsewhere["\(s.kind ?? ""):\($0)"] != nil }) == true { return }
            slides[s.id] = s
            let keys = [s.tmdb.map { "\(s.kind ?? ""):\($0)" }, s.titleID.map { "id:\($0)" }].compactMap { $0 } + extraKeys
            all.append(.init(id: s.id, keys: Set(keys.isEmpty ? [s.id] : keys), kind: s.kind, scores: [reason: score],
                             genres: genres.isEmpty ? known?.genres ?? [] : genres, have: have || known != nil))
        }

        // Watching: half-watched titles and the next episode of shows, one card per show. `item` is the film or the series.
        if let j = jellyfinClient {
            var seen = Set<String>()
            let current = (watching + next).filter { seen.insert($0.SeriesId ?? $0.Id).inserted }.prefix(10)
            var items: [String: JFItem] = [:]
            await withTaskGroup(of: (String, JFItem?).self) { g in
                for it in current { let id = it.SeriesId ?? it.Id; g.addTask { (id, try? await j.item(id)) } }
                for await (id, x) in g { if let x { items[id] = x } }
            }
            for it in current {
                let id = it.SeriesId ?? it.Id
                let score = if it.resumeSeconds != nil { FeaturedMix.watching(daysAgo: days(since: it.UserData?.LastPlayedDate), progress: it.progress ?? 0) }
                    else { FeaturedMix.nextUp(place: next.firstIndex { $0.Id == it.Id } ?? 0) }
                add(HeroSlide(watching: it, of: items[id] ?? it, client: j), .watching, score, genres: items[id]?.Genres ?? [], extraKeys: ["jf:\(id)"])
            }
        }

        // New in the library. Old arrivals only count when nothing else is there: they fade to nearly nothing.
        let recent = (h.arrived ?? []).filter { $0.kind != "artist" && $0.backdrop != nil }
        // All of them: a batch of old films added together must not push out the new season that came just before.
        let picks = recent.isEmpty ? h.new_seasons ?? h.soon ?? [] : recent
        var titles: [Int: LibraryTitle] = [:]
        await withTaskGroup(of: (Int, LibraryTitle?).self) { g in
            for p in picks { if let id = p.title_id { g.addTask { (id, try? await c.get("/titles/\(id)", as: LibraryTitle.self)) } } }
            for await (id, t) in g { if let t { titles[id] = t } }
        }
        for f in picks {
            let t = f.title_id.flatMap { titles[$0] }
            let tmdb = tmdbKey(titleID: f.title_id)?.tmdb ?? t?.ids?.tmdb?.value
            add(HeroSlide(id: "lib:\(f.id)", content: BillboardContent(
                kind: f.kind, tmdb: tmdb, titleID: f.title_id, name: f.name ?? "",
                logo: f.logo ?? t?.logo, backdrop: f.backdrop ?? t?.backdrop,
                headline: f.line, rating: t?.rating,
                meta: [f.year.map(String.init), Fmt.runtime(t?.runtime_minutes), HeroSlide.stars(t?.imdb_rating ?? t?.score),
                       (t?.genres?.names ?? []).prefix(2).joined(separator: " · ")]
                    .compactMap { $0 }.filter { !$0.isEmpty },
                overview: t?.overview, route: f.route),
                inLibrary: true, kind: f.kind, tmdb: tmdb, titleID: f.title_id, name: f.name ?? "", route: f.route),
                .new, FeaturedMix.new(daysAgo: days(since: f.at)) * (f.kind == "movie" ? FeaturedMix.newness(f.year, now: year, floor: 0.45) : 1) * FeaturedMix.liked(t?.weightedRating),
                genres: t?.genres?.names ?? [])
        }

        // Popular, in the list's order; Explore's picks fill up when that list is short.
        var seen = Set<String>()
        let popular = ((trending?.items ?? []) + (explore?.hero ?? []) + (explore?.head ?? []).flatMap { $0.items ?? [] })
            .filter { m in
                (m.backdrop ?? m.card_art) != nil && !HeroSlide.looksLikeSpam(m.displayName)
                    && seen.insert("\(m.kind ?? ""):\(m.tmdbID ?? m.displayName)").inserted
            }
        await loadOutsideRatings(popular.prefix(20).compactMap { m in
            guard m.title_id == nil, let k = m.kind, k == "movie" || k == "show", let t = m.tmdbID else { return nil }
            return (k, t)
        })
        for (n, m) in popular.prefix(40).enumerated() {
            let key = "\(m.kind ?? ""):\(m.tmdbID ?? "")"
            let have = m.in_library == true || m.title_id != nil, genres = m.genres?.names ?? []
            let score = FeaturedMix.popular(place: n) * FeaturedMix.liked(taste?.ratings?[key] ?? outsideRatings[key]) * FeaturedMix.newness(m.year, now: year, floor: 0.7) + (have ? 0 : 0.15 * (taste?.library.fit(genres) ?? 0))
            add(HeroSlide(item: m, headline: "Popular now"), .popular, score, genres: genres, have: have)
        }

        // For you: in the library and never started, the forty best.
        var unwatched: [String: Taste.Title] = [:]
        if let taste {
            let best = taste.titles.filter { !$0.played && !$0.started && $0.hasArt && !$0.genres.isEmpty }
                .map { ($0, FeaturedMix.forYou(rating: $0.key.flatMap { taste.ratings?[$0] } ?? FeaturedMix.rating($0.rating, votes: nil), fit: taste.watched.fit($0.genres), year: $0.year, now: year)) }
                .sorted { $0.1 > $1.1 }.prefix(40)
            for (t, score) in best {
                if let k = t.key, seenElsewhere[k] != nil { continue }
                unwatched["jf:\(t.id)"] = t
                all.append(.init(id: "jf:\(t.id)", keys: Set([t.key, "jf:\(t.id)"].compactMap { $0 }), kind: t.kind, scores: [.forYou: score], genres: t.genres, have: true))
            }
        }

        let day = Int(Date().timeIntervalSince1970 / 86400)
        let picked = FeaturedMix.pick(all, limit: 12, day: day, watched: taste?.watched ?? GenreMix(), library: taste?.library ?? GenreMix())
        if let j = jellyfinClient {
            await withTaskGroup(of: (String, JFItem?).self) { g in
                for p in picked where slides[p.id] == nil { if let t = unwatched[p.id] { g.addTask { (p.id, try? await j.item(t.id)) } } }
                for await (id, x) in g { if let x { slides[id] = HeroSlide(unwatched: x, tmdb: x.ProviderIds?["Tmdb"], client: j) } }
            }
        }
        return picked.compactMap { p in
            guard var s = slides[p.id] else { return nil }
            if s.playID == nil, s.kind == "movie", let t = s.tmdb { s.playID = jellyfinIDByKey["movie:\(t)"] }
            switch p.reason {
            case .watching: s.label = "Keep watching"
            case .popular: s.label = "Popular"
            case .forYou: s.label = "For you"
            case .new:
                s.label = p.kind == "show" ? "New episodes" : "New"
                // A show you watch: its card came from Jellyfin, the news about it from HolyArrs.
                if let news = all.first(where: { $0.scores[.new] != nil && !$0.keys.isDisjoint(with: p.keys) }).flatMap({ slides[$0.id] }) {
                    s.content.headline = news.content.headline
                }
            }
            return s
        }
    }

    /// Resume and Next Up for the top row, without letting a slow or sleeping Jellyfin hold the page back.
    func watchingNow() async -> (resume: [JFItem], next: [JFItem]) {
        guard let j = jellyfinClient else { return ([], []) }
        return await withTaskGroup(of: ([JFItem], [JFItem])?.self) { g in
            g.addTask {
                async let r = try? j.resume()
                async let n = try? j.nextUp()
                return (await r ?? [], await n ?? [])
            }
            g.addTask { try? await Task.sleep(for: .seconds(4)); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first ?? ([], [])
        }
    }

    /// Makes the Featured row again without Home, for the Apple TV home screen. Runs in the background, where the
    /// system gives about half a minute; when that ends early the last list stays.
    func refreshTopShelf() async {
        if phase == .starting { await start() }
        guard phase == .signedIn, let c = client else { return }
        if jellyfinIDByKey.isEmpty { await loadQuality() }
        async let home: HomeAnswer? = try? c.get("/home")
        async let trending: DiscoverAnswer? = try? c.get("/discover?row=trending")
        async let explore: ExploreHead? = try? c.get("/explore/head?type=all&tz=\(TimeZone.current.identifier.q)")
        async let watching = watchingNow()
        async let taste = self.taste()
        guard let h = await home else { return }
        let w = await watching
        let slides = await featuredSlides(home: h, trending: await trending, explore: await explore, watching: w.resume, next: w.next, taste: await taste, client: c)
        guard !Task.isCancelled, client === c else { return }
        TopShelf.publish(slides, client: c)
        #if os(tvOS)
        await TopShelf.finish()
        #endif
    }
}
