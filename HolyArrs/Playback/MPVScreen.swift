#if !os(visionOS)
import MPVUI
import SwiftUI
import UIKit

/// The second player, for files Apple's player cannot open (most MKV files with HDR or Dolby Vision, DTS and
/// TrueHD sound, older codecs). mpv plays the original file, so the server does not convert anything.
final class MPVPlayerViewController: UIHostingController<MPVScreen> {
    private let model: MPVPlayback
    var returnToShow: (() -> Void)?

    init(model: MPVPlayback) {
        self.model = model
        super.init(rootView: MPVScreen(model: model))
        modalPresentationStyle = .fullScreen
        view.backgroundColor = .black
        #if os(tvOS)
        for arrow in [UIPress.PressType.leftArrow, .rightArrow] {
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(heldArrow(_:)))
            hold.allowedPressTypes = [NSNumber(value: arrow.rawValue)]
            hold.allowedTouchTypes = []
            hold.minimumPressDuration = 0.4
            view.addGestureRecognizer(hold)
        }
        #endif
        model.close = { [weak self] in self?.dismiss(animated: true) }
        // Apple's player takes over (server conversion) when mpv cannot play the file either.
        model.fallBack = { [weak self] item, seconds in
            guard let self else { return }
            let openShow = returnToShow
            returnToShow = nil
            Player.replace(self, with: item, client: model.client, from: seconds, engine: .native, returnToShow: openShow)
        }
        model.playOther = { [weak self] item in
            guard let self else { return }
            let openShow = returnToShow
            returnToShow = nil
            Player.replace(self, with: item, client: model.client, from: nil, engine: nil, returnToShow: openShow)
        }
    }

    #if os(tvOS)
    @objc private func heldArrow(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            model.beginScanning(forward: gesture.allowedPressTypes.first?.intValue == UIPress.PressType.rightArrow.rawValue)
        case .ended, .cancelled, .failed: model.endScanning()
        default: break
        }
    }
    #endif

    @available(*, unavailable)
    @MainActor dynamic required init?(coder aDecoder: NSCoder) { fatalError("not used") }

    #if os(iOS)
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    #endif

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            model.stop()
            returnToShow?()
            returnToShow = nil
        }
    }
}

#if os(tvOS)
/// Preserve precise taps. Only repeated movement in the same direction accelerates.
nonisolated struct RemoteSeek {
    private var previous: TimeInterval?
    private var direction = 0
    private var count = 0

    mutating func step(forward: Bool, at time: TimeInterval) -> Double {
        let sign = forward ? 1 : -1
        if direction != sign || time - (previous ?? time) > 0.5 { count = 0 }
        direction = sign
        previous = time
        count += 1
        let seconds = count <= 2 ? 10 : count <= 5 ? 30 : count <= 9 ? 60 : 120
        return Double(sign * seconds)
    }
}
#endif

/// One mpv playback: the player, the Jellyfin session and what the controls show.
@Observable
final class MPVPlayback {
    let player = MPVPlayer()
    let client: JellyfinClient
    private(set) var item: JFItem
    private(set) var captions: TextSubtitleSnapshot?
    var controlsVisible = true
    /// Where a skip is heading, until the player gets there.
    private(set) var target: Double?

    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var fallBack: (JFItem, Double) -> Void = { _, _ in }
    @ObservationIgnored var playOther: (JFItem) -> Void = { _ in }
    @ObservationIgnored private var session: JellyfinPlayback?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var mayFallBack: Bool
    @ObservationIgnored private var stopped = false
    #if os(tvOS)
    @ObservationIgnored var timelineFocused = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var remoteSeek = RemoteSeek()
    #endif

