import Foundation
#if os(tvOS)
import BackgroundTasks
import TVServices
import UIKit
#endif

/// Keeps the Apple TV home screen's list equal to the Featured row. Does nothing on other devices.
enum TopShelf {
    #if os(tvOS)
    private static var task: Task<Void, Never>?
    #endif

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
        guard !items.isEmpty else { return }
        task?.cancel()
        task = Task { await save(items) }
        #endif
    }

    #if os(tvOS)
    /// Waits until the last list and its pictures are saved.
    static func finish() async { await task?.value }

    /// Draws the pictures that are missing, then hands the list over. Goes on for a moment when the app is left.
    private static func save(_ items: [TopShelfList.Item]) async {
        var more = UIBackgroundTaskIdentifier.invalid
        func end() {
            if more != .invalid { UIApplication.shared.endBackgroundTask(more) }
            more = .invalid
        }
        // The system stops an app that does not end this in time.
        more = UIApplication.shared.beginBackgroundTask(withName: "topshelf") { task?.cancel(); end() }
        defer { end() }
        var there = TopShelfList.posterNames()
        for i in items where !there.contains(Poster.key(i)) {
            let data = await Poster.make(i)
            if Task.isCancelled { return } // signed out, or a newer list
            if let data, TopShelfList.savePoster(data, Poster.key(i)) { there.insert(Poster.key(i)) }
        }
        let list = TopShelfList(items: items.map { i in var i = i; let k = Poster.key(i); i.poster = there.contains(k) ? k : nil; return i })
        guard list != TopShelfList.load(), list.save() else { return }
        TopShelfList.removePosters(except: Set(list.items.compactMap(\.poster)))
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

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
        task?.cancel()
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
