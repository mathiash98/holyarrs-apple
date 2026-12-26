import AVKit
import SwiftUI
import UIKit
import VideoToolbox

/// Which player shows a video.
nonisolated enum PlayerEngine {
    /// Apple's player.
    case native
    /// mpv, for what Apple's player cannot open.
    case mpv

    #if os(visionOS)
    static let hasMPV = false
    #else
    static let hasMPV = true
    #endif

    /// Apple's player when it can open the file, or when the server only has to repackage plain H.264 or HEVC video.
    /// Jellyfin would convert HDR and Dolby Vision in an MKV to SDR for it, so those go to mpv, like the odd codecs.
    static func best(for src: JFPlaybackInfo.Source) -> PlayerEngine {
        guard hasMPV else { return .native }
        if src.SupportsDirectPlay == true { return .native }
        guard let v = src.MediaStreams?.first(where: { $0.Type == "Video" }) else { return .native }
        let bits = v.BitDepth ?? 8
        switch v.Codec?.lowercased() {
        case "h264": return bits <= 8 && v.IsInterlaced != true ? .native : .mpv
        case "hevc": return bits <= 10 && v.VideoRange != "HDR" && v.IsInterlaced != true ? .native : .mpv
        // Without a hardware decoder AV1 stutters in 4K, so the server converts it.
        case "av1": return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) ? .mpv : .native
        default: return .mpv
        }
    }
}

/// Presents AVPlayerViewController from UIKit: full-window on visionOS (with docking in environments) and the
/// standard player on tvOS. Jellyfin sessions report start, progress and stop so resume works across apps, and
/// episodes roll on to the next one when they end (Settings › Autoplay next episode).
enum Player {
    #if DEBUG
    /// Simulator screenshots: close the player after this many seconds.
    static var debugAutoClose: Double = 0
    #endif

    /// Plays a plain URL (trailers).
    static func play(url: URL, title: String, subtitle: String? = nil) {
        let item = AVPlayerItem(url: url)
        item.externalMetadata = metadata(title: title, subtitle: subtitle)
        let vc = PlayerViewController()
        vc.player = AVPlayer(playerItem: item)
        present(vc)
    }

    /// Plays a Jellyfin item, starting at `from` seconds.
    static func play(_ item: JFItem, client: JellyfinClient, from start: Double?, openShow: @escaping (String) -> Void) async throws {
        var back: (() -> Void)?
        #if os(visionOS) || os(tvOS)
        if item.isEpisode, let seriesID = item.SeriesId { back = { openShow(seriesID) } }
        #endif
        try await open(item, client: client, from: start, engine: nil, returnToShow: back)
    }

    /// Closes one player and opens another for `item`: the first could not play it, or the next episode needs the other one.
    static func replace(_ old: UIViewController, with item: JFItem, client: JellyfinClient, from start: Double?, engine: PlayerEngine?, returnToShow: (() -> Void)?) {
        old.dismiss(animated: false) {
            Task {
                do { try await open(item, client: client, from: start, engine: engine, returnToShow: returnToShow) }
                catch { returnToShow?() }
            }
        }
    }