    init(item: JFItem, stream: Player.StreamInfo, client: JellyfinClient, from start: Double?, mayFallBack: Bool) {
        self.item = item
        self.client = client
        self.mayFallBack = mayFallBack
        // mpv cannot draw text into Dolby Vision frames, so the captions are drawn above the video.
        player.setTextSubtitleInterceptionEnabled(true)
        tasks.append(Task { [weak self, player] in
            for await s in player.makeTextSubtitleStream() { self?.captions = s }
        })
        tasks.append(Task { [weak self, player] in
            for await e in player.makeEventStream() {
                guard let self, !Task.isCancelled else { return }
                guard e.generation == player.generation else { continue }
                if case let .stateChanged(s) = e.change { changed(to: s) }
                if case .pauseChanged = e.change { paused() }
            }
        })
        tasks.append(Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification) {
                self?.player.pause()
            }
        })
        open(stream, from: start)
    }

    var title: String { item.isEpisode ? (item.SeriesName ?? item.Name ?? "") : (item.Name ?? "") }
    var subtitle: String? { item.isEpisode ? item.displayTitle : item.ProductionYear.map(String.init) }
    var position: Double { target ?? player.position.inSeconds }
    var duration: Double {
        let d = player.duration.inSeconds
        return d > 0 ? d : Double(item.RunTimeTicks ?? 0) / 10_000_000
    }
    var isWaiting: Bool {
        switch player.state {
        case .idle, .loading, .buffering, .seeking: true
        default: false
        }
    }

    private func open(_ s: Player.StreamInfo, from start: Double?) {
        target = nil
        captions = nil
        player.load(s.url, playAutomatically: true, startTime: start.flatMap { $0 > 5 ? .seconds($0) : nil })
        session = JellyfinPlayback(client: client, itemID: item.Id, mediaSourceID: s.mediaSourceID, playSessionID: s.playSessionID, method: s.method) { [player] in
            let ended = player.state == .ended
            return ((ended ? player.duration : player.position).inSeconds, player.isPaused || ended)
        }
        session?.started()
        UIApplication.shared.isIdleTimerDisabled = true
        showControls()
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            guard let self, !player.isPlaybackReady else { return }
            failed()
        }
    }

    private func changed(to s: MPVPlaybackState) {
        switch s {
        case .ended: Task { await ended() }
        case .failed: failed()
        default: break
        }
    }

    private func paused() {
        UIApplication.shared.isIdleTimerDisabled = !player.isPaused
        session?.progress()
        showControls()
    }

    private func failed() {
        guard !stopped else { return }
        if mayFallBack {
            fallBack(item, player.position.inSeconds)
        } else {
            close()
        }
    }

    private func ended() async {
        guard !stopped else { return }
        endSession()
        guard item.isEpisode, UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true,
              let next = await client.nextEpisode(after: item), !stopped,
              let s = try? await client.playback(itemID: next.Id, engine: nil), !stopped else { close(); return }
        guard s.engine == .mpv else { playOther(next); return }
        item = next
        mayFallBack = true
        open(s, from: nil)
    }

    private func endSession() {
        #if os(tvOS)
        endScanning()
        seekTask?.cancel()
        #endif
        session?.stop()
        session = nil
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        endSession()
        (tasks + [hideTask, watchdog, seekTask].compactMap { $0 }).forEach { $0.cancel() }
        player.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Controls

    func togglePlay() {
        player.togglePlayback()
        showControls()
    }

    #if os(tvOS)
    func step(forward: Bool) {
        guard scanTask == nil else { return }
        skip(remoteSeek.step(forward: forward, at: ProcessInfo.processInfo.systemUptime))
    }

    func beginScanning(forward: Bool) {
        guard timelineFocused, !stopped, scanTask == nil else { return }
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, timelineFocused, !stopped else { return }
                skip(remoteSeek.step(forward: forward, at: ProcessInfo.processInfo.systemUptime))
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
    }

    func endScanning() {
        scanTask?.cancel()
        scanTask = nil
        remoteSeek = RemoteSeek()
    }
    #endif

    func skip(_ seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        let t = min(max(0, seconds), max(0, duration - 1))
        target = t
        showControls()
        seekTask?.cancel()
        // Quick presses add up; the player jumps once they pause.
        seekTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self else { return }
            _ = try? await player.seekAndWait(to: .seconds(t))
            guard !Task.isCancelled else { return }
            target = nil
            session?.progress()
        }
    }

    /// Shows the controls; they go away after a few seconds while the video plays.
    func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, !player.isPaused, !isWaiting else { return }
            controlsVisible = false
        }
    }

    func selectAudio(_ t: MPVMediaTrack) { player.selectTrack(t.id); showControls() }
    func selectSubtitle(_ t: MPVMediaTrack?) {
        captions = nil
        player.selectSubtitle(t?.id)
        showControls()
    }
}

