import Foundation

/// Links that open the app at a title or start it, used by the Apple TV home screen:
/// `holyarrs://title/movie/350`, `holyarrs://library/187`, `holyarrs://series/<jellyfin id>`, `holyarrs://play/<jellyfin id>`.
enum AppLink: Equatable {
    case open(Route)
    case play(String)

    /// Any app can open these, so only well-formed ids are taken.
    init?(_ url: URL) {
        guard url.scheme == "holyarrs", let what = url.host() else { return nil }
        let p = url.pathComponents.filter { $0 != "/" }
        func isID(_ s: String) -> Bool { !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
        switch what {
        case "title" where p.count == 2 && ["movie", "show"].contains(p[0]) && isID(p[1]): self = .open(.title(kind: p[0], tmdb: p[1]))
        case "library" where p.count == 1: guard let i = Int(p[0]) else { return nil }; self = .open(.libraryTitle(i))
        case "series" where p.count == 1 && isID(p[0]): self = .open(.jellyfinSeries(p[0]))
        case "play" where p.count == 1 && isID(p[0]): self = .play(p[0])
        default: return nil
        }
    }

    /// Nil for pages that have no link.
    var url: String? {
        switch self {
        case let .open(.title(kind, tmdb)): "holyarrs://title/\(kind)/\(tmdb)"
        case let .open(.libraryTitle(id)): "holyarrs://library/\(id)"
        case let .open(.jellyfinSeries(id)): "holyarrs://series/\(id)"
        case let .play(id): "holyarrs://play/\(id)"
        default: nil
        }
    }
}