    /// `engine` is set when the other player already failed, so the two never take turns for ever.
    private static func open(_ item: JFItem, client: JellyfinClient, from start: Double?, engine: PlayerEngine?, returnToShow: (() -> Void)?) async throws {
        let info = try await client.playback(itemID: item.Id, engine: engine)
        #if !os(visionOS)
        if info.engine == .mpv {
            let vc = MPVPlayerViewController(model: MPVPlayback(item: item, stream: info, client: client, from: start, mayFallBack: engine == nil))
            vc.returnToShow = returnToShow
            present(vc)
            return
        }
        #endif
        let avItem = makeItem(item, info)
        let wantsSubtitles = await holdSubtitles(avItem, info)
        let player = AVPlayer()
        player.appliesMediaSelectionCriteriaAutomatically = info.textSubtitle == nil
        player.replaceCurrentItem(with: avItem)
        if let start, start > 5 {
            await player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 2, preferredTimescale: 600))
        }
        let driver = JellyfinDriver(client: client, startSeconds: start, mayFallBack: engine == nil && PlayerEngine.hasMPV)
        let vc = screen(player: player, driver: driver)
        vc.returnToShow = returnToShow
        driver.attach(item: item, avItem: avItem, info: info, wantsSubtitles: wantsSubtitles)
        present(vc)
    }

    /// The screen for library playback: the system player, or on Vision Pro the curved screen when Settings has it on.
    static func screen(player: AVPlayer, driver: PlayerDriver) -> any PlayerScreen {
        let vc: any PlayerScreen
        #if os(visionOS)
        if CurvedPlayerViewController.isOn {
            vc = CurvedPlayerViewController(player: player)
        } else {
            vc = PlayerViewController()
            vc.ornaments = [CurveButton.ornament(player: player) { [weak vc] in if let vc { switchScreen(from: vc) } }]
        }
        #else
        vc = PlayerViewController()
        #endif
        vc.player = player
        vc.driver = driver
        driver.screen = vc
        return vc
    }

    #if os(visionOS)
    /// Swaps the flat and the curved screen while the video goes on: the same player and session move to the other one.
    static func switchScreen(from old: any PlayerScreen) {
        guard let player = old.player, let driver = old.driver, let presenter = old.presentingViewController, !old.isBeingDismissed else { return }
        let playing = player.timeControlStatus != .paused
        UserDefaults.standard.set(!CurvedPlayerViewController.isOn, forKey: CurvedPlayerViewController.setting)
        let back = old.returnToShow
        // The old screen closes with nothing left to stop or report.
        old.returnToShow = nil
        old.driver = nil
        old.player = nil
        let new = screen(player: player, driver: driver)
        new.returnToShow = back
        new.modalPresentationStyle = .fullScreen
        old.dismiss(animated: false) {
            presenter.present(new, animated: false) { if playing { player.play() } }
        }
    }
    #endif

    typealias StreamInfo = (url: URL, mediaSourceID: String, playSessionID: String, method: String, engine: PlayerEngine, textSubtitle: Int?)

    static func makeItem(_ item: JFItem, _ p: StreamInfo) -> AVPlayerItem {
        let avItem = AVPlayerItem(url: p.url)
        avItem.externalMetadata = metadata(title: item.isEpisode ? (item.SeriesName ?? item.Name ?? "") : (item.Name ?? ""),
                                           subtitle: item.isEpisode ? item.displayTitle : item.ProductionYear.map(String.init))
        return avItem
    }

    /// Apple's player does not start until the subtitles it picked have arrived, and the server only has them after
    /// reading the whole file. So the video starts without them. Call before the item gets a player.
    /// Returns whether the system would have shown subtitles; `PlayerViewController` turns them on when they are ready.
    static func holdSubtitles(_ avItem: AVPlayerItem, _ p: StreamInfo) async -> Bool {
        guard p.textSubtitle != nil, let group = try? await avItem.asset.loadMediaSelectionGroup(for: .legible) else { return false }
        avItem.selectMediaOptionAutomatically(in: group)
        let wanted = avItem.currentMediaSelection.selectedMediaOption(in: group) != nil
        avItem.select(nil, in: group)
        return wanted
    }

    static func metadata(title: String, subtitle: String?) -> [AVMetadataItem] {
        func m(_ id: AVMetadataIdentifier, _ v: String) -> AVMetadataItem {
            let i = AVMutableMetadataItem()
            i.identifier = id
            i.value = v as NSString
            i.extendedLanguageTag = "und"
            return i
        }
        var out = [m(.commonIdentifierTitle, title)]
        if let subtitle, !subtitle.isEmpty { out.append(m(.iTunesMetadataTrackSubTitle, subtitle)) }
        return out
    }

    private static func present(_ vc: UIViewController) {
        #if os(visionOS) || os(iOS)
        vc.modalPresentationStyle = .fullScreen
        #endif
        #if os(iOS)
        // Plays with the ring/silent switch on silent and keeps Picture in Picture working.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        guard let top = topViewController() else { return }
        top.present(vc, animated: true) {
            if let vc = vc as? any PlayerScreen {
                vc.player?.play()
                vc.driver?.began()
            }
            #if DEBUG
            if debugAutoClose > 0 {
                let secs = debugAutoClose
                debugAutoClose = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + secs) { vc.dismiss(animated: true) }
            }
            #endif
        }
    }

    /// A link was opened: close what is playing first (without going back to its show), then go on.
    static func closeForLink(_ done: @escaping () -> Void) {
        guard let top = topViewController(), let base = top.presentingViewController else { return done() }
        (top as? any PlayerScreen)?.returnToShow = nil
        #if !os(visionOS)
        (top as? MPVPlayerViewController)?.returnToShow = nil
        #endif
        base.dismiss(animated: false, completion: done)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }
}

