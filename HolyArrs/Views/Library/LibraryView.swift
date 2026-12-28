import SwiftUI

/// Build the shelves once per refresh. The catalog keeps every entry, including pending downloads.
private struct LibraryContent {
    struct Row: Identifiable {
        let id: String
        let titles: [LibraryTitle]
    }

    let titles: [LibraryTitle]
    let rows: [Row]
    let genres: [String]

    init(_ all: [LibraryTitle]) {
        let media = all.filter { $0.kind == "movie" || $0.kind == "show" }
        titles = media
        genres = Set(media.flatMap { $0.genres?.names ?? [] }.filter { !$0.isEmpty }).sorted()
        let available = media.filter(\.hasFiles)
        let recent = available.sorted { ($0.added_at ?? "") > ($1.added_at ?? "") }
        let rated = available.sorted { ($0.weightedRating ?? 0) > ($1.weightedRating ?? 0) }
        var shelves: [Row] = []
        var used = Set<Int>()
        func add(_ title: String, _ candidates: [LibraryTitle], limit: Int = 12) {
            let picks = Array(candidates.lazy.filter { !used.contains($0.id) }.prefix(limit))
            guard picks.count >= 4 || (shelves.isEmpty && !picks.isEmpty) else { return }
            shelves.append(Row(id: title, titles: picks))
            used.formUnion(picks.map(\.id))
        }
        add("Recently added", recent, limit: 10)
        add("Top rated movies", rated.filter { $0.kind == "movie" && $0.weightedRating != nil })
        add("Series to explore", rated.filter { $0.kind == "show" })
        add("Under 100 minutes", rated.filter { $0.kind == "movie" && (1..<100).contains($0.runtime_minutes ?? 0) })
        // Use the most represented genres so a title never fills several rows.
        var counts: [String: Int] = [:]
        for item in rated {
            for genre in item.genres?.names ?? [] { counts[genre, default: 0] += 1 }
        }
        let bySize = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        for (genre, _) in bySize {
            add(genre, rated.filter { $0.genres?.names.contains(genre) == true })
            if shelves.count == 10 { break }
        }
        rows = shelves
    }
}

private extension LibraryTitle {
    var spotlight: BillboardContent {
        let facts = [year.map(String.init), kind == "show" ? "Series" : Fmt.runtime(runtime_minutes),
                     HeroSlide.stars(imdb_rating ?? score)] + (genres?.names ?? []).prefix(2).map(Optional.some)
        return BillboardContent(kind: kind, tmdb: ids?.tmdb?.value, titleID: id, name: name ?? "",
                                logo: logo, backdrop: backdrop ?? poster, meta: facts.compactMap { $0 },
                                overview: overview, route: .libraryTitle(id))
    }
}

struct LibraryView: View {
    @Environment(\.openEpisodeShow) private var openEpisodeShow
    @Environment(AppModel.self) private var app
    @State private var library: Loadable<LibraryContent> = .loading
    @State private var resume: [JFItem] = []
    @State private var nextUp: [JFItem] = []
    @State private var showConnect = false
    @State private var actionError: String?
    @State private var selected: BillboardContent?

