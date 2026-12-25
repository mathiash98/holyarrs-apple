import Foundation
import TVServices

/// Shown above the apps on the Apple TV home screen while HolyArrs is selected in the top row: the Featured titles,
/// full screen, in the app's own order. With nothing to show the system uses the app's still picture.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        let list = TopShelfList.load()?.items ?? []
        guard !list.isEmpty else { return nil }
        let posters = await Poster.make(list, seconds: 6)
        if posters.count == list.count { Poster.clean(keeping: posters.values) }
        let items = list.compactMap { Self.item($0, poster: posters[$0.id]) }
        // The words are in the picture already, so only the buttons are added.
        return items.isEmpty ? nil : TVTopShelfCarouselContent(style: .actions, items: items)
    }

    private static func item(_ i: TopShelfList.Item, poster: URL?) -> TVTopShelfCarouselItem? {
        guard let picture = poster ?? URL(string: i.picture), let open = URL(string: i.open) else { return nil }
        let item = TVTopShelfCarouselItem(identifier: i.id)
        item.title = i.title
        item.contextTitle = i.context
        item.summary = i.summary
        item.setImageURL(picture, for: .screenScale1x)
        item.setImageURL(picture, for: .screenScale2x)
        item.displayAction = TVTopShelfAction(url: open)
        item.playAction = i.play.flatMap(URL.init(string:)).map(TVTopShelfAction.init(url:))
        return item
    }
}
