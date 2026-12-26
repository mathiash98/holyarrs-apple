#if os(visionOS)
import AVKit
import RealityKit
import SwiftUI

/// Plays on a curved screen in the app's own window (Settings › Curved screen), so it also works inside the system
/// environments. The system player is always flat, so the picture, subtitles and controls are drawn here.
/// It stays in the window on purpose: an immersive space needs UIApplicationSupportsMultipleScenes, and with that on
/// the system player crashed on the device.
final class CurvedPlayerViewController: UIHostingController<CurvedScreen>, PlayerScreen {
    static let setting = "curvedScreen"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: setting) }

    var player: AVPlayer?
    var driver: PlayerDriver?
    var returnToShow: (() -> Void)?
    private let model: CurvedPlayback

    init(player: AVPlayer) {
        self.player = player
        model = CurvedPlayback(player: player)
        super.init(rootView: CurvedScreen(model: model))
        model.close = { [weak self] in self?.dismiss(animated: true) }
        model.goFlat = { [weak self] in
            guard let self else { return }
            model.stop()
            Player.switchScreen(from: self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var preferredContainerBackgroundStyle: UIContainerBackgroundStyle { .hidden }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { model.stop() }
        screenDidDisappear()
    }
}

/// What the curved screen shows: where the video is, its tracks and the current subtitle.
@MainActor @Observable
final class CurvedPlayback: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    let player: AVPlayer
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var goFlat: () -> Void = {}

    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var isPaused = true
    private(set) var isWaiting = true
    private(set) var aspect: Float = 16 / 9
    private(set) var caption = ""
    private(set) var title = ""
    private(set) var subtitle: String?
    private(set) var error: String?
    private(set) var audio: AVMediaSelectionGroup?
    private(set) var legible: AVMediaSelectionGroup?
    private(set) var controlsVisible = true

    @ObservationIgnored private var item: AVPlayerItem?
    @ObservationIgnored private var output: AVPlayerItemLegibleOutput?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Where a skip is going, so quick presses add up.
    @ObservationIgnored private var target: Double?

    init(player: AVPlayer) {
        self.player = player
        super.init()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        showControls()
    }

    func stop() {
        ticker?.cancel()
        hideTask?.cancel()
        if let output { item?.remove(output) }
        output = nil
    }

    private func set<T: Equatable>(_ path: ReferenceWritableKeyPath<CurvedPlayback, T>, _ v: T) {
        if self[keyPath: path] != v { self[keyPath: path] = v }
    }

    private func tick() {
        // The next episode comes in the same player.
        if player.currentItem !== item { follow(player.currentItem) }
        let now = target ?? player.currentTime().seconds
        if now.isFinite { set(\.position, max(0, now)) }
        if let d = item?.duration.seconds, d.isFinite { set(\.duration, d) }
        set(\.isPaused, player.timeControlStatus == .paused)
        set(\.isWaiting, player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        if let s = item?.presentationSize, s.width > 0, s.height > 0 { set(\.aspect, Float(s.width / s.height)) }
        set(\.error, item?.status == .failed ? (item?.error?.localizedDescription ?? "This video could not be played.") : nil)
    }

    private func follow(_ new: AVPlayerItem?) {
        if let output { item?.remove(output) }
        output = nil
        item = new
        caption = ""
        audio = nil
        legible = nil
        target = nil
        guard let new else { return }
        func text(_ id: AVMetadataIdentifier) -> String? { new.externalMetadata.first { $0.identifier == id }?.value as? String }
        title = text(.commonIdentifierTitle) ?? ""
        subtitle = text(.iTunesMetadataTrackSubTitle)
        let out = AVPlayerItemLegibleOutput()
        out.suppressesPlayerRendering = true
        out.setDelegate(self, queue: .main)
        new.add(out)
        output = out
        Task { [weak self] in
            let a = try? await new.asset.loadMediaSelectionGroup(for: .audible)
            let l = try? await new.asset.loadMediaSelectionGroup(for: .legible)
            guard let self, self.item === new else { return }
            self.audio = a
            self.legible = l
        }
    }

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString], nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map(\.string).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        MainActor.assumeIsolated { caption = text }
    }

    nonisolated func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        MainActor.assumeIsolated { caption = "" }
    }

    // MARK: Controls

    func togglePlay() {
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        showControls()
    }

    func skip(_ seconds: Double) { seek(to: (target ?? position) + seconds) }

    func seek(to seconds: Double) {
        let t = min(max(0, seconds), max(0, duration - 1))
        target = t
        position = t
        showControls()
        Task {
            _ = await player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
            if target == t { target = nil }
        }
    }

    func selected(in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? { item?.currentMediaSelection.selectedMediaOption(in: group) }

    func select(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup) {
        item?.select(option, in: group)
        if group === legible { caption = "" }
        showControls()
    }

    func toggleControls() { if controlsVisible { controlsVisible = false } else { showControls() } }

    /// Shows the controls; they go away after a few seconds while the video plays.
    func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            do {
                repeat { try await Task.sleep(for: .seconds(6)) } while self?.isPaused == true || self?.isWaiting == true
            } catch { return }
            self?.controlsVisible = false
        }
    }
}