/// A full-screen player: the system one, or the curved screen on Vision Pro.
protocol PlayerScreen: UIViewController {
    var player: AVPlayer? { get set }
    var driver: PlayerDriver? { get set }
    /// Opens the episode's series when the player closes.
    var returnToShow: (() -> Void)? { get set }
}

extension PlayerScreen {
    /// Call from viewDidDisappear.
    func screenDidDisappear() {
        guard isBeingDismissed || presentingViewController == nil else { return }
        returnToShow?()
        returnToShow = nil
        driver?.closed()
        driver = nil
    }
}

/// What goes on behind a player screen: reporting the position and moving on to the next episode.
class PlayerDriver {
    weak var screen: (any PlayerScreen)?
    init() {}
    var player: AVPlayer? { screen?.player }
    /// The screen is up and the video was told to play.
    func began() {}
    /// The screen is gone.
    func closed() {}
}

/// The system player. Return to the episode's series through its native Back control.
final class PlayerViewController: AVPlayerViewController, PlayerScreen {
    var driver: PlayerDriver?
    var returnToShow: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        screenDidDisappear()
    }
}

/// Streams from Jellyfin: owns the session and moves on to the next episode when one ends.
final class JellyfinDriver: PlayerDriver {
    private var session: JellyfinPlayback?
    private let client: JellyfinClient
    /// Where this item was asked to start, for the hand-over to mpv.
    private var startSeconds: Double?
    /// Whether mpv may take over when this player cannot play the file.
    private var mayFallBack: Bool
    private var current: JFItem?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var failObserver: NSObjectProtocol?
    private var watchdog: Task<Void, Never>?
    private var subtitles: Task<Void, Never>?

    init(client: JellyfinClient, startSeconds: Double?, mayFallBack: Bool) {
        self.client = client
        self.startSeconds = startSeconds
        self.mayFallBack = mayFallBack
    }

    private var isClosing: Bool { screen?.isBeingDismissed ?? true }

    override func began() { session?.started() }

