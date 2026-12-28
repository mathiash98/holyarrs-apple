import SwiftUI

struct PersonView: View {
    @Environment(AppModel.self) private var app
    let id: String
    @State private var state: Loadable<PersonAnswer> = .loading
    @State private var movies: [MediaItem] = []
    @State private var page = 1
    @State private var totalPages = 1
    @State private var section = Section.movies
    @State private var loadingMore = false
    @State private var pageError: String?
    @State private var firstNewID: String?
    @State private var showBio = false

    private enum Section: String, CaseIterable {
        case movies = "Movies", library = "In library", known = "Known for", soon = "Upcoming"
    }

    var body: some View {
        LoadView(state: state, retry: load) { p in
            DiscoveryPage(firstNewID: firstNewID) {
                VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    header(p)
                    let sections = Section.allCases.filter { $0 == .movies || !items($0, p).isEmpty }
                    if sections.count > 1 {
                        BrowsePicker(title: "Filmography", options: sections, selection: $section, label: { $0.rawValue })
                            .frame(maxWidth: 1100)
                            .padding(.horizontal, Metrics.gutter)
                    }
                    let credits = items(section, p)
                    if !credits.isEmpty {
                        PosterGrid(items: credits, defaultKind: "movie", showCharacter: true)
                    } else {
                        EmptyNote(title: "No movie credits available", systemImage: "film")
                    }
                    if section == .movies && page < totalPages {
                        moreButton
                    }
                    PeopleShelf(title: "Often with", people: p.often_with ?? [])
                }
                .padding(.vertical, 20)
            }
        }
        #if os(visionOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if state.value == nil { await load() } }
    }

    private func items(_ section: Section, _ p: PersonAnswer) -> [MediaItem] {
        switch section {
        case .movies: movies
        case .library: p.library ?? []
        case .known: p.known_for ?? []
        case .soon: p.coming_soon ?? []
        }
    }

    private var moreButton: some View {
        VStack(spacing: 12) {
            if let pageError { Text(pageError).font(.xCallout) }
            Button {
                guard !loadingMore else { return }
                loadingMore = true
                pageError = nil
            } label: {
                Label(loadingMore ? "Loading…" : (pageError == nil ? "More movies" : "Try again"),
                      systemImage: "chevron.down").frame(maxWidth: .infinity).padding()
            }
            .rowButton()
            // A new button at the end must not carry focus away from the new posters.
            .id(page)
        }
        .padding(.horizontal, Metrics.gutter)
        .task(id: loadingMore) { if loadingMore { await loadMore() } }
        .onDisappear { loadingMore = false }
    }

    private func header(_ p: PersonAnswer) -> some View {
        let size: CGFloat = Metrics.isPhone ? 72 : 132
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: Metrics.isPhone ? 12 : 24) {
                RemoteImage(path: p.person?.profile)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.person?.name ?? "").font(.xTitle.bold())
                    Text(detailLine(p)).font(.xCallout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let bio = p.person?.biography, !bio.isEmpty {
                    Button { showBio.toggle() } label: {
                        Label(showBio ? "Hide biography" : "Biography", systemImage: "info.circle")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
            if showBio, let bio = p.person?.biography {
                Text(bio).font(.xCallout)
            }
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func detailLine(_ p: PersonAnswer) -> String {
        var out: [String] = []
        if let d = p.person?.department { out.append(d) }
        if let count = p.stats?.films { out.append("\(count) \(count == 1 ? "movie" : "movies")") }
        if section == .movies || section == .library { out.append("Newest first") }
        if showBio {
            if let b = p.person?.birthday, let date = HADate.parse(b) { out.append("Born \(date.formatted(date: .long, time: .omitted))") }
            if let place = p.person?.birthplace { out.append(place) }
        }
        return out.joined(separator: " · ")
    }

    // Sort before pagination. The server defaults to oldest first and puts unreleased credits last.
    private func fetch(page: Int) async throws -> PersonAnswer {
        guard let c = app.client else { throw APIError.transport("Please sign in again.") }
        return try await c.get("/people/\(id.q)?sort=newest&page=\(page)")
    }

    private func load() async {
        do {
            let p = try await fetch(page: 1)
            guard !Task.isCancelled else { return }
            movies = p.movies ?? []
            page = p.page ?? 1
            totalPages = p.total_pages ?? 1
            state = .loaded(p)
        } catch {
            if !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }

    private func loadMore() async {
        defer { loadingMore = false }
        do {
            let next = page + 1
            let p = try await fetch(page: next)
            guard !Task.isCancelled else { return }
            var have = Set(movies.map(\.id))
            let additions = (p.movies ?? []).filter { have.insert($0.id).inserted }
            movies += additions
            page = next
            totalPages = p.total_pages ?? totalPages
            firstNewID = additions.first(where: { $0.withKind("movie").route != nil })?.id
        } catch {
            if !Task.isCancelled { pageError = error.localizedDescription }
        }
    }
}
