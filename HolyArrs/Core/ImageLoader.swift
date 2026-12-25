import SwiftUI
import UIKit

/// A tiny in-memory image cache. HolyArrs' own artwork (`/api/v1/artwork/...`) needs the auth header, so AsyncImage is not enough.
final class ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 300 << 20 // a full 4K picture takes 33 MB
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        session = URLSession(configuration: config)
    }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL, client: APIClient) async -> UIImage? {
        if let img = cache.object(forKey: url as NSURL) { return img }
        if let t = inFlight[url] { return await t.value }
        let session = session
        let headers = client.artworkHeaders(for: url)
        let t = Task<UIImage?, Never> {
            guard let headers else {
                guard let data = await client.artwork(url) else { return nil }
                return await Self.decode(data)
            }
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse, http.statusCode == 200
            else { return nil }
            return await Self.decode(data)
        }
        inFlight[url] = t
        let img = await t.value
        inFlight[url] = nil
        if let img { cache.setObject(img, forKey: url as NSURL, cost: Int(img.size.width * img.scale * img.size.height * img.scale) * 4)
            if let k = Self.fileKey(url) { cache.setObject(img, forKey: k) } // the same object, so no extra memory
        }
        return img
    }

    /// The same picture in any size loaded before (TMDB's file names are the same for every size).
    func anySize(_ url: URL) -> UIImage? { Self.fileKey(url).flatMap { cache.object(forKey: $0) } }

    nonisolated private static func fileKey(_ url: URL) -> NSURL? {
        let s = url.absoluteString
        guard s.contains("/t/p/") || s.contains("/artwork/tmdb/") else { return nil }
        return NSURL(string: "any:" + url.lastPathComponent)
    }

    nonisolated private static func decode(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .utility) {
            UIImage(data: data)?.preparingForDisplay()
        }.value
    }
}

/// Picture addresses name a small size (342 pixel posters, 800 pixel stills). On a 4K TV that is blurry, so Apple TV
/// asks for the size it shows, up to the original.
nonisolated enum ArtworkSize {
    /// The width to ask for: the first step that covers `pixels`. 3840 stands for TMDB's original.
    static func step(_ pixels: CGFloat) -> Int { [500, 780, 1280].first { CGFloat($0) >= pixels } ?? 3840 }

    /// The same picture at a width of `step`, or nil when its address has no size or already is that large.
    static func url(_ url: URL, step: Int) -> URL? {
        let s = url.absoluteString
        if let r = s.range(of: #"(?<=/t/p/|/artwork/tmdb/)w\d+(?=/)"#, options: .regularExpression) {
            guard let now = Int(s[r].dropFirst()), now < step else { return nil }
            return URL(string: s.replacingCharacters(in: r, with: step > 1280 ? "original" : "w\(step)"))
        }
        if s.contains("/Images/"), let r = s.range(of: #"(?<=[?&]maxWidth=)\d+"#, options: .regularExpression) {
            guard let now = Int(s[r]), now < step else { return nil }
            return URL(string: s.replacingCharacters(in: r, with: "\(step)") + "&quality=95")
        }
        return nil
    }
}

/// Shows a remote picture from the API, with a quiet placeholder.
struct RemoteImage: View {
    @Environment(AppModel.self) private var app
    let path: String?
    var contentMode: ContentMode = .fill
    /// False for pictures that are only shown blurred.
    var sharp = true
    /// False to show nothing, not a grey box, until the picture is there.
    var placeholder = true
    /// Shown when the picture at `path` cannot be loaded.
    var fallback: String? = nil
    @Environment(\.displayScale) private var scale
    /// The size step for the shown width (Apple TV only); nil until the width is known.
    @State private var step: Int?

    @State private var image: UIImage?

    var body: some View {
        // Color.clear takes exactly the offered size; the picture fills it and is clipped, so a fill
        // image never makes its container (and the text laid over it) larger than the frame.
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .transition(.opacity)
                } else if contentMode == .fill, placeholder {
                    Rectangle().fill(.quaternary)
                }
            }
            .clipped()
        #if os(tvOS)
        // A focused card grows by about a fifth.
        .onGeometryChange(for: Int?.self) { $0.size.width > 0 ? ArtworkSize.step($0.size.width * scale * 1.2) : nil } action: { step = $0 }
        .task(id: [path, step.map(String.init)]) { await loadLarge() }
        #else
        .task(id: path) { await load() }
        #endif
    }

    #if os(tvOS)
    private func loadLarge() async {
        guard sharp, let client = app.client, let url = client.imageURL(path) else { return await load() }
        guard let step else { return }
        guard let large = ArtworkSize.url(url, step: step) else { return await load() }
        if let hit = ImageLoader.shared.cached(large) { image = hit; return }
        // An original takes a moment to arrive: show the normal picture (often already loaded by a card) meanwhile.
        if step > 1280 { await load() }
        guard !Task.isCancelled else { return }
        let img = await ImageLoader.shared.load(large, client: client)
        guard !Task.isCancelled else { return }
        guard let img else { return await load() } // not every picture has the larger size
        withAnimation(.easeOut(duration: 0.2)) { image = img }
    }
    #endif

    private func load() async {
        guard let client = app.client, let url = client.imageURL(path) else { image = nil; return }
        if let hit = ImageLoader.shared.cached(url) { image = hit; return }
        if let near = ImageLoader.shared.anySize(url) { image = near }
        var img = await ImageLoader.shared.load(url, client: client)
        if img == nil, let other = client.imageURL(fallback) { img = await ImageLoader.shared.load(other, client: client) }
        guard !Task.isCancelled else { return } // the address changed meanwhile: a newer load shows its own picture
        withAnimation(.easeOut(duration: 0.2)) { image = img }
    }
}
