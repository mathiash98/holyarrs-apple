import Foundation
#if os(tvOS)
import BackgroundTasks
import TVServices
#endif

/// Keeps the Apple TV home screen's list equal to the Featured row. Does nothing on other devices.
enum TopShelf {
    static func publish(_ slides: [HeroSlide], client: APIClient) {
        #if os(tvOS)
        let items = slides.compactMap { s -> TopShelfList.Item? in
            guard let open = s.route.flatMap({ AppLink.open($0).url }), let picture = picture(s.content.backdrop, client: client) else { return nil }
            let facts = (s.label == "Keep watching" ? [s.content.headline ?? ""] : []) + s.content.meta
            return .init(id: s.id, title: s.name, context: s.label, summary: s.content.overview,
                         facts: facts.filter { !$0.isEmpty }.joined(separator: "  ·  "),
                         logo: Self.picture(s.content.logo, client: client)?.absoluteString, picture: picture.absoluteString,
                         open: open, play: s.playID.flatMap { AppLink.play($0).url })
        }
        let list = TopShelfList(items: items)
        guard !items.isEmpty, list != TopShelfList.load(), list.save() else { return }
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }

    #if os(tvOS)
    /// Also in project.yml, under BGTaskSchedulerPermittedIdentifiers.
    static let refreshID = "holyarrs.topshelf.refresh"

    /// Asks for a background refresh in two hours. The system never does it earlier, but may be later.
    static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshID)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        try? BGTaskScheduler.shared.submit(r)
    }
    #endif

    /// Signed out, or another person signed in.
    static func clear() {
        #if os(tvOS)
        TopShelfList.clear()
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }

    /// The picture for a 4K screen, at an address that needs no sign-in: the home screen loads it by itself.
    private static func picture(_ path: String?, client: APIClient) -> URL? {
        guard var url = client.imageURL(path) else { return nil }
        if url.host() == client.baseURL.host(), url.port == client.baseURL.port {
            // HolyArrs' own artwork asks for a sign-in; its TMDB pictures are also at TMDB.
            guard url.path().contains("/artwork/tmdb/"), let tmdb = URL(string: "https://image.tmdb.org/t/p/w1280/" + url.lastPathComponent) else { return nil }
            url = tmdb
        }
        return ArtworkSize.url(url, step: 3840) ?? url
    }
}