struct MPVScreen: View {
    let model: MPVPlayback
    #if os(tvOS)
    @FocusState private var barFocused: Bool
    #else
    @State private var dragging: Double?
    #endif

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MPVVideoPlayer(player: model.player).ignoresSafeArea()
            if let c = model.captions {
                MPVTextSubtitleOverlay(snapshot: c, videoSize: videoSize) { r in
                    Text(r.text)
                        .font(.system(size: captionSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 3, y: 1)
                        .multilineTextAlignment(.center)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            if model.isWaiting { ProgressView().controlSize(.large).tint(.white) }
            controls
        }
        .animation(.easeOut(duration: 0.2), value: model.controlsVisible)
        .persistentSystemOverlays(.hidden)
        #if os(tvOS)
        .onAppear { barFocused = true }
        .onChange(of: barFocused, initial: true) { _, focused in
            model.timelineFocused = focused
            if !focused { model.endScanning() }
        }
        .onDisappear { model.endScanning() }
        .onPlayPauseCommand { model.togglePlay() }
        .onExitCommand {
            if model.controlsVisible, !model.player.isPaused, !model.isWaiting {
                barFocused = true
                model.controlsVisible = false
            } else {
                model.close()
            }
        }
        .onChange(of: model.controlsVisible) { _, shown in if !shown { barFocused = true } }
        #endif
    }

    private var videoSize: CGSize? {
        model.player.mediaInformation.presentationDimensions.map { CGSize(width: $0.width, height: $0.height) }
    }

    private var captionSize: CGFloat {
        #if os(tvOS)
        48
        #elseif os(visionOS)
        36
        #else
        22
        #endif
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.title).font(.title3.weight(.semibold)).lineLimit(1)
            if let s = model.subtitle { Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private var trackMenus: some View {
        HStack(spacing: 20) {
            if model.player.audioTracks.count > 1 {
                Menu {
                    ForEach(model.player.audioTracks, id: \.self) { t in
                        Button { model.selectAudio(t) } label: { trackLabel(t, selected: t.isSelected) }
                    }
                } label: { Label("Audio", systemImage: "waveform") }
            }
            if !model.player.subtitleTracks.isEmpty {
                Menu {
                    let current = model.player.selectedSubtitle()?.id
                    Button { model.selectSubtitle(nil) } label: {
                        if current == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
                    }
                    ForEach(model.player.subtitleTracks, id: \.self) { t in
                        Button { model.selectSubtitle(t) } label: { trackLabel(t, selected: t.id == current) }
                    }
                } label: { Label("Subtitles", systemImage: "captions.bubble") }
            }
        }
    }

    @ViewBuilder
    private func trackLabel(_ t: MPVMediaTrack, selected: Bool) -> some View {
        let language = t.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        let name = [language, t.title].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let text = name.isEmpty ? "Track \(t.mpvID)" : name.joined(separator: " · ")
        if selected { Label(text, systemImage: "checkmark") } else { Text(text) }
    }

    private func clock(_ s: Double) -> String {
        Duration.seconds(max(0, s)).formatted(.time(pattern: s >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    #if os(tvOS)
    /// Hidden means fully hidden: over HDR video even 1% of white can be seen. Only the bar's button itself stays,
    /// with nothing drawn in it, because a view that is hidden as a whole cannot keep the focus.
    private var controls: some View {
        let shown = model.controlsVisible ? 1.0 : 0
        return VStack(alignment: .leading, spacing: 24) {
            Spacer()
            HStack(alignment: .bottom) {
                heading
                Spacer()
                if model.player.isPaused { Image(systemName: "pause.fill").font(.title2) }
            }
            .opacity(shown)
            // The bar keeps the focus while the controls are hidden, so the remote always works.
            Button { model.togglePlay() } label: {
                VStack(spacing: 10) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.3))
                            Capsule().fill(.white)
                                .frame(width: g.size.width * min(1, max(0, model.position / max(1, model.duration))))
                        }
                    }
                    .frame(height: barFocused ? 14 : 8)
                    HStack {
                        Text(clock(model.position))
                        Spacer()
                        Text("-" + clock(model.duration - model.position))
                    }
                    .font(.caption).monospacedDigit()
                }
                .opacity(shown)
                .contentShape(Rectangle())
            }
            .buttonStyle(BarButtonStyle())
            .focused($barFocused)
            .onMoveCommand { d in
                switch d {
                case .left: model.step(forward: false)
                case .right: model.step(forward: true)
                default: model.showControls()
                }
            }
            .accessibilityLabel("Playback position")
            .accessibilityValue(clock(model.position))
            trackMenus.disabled(!model.controlsVisible).opacity(shown)
        }
        .padding(.horizontal, 80)
        .padding(.bottom, 50)
        .foregroundStyle(.white)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).frame(height: 480).opacity(shown)
        }
        .ignoresSafeArea()
    }

    private struct BarButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }
    #else
    private var controls: some View {
        ZStack {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if model.controlsVisible { model.controlsVisible = false } else { model.showControls() } }
            if model.controlsVisible {
                VStack {
                    HStack(alignment: .top, spacing: 16) {
                        Button("Close", systemImage: "xmark") { model.close() }.labelStyle(.iconOnly)
                        heading
                        Spacer()
                        trackMenus.labelStyle(.iconOnly)
                    }
                    Spacer()
                    HStack(spacing: 48) {
                        Button("Back 10 seconds", systemImage: "gobackward.10") { model.skip(-10) }
                        Button(model.player.isPaused ? "Play" : "Pause", systemImage: model.player.isPaused ? "play.fill" : "pause.fill") { model.togglePlay() }
                            .font(.largeTitle)
                        Button("Forward 10 seconds", systemImage: "goforward.10") { model.skip(10) }
                    }
                    .labelStyle(.iconOnly).font(.title)
                    Spacer()
                    HStack(spacing: 14) {
                        Text(clock(dragging ?? model.position))
                        Slider(value: Binding(get: { dragging ?? min(model.position, model.duration) }, set: { dragging = $0; model.showControls() }),
                               in: 0 ... max(1, model.duration)) { editing in
                            if !editing, let d = dragging { model.seek(to: d); dragging = nil }
                        }
                        .accessibilityLabel("Playback position")
                        Text("-" + clock(model.duration - (dragging ?? model.position)))
                    }
                    .font(.caption).monospacedDigit()
                }
                .padding(24)
                .foregroundStyle(.white)
                .background { Color.black.opacity(0.4).ignoresSafeArea().allowsHitTesting(false) }
                .transition(.opacity)
            }
        }
    }
    #endif
}

private extension Duration {
    var inSeconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
#endif