    var body: some View {
        LoadView(state: library, retry: loadTitles) { data in
            let feature = selected ?? data.rows.first?.titles.first?.spotlight ?? data.titles.first?.spotlight
            #if os(tvOS)
            GeometryReader { bounds in
                ZStack(alignment: .topLeading) {
                    if let feature {
                        backdrop(feature).frame(height: bounds.size.height * 0.86)
                    }
                    VStack(alignment: .leading, spacing: 26) {
                        if let feature {
                            summary(feature)
                                .frame(height: bounds.size.height * 0.30, alignment: .bottomLeading)
                        }
                        PageScrollView { shelves(data) }
                    }
                    .padding(.top, bounds.size.height * 0.125)
                }
            }
            .ignoresSafeArea()
            .scrollEdgeEffectHidden(true, for: .top)
            #else
            PageScrollView {
                VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    if let feature {
                        NavigationLink(value: feature.route ?? .popular) {
                            ZStack(alignment: .bottomLeading) {
                                backdrop(feature)
                                summary(feature).padding(.bottom, 20)
                            }
                            .frame(height: Metrics.isPhone ? 330 : 420)
                        }
                        .buttonStyle(.plain)
                        .disabled(feature.route == nil)
                    }
                    shelves(data)
                }
            }
            .refreshable { await loadTitles(); await loadJellyfin() }
            #endif
        }
        .task { await loadTitles() }
        .task(id: app.jellyfin?.userID) { await loadJellyfin() }
        .sheet(isPresented: $showConnect) {
            JellyfinConnectSheet {
                showConnect = false
                Task { await loadJellyfin() }
            }
        }
    }

    private func backdrop(_ item: BillboardContent) -> some View {
        ZStack {
            RemoteImage(path: item.backdrop, placeholder: false)
                .id(item.backdrop)
                .transition(.opacity)
            LinearGradient(colors: [.black.opacity(0.9), .black.opacity(0.5), .clear],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.36), .init(color: .black.opacity(0.75), location: 0.78),
                                   .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeOut(duration: 0.22), value: item.backdrop)
        .allowsHitTesting(false)
    }

    private func summary(_ item: BillboardContent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let logo = item.logo {
                RemoteImage(path: logo, contentMode: .fit, placeholder: false)
                    .frame(width: Metrics.isPhone ? 210 : 410, height: Metrics.isPhone ? 76 : 112)
            } else {
                Text(item.name).font(.xLargeTitle.bold()).lineLimit(2)
            }
            if !item.meta.isEmpty {
                Text(item.meta.joined(separator: "  ·  ")).font(.xCallout.weight(.semibold)).lineLimit(1)
            }
            if let headline = item.headline, !headline.isEmpty {
                Text(headline).font(.xHeadline).lineLimit(1)
            }
            if let overview = item.overview {
                Text(overview).font(.xCallout).foregroundStyle(.white.opacity(0.88)).lineLimit(2)
            }
        }
        .frame(maxWidth: 850, alignment: .leading)
        .foregroundStyle(.white)
        .shadow(radius: 6)
        .padding(.horizontal, Metrics.gutter)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.name)
    }

    private func shelves(_ data: LibraryContent) -> some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            ActionErrorBanner(message: $actionError)
            if let j = app.jellyfinClient {
                watching("Continue watching", resume, j)
                watching("Next up", nextUp, j)
            }
            ForEach(data.rows) { row in
                Shelf(title: row.id, items: row.titles) { title in
                    TileCard(title: title.name ?? "", line: title.year.map(String.init),
                             art: title.backdrop ?? title.poster, logo: title.logo, route: .libraryTitle(title.id),
                             kind: title.kind, tmdb: title.ids?.tmdb?.value, titleID: title.id,
                             onFocusChange: { if $0 { selected = title.spotlight } }, inLibrary: true)
                }
            }
            if data.rows.isEmpty && resume.isEmpty && nextUp.isEmpty {
                EmptyNote(title: "Nothing ready to watch", systemImage: "film", detail: "Open the catalog to see pending titles.")
            }
            HStack(spacing: 20) {
                NavigationLink {
                    LibraryCatalog(data: data, kind: .all)
                } label: {
                    Label("Full catalog", systemImage: "square.grid.2x2")
                }
                if app.jellyfinClient == nil {
                    Button { showConnect = true } label: {
                        Label("Connect Jellyfin", systemImage: "play.circle")
                    }
                }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, Metrics.gutter)
            OfflineLibraryLink()
        }
        .padding(.bottom, 60)
    }

    private func watching(_ title: String, _ items: [JFItem], _ client: JellyfinClient) -> some View {
        JellyfinShelf(title: title, items: items, client: client,
                      play: { it in Task { await play(it, resume: true) } },
                      marked: { Task { await loadJellyfin() } },
                      onFocus: { it in selected = HeroSlide(watching: it, of: it, client: client).content })
    }

    private func loadTitles() async {
        guard let c = app.client else { return }
        struct Answer: Decodable { var titles: [LibraryTitle]? }
        do {
            let a: Answer = try await c.get("/titles")
            library = .loaded(LibraryContent(a.titles ?? []))
        } catch is CancellationError {
        } catch {
            if library.value == nil { library = .failed(error.localizedDescription) }
        }
    }

    private func loadJellyfin() async {
        guard let j = app.jellyfinClient else { resume = []; nextUp = []; return }
        async let r = try? j.resume()
        async let n = try? j.nextUp()
        resume = await r ?? []
        let watching = Set(resume.compactMap(\.SeriesId))
        nextUp = (await n ?? []).filter { !watching.contains($0.SeriesId ?? $0.Id) }
    }

    private func play(_ it: JFItem, resume: Bool) async {
        guard let j = app.jellyfinClient else { return }
        do {
            let fresh = (try? await j.item(it.Id)) ?? it
            if await OfflineHooks.playIfDownloaded(fresh, resume: resume, openShow: openEpisodeShow) { return }
            try await Player.play(fresh, client: j, from: resume ? fresh.resumeSeconds : nil, openShow: openEpisodeShow)
        } catch {
            actionError = "Could not start playback: \(error.localizedDescription)"
        }
    }
}