struct CurvedScreen: View {
    let model: CurvedPlayback
    /// Degrees from edge to edge.
    @AppStorage("curvedScreenAngle") private var degrees = 60.0
    @AppStorage("curvedScreenDim") private var dim = true
    @State private var screen = ModelEntity()
    @State private var built: CurvedShape?
    @State private var dragging: Double?
    @Environment(\.physicalMetrics) private var metrics

    var body: some View {
        GeometryReader { g in
            let metres = SIMD2<Float>(Float(metrics.convert(g.size.width, to: .meters)), Float(metrics.convert(g.size.height, to: .meters)))
            let shape = CurvedShape(angle: Float(degrees * .pi / 180), aspect: model.aspect, fitting: metres)
            let depth = metrics.convert(CGFloat(shape.depth), from: .meters)
            ZStack {
                RealityView { content in
                    screen.model = ModelComponent(mesh: .generatePlane(width: 0.01, height: 0.01), materials: [VideoMaterial(avPlayer: model.player)])
                    // The picture itself takes the taps: an invisible view over it did not get them once the controls were gone.
                    screen.components.set(InputTargetComponent())
                    content.add(screen)
                    build(shape)
                }
                .onChange(of: shape) { _, s in build(s) }
                .frame(width: g.size.width, height: g.size.height)
                .frame(depth: 0)
                .gesture(TapGesture().targetedToEntity(screen).onEnded { _ in model.toggleControls() })
                .accessibilityLabel("Show or hide the controls")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.toggleControls() }
                messages(height: metrics.convert(CGFloat(shape.height), from: .meters))
                    .offset(z: 30)
                    .allowsHitTesting(false)
            }
            // The edges come out in front of the window, where they would be cut off.
            .preferredWindowClippingMargins(.front, depth + 60)
        }
        .ornament(visibility: model.controlsVisible ? .visible : .hidden, attachmentAnchor: .scene(.bottom), contentAlignment: .top) { controls }
        .ornament(visibility: model.controlsVisible ? .visible : .hidden, attachmentAnchor: .scene(.topLeading), contentAlignment: .bottomLeading) { corner }
        .persistentSystemOverlays(model.controlsVisible ? .automatic : .hidden)
        .preferredSurroundingsEffect(dim ? .dark : nil)
    }

    private func build(_ s: CurvedShape) {
        guard s != built, s.chord > 0.01, let mesh = try? s.mesh() else { return }
        screen.model?.mesh = mesh
        screen.components.set(CollisionComponent(shapes: s.touchShapes(), isStatic: true))
        built = s
    }

    private func messages(height: CGFloat) -> some View {
        ZStack {
            if let e = model.error {
                Text(e).font(.title3).padding(24).glassBackgroundEffect()
            } else if model.isWaiting {
                ProgressView().controlSize(.large)
            }
            if !model.caption.isEmpty {
                Text(model.caption)
                    .font(.system(size: max(24, height * 0.045), weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 3, y: 1)
                    .multilineTextAlignment(.center)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, height * 0.05)
            }
        }
        .frame(height: height)
    }

    /// Top left: back, flat or curved, and the room behind.
    private var corner: some View {
        HStack(spacing: 12) {
            Button("Back", systemImage: "chevron.backward") { model.close() }
            Button("Flat screen", systemImage: "pano.fill") { model.goFlat() }
                .help("Flat screen")
            Button(dim ? "Brighten background" : "Dim background", systemImage: dim ? "moon.fill" : "moon") { dim.toggle(); model.showControls() }
                .help(dim ? "Brighten background" : "Dim background")
        }
        .labelStyle(.iconOnly)
        .padding(12)
        .glassBackgroundEffect()
        .padding(.bottom, 16)
    }

    private var controls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.headline).lineLimit(1)
                    if let s = model.subtitle { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Back 10 seconds", systemImage: "gobackward.10") { model.skip(-10) }
                Button(model.isPaused ? "Play" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill") { model.togglePlay() }
                Button("Forward 10 seconds", systemImage: "goforward.10") { model.skip(10) }
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    if let g = model.audio, g.options.count > 1 { trackMenu("Audio", "waveform", g, off: false) }
                    if let g = model.legible, !g.options.isEmpty { trackMenu("Subtitles", "captions.bubble", g, off: true) }
                    Menu {
                        Picker("Curve", selection: $degrees) {
                            Text("Gentle").tag(35.0)
                            Text("Medium").tag(60.0)
                            Text("Strong").tag(90.0)
                        }
                    } label: { Label("Curve", systemImage: "pano") }
                }
                .frame(maxWidth: .infinity)
            }
            .labelStyle(.iconOnly)
            HStack(spacing: 14) {
                Text(clock(dragging ?? model.position))
                Slider(value: Binding(get: { dragging ?? min(model.position, max(1, model.duration)) }, set: { dragging = $0; model.showControls() }),
                       in: 0 ... max(1, model.duration)) { editing in
                    if !editing, let d = dragging { model.seek(to: d); dragging = nil }
                }
                .accessibilityLabel("Playback position")
                Text("-" + clock(model.duration - (dragging ?? model.position)))
            }
            .font(.caption).monospacedDigit()
        }
        .padding(20)
        .frame(width: 860)
        .glassBackgroundEffect()
        .padding(.top, 20)
    }

    private func trackMenu(_ name: String, _ icon: String, _ g: AVMediaSelectionGroup, off: Bool) -> some View {
        Menu {
            let current = model.selected(in: g)
            if off { choice("Off", current == nil) { model.select(nil, in: g) } }
            ForEach(g.options, id: \.self) { o in
                choice(o.displayName, o == current) { model.select(o, in: g) }
            }
        } label: { Label(name, systemImage: icon) }
    }

    private func choice(_ name: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { if on { Label(name, systemImage: "checkmark") } else { Text(name) } }
    }

    private func clock(_ s: Double) -> String {
        Duration.seconds(max(0, s)).formatted(.time(pattern: s >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// The button that turns the flat system player into the curved screen. Apps cannot add to the system player's own
/// corner buttons, so it sits right above them. It shows at first and while paused; otherwise looking at it brings it back.
struct CurveButton: View {
    let player: AVPlayer
    let action: () -> Void
    @State private var shown = true
    @State private var paused = false

    static func ornament(player: AVPlayer, action: @escaping () -> Void) -> UIOrnament {
        UIHostingOrnament(sceneAnchor: .topLeading, contentAlignment: .bottomLeading) { CurveButton(player: player, action: action) }
    }

    var body: some View {
        let visible = shown || paused
        Button("Curved screen", systemImage: "pano", action: action)
            .labelStyle(.iconOnly)
            .help("Curved screen")
            .padding(12)
            .glassBackgroundEffect()
            .hoverEffect { effect, isActive, _ in effect.opacity(isActive || visible ? 1 : 0) }
            .padding(.bottom, 16)
            .task {
                let start = Date.now
                while !Task.isCancelled {
                    paused = player.timeControlStatus == .paused
                    shown = Date.now.timeIntervalSince(start) < 10
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
    }
}
#endif
