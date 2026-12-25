import SwiftUI

/// The landing page: a big featured billboard, then rows of landscape tiles.
struct HomeView: View {
    @Environment(\.openEpisodeShow) private var openEpisodeShow
    @Environment(AppModel.self) private var app

    struct Data {
        var home: HomeAnswer
        /// The top slider: watching, new and popular titles mixed.
        var slides: [HeroSlide]
        var waiting: [Ask]
        var mine: [Ask]
        var trending: DiscoverAnswer?
        var messages: MessagesAnswer?
    }

    @State private var state: Loadable<Data> = .loading
    @State private var resume: [JFItem] = []
    @State private var nextUp: [JFItem] = []
    @State private var latest: [JFItem] = []
    @State private var loadedAt = Date.distantPast
    @State private var loadedVersion = 0
    /// The half-watched items the top row was made from; it is made again when they change (something was watched).
    @State private var slidesFrom: [String]?
    @Environment(\.scenePhase) private var scenePhase
    @State private var actionError: String?
    @State private var page = ScrollPosition(edge: .top)
    /// The billboard is on screen (the trailer pauses once the page scrolls on to other rows).
    @State private var heroVisible = true

    var body: some View {
        LoadView(state: state, retry: load) { d in
            PageScrollView(position: $page) {
                VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    billboard(d)
                    ActionErrorBanner(message: $actionError)
                    if let j = app.jellyfinClient {
                        jellyfinRow("Continue Watching", resume, client: j)
                        jellyfinRow("Latest Episodes", latest, client: j)
                        jellyfinRow("Next Up", nextUp, client: j)
                    }
                    homeTiles("New in your library", d.home.arrived, eager: app.jellyfinClient == nil)
                    if let t = d.trending, let items = t.items, !items.isEmpty {
                        MediaShelf(title: "Trending Now", items: items, style: .tiles)
                    }
                    homeTiles("New seasons", d.home.new_seasons)
                    homeTiles("Following", d.home.following)
                    homeTiles("Coming soon", d.home.soon)
                    if !d.waiting.isEmpty {
                        Shelf(title: "Waiting for your approval", items: d.waiting) { a in
                            PosterCard(title: a.name ?? "Untitled", subtitle: a.season_words ?? a.asked_by?.name, image: a.poster, badge: a.state_label, route: a.route)
                        }
                    }
                    if !d.mine.isEmpty {
                        Shelf(title: "Your requests", items: d.mine) { a in
                            PosterCard(title: a.name ?? "Untitled", subtitle: a.season_words ?? a.year.map(String.init), image: a.poster, badge: a.state_label, route: a.route)
                        }
                    }
                    if let m = d.messages, (m.unread ?? 0) > 0 {
                        NavigationLink(value: Route.messages) {
                            Label("\(m.unread ?? 0) unread message\((m.unread ?? 0) == 1 ? "" : "s")", systemImage: "bell.badge")
                                .font(.xHeadline)
                                .padding(.horizontal, 24).padding(.vertical, 14)
                        }
                        .rowButton()
                        .padding(.horizontal, Metrics.gutter)
                    }
                    if let lib = d.home.library { libraryPanel(lib) }
                }
                .padding(.bottom, 60)
            }
            #if os(tvOS)
            // Immersive: the hero runs to the top edge, under the floating tab bar.
            .ignoresSafeArea(edges: .top)
            // No dark band behind the tab bar while focus is in the page: the trailer runs to the top edge.
            .scrollEdgeEffectHidden(true, for: .top)
            .scrollTargetBehavior(PinnedTop())
            #endif
            .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y < 300 }) { _, v in heroVisible = v }
            .refreshable { await load() }
        }
        #if os(visionOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.messages) { Label("Messages", systemImage: "bell") }
            }
        }
        #endif
        // Again when it is shown after a while: the app stays open for days on a TV.
        .task(id: scenePhase) {
            guard scenePhase == .active, state.value == nil || Date().timeIntervalSince(loadedAt) > 600 || app.watchedVersion != loadedVersion else { return }
            let again = state.value != nil
            await load()
            if again { await loadJellyfin() }
        }
        .task(id: app.jellyfin?.userID) { await loadJellyfin() }
    }

    // MARK: Billboard

    @ViewBuilder
    private func billboard(_ d: Data) -> some View {
        BillboardCarousel(slides: d.slides, active: heroVisible, onRowFocus: { withAnimation(.smooth) { page.scrollTo(edge: .top) } })
    }

    // MARK: Rows

    @ViewBuilder
    private func homeTiles(_ title: String, _ cards: [HomeCard]?, eager: Bool = false) -> some View {
        Shelf(title: title, items: cards ?? [], eager: eager) { c in
            let key = app.tmdbKey(titleID: c.title_id)
            TileCard(title: c.name ?? "", line: [c.line, c.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                     art: c.backdrop ?? c.poster, logo: c.logo, route: c.route,
                     kind: c.kind, tmdb: key?.tmdb, titleID: c.title_id, inLibrary: c.title_id != nil)
        }
    }

    private func jellyfinRow(_ title: String, _ items: [JFItem], client: JellyfinClient) -> some View {
        JellyfinShelf(title: title, items: items, client: client, play: { it in Task { await play(it) } }, marked: { Task { await loadJellyfin() } })
    }

    private func libraryPanel(_ lib: [String: LibraryCount]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(text: "Your library")
            HStack(spacing: 24) {
                ForEach(["movie", "show", "artist"], id: \.self) { k in
                    if let c = lib[k], (c.titles ?? 0) > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(k == "movie" ? "Movies" : k == "show" ? "Shows" : "Music").font(.xHeadline)
                            Text("\(c.titles ?? 0)").font(.system(size: 44, weight: .bold, design: .rounded))
                            Text("\(c.on_disk ?? 0) on disk · \(c.missing ?? 0) missing").font(.xCaption).foregroundStyle(.secondary)
                            if (c.downloading ?? 0) > 0 { Text("\(c.downloading ?? 0) downloading").font(.xCaption).foregroundStyle(.tint) }
                            Text(Fmt.bytes(c.size)).font(.xCaption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .panel(corner: 22, padding: 22)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
        }
    }

    // MARK: Load

    private func load() async {
        guard let c = app.client else { return }
        do {
            async let home: HomeAnswer = c.get("/home")
            async let mine: AsksAnswer? = try? c.get("/asks?mine=1&limit=20")
            async let trending: DiscoverAnswer? = try? c.get("/discover?row=trending")
            async let messages: MessagesAnswer? = try? c.get("/messages?limit=20")
            async let explore: ExploreHead? = try? c.get("/explore/head?type=all&tz=\(TimeZone.current.identifier.q)")
            async let watching = watchingNow()
            async let taste = app.taste()
            let version = app.watchedVersion
            var waiting: [Ask] = []
            if app.me?.can("approve") == true {
                waiting = (try? await c.get("/asks?state=asked&limit=30", as: AsksAnswer.self))?.asks ?? []
            }
            let h = try await home
            let w = await watching
            let slides = await heroSlides(home: h, trending: await trending, explore: await explore, watching: w.resume, next: w.next, taste: await taste, client: c)
            slidesFrom = w.resume.map(\.Id)
            let m = await mine
            state = .loaded(Data(home: h, slides: slides, waiting: waiting,
                                 mine: (m?.asks ?? []).filter { $0.state != "available" },
                                 trending: await trending, messages: await messages))
            loadedAt = Date()
            loadedVersion = version
        } catch is CancellationError {
        } catch {
            if state.value == nil { state = .failed(error.localizedDescription) }
        }
    }

    /// The top row: what you are watching, what is new and what is popular, mixed by `FeaturedMix`,
    /// and unwatched library titles that fit your taste.
    private func heroSlides(home h: HomeAnswer, trending: DiscoverAnswer?, explore: ExploreHead?, watching: [JFItem], next: [JFItem], taste: Taste?, client c: APIClient) async -> [HeroSlide] {
        var slides: [String: HeroSlide] = [:]
        var all: [FeaturedMix.Candidate] = []
        func days(since s: String?) -> Double { HADate.parse(s).map { Date().timeIntervalSince($0) / 86400 } ?? 14 }
        let year = Calendar.current.component(.year, from: .now)
        let mine = Dictionary((taste?.titles ?? []).compactMap { t in t.key.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        func add(_ s: HeroSlide, _ reason: FeaturedMix.Reason, _ score: Double, genres: [String], have: Bool = true, extraKeys: [String] = []) {
            let known = s.tmdb.flatMap { mine["\(s.kind ?? ""):\($0)"] }
            // Watched already (a series with a new episode is not), or marked as seen.
            if reason != .watching, known?.played == true || s.tmdb.map({ app.seenElsewhere["\(s.kind ?? ""):\($0)"] != nil }) == true { return }
            slides[s.id] = s
            let keys = [s.tmdb.map { "\(s.kind ?? ""):\($0)" }, s.titleID.map { "id:\($0)" }].compactMap { $0 } + extraKeys
            all.append(.init(id: s.id, keys: Set(keys.isEmpty ? [s.id] : keys), kind: s.kind, scores: [reason: score],
                             genres: genres.isEmpty ? known?.genres ?? [] : genres, have: have || known != nil))
        }

        // Watching: half-watched titles and the next episode of shows, one card per show. `item` is the film or the series.
        if let j = app.jellyfinClient {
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
            let tmdb = app.tmdbKey(titleID: f.title_id)?.tmdb ?? t?.ids?.tmdb?.value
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
        await app.loadOutsideRatings(popular.prefix(20).compactMap { m in
            guard m.title_id == nil, let k = m.kind, k == "movie" || k == "show", let t = m.tmdbID else { return nil }
            return (k, t)
        })
        for (n, m) in popular.prefix(40).enumerated() {
            let key = "\(m.kind ?? ""):\(m.tmdbID ?? "")"
            let have = m.in_library == true || m.title_id != nil, genres = m.genres?.names ?? []
            let score = FeaturedMix.popular(place: n) * FeaturedMix.liked(taste?.ratings?[key] ?? app.outsideRatings[key]) * FeaturedMix.newness(m.year, now: year, floor: 0.7) + (have ? 0 : 0.15 * (taste?.library.fit(genres) ?? 0))
            add(HeroSlide(item: m, headline: "Popular now"), .popular, score, genres: genres, have: have)
        }

        // For you: in the library and never started, the forty best.
        var unwatched: [String: Taste.Title] = [:]
        if let taste {
            let best = taste.titles.filter { !$0.played && !$0.started && $0.hasArt && !$0.genres.isEmpty }
                .map { ($0, FeaturedMix.forYou(rating: $0.key.flatMap { taste.ratings?[$0] } ?? FeaturedMix.rating($0.rating, votes: nil), fit: taste.watched.fit($0.genres), year: $0.year, now: year)) }
                .sorted { $0.1 > $1.1 }.prefix(40)
            for (t, score) in best {
                if let k = t.key, app.seenElsewhere[k] != nil { continue }
                unwatched["jf:\(t.id)"] = t
                all.append(.init(id: "jf:\(t.id)", keys: Set([t.key, "jf:\(t.id)"].compactMap { $0 }), kind: t.kind, scores: [.forYou: score], genres: t.genres, have: true))
            }
        }

        let day = Int(Date().timeIntervalSince1970 / 86400)
        let picked = FeaturedMix.pick(all, limit: 12, day: day, watched: taste?.watched ?? GenreMix(), library: taste?.library ?? GenreMix())
        if let j = app.jellyfinClient {
            await withTaskGroup(of: (String, JFItem?).self) { g in
                for p in picked where slides[p.id] == nil { if let t = unwatched[p.id] { g.addTask { (p.id, try? await j.item(t.id)) } } }
                for await (id, x) in g { if let x { slides[id] = HeroSlide(unwatched: x, tmdb: x.ProviderIds?["Tmdb"], client: j) } }
            }
        }
        return picked.compactMap { p in
            guard var s = slides[p.id] else { return nil }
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
    private func watchingNow() async -> (resume: [JFItem], next: [JFItem]) {
        guard let j = app.jellyfinClient else { return ([], []) }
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

    private func loadJellyfin() async {
        guard let j = app.jellyfinClient else { resume = []; nextUp = []; latest = []; return }
        async let r = try? j.resume()
        async let n = try? j.nextUp()
        async let l = try? j.latestEpisodes()
        resume = await r ?? []
        nextUp = await n ?? []
        latest = await l ?? []
        if state.value != nil, let from = slidesFrom, from != resume.map(\.Id) { await load() }
    }

    private func play(_ it: JFItem) async {
        guard let j = app.jellyfinClient else { return }
        do {
            let fresh = (try? await j.item(it.Id)) ?? it
            try await Player.play(fresh, client: j, from: fresh.resumeSeconds, openShow: openEpisodeShow)
        } catch {
            actionError = "Could not start playback: \(error.localizedDescription)"
        }
    }
}
