import Foundation
import TVServices

/// Shown above the apps on the Apple TV home screen while HolyArrs is selected in the top row: the Featured titles,
/// full screen, in the app's own order. With nothing to show the system uses the app's still picture.
/// The system stops an extension at about 26 MB of memory, so this only hands over what the app made.
final class ContentProvider: TVTopShelfContentProvider {
    /// Bytes of drawn pictures in one answer, at most; titles after that get the plain picture.
    private static let limit = 4_500_000

    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        var left = Self.limit
        let items = (TopShelfList.load()?.items ?? []).compactMap { Self.item($0, left: &left) }
        // The words are in the picture already, so only the buttons are added.
        return items.isEmpty ? nil : TVTopShelfCarouselContent(style: .actions, items: items)
    }

    /// The home screen may not read this extension's files, so the picture itself is the address.
    private static func drawn(_ name: String, left: inout Int) -> URL? {
        autoreleasepool {
            guard let data = TopShelfList.poster(name), data.count <= left else { return nil }
            left -= data.count
            return URL(string: "data:image/jpeg;base64," + data.base64EncodedString())
        }
    }

    private static func item(_ i: TopShelfList.Item, left: inout Int) -> TVTopShelfCarouselItem? {
        guard let plain = URL(string: i.picture), let open = URL(string: i.open) else { return nil }
        let item = TVTopShelfCarouselItem(identifier: i.id)
        item.title = i.title
        item.contextTitle = i.context
        item.summary = i.summary
        let picture = i.poster.flatMap { drawn($0, left: &left) } ?? plain
        item.setImageURL(picture, for: .screenScale1x)
        item.setImageURL(picture, for: .screenScale2x)
        item.displayAction = TVTopShelfAction(url: open)
        item.playAction = i.play.flatMap(URL.init(string:)).map(TVTopShelfAction.init(url:))
        return item
    }
}
