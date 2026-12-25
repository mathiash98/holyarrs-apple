import Foundation
import Observation
import UIKit

/// App-wide sign-in state. One instance lives in the environment.
@Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        case signedOut
        case signedIn
        /// HolyArrs could not be reached: the saved login is kept and downloads stay playable (Offline/).
        case offline
    }

    var phase: Phase = .starting
    private(set) var client: APIClient?
    private(set) var me: Me?
    private(set) var serverVersion: String?
    /// Jellyfin login kept for playback (batch 1.5) and for "Play in Swiftfin".
    private(set) var jellyfin: JellyfinLogin?
    /// True when the DEBUG dev-key hook is active: every change is blocked locally.
    private(set) var readOnly = false
    /// Debug hooks for screenshots: which tab to open and which route to push.
    var debugStartTab: String?
    var debugRoute: Route?
    var debugQuery: String?
    var debugOpenAsk = false
    /// A link that was opened (from the Apple TV home screen), until Home has handled it. It waits for the sign-in.
    var pendingLink: AppLink?
    /// Seconds to play before the player closes itself (0 = off).
    var debugAutoPlay: Double = 0

    var serverURL: String { client?.baseURL.absoluteString ?? "" }

    /// The picture behind every page (blurred): the billboard's title, or the focused card on Apple TV.
    var ambient: String?
    /// The wide picture each card on screen shows, so its title page can open with that instead of an empty banner.
    @ObservationIgnored private var cardArt: [String: String] = [:]

    func rememberArt(_ picture: String?, kind: String?, tmdb: String?, titleID: Int?) {
        guard let picture else { return }
        if let kind, let tmdb { cardArt["\(kind):\(tmdb)"] = picture }
        if let titleID { cardArt["id:\(titleID)"] = picture }
    }

    func rememberedArt(kind: String?, tmdb: String?, titleID: Int?) -> String? {
        titleID.flatMap { cardArt["id:\($0)"] } ?? tmdb.flatMap { t in kind.flatMap { cardArt["\($0):\(t)"] } }
    }

    private var starting: Task<Void, Never>?

    /// Signs in with the saved login. The window and a background refresh may both ask for it: it runs once at a time.
    func start() async {
        if let t = starting { return await t.value }
        let t = Task { await signInSaved() }
        starting = t
        await t.value
        starting = nil
    }

    private func signInSaved() async {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let key = env["HOLYARRS_API_KEY"], !key.isEmpty {
            // Kept in memory only, never written to the Keychain, and the client refuses every change.
            if let server = env["HOLYARRS_SERVER"], let url = URL(string: server) {
                readOnly = true
                debugStartTab = env["HOLYARRS_TAB"]
                debugRoute = env["HOLYARRS_OPEN"].flatMap(Route.init(debugString:))
                debugQuery = env["HOLYARRS_QUERY"]
                debugOpenAsk = env["HOLYARRS_ASK"] == "1"
                debugAutoPlay = Double(env["HOLYARRS_PLAY"] ?? "") ?? 0
                if let t = env["HOLYARRS_JF_TOKEN"], !t.isEmpty, let u = env["HOLYARRS_JF_USER"] {
                    // In memory only; never saved to the Keychain.
                    jellyfin = JellyfinLogin(server: JellyfinAuth.defaultServer, serverID: nil, userID: u, userName: "debug", accessToken: t)
                }
                let c = APIClient(baseURL: url, credential: .apiKey(key), readOnly: !(env["HOLYARRS_WRITES"] == "1" && url.host() == "localhost")) // writes only to a mock server
                if await adopt(c) { return }
                if !lastFailureRefused { phase = .offline; return }
            }
        }
        #endif
        jellyfin = JellyfinStore.load()
        guard let saved = Keychain.load(), let url = URL(string: saved.server) else {
            phase = .signedOut
            return
        }
        let c = APIClient(baseURL: url, credential: saved.credential)
        keepSaved(saved, for: c)
        // A server that does not answer shows the offline page after a few seconds; the check keeps going.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if phase == .starting { phase = .offline }
        }
        defer { watchdog.cancel() }
        if await adopt(c) { return }
        // Keep the saved login when the server is just unreachable; only ask to sign in when it was refused.
        if lastFailureRefused {
            signInNotice = "HolyArrs no longer accepts the saved sign-in. Sign in again to continue."
            phase = .signedOut
        } else {
            phase = .offline
        }
    }

    /// Checks the credential with `/auth/me` and switches to the signed-in state.
    @discardableResult
    func adopt(_ c: APIClient) async -> Bool {
        do {
            let me: Me = try await c.get("/auth/me")
            if let csrf = me.csrf, !csrf.isEmpty { c.csrf = csrf }
            c.onUnauthorized = { [weak self, weak c] in self?.signInEnded(c) }
            self.client = c
            self.signInNotice = nil
            self.me = me
            self.phase = .signedIn
            Task { await loadAbout() }
            Task { await loadQuality() }
            OfflineHooks.cameOnline()
            return true
        } catch {
            lastError = error.localizedDescription
            lastFailureRefused = [401, 403].contains((error as? APIError)?.status ?? 0)
            return false
        }
    }

    /// The login as it is in the Keychain.
    private var saved: SavedLogin?

    /// Saves the login, and again each time the client's credential changes.
    private func keepSaved(_ login: SavedLogin, for c: APIClient) {
        saved = login
        Keychain.save(login)
        c.appToken = login.appToken
        c.onCredentialChange = { [weak self] credential in
            guard let self, var s = self.saved else { return }
            s.credential = credential
            self.saved = s
            Keychain.save(s)
        }
    }

    /// App sign-ins this device no longer uses, as "id server". Only a full session may remove them, and the
    /// server allows 20 per person, so they wait here until the next sign-in.
    private var retiredAppSignIns: [String] {
        get { UserDefaults.standard.stringArray(forKey: "retiredAppSignIns") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "retiredAppSignIns") }
    }

    private func retireAppSignIn(_ login: SavedLogin?) {
        guard let login, let id = login.appTokenID else { return }
        retiredAppSignIns.append("\(id) \(login.server)")
    }

    private func removeRetiredAppSignIns(_ c: APIClient) async {
        for entry in retiredAppSignIns {
            let p = entry.split(separator: " ", maxSplits: 1).map(String.init)
            guard p.count == 2, p[1] == c.baseURL.absoluteString else { continue }
            do { try await c.delete("/auth/app-tokens/\(p[0])") } catch {
                guard (error as? APIError)?.status == 404 else { continue }
            }
            retiredAppSignIns.removeAll { $0 == entry }
        }
    }

    private func forgetSaved(_ c: APIClient?) {
        c?.onCredentialChange = nil
        saved = nil
        Keychain.clear()
    }

    /// Asks for a sign-in of this device's own. The server ends a session after 7 unused days, and always after
    /// 30 days; an app sign-in lasts until it goes unused for 90. Older servers do not have it: the session is kept.
    private func askForAppSignIn(_ c: APIClient) async {
        guard case .session = c.credential, !c.readOnly else { return }
        await removeRetiredAppSignIns(c)
        guard let t: AppTokenAnswer = try? await c.post("/auth/app-tokens", body: AppTokenBody(device: UIDevice.current.name))
        else { return }
        // Some servers refuse keys on some addresses, so check that this one works here.
        let check = APIClient(baseURL: c.baseURL, credential: .apiKey(t.token))
        guard (try? await check.get("/auth/me", as: Me.self)) != nil, var s = saved, client === c else {
            _ = try? await c.delete("/auth/app-tokens/\(t.id)")
            return
        }
        s.credential = c.credential ?? s.credential
        s.appToken = t.token
        s.appTokenID = t.id
        keepSaved(s, for: c)
    }

    var lastError: String?
    /// Shown on the sign-in page when the server stopped accepting the saved sign-in.
    var signInNotice: String?

    /// The server answered 401 while signed in (the session expired or was revoked): go to the sign-in page.
    /// The Jellyfin login for playback and the downloads are kept.
    private func signInEnded(_ c: APIClient?) {
        guard phase == .signedIn, let c, client === c, !readOnly else { return }
        forgetSaved(c)
        TopShelf.clear()
        signInNotice = "Your HolyArrs sign-in has ended. Sign in again to continue."
        client = nil
        me = nil
        phase = .signedOut
    }
    /// The last /auth/me failure was a refused login (not an unreachable server).
    private(set) var lastFailureRefused = false

    private func loadAbout() async {
        guard let client else { return }
        if let a: AboutAnswer = try? await client.get("/app/about") { serverVersion = a.version }
    }

    func signedIn(client c: APIClient, credential: Credential) async throws {
        c.setCredential(credential)
        guard await adopt(c) else { throw APIError.transport(lastError ?? "Signed in, but /auth/me failed.") }
        retireAppSignIn(saved ?? Keychain.load())
        keepSaved(SavedLogin(server: c.baseURL.absoluteString, credential: c.credential ?? credential, name: me?.name), for: c)
        await askForAppSignIn(c)
    }

    func saveJellyfin(_ j: JellyfinLogin) {
        if jellyfin?.userID != j.userID { forgetTaste(); TopShelf.clear() }
        jellyfin = j
        jellyfinClientCache = nil
        JellyfinStore.save(j)
        Task { await loadQuality() }
    }

    /// Quality labels by "kind:tmdb" (from Jellyfin) and Library title id to "kind:tmdb" (from /titles/owned).
    private(set) var qualityByKey: [String: String] = [:]
    private(set) var keyByTitleID: [Int: String] = [:]
    private(set) var jellyfinIDByKey: [String: String] = [:]

    /// A poster from Jellyfin for a Library title, when HolyArrs has no artwork for it.
    func posterFallback(kind: String?, tmdb: String?, titleID: Int?) -> String? {
        guard let j = jellyfinClient else { return nil }
        var key: String?
        if let k = kind, let t = tmdb { key = "\(k):\(t)" }
        if key == nil || jellyfinIDByKey[key!] == nil, let id = titleID { key = keyByTitleID[id] }
        guard let key, let jid = jellyfinIDByKey[key] else { return nil }
        return j.posterURL(itemID: jid)
    }

    /// "movie" / "show" and the TMDB id for a Library title id.
    func tmdbKey(titleID: Int?) -> (kind: String, tmdb: String)? {
        guard let id = titleID, let k = keyByTitleID[id] else { return nil }
        let p = k.split(separator: ":", maxSplits: 1).map(String.init)
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    /// The small symbol in a card's corner: on Jellyfin (downloaded), asked by me, in the library but not
    /// downloaded yet, or not in the library (can be asked for). Nil when the card is not a title.
    func statusIcon(kind: String?, tmdb: String?, titleID: Int?, inLibrary: Bool?, ask: AskBrief?) -> String? {
        guard kind != nil || tmdb != nil || titleID != nil else { return nil }
        if quality(kind: kind, tmdb: tmdb, titleID: titleID) != nil { return "arrow.down.circle.fill" }
        if let a = ask, a.mine == true, a.state == "asked" || a.state == "approved" { return "checkmark.circle.fill" }
        if inLibrary == true || titleID != nil { return "arrow.down.circle" }
        return "plus.circle"
    }

    func quality(kind: String?, tmdb: String?, titleID: Int?) -> String? {
        if let k = kind, let t = tmdb, let q = qualityByKey["\(k):\(t)"] { return q }
        if let id = titleID, let key = keyByTitleID[id] { return qualityByKey[key] }
        return nil
    }

    private struct OwnedAnswer: Decodable {
        struct Item: Decodable { var kind: String?; var tmdb: String?; var id: Int? }
        var items: [Item]?
    }

    func loadQuality() async {
        if let c = client, let o: OwnedAnswer = try? await c.get("/titles/owned") {
            var m: [Int: String] = [:]
            for i in o.items ?? [] { if let id = i.id, let k = i.kind, let t = i.tmdb { m[id] = "\(k):\(t)" } }
            keyByTitleID = m
        }
        if let j = jellyfinClient {
            let r = await j.qualityIndex()
            qualityByKey = r.quality
            jellyfinIDByKey = r.ids
        }
    }

    private var jellyfinClientCache: JellyfinClient?
    /// One shared Jellyfin client (it caches the TMDB-to-Jellyfin item map).
    var jellyfinClient: JellyfinClient? {
        if let c = jellyfinClientCache { return c }
        guard let j = jellyfin, let c = JellyfinClient(login: j) else { return nil }
        jellyfinClientCache = c
        return c
    }

    // MARK: Taste and watched

    /// Goes up when something is marked as watched, so Home knows its rows are old.
    private(set) var watchedVersion = 0
    /// Titles marked as seen that are not on Jellyfin ("movie:350" and its genres).
    private(set) var seenElsewhere = SeenStore.load()
    private var tasteCache: Taste?
    private var tasteTask: Task<Taste?, Never>?
    private var tasteOutdated = false
    /// Goes up with every read, so an older one that ends late does not replace a newer one.
    private var tasteRead = 0

    func watchedChanged() {
        watchedVersion += 1
        tasteOutdated = true
    }

    func setSeenElsewhere(_ key: String, genres: [String], _ seen: Bool) {
        seenElsewhere[key] = seen ? genres : nil
        SeenStore.save(seenElsewhere)
        watchedChanged()
    }

    /// The Jellyfin user's taste. The saved one straight away, read again in the background when it is older than six
    /// hours; only the first time, or after a change, it is waited for (four seconds at most).
    func taste() async -> Taste? {
        guard let j = jellyfinClient else { return nil }
        let user = j.login.userID
        if tasteCache == nil { tasteCache = TasteStore.load(user) }
        if let t = tasteCache, !tasteOutdated, t.ratings != nil, Date().timeIntervalSince(t.at) < 6 * 3600 { return t }
        let wait = tasteCache == nil || tasteOutdated
        if tasteTask == nil || tasteOutdated {
            tasteOutdated = false
            tasteRead += 1
            let read = tasteRead
            let seen = Array(seenElsewhere.values)
            let server = client
            tasteTask = Task {
                struct Titles: Decodable { var titles: [LibraryTitle]? }
                async let rated: Titles? = try? server?.get("/titles")
                var t = try? await j.taste(seen: seen)
                if let all = await rated?.titles {
                    t?.ratings = Dictionary(all.compactMap { x in
                        guard let k = x.kind, let id = x.ids?.tmdb?.value, let r = x.weightedRating else { return nil }
                        return ("\(k):\(id)", r)
                    }, uniquingKeysWith: { a, _ in a })
                }
                guard jellyfin?.userID == user, read == tasteRead else { return nil }
                if let t { tasteCache = t; TasteStore.save(t, user) }
                tasteTask = nil
                return t
            }
        }
        guard wait, let task = tasteTask else { return tasteCache }
        await Self.wait(for: { _ = await task.value }, seconds: 4)
        return tasteCache
    }

    /// Ratings of titles outside the library, by "kind:tmdb"; kept while the app runs.
    private(set) var outsideRatings: [String: Double] = [:]

    /// Reads the missing ones, for three seconds at most: late answers are there the next time.
    func loadOutsideRatings(_ keys: [(kind: String, tmdb: String)]) async {
        let missing = keys.filter { outsideRatings["\($0.kind):\($0.tmdb)"] == nil }
        guard let c = client, !missing.isEmpty else { return }
        await Self.wait(for: {
            await withTaskGroup(of: (String, Double?).self) { g in
                for k in missing {
                    g.addTask {
                        let m: TitleMeta? = try? await c.get("/metadata/\(k.kind)/\(k.tmdb.q)")
                        return ("\(k.kind):\(k.tmdb)", FeaturedMix.rating(m?.score, votes: m?.votes))
                    }
                }
                for await (k, r) in g { if let r { self.outsideRatings[k] = r } }
            }
        }, seconds: 3)
    }

    /// Waits for `work`, but not longer than `seconds`; it goes on by itself after that.
    private static func wait(for work: @escaping @MainActor () async -> Void, seconds: Double) async {
        let done = AsyncStream<Void> { s in
            Task { await work(); s.finish() }
            Task { try? await Task.sleep(for: .seconds(seconds)); s.finish() }
        }
        for await _ in done {}
    }

    private func forgetTaste() {
        if let user = jellyfin?.userID { TasteStore.clear(user) }
        tasteTask?.cancel()
        tasteTask = nil
        tasteRead += 1
        tasteCache = nil
    }

    func signOut() async {
        if let client, case .session = client.credential, !readOnly {
            retireAppSignIn(saved)
            saved?.appTokenID = nil
            await removeRetiredAppSignIns(client)
            _ = try? await client.post("/auth/logout")
        } else {
            retireAppSignIn(saved)
        }
        forgetSaved(client)
        forgetTaste()
        TopShelf.clear()
        seenElsewhere = [:]
        SeenStore.save([:])
        JellyfinStore.clear()
        jellyfin = nil
        jellyfinClientCache = nil
        client = nil
        me = nil
        phase = .signedOut
    }
}