/// The full catalog lives one step away from the shelves. Its filters survive opening a title.
private struct LibraryCatalog: View {
    @Environment(AppModel.self) private var app
    let data: LibraryContent
    @State var kind: MediaFilter
    @State private var genre = ""
    @State private var sort: Sort = .added
    @State private var filter = ""

    private enum Sort: String, CaseIterable, Identifiable {
        case added = "Recently added", name = "Name", year = "Newest first", rating = "Top rated"
        var id: String { rawValue }
    }

    var body: some View {
        DiscoveryPage {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                controls
                let shown = visible(data.titles)
                if shown.isEmpty {
                    VStack(spacing: 16) {
                        EmptyNote(title: "No matching titles", systemImage: "film",
                                  detail: "Try another title, cast member or genre.")
                        if kind != .all || !filter.isEmpty || !genre.isEmpty {
                            Button("Clear filters") { kind = .all; filter = ""; genre = "" }
                        }
                    }
                } else {
                    Text("\(shown.count) \(shown.count == 1 ? "title" : "titles")")
                        .font(.xCaption).foregroundStyle(.secondary).padding(.horizontal, Metrics.gutter)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.posterWidth), spacing: Metrics.cardSpacing, alignment: .top)], spacing: Metrics.cardSpacing) {
                    ForEach(shown) { t in
                        PosterCard(title: t.name ?? "", subtitle: subtitle(t), image: t.poster ?? app.posterFallback(kind: t.kind, tmdb: t.ids?.tmdb?.value, titleID: t.id) ?? t.backdrop, route: .libraryTitle(t.id),
                                   kind: t.kind, tmdb: t.ids?.tmdb?.value, titleID: t.id, backdrop: t.backdrop, focusID: "library:\(t.id)")
                            .id("library:\(t.id)")
                    }
                }
                .padding(.horizontal, Metrics.gutter)
            }
            .padding(.vertical, 24)
        }
        .navigationTitle("Library")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            if Metrics.isPhone {
                MediaFilterPicker(selection: $kind)
                menus
            } else {
                HStack(spacing: 24) {
                    MediaFilterPicker(selection: $kind).frame(maxWidth: 640)
                    menus
                }
            }
            TextField("Filter by title or cast", text: $filter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #if os(iOS)
                .textFieldStyle(.roundedBorder)
                #endif
                .frame(maxWidth: 640)
        }
        .padding(.horizontal, Metrics.gutter)
    }


    private var menus: some View {
        HStack(spacing: 16) {
            if !data.genres.isEmpty {
                Menu {
                    Button("All genres") { genre = "" }
                    ForEach(data.genres, id: \.self) { name in
                        Button(name) { genre = name }
                    }
                } label: {
                    Label(genre.isEmpty ? "All genres" : genre, systemImage: "line.3.horizontal.decrease")
                }
            }
            Menu {
                ForEach(Sort.allCases) { order in
                    Button(order.rawValue) { sort = order }
                }
            } label: {
                Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
            }
        }
        .lineLimit(1)
        .font(.xCallout)
        #if os(tvOS)
        .tint(nil)
        #endif
    }

    private func visible(_ all: [LibraryTitle]) -> [LibraryTitle] {
        let f = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = all.filter { title in
            guard title.kind == "movie" || title.kind == "show",
                  kind == .all || title.kind == (kind == .movies ? "movie" : "show"),
                  genre.isEmpty || title.genres?.names.contains(genre) == true else { return false }
            return f.isEmpty || title.name?.localizedStandardContains(f) == true ||
                title.people?.contains(where: { $0.localizedStandardContains(f) }) == true
        }
        switch sort {
        case .added: return list.sorted { ($0.added_at ?? "") > ($1.added_at ?? "") }
        case .name: return list.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "") == .orderedAscending }
        case .rating: return list.sorted { ($0.weightedRating ?? 0) > ($1.weightedRating ?? 0) }
        case .year: return list.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        }
    }

    private func subtitle(_ t: LibraryTitle) -> String? {
        if kind == .all {
            return [t.year.map(String.init), t.kind == "show" ? "Show" : "Movie"].compactMap { $0 }.joined(separator: " · ")
        }
        if t.kind == "show", let s = t.show {
            if let i = s.in_library, let e = s.episodes { return "\(i)/\(e) episodes" }
        }
        return t.year.map(String.init)
    }
}