    func attach(item: JFItem, avItem: AVPlayerItem, info: Player.StreamInfo, wantsSubtitles: Bool) {
        subtitles?.cancel()
        guard let player else { return }
        current = item
        session = JellyfinPlayback(client: client, itemID: item.Id, mediaSourceID: info.mediaSourceID, playSessionID: info.playSessionID, method: info.method, player: player)
        if wantsSubtitles, let index = info.textSubtitle { showSubtitles(avItem, client: client, itemID: item.Id, mediaSourceID: info.mediaSourceID, index: index) }
        watch(avItem)
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: avItem, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.playNext() }
        }
    }

    /// Turns on the subtitles the system prefers once the server has them, unless a track was picked by hand meanwhile.
    private func showSubtitles(_ avItem: AVPlayerItem, client: JellyfinClient, itemID: String, mediaSourceID: String, index: Int) {
        subtitles = Task { [weak self, weak avItem] in
            guard await client.prepareSubtitles(itemID: itemID, mediaSourceID: mediaSourceID, index: index), !Task.isCancelled,
                  let avItem, self?.player?.currentItem === avItem,
                  let group = try? await avItem.asset.loadMediaSelectionGroup(for: .legible),
                  avItem.currentMediaSelection.selectedMediaOption(in: group) == nil else { return }
            avItem.selectMediaOptionAutomatically(in: group)
        }
    }

    /// Hands the video to mpv when it fails, or when it still has not started after 20 seconds.
    private func watch(_ avItem: AVPlayerItem) {
        stopWatching()
        guard mayFallBack else { return }
        statusObserver = avItem.observe(\.status, options: [.new]) { [weak self] i, _ in
            guard i.status == .failed else { return }
            Task { @MainActor in self?.fallBack() }
        }
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: avItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.fallBack() }
        }
        watchdog = Task { [weak self, weak avItem] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            if avItem?.status != .readyToPlay { self?.fallBack() }
        }
    }

    private func stopWatching() {
        statusObserver = nil
        if let o = failObserver { NotificationCenter.default.removeObserver(o) }
        failObserver = nil
        watchdog?.cancel()
        watchdog = nil
    }

    private func fallBack() {
        guard mayFallBack, let screen, let current, !isClosing else { return }
        mayFallBack = false
        stopWatching()
        let now = player?.currentTime().seconds ?? 0
        let back = screen.returnToShow
        screen.returnToShow = nil
        Player.replace(screen, with: current, client: client, from: now.isFinite && now > 5 ? now : startSeconds, engine: .mpv, returnToShow: back)
    }

    /// Autoplay: the episode ended, so start the next one in the same player.
    private func playNext() async {
        guard let current, current.isEpisode,
              UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true,
              let next = await client.nextEpisode(after: current), self.current?.Id == current.Id, !isClosing else { return }
        session?.stop()
        session = nil
        do {
            let info = try await client.playback(itemID: next.Id, engine: nil)
            guard self.current?.Id == current.Id, !isClosing else { return }
            if info.engine == .mpv {
                guard let screen else { return }
                let back = screen.returnToShow
                screen.returnToShow = nil
                Player.replace(screen, with: next, client: client, from: nil, engine: nil, returnToShow: back)
                return
            }
            let avItem = Player.makeItem(next, info)
            let wantsSubtitles = await Player.holdSubtitles(avItem, info)
            guard self.current?.Id == current.Id, !isClosing else { return }
            player?.appliesMediaSelectionCriteriaAutomatically = info.textSubtitle == nil
            mayFallBack = PlayerEngine.hasMPV
            startSeconds = nil
            player?.replaceCurrentItem(with: avItem)
            attach(item: next, avItem: avItem, info: info, wantsSubtitles: wantsSubtitles)
            player?.play()
            session?.started()
        } catch {
            screen?.dismiss(animated: true)
        }
    }

    override func closed() {
        current = nil
        subtitles?.cancel()
        stopWatching()
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = nil
        // Report the stop (with the position) first, then detach the stream so AVPlayer cannot
        // ask for the HLS playlist again and restart a transcode after the session ended.
        session?.stop()
        session = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }
}

/// Reports a Jellyfin play session: start, progress every 10 seconds and on pause, and stop.
final class JellyfinPlayback {
    let client: JellyfinClient
    let itemID: String
    let mediaSourceID: String
    let playSessionID: String
    let method: String
    /// Seconds played, and whether the player is paused.
    private let clock: () -> (seconds: Double, paused: Bool)
    private weak var player: AVPlayer?
    private var timer: Timer?
    private var rateObserver: NSKeyValueObservation?
    private var stopped = false

    convenience init(client: JellyfinClient, itemID: String, mediaSourceID: String, playSessionID: String, method: String, player: AVPlayer) {
        self.init(client: client, itemID: itemID, mediaSourceID: mediaSourceID, playSessionID: playSessionID, method: method) { [weak player] in
            (player?.currentTime().seconds ?? 0, (player?.rate ?? 0) == 0)
        }
        self.player = player
    }

    init(client: JellyfinClient, itemID: String, mediaSourceID: String, playSessionID: String, method: String, clock: @escaping () -> (seconds: Double, paused: Bool)) {
        self.client = client
        self.itemID = itemID
        self.mediaSourceID = mediaSourceID
        self.playSessionID = playSessionID
        self.method = method
        self.clock = clock
    }

    private func report() -> PlaybackReport {
        let (secs, paused) = clock()
        return PlaybackReport(ItemId: itemID, MediaSourceId: mediaSourceID, PlaySessionId: playSessionID,
                              PositionTicks: Int64((secs.isFinite ? secs : 0) * 10_000_000),
                              IsPaused: paused, PlayMethod: method)
    }

    func started() {
        let r = report()
        let c = client
        Task { await c.reportStart(r) }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.progress() }
        }
        rateObserver = player?.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.progress() }
        }
    }

    func progress() {
        guard !stopped else { return }
        let r = report()
        let c = client
        Task { await c.reportProgress(r) }
    }

    func stop() {
        guard !stopped else { return }
        let r = report()
        stopped = true
        timer?.invalidate()
        rateObserver = nil
        let c = client
        Task { await c.reportStopped(r) }
    }
}
