import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var results: Results?
    @State private var popularPeople: [PersonSummary] = []
    @State private var retry = 0

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private struct Request: Equatable { let term: String; let retry: Int }

    private struct Results {
        let term: String
        let titles: [MediaItem]
        let people: [PersonSummary]
        let unavailable: [String]

        var peopleFirst: Bool {
            titles.isEmpty || people.contains { person in
                guard let name = person.name else { return false }
                return name.localizedCaseInsensitiveCompare(term) == .orderedSame ||
                    (term.count >= 3 && name.localizedStandardContains(term) &&
                     !titles.contains { $0.displayName.localizedStandardContains(term) })
            }
        }
    }

    var body: some View {
        DiscoveryPage {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                if term.isEmpty {
                    PeopleShelf(title: "Popular people", people: popularPeople)
                    if popularPeople.isEmpty {
                        EmptyNote(title: "Search movies, shows and people", systemImage: "magnifyingglass")
                    }
                } else if let results, results.term == term {
                    content(results)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                }
            }
            .padding(.vertical, 20)
        }
        .id(term)
        .searchable(text: $query, prompt: "Movies, shows, people")
        .task(id: Request(term: term, retry: retry)) { await search(term) }
        .task { await loadPopularPeople() }
        .onAppear {
            if let q = app.debugQuery, !q.isEmpty { app.debugQuery = nil; query = q }
        }
    }

    @ViewBuilder private func content(_ result: Results) -> some View {
        if !result.unavailable.isEmpty {
            HStack {
                Text("Couldn’t search \(result.unavailable.formatted(.list(type: .and))).")
                    .font(.xCallout).foregroundStyle(.secondary)
                Spacer()
                Button("Try again") { results = nil; retry += 1 }
            }
            .padding(.horizontal, Metrics.gutter)
        }
        if result.peopleFirst { PeopleShelf(title: "People", people: result.people) }
        if !result.titles.isEmpty {
            PosterGrid(items: result.titles, showKind: true)
        }
        if !result.peopleFirst { PeopleShelf(title: "People", people: result.people) }
        if result.titles.isEmpty && result.people.isEmpty && result.unavailable.isEmpty {
            EmptyNote(title: "No results for “\(result.term)”", systemImage: "magnifyingglass",
                      detail: "Try a shorter title or a different spelling.")
        }
    }

    private func search(_ q: String) async {
        // Keep the exact grid when popping a title. A fresh lookup can reorder or replace focused links.
        guard results?.term != q else { return }
        results = nil
        guard !q.isEmpty, let c = app.client else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        async let lib: LibrarySearchAnswer? = try? c.get("/search?q=\(q.q)")
        async let movies: MovieLookup? = try? c.get("/titles/lookup?term=\(q.q)")
        async let shows: ShowLookup? = try? c.get("/shows/lookup?term=\(q.q)")
        async let people: PeopleAnswer? = try? c.get("/people/search?q=\(q.q)")
        let (library, films, series, persons) = await (lib, movies, shows, people)
        guard !Task.isCancelled, q == term else { return }
        var unavailable = [String]()
        if library == nil { unavailable.append("your library") }
        if films == nil { unavailable.append("movies") }
        if series == nil { unavailable.append("shows") }
        if persons == nil { unavailable.append("people") }
        results = Results(term: q,
                          titles: Self.mixed(q, library?.titles ?? [], films?.movies ?? [], series?.shows ?? []),
                          people: persons?.people ?? [], unavailable: unavailable)
    }

    /// Interleave equally ranked hits. A movie and a show can have the same numeric TMDB id.
    static func mixed(_ term: String, _ library: [LibraryTitle], _ movies: [MediaItem], _ shows: [MediaItem]) -> [MediaItem] {
        var items = library.filter { $0.kind == "movie" || $0.kind == "show" }.map { t in
            MediaItem(ids: t.ids, kind: t.kind, name: t.name, year: t.year, poster: t.poster,
                      backdrop: t.backdrop, in_library: true, title_id: t.id)
        }
        for i in 0..<max(movies.count, shows.count) {
            if i < movies.count { items.append(movies[i].withKind("movie")) }
            if i < shows.count { items.append(shows[i].withKind("show")) }
        }
        var seen = Set<String>()
        func rank(_ item: MediaItem) -> Int {
            let name = item.displayName
            if name.localizedCaseInsensitiveCompare(term) == .orderedSame { return 0 }
            if name.localizedStandardRange(of: term)?.lowerBound == name.startIndex { return 1 }
            return name.localizedStandardContains(term) ? 2 : 3
        }
        return items.filter { item in
            guard item.route != nil else { return false }
            let key = item.tmdbID.map { "\(item.kind ?? ""):\($0)" } ?? item.id
            return seen.insert(key).inserted
        }.sorted { rank($0) < rank($1) }
    }

    private func loadPopularPeople() async {
        guard popularPeople.isEmpty, let c = app.client else { return }
        popularPeople = (try? await c.get("/people/popular", as: PeopleAnswer.self))?.people ?? []
    }
}

struct PeopleShelf: View {
    let title: String
    let people: [PersonSummary]
    var body: some View {
        Shelf(title: title, items: people) { p in
            PersonCard(name: p.name ?? "", detail: p.department, image: p.profile, id: p.id.value)
                .id("person:\(p.id.value)")
        }
    }
}
