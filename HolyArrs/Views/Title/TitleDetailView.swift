import SwiftUI

enum TitleSource: Hashable {
    case tmdb(kind: String, id: String)
    case library(Int)
    case jellyfinSeries(String)
}

/// One movie or show, whether it is in the library or not (the web's /title/[kind]/[tmdb]).
struct TitleDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let source: TitleSource

    struct Model {
        var kind: String
        var tmdb: String?
        var meta: TitleMeta?
        var lib: LibraryTitle?
        var swiftfin: URL?
        /// The Jellyfin movie or series, the show's next episode, and its episodes (for playback).
        var jf: JFItem?
        var nextUp: JFItem?
        var jfEpisodes: [JFItem] = []

        /// What Play starts: the movie, or the show's next episode.
        var playTarget: JFItem? { kind == "movie" ? jf : (nextUp ?? jfEpisodes.first) }

        var name: String { meta?.name ?? lib?.name ?? jf?.Name ?? "Untitled" }
        var titleID: Int? { lib?.id ?? meta?.title_id }
        var inLibrary: Bool { lib != nil || meta?.in_library == true }
        var ask: AskBrief? { meta?.ask }
        /// Jellyfin was asked, so a missing `jf` means it does not have the title.
        var jellyfinAsked = false
        /// The film, or every episode Jellyfin has (specials aside), is watched.
        var watched: Bool {
            if kind == "movie" { return jf?.UserData?.Played == true }
            let e = jfEpisodes.filter { $0.ParentIndexNumber != 0 }
            return !e.isEmpty && e.allSatisfy { $0.UserData?.Played == true }
        }
        /// Kept, not worked out on every redraw: a long show has thousands of tracks.
        var tracks = TrackSummary([])
    }

    @State private var state: Loadable<Model> = .loading
    @State private var showAsk = false
    @State private var actionError: String?
    @State private var notice: String?
    @State private var showConnect = false
    @State private var showQuality = false
    @State private var showWatched = false
    @State private var marking = false
    /// Bumped when a better copy starts to download, so its progress is followed although a file is already here.
    @State private var betterFound = 0
    /// Qualities kept as a copy of their own (such as 4K) that this person may ask for.
    @State private var extraQualities: [AskLimit.Line] = []
    /// Active downloads for this title, refreshed while any are running.
    @State private var downloads: [DownloadRow] = []
    @State private var starting = false
    /// A movie ask or its removal is being sent (one click asks, a second click takes the ask back).
    @State private var asking = false
    /// The page's main button (Play, or Ask / Asked) is selected when the page opens.
    enum MainButton: Hashable { case play, ask }
    @FocusState private var mainFocus: MainButton?
    @State private var openedAt = Date()

    var body: some View {
        LoadView(state: state, retry: load) { m in
            PageScrollView {
                VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    header(m)
                    ActionErrorBanner(message: $actionError)
                    if m.kind != "show" { TracksSection(tracks: m.tracks) }
                    if m.kind == "show" {
                        SeasonsSection(tmdb: m.tmdb, seasons: seasons(m), library: m.lib?.show?.seasons ?? [], jfEpisodes: m.jfEpisodes, series: m.jf, poster: m.meta?.poster ?? m.lib?.poster,
                                       mark: { ep in Task { await mark(ep.Id, ep.UserData?.Played != true) } }) { ep in
                            Task { await play(ep, resume: true) }
                        }
                    }
                    if m.kind == "show" { TracksSection(tracks: m.tracks) }
                    let cast = (m.meta?.people ?? []).filter { $0.name != nil }
                    if !cast.isEmpty {
                        Shelf(title: "Cast & crew", items: cast.map { IdentifiedPerson(p: $0) }) { ip in
                            PersonCard(name: ip.p.name ?? "", detail: ip.p.character ?? ip.p.job ?? ip.p.role, image: ip.p.profile, id: ip.p.id?.value)
                        }
                    }
                    if let col = m.meta?.collection, let parts = col.parts, parts.count > 1 {
                        MediaShelf(title: col.name ?? "Collection", items: parts, defaultKind: m.kind)
                    }
                    MediaShelf(title: "More like this", items: m.meta?.similar ?? [], defaultKind: m.kind)
                }
                .padding(.bottom, 60)
            }
            #if os(tvOS)
            // Start the page at the very top of the screen (no room kept for the hidden tab bar).
            .ignoresSafeArea(edges: .top)
            #endif
            .confirmationDialog("Better quality", isPresented: $showQuality, titleVisibility: .visible) {
                if canSearch { Button("Look for a better copy now") { Task { await findBetter(m) } } }
                ForEach(askableQualities(m)) { q in
                    Button("Ask for \(qualityName(q))") { Task { await askQuality(q, m) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(qualityMessage(m))
            }
            .confirmationDialog("Watched", isPresented: $showWatched, titleVisibility: .visible) {
                if let id = m.jf?.Id {
                    Button(m.watched ? "Mark all as unwatched" : "Mark all as watched") { Task { await mark(id, !m.watched) } }
                    ForEach(watchedSeasons(m)) { s in
                        Button("\(s.name): \(s.watched ? "unwatched" : "watched")") { Task { await mark(s.id, !s.watched) } }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This changes every episode in Jellyfin, on all your devices. For a single episode, press and hold it in the list.")
            }
            .sheet(isPresented: $showConnect) {
                JellyfinConnectSheet {
                    showConnect = false
                    Task { await load() }
                }
            }
            .sheet(isPresented: $showAsk) {
                AskSheet(kind: m.kind, tmdb: m.tmdb ?? "", name: m.name, year: m.meta?.year ?? m.lib?.year, poster: m.meta?.poster ?? m.lib?.poster, seasons: askableSeasons(m)) { ok in
                    showAsk = false
                    if ok {
                        notice = "Asked for \(m.name)."
                        Task { await load() }
                    }
                }
            }
        }
        // No bar title: the header already shows the name, and a bar title floats over the content while scrolling.
        #if os(visionOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(tvOS)
        // Netflix-style: the picture or trailer fills the screen, so the tab bar is hidden on title pages.
        .toolbar(.hidden, for: .tabBar)
        #endif
        .task { if state.value == nil { await load() } }
        .task(id: "\(state.value?.titleID ?? 0)/\(betterFound)") { await watchDownloads() }
        // Select Play (it can show up a moment later, once Jellyfin answers) or else Ask, while the page is new.
        .task(id: mainButton) {
            guard let b = mainButton, Date().timeIntervalSince(openedAt) < 6 else { return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            mainFocus = b
        }
    }

    private func seasons(_ m: Model) -> [TitleMeta.Season] {
        if let s = m.meta?.seasons, !s.isEmpty { return s.filter { $0.number > 0 } }
        if let library = m.lib?.show?.seasons, !library.isEmpty {
            return library.filter { $0.number > 0 }.map { TitleMeta.Season(number: $0.number, episode_count: $0.episodes, year: nil, name: $0.name) }
        }
        return Dictionary(grouping: m.jfEpisodes) { $0.ParentIndexNumber ?? 0 }
            .sorted { $0.key < $1.key }
            .map { TitleMeta.Season(number: $0.key, episode_count: $0.value.count, name: $0.key == 0 ? "Specials" : nil) }
    }

    /// The seasons an ask would add something for. HolyArrs refuses the ones it already has or already looks for.
    private func askableSeasons(_ m: Model) -> [TitleMeta.Season] {
        guard let lib = m.lib else { return seasons(m) }
        return seasons(m).filter { lib.seasonState($0.number) == .canAsk && $0.episode_count != 0 }
    }

    // MARK: Header

    @ViewBuilder
    private func header(_ m: Model) -> some View {
        Billboard(content: BillboardContent(kind: m.kind, tmdb: m.tmdb, titleID: m.titleID, name: m.name,
                                            logo: m.meta?.logo ?? m.lib?.logo, backdrop: m.meta?.backdrop ?? m.lib?.backdrop,
                                            standIn: app.rememberedArt(kind: m.kind, tmdb: m.tmdb, titleID: m.titleID),
                                            tagline: m.meta?.tagline, headline: notice, meta: [metaLine(m)], pills: pills(m), downloads: myMovieAsk(m) == nil ? downloads : [],
                                            overview: m.meta?.overview ?? m.lib?.overview ?? m.jf?.Overview),
                  height: headerHeight, overviewLines: overviewLines, animateBackdrop: false) {
            actions(m)
        }
        #if os(tvOS)
        .ignoresSafeArea()
        #else
        .ignoresSafeArea(edges: .top)
        #endif
        .padding(.bottom, -70)
    }

    /// Full screen on Apple TV (the trailer plays behind the text, like Netflix); a tall hero elsewhere.
    private var headerHeight: CGFloat {
        #if os(tvOS)
        BillboardMetrics.fullScreen
        #else
        BillboardMetrics.height + 60
        #endif
    }

    private var overviewLines: Int {
        #if os(tvOS)
        4
        #else
        6
        #endif
    }

    private func metaLine(_ m: Model) -> String {
        var p: [String] = []
        if let y = m.meta?.year ?? m.lib?.year { p.append(String(y)) }
        p.append(m.kind == "show" ? "TV show" : "Movie")
        if let r = Fmt.runtime(m.meta?.runtime_minutes ?? m.meta?.episode_runtime ?? m.lib?.runtime_minutes) { p.append(r) }
        if let r = m.meta?.rating ?? m.lib?.rating, !r.isEmpty { p.append(r) }
        if let s = m.lib?.imdb_rating, s > 0 { p.append(String(format: "IMDb %.1f", s)) }
        else if let s = m.meta?.score ?? m.lib?.score, s > 0 { p.append(String(format: "★ %.1f", s)) }
        p += Array((m.meta?.genres?.names ?? m.lib?.genres?.names ?? []).prefix(3))
        return p.joined(separator: " · ")
    }

    @ViewBuilder
    private func actions(_ m: Model) -> some View {
        Group {
            if let target = m.playTarget {
                Button {
                    Task { await play(target, resume: true) }
                } label: {
                    Label(playLabel(target, m), systemImage: "play.fill")
                }
                .primaryAction()
                .disabled(starting)
                .focused($mainFocus, equals: .play)
                if target.resumeSeconds != nil {
                    Button {
                        Task { await play(target, resume: false) }
                    } label: {
                        Label("From start", systemImage: "arrow.counterclockwise")
                    }
                    .secondaryAction()
                    .disabled(starting)
                }
            }
            OfflineDownloadButton(item: m.kind == "movie" ? m.jf : nil)
            if m.playTarget == nil, m.lib?.hasFiles == true, app.jellyfin == nil {
                Button {
                    showConnect = true
                } label: {
                    Label("Connect Jellyfin to play", systemImage: "play.circle")
                }
                .secondaryAction()
            }
            if let url = m.swiftfin {
                Button {
                    openURL(url) { ok in if !ok { actionError = "Could not open Swiftfin. Is it installed and signed in to this Jellyfin user?" } }
                } label: {
                    Label("Swiftfin", systemImage: "play.fill")
                }
                .secondaryAction()
            }
            if let mine = myMovieAsk(m) {
                // Like Netflix's My List: a check mark with the ask's status; one click takes the ask back.
                Button {
                    Task { await removeAsk(mine) }
                } label: {
                    AskedLabel(text: askedLabel(mine), progress: downloads.first?.progress)
                }
                .secondaryAction()
                .disabled(asking)
                .focused($mainFocus, equals: .ask)
            } else if canAsk(m) {
                // One click asks for the movie, or for every season of a show.
                Button {
                    Task { await askTitle(m) }
                } label: {
                    Label("Ask", systemImage: "plus")
                }
                .primaryAction()
                .disabled(asking || !mayAsk)
                .focused($mainFocus, equals: .ask)
            }
            if m.kind == "show", m.tmdb != nil, m.meta?.never_add != true, !askableSeasons(m).isEmpty {
                Button {
                    showAsk = true
                } label: {
                    Label("Choose seasons", systemImage: "checklist")
                }
                .secondaryAction()
                .disabled(asking || !mayAsk)
            }
            watchedButton(m)
            if let key = m.meta?.trailerKey {
                Button {
                    Task { await playTrailer(m, key: key) }
                } label: {
                    Label("Trailer", systemImage: "play.rectangle")
                }
                .secondaryAction()
            }
            if m.lib?.hasFiles == true, canSearch || !askableQualities(m).isEmpty {
                Button {
                    showQuality = true
                } label: {
                    Label("Better quality", systemImage: "arrow.up.circle")
                }
                .secondaryAction()
                .disabled(asking)
            }
        }
    }

    // MARK: Watched

    /// An eye, or a check mark once watched. What Jellyfin has is marked there; other titles are remembered on this device.
    @ViewBuilder
    private func watchedButton(_ m: Model) -> some View {
        let key = m.tmdb.map { "\(m.kind):\($0)" }
        if let jf = m.jf, m.kind == "movie" || !m.jfEpisodes.isEmpty {
            watchedButton(on: m.watched) {
                if m.kind == "show" { showWatched = true } else { Task { await mark(jf.Id, !m.watched) } }
            }
        } else if let key, m.jf == nil, app.jellyfin == nil || (m.jellyfinAsked && m.lib?.hasFiles != true) {
            let seen = app.seenElsewhere[key] != nil
            watchedButton(on: seen) { app.setSeenElsewhere(key, genres: m.meta?.genres?.names ?? m.lib?.genres?.names ?? [], !seen) }
        }
    }

    private func watchedButton(on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(on ? "Watched" : "Mark watched", systemImage: on ? "checkmark.circle.fill" : "eye")
        }
        .secondaryAction() // not disabled while it is sent: that would move the focus away
    }

    private struct WatchedSeason: Identifiable {
        var id: String
        var number: Int
        var watched: Bool
        var name: String { number == 0 ? "Specials" : "Season \(number)" }
    }

    private func watchedSeasons(_ m: Model) -> [WatchedSeason] {
        var out: [WatchedSeason] = []
        for (id, eps) in Dictionary(grouping: m.jfEpisodes, by: { $0.SeasonId }) {
            guard let id else { continue }
            out.append(WatchedSeason(id: id, number: eps.first?.ParentIndexNumber ?? 0, watched: eps.allSatisfy { $0.UserData?.Played == true }))
        }
        return out.sorted { $0.number < $1.number }
    }

    private func mark(_ id: String, _ played: Bool) async {
        guard let j = app.jellyfinClient, !marking else { return }
        marking = true
        defer { marking = false }
        do {
            try await j.setPlayed(id, played)
            app.watchedChanged()
        } catch {
            actionError = "Could not change it in Jellyfin: \(error.localizedDescription)"
            return
        }
        // Only what Jellyfin knows is read again, so the page and its selected button stay as they are.
        guard var m = state.value, let item = m.jf?.Id else { return }
        if let fresh = try? await j.item(item) { m.jf = fresh }
        if m.kind == "show" {
            m.nextUp = (try? await j.nextUp(series: item, limit: 1))?.first
            if let e = try? await j.episodes(series: item) { m.jfEpisodes = e }
        }
        state = .loaded(m)
    }

    // MARK: Better quality

    /// Searching changes the library, so it needs the manage permission; asking for 4K needs only the ask one.
    private var canSearch: Bool { app.me?.can("manage_library") == true }

    private func askableQualities(_ m: Model) -> [AskLimit.Line] {
        guard mayAsk, m.tmdb != nil, m.meta?.never_add != true else { return [] }
        let have = m.kind == "movie" ? m.lib?.fileQuality?.label : nil
        return extraQualities.filter { !($0.id == "4k" && have == "4K") }
    }

    private func qualityName(_ q: AskLimit.Line) -> String {
        if let n = q.name, !n.isEmpty { return n }
        return q.id == "4k" ? "4K" : q.id
    }

    private func qualityMessage(_ m: Model) -> String {
        let now = m.lib?.fileQuality.map { [$0.label, $0.detail].filter { !$0.isEmpty }.joined(separator: " · ") }
            ?? app.quality(kind: m.kind, tmdb: m.tmdb, titleID: m.titleID)
        return (now.map { "You have \($0). " } ?? "") + "A better copy replaces this one when it fits your quality rules."
    }

    private func askQuality(_ q: AskLimit.Line, _ m: Model) async {
        guard let c = app.client, let tmdb = m.tmdb else { return }
        asking = true
        defer { asking = false }
        do {
            var body = AskBody(id: "tmdb:\(tmdb)", kind: m.kind)
            body.quality = q.id
            // A show: the seasons that are here now, not the ones nobody asked for.
            if m.kind == "show" { body.seasons = (m.lib?.show?.seasons ?? []).filter { $0.number > 0 && ($0.in_library ?? 0) > 0 }.map(\.number) }
            let _: AskAnswer = try await c.post("/asks", body: body)
            notice = "Asked for \(m.name) in \(qualityName(q))."
            await load()
        } catch {
            actionError = "Could not ask for \(qualityName(q)): \(error.localizedDescription)"
        }
    }

    /// Starts a search for a better copy and says how it went.
    private func findBetter(_ m: Model) async {
        guard let c = app.client, let id = m.titleID else { return }
        asking = true
        let before = (try? await c.get("/titles/\(id)/search-outcome", as: SearchOutcome.self))?.at
        do {
            let a: SearchStarted = try await c.post("/titles/\(id)/search", body: Empty())
            asking = false
            guard a.job_ids?.isEmpty == false else {
                notice = "Nothing to look for: HolyArrs is happy with the quality of every episode it keeps up to date."
                return
            }
        } catch {
            asking = false
            actionError = "Could not look for a better copy: \(error.localizedDescription)"
            return
        }
        notice = "Looking for a better copy…"
        for _ in 0 ..< 18 {
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled { return }
            if let d: DownloadsAnswer = try? await c.get("/downloads/view?limit=200"),
               case let mine = (d.downloads ?? []).filter({ $0.title_id == id && !$0.isDone }), !mine.isEmpty {
                downloads = mine
                notice = "Found a better copy. It is downloading now."
                betterFound += 1
                return
            }
            // A show is many searches; only a movie's single one says when it is over.
            if m.kind == "movie", let o: SearchOutcome = try? await c.get("/titles/\(id)/search-outcome"), o.empty == true, o.at != before {
                notice = o.refused == true ? "Other copies were found, but none is better by your quality rules." : "No better copy was found right now."
                return
            }
        }
        notice = "Still looking. A better copy shows up in Downloads when one is found."
    }

    private var mainButton: MainButton? {
        guard let m = state.value else { return nil }
        if m.playTarget != nil { return .play }
        if myMovieAsk(m) != nil || canAsk(m) { return .ask }
        return nil
    }

    private var mayAsk: Bool { app.me?.can("ask") == true || app.me?.isOwner == true }

    /// My own waiting or approved ask (shown as a toggled "Asked" button): a movie not on disk yet, or a show.
    private func myMovieAsk(_ m: Model) -> AskBrief? {
        guard m.kind == "show" || m.lib?.hasFiles != true, let a = m.ask, a.mine == true, a.id != nil,
              a.state == "asked" || a.state == "approved" else { return nil }
        return a
    }

    /// Asks straight away: the movie, or every season of a show (Choose seasons is the other way).
    private func askTitle(_ m: Model) async {
        guard let c = app.client, let tmdb = m.tmdb else { return }
        asking = true
        defer { asking = false }
        do {
            var body = AskBody(id: "tmdb:\(tmdb)", kind: m.kind)
            // A show that is partly in the library: only the seasons it does not have or look for yet.
            if m.kind == "show", m.lib != nil { body.seasons = askableSeasons(m).map(\.number) }
            let _: AskAnswer = try await c.post("/asks", body: body)
            await load()
        } catch {
            actionError = "Could not ask for \(m.name): \(error.localizedDescription)"
        }
    }

    /// Takes my ask back, the same way as the Requests page: a waiting ask through /asks/remove, any other by id.
    private func removeAsk(_ a: AskBrief) async {
        guard let c = app.client, let id = a.id else { return }
        asking = true
        defer { asking = false }
        do {
            if a.state == "asked" {
                try await c.post("/asks/remove", body: RemoveAsksBody(ids: [id]))
            } else {
                try await c.delete("/asks/\(id)")
            }
            await load()
        } catch {
            actionError = "Could not take the ask back: \(error.localizedDescription)"
        }
    }

    /// "Asked", plus where the ask is: waiting for approval, approved, downloading.
    private func askedLabel(_ a: AskBrief) -> String {
        if let d = downloads.first {
            var p = ["Downloading", String(format: "%.0f%%", (d.progress ?? 0) * 100)]
            if let eta = d.eta { p.append("\(Fmt.duration(eta)) left") }
            if d.state != "downloading" { p[0] = d.label ?? "Waiting" }
            return p.joined(separator: " · ")
        }
        let s = a.state_label ?? a.state?.capitalized ?? ""
        return s.isEmpty ? "Asked" : "Asked · \(s)"
    }

    private func canAsk(_ m: Model) -> Bool {
        guard m.tmdb != nil, m.meta?.never_add != true else { return false }
        if let a = m.ask, a.mine == true, a.state == "asked" || a.state == "approved" { return false }
        // A movie can be asked for until it is on disk (also when it is wanted in the library without an ask).
        if m.kind == "movie" { return m.lib?.hasFiles != true }
        // A show in the library: only while a season is neither there nor already being looked for.
        return m.lib == nil || !askableSeasons(m).isEmpty
    }

    private func playLabel(_ t: JFItem, _ m: Model) -> String {
        let verb = t.resumeSeconds != nil ? "Resume" : "Play"
        var label = verb
        if t.isEpisode, let s = t.ParentIndexNumber, let e = t.IndexNumber { label += " S\(s)E\(e)" }
        if let r = t.resumeSeconds { label += " · \(Fmt.clock(r))" }
        return label
    }

    /// Plays a Jellyfin item in the built-in player; `resume` starts at the saved position.
    private func play(_ it: JFItem, resume: Bool) async {
        guard let j = app.jellyfinClient else { showConnect = true; return }
        starting = true
        defer { starting = false }
        do {
            // Re-read the item so the resume point is current (it may have changed in another app).
            let fresh = (try? await j.item(it.Id)) ?? it
            if await OfflineHooks.playIfDownloaded(fresh, resume: resume, openShow: { _ in }) { return }
            try await Player.play(fresh, client: j, from: resume ? fresh.resumeSeconds : nil, openShow: { _ in })
        } catch {
            actionError = "Could not start playback: \(error.localizedDescription)"
        }
    }

    /// Plays the trailer HolyArrs already resolved (native player); otherwise opens it on YouTube.
    private func playTrailer(_ m: Model, key: String) async {
        if let c = app.client, let tmdb = m.tmdb,
           let t: TrailerStream = try? await c.get("/trailer/\(m.kind)/\(tmdb.q)"),
           let s = t.url, let u = URL(string: s) {
            Player.play(url: u, title: m.name, subtitle: "Trailer")
            return
        }
        openTrailerExternally(key)
    }

    private func openTrailerExternally(_ key: String) {
        #if os(tvOS)
        // The YouTube app on tvOS answers youtube://watch/<id>; there is no web browser.
        guard let app = URL(string: "youtube://watch/\(key)") else { return }
        openURL(app) { ok in
            if !ok { actionError = "Install the YouTube app to watch trailers (video \(key))." }
        }
        #else
        guard let web = URL(string: "https://www.youtube.com/watch?v=\(key)") else { return }
        openURL(web) { ok in if !ok { actionError = "Could not open the trailer." } }
        #endif
    }

    // MARK: Status

    /// Status as short pills in the billboard: what is on disk, the file's traits, downloads, asks and progress.
    private func pills(_ m: Model) -> [String] {
        var out: [String] = []
        if let lib = m.lib {
            if lib.kind == "show", let sh = lib.show, let i = sh.in_library, let e = sh.episodes {
                out.append(i == 0 ? "Not downloaded yet" : i >= e ? "All \(e) episodes" : "\(i) of \(e) episodes")
            } else if lib.hasFiles {
                out.append("In library")
            } else if downloads.isEmpty {
                out.append(lib.slots?.first?.state_label ?? "Wanted")
            }
            if lib.isDownloading && downloads.isEmpty { out.append("Downloading") }
            // Why there is no Ask button: HolyArrs already looks for these.
            let looking = (lib.show?.seasons ?? []).reduce(0) { n, s in
                if s.number > 0, case .looking(let missing) = lib.seasonState(s.number) { return n + missing }
                return n
            }
            if looking > 0 { out.append("Looking for \(looking) missing episode\(looking == 1 ? "" : "s")") }
        } else if m.inLibrary {
            out.append("In library")
        }
        if let fq = m.lib?.fileQuality {
            if app.quality(kind: m.kind, tmdb: m.tmdb, titleID: m.titleID) == nil { out.insert(fq.label, at: 0) }
            out += fq.detail.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        // My own movie ask already shows on the Asked button.
        if let a = m.ask, let label = a.state_label ?? a.state, m.lib?.hasFiles != true, myMovieAsk(m) == nil {
            out.append("Asked · \(label)")
        }
        if let s = m.tracks.short { out.append(s) }
        if m.kind == "movie", let p = m.jf?.progress {
            out.append("\(Int(p * 100))% watched")
        }
        return out
    }

    /// Polls the Downloads list for this title: every 4 seconds while something downloads, once otherwise.
    private func watchDownloads() async {
        guard let c = app.client else { return }
        while !Task.isCancelled {
            guard let m = state.value, let lib = m.lib, !(lib.kind == "movie" && lib.hasFiles) || lib.isDownloading || betterFound > 0 else {
                downloads = []
                return
            }
            let had = !downloads.isEmpty
            if let a: DownloadsAnswer = try? await c.get("/downloads/view?limit=200") {
                downloads = (a.downloads ?? []).filter { $0.title_id == lib.id && !$0.isDone }
            }
            if had && downloads.isEmpty {
                // Finished: reload so Play shows up.
                await load()
                return
            }
            if downloads.isEmpty {
                // My ask is waiting for a download to start: look again now and then.
                guard myMovieAsk(m) != nil else { return }
                try? await Task.sleep(for: .seconds(15))
                continue
            }
            try? await Task.sleep(for: .seconds(4))
        }
    }

    // MARK: Load

    private func load() async {
        guard let c = app.client else { return }
        do {
            var kind: String
            var tmdb: String?
            var lib: LibraryTitle?
            var series: JFItem?
            switch source {
            case let .jellyfinSeries(id):
                guard let j = app.jellyfinClient else { throw APIError.transport("Connect Jellyfin to open this show.") }
                series = try await j.item(id)
                kind = "show"
                tmdb = series?.ProviderIds?["Tmdb"]
            case let .tmdb(k, id):
                kind = k
                tmdb = id
            case let .library(id):
                let t: LibraryTitle = try await c.get("/titles/\(id)")
                lib = t
                kind = t.kind ?? "movie"
                tmdb = t.ids?.tmdb?.value
            }
            var meta: TitleMeta?
            if let tmdb {
                do {
                    meta = try await c.get("/metadata/\(kind)/\(tmdb.q)")
                } catch let e as APIError where e.status == 404 {
                    meta = nil
                }
            }
            if lib == nil, let id = meta?.title_id {
                lib = try? await c.get("/titles/\(id)")
            }
            var model = Model(kind: kind, tmdb: tmdb, meta: meta, lib: lib, jf: series)
            state = .loaded(model)
            if app.debugOpenAsk { app.debugOpenAsk = false; showAsk = true }
            if let j = app.jellyfinClient {
                let id: String?
                if let series { id = series.Id }
                else { id = await j.itemID(kind: kind, tmdb: tmdb, tvdb: lib?.ids?.tvdb?.value) }
                if let id {
                    if model.jf == nil { model.jf = try? await j.item(id) }
                    if kind == "show" {
                        model.nextUp = (try? await j.nextUp(series: id, limit: 1))?.first
                        model.jfEpisodes = (try? await j.episodes(series: id)) ?? []
                    }
                    model.tracks = TrackSummary(kind == "show" ? model.jfEpisodes : [model.jf].compactMap { $0 })
                }
                model.jellyfinAsked = true
                state = .loaded(model)
            }
            if lib?.hasFiles == true, let l: AskLimit = try? await c.get("/asks/limit") {
                extraQualities = ((kind == "show" ? l.qualities?.show : l.qualities?.movie) ?? []).filter { $0.extra == true || $0.id == "4k" }
            }
            #if DEBUG
            if app.debugAutoPlay > 0, let t = model.playTarget {
                Player.debugAutoClose = app.debugAutoPlay
                app.debugAutoPlay = 0
                Task { await play(t, resume: true) }
            }
            #endif
            if let lib, lib.hasFiles {
                model.swiftfin = await swiftfinURL(titleID: lib.id)
                state = .loaded(model)
            }
        } catch is CancellationError {
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// A Swiftfin deep link when the title is on Jellyfin and we know the Jellyfin user (from our own Jellyfin
    /// login, or for owners from `/users/media-accounts`). Both HolyArrs routes need manage_library or owner.
    private func swiftfinURL(titleID: Int) async -> URL? {
        guard let c = app.client, app.me?.can("manage_library") == true else { return nil }
        guard let links: WatchLinks = try? await c.get("/media-servers/watch-links?title=\(titleID)") else { return nil }
        guard let link = links.links?.first(where: { $0.kind == "jellyfin" }), let u = link.url,
              let ids = SwiftfinLink.ids(fromWatchURL: u) else { return nil }
        var userID = app.jellyfin?.userID
        if userID == nil, app.me?.isOwner == true, let me = app.me,
           let accts: MediaAccounts = try? await c.get("/users/media-accounts") {
            userID = accts.servers?.filter { $0.kind == "jellyfin" }
                .flatMap { $0.accounts ?? [] }
                .first { $0.taken_by == me.id }?.id
        }
        guard let userID else { return nil }
        return SwiftfinLink.url(server: ids.server, user: userID, item: ids.item)
    }
}

private struct IdentifiedPerson: Identifiable {
    let p: TitleMeta.Person
    var id: String { p.identity }
}

/// Seasons of a show with library counts, and the chosen season's episodes.
struct SeasonsSection: View {
    @Environment(AppModel.self) private var app
    let tmdb: String?
    let seasons: [TitleMeta.Season]
    let library: [LibraryTitle.ShowInfo.Season]
    var jfEpisodes: [JFItem] = []
    /// The Jellyfin series (saved with downloaded episodes).
    var series: JFItem? = nil
    /// The show's poster, for episodes without a picture.
    var poster: String? = nil
    /// Marks an episode as watched, or not watched when it is.
    var mark: ((JFItem) -> Void)? = nil
    var play: ((JFItem) -> Void)? = nil
    @State private var selected: Int?
    @State private var episodes: [SeasonEpisodes.Episode] = []
    @State private var loading = false

    var body: some View {
        if !seasons.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(text: "Seasons")
                PageScrollView(.horizontal) {
                    HStack(spacing: Metrics.cardSpacing / 2) {
                        ForEach(seasons) { s in
                            Button {
                                selected = s.number
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(s.name ?? "Season \(s.number)").font(.xHeadline)
                                    Text(seasonLine(s)).font(.xCaption).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 20).padding(.vertical, 14)
                                .background(selected == s.number ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .rowButton()
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .scrollClipDisabled()
                #endif

                OfflineSeasonButton(episodes: jfEpisodes.filter { $0.ParentIndexNumber == selected }, series: series)
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    let rows = episodes.isEmpty ? jellyfinEpisodeRows : episodes
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(rows) { e in
                            let jf = jfEpisodes.first { $0.ParentIndexNumber == selected && $0.IndexNumber == e.number }
                            HStack(spacing: 12) {
                                EpisodeRow(e: e, jf: jf, seasonPoster: seasonPoster, showPoster: poster, mark: mark, play: play)
                                OfflineEpisodeButton(item: jf, series: series)
                            }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                }
            }
            .task(id: selected) { await loadEpisodes() }
            .onAppear { if selected == nil { selected = seasons.first?.number } }
        }
    }

    private func seasonLine(_ s: TitleMeta.Season) -> String {
        if let l = library.first(where: { $0.number == s.number }) {
            var p = ["\(l.in_library ?? 0)/\(l.episodes ?? s.episode_count ?? 0) in library"]
            if let d = l.downloading, d > 0 { p.append("\(d) downloading") }
            if l.keep_up_to_date == false { p.append("not wanted") }
            return p.joined(separator: " · ")
        }
        var p: [String] = []
        if let n = s.episode_count { p.append("\(n) episodes") }
        if let y = s.year { p.append(String(y)) }
        return p.joined(separator: " · ")
    }

    /// The selected season's poster in Jellyfin (HolyArrs has none for seasons).
    private var seasonPoster: String? {
        guard let j = app.jellyfinClient, let id = jfEpisodes.first(where: { $0.ParentIndexNumber == selected && $0.SeasonId != nil })?.SeasonId else { return nil }
        return j.posterURL(itemID: id)
    }

    private var jellyfinEpisodeRows: [SeasonEpisodes.Episode] {
        jfEpisodes.filter { $0.ParentIndexNumber == selected }.compactMap { item in
            guard let number = item.IndexNumber else { return nil }
            return SeasonEpisodes.Episode(number: number, name: item.Name, overview: item.Overview)
        }
    }

    private func loadEpisodes() async {
        guard let n = selected, let tmdb, let c = app.client else { return }
        loading = true
        defer { loading = false }
        episodes = (try? await c.get("/metadata/show/\(tmdb.q)/seasons/\(n)", as: SeasonEpisodes.self))?.episodes ?? []
    }
}

struct EpisodeRow: View {
    @Environment(AppModel.self) private var app
    let e: SeasonEpisodes.Episode
    var jf: JFItem? = nil
    var seasonPoster: String? = nil
    var showPoster: String? = nil
    var mark: ((JFItem) -> Void)? = nil
    var play: ((JFItem) -> Void)? = nil

    var body: some View {
        if let jf, let play {
            Button { play(jf) } label: { content.padding(14) }
                .rowButton(corner: 18)
                #if os(visionOS)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                #endif
                .contextMenu {
                    if let mark {
                        let seen = jf.UserData?.Played == true
                        Button { mark(jf) } label: { Label(seen ? "Mark as not watched" : "Mark as watched", systemImage: seen ? "eye.slash" : "eye") }
                    }
                }
        } else {
            content
                .panel(corner: 18, padding: 14)
                #if os(tvOS)
                .focusable()
                #endif
        }
    }

    // MARK: Picture and facts

    /// The episode's own picture (TMDB's, else Jellyfin's), else the season's or the show's poster.
    private var still: String? {
        if let s = e.still, !s.isEmpty { return s }
        guard let jf, jf.ImageTags?["Primary"] != nil else { return nil }
        return app.jellyfinClient?.wideImage(jf)
    }

    @ViewBuilder
    private var picture: some View {
        if let still {
            RemoteImage(path: still)
        } else if let p = seasonPoster ?? showPoster {
            // A poster is upright: show all of it, over a blurred copy that fills the wide frame.
            ZStack {
                RemoteImage(path: p, sharp: false, fallback: showPoster).blur(radius: 18).opacity(0.6)
                RemoteImage(path: p, contentMode: .fit, sharp: false, fallback: showPoster)
            }
        } else {
            RemoteImage(path: nil)
        }
    }

    private var airDate: Date? { e.air_day.flatMap { HADate.parse($0) } }

    /// Not aired yet: a later day than today, or no day at all while nothing else is known about it.
    private var upcoming: Bool {
        guard jf == nil else { return false }
        guard let d = airDate else { return (e.still ?? "").isEmpty && (e.overview ?? "").isEmpty }
        return Calendar.current.startOfDay(for: d) > Calendar.current.startOfDay(for: .now)
    }

    private var airLine: String? {
        guard let d = airDate else { return upcoming ? "Air date not announced" : nil }
        let day = d.formatted(date: .abbreviated, time: .omitted)
        guard upcoming else { return day }
        let n = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now), to: Calendar.current.startOfDay(for: d)).day ?? 0
        return "Airs \(day)" + (n == 1 ? " (tomorrow)" : n < 60 ? " (in \(n) days)" : "")
    }

    /// "3. The Letter", or just "Episode 3" while it has no name of its own.
    private var heading: String {
        let plain = "Episode \(e.number)"
        guard let n = e.name, !n.isEmpty, n != plain else { return plain }
        return "\(e.number). \(n)"
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 20) {
            ZStack(alignment: .bottomLeading) {
                picture
                if upcoming {
                    Text("Not out yet")
                        .font(.xCaption2.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.75), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                }
                if jf != nil {
                    Image(systemName: "play.circle.fill")
                        .font(.xLargeTitle)
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let p = jf?.progress {
                    GeometryReader { g in
                        Capsule().fill(.white.opacity(0.3)).frame(height: 5)
                            .overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: g.size.width * p, height: 5) }
                    }
                    .frame(height: 5)
                    .padding(8)
                }
            }
            .frame(width: Metrics.isPhone ? 130 : 220, height: Metrics.isPhone ? 73 : 124)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(heading).font(.xHeadline)
                    if jf?.UserData?.Played == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                Text([airLine, Fmt.runtime(e.runtime), jf == nil ? nil : "On Jellyfin", jf.flatMap { TrackSummary([$0]).short }].compactMap { $0 }.joined(separator: " · "))
                    .font(.xCaption).foregroundStyle(.secondary)
                if let o = e.overview, !o.isEmpty {
                    Text(o).font(.xCallout).lineLimit(3).foregroundStyle(.secondary)
                } else if upcoming {
                    Text("No description yet. It usually comes closer to the air date.").font(.xCallout).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Asked button's label: a check mark and the ask's status, with a thin progress bar while it downloads.
private struct AskedLabel: View {
    let text: String
    let progress: Double?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark")
            VStack(alignment: .leading, spacing: 6) {
                Text(text).lineLimit(1)
                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(.green)
                        .frame(width: 220)
                }
            }
        }
    }
}
