import SwiftUI

/// A ScrollView that also scrolls with mouse and trackpad click-and-drag on visionOS, where the system scroll
/// view does not follow a pointer drag. Only pointer events are handled here (gaze-and-pinch and touch keep the
/// system behaviour), and each drag locks to one direction after a few points, so in a vertical page a sideways
/// drag on a row moves the row and an up-down drag moves the page.
struct PageScrollView<Content: View>: View {
    let axes: Axis.Set
    var position: Binding<ScrollPosition>?
    @ViewBuilder let content: () -> Content

    @State private var own = ScrollPosition()
    @State private var offset: CGPoint = .zero
    @State private var drag: Drag?

    private struct Drag {
        var start: CGPoint
        var startOffset: CGPoint
        var locked: Axis?
    }

    init(_ axes: Axis.Set = .vertical, position: Binding<ScrollPosition>? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.axes = axes
        self.position = position
        self.content = content
    }

    var body: some View {
        #if os(visionOS)
        ScrollView(axes) { content() }
            .scrollPosition(position ?? $own)
            .onScrollGeometryChange(for: CGPoint.self, of: { $0.contentOffset }) { _, new in offset = new }
            .simultaneousGesture(pointerDrag)
        #elseif os(tvOS)
        // Each sideways row is a focus section: pressing up or down from any card reaches the next row,
        // even when no card sits straight above or below.
        Group {
            if let position {
                ScrollView(axes) { content() }.scrollPosition(position)
            } else {
                ScrollView(axes) { content() }
            }
        }
        .modifier(RowFocusSection(on: axes == .horizontal))
        // Pages run edge to edge like Netflix; text keeps its own gutter and rows scroll off the screen edges.
        .ignoresSafeArea(edges: axes == .vertical ? .horizontal : [])
        #else
        if let position {
            ScrollView(axes) { content() }.scrollPosition(position)
        } else {
            ScrollView(axes) { content() }
        }
        #endif
    }

    #if os(visionOS)
    private var pointerDrag: some Gesture {
        SpatialEventGesture()
            .onChanged { events in
                guard let e = events.first(where: { $0.kind == .pointer }) else { return }
                if drag == nil { drag = Drag(start: e.location, startOffset: offset, locked: nil) }
                guard var d = drag else { return }
                let dx = e.location.x - d.start.x
                let dy = e.location.y - d.start.y
                if d.locked == nil {
                    guard hypot(dx, dy) > 8 else { return }
                    d.locked = abs(dx) > abs(dy) ? .horizontal : .vertical
                    drag = d
                }
                var pos = position?.wrappedValue ?? own
                switch d.locked {
                case .vertical? where axes.contains(.vertical):
                    pos.scrollTo(y: max(0, d.startOffset.y - dy))
                case .horizontal? where axes.contains(.horizontal):
                    pos.scrollTo(x: max(0, d.startOffset.x - dx))
                default:
                    return
                }
                if let position { position.wrappedValue = pos } else { own = pos }
            }
            .onEnded { _ in drag = nil }
    }
    #endif
}

#if os(tvOS)
/// Keeps the page at the very top while focus is in the Featured row: the system scrolls a focused card towards the
/// middle of the screen, which pushed the trailer up. Real moves to the rows below go further than this.
struct PinnedTop: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        if target.rect.minY < context.containerSize.height * 0.3 { target.rect.origin.y = 0 }
    }
}

private struct RowFocusSection: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.focusSection() } else { content }
    }
}
#endif

/// Remember the card that opened a detail page, even when tvOS clears focus during the push.
struct DiscoveryPage<Content: View>: View {
    var firstNewID: String? = nil
    @ViewBuilder let content: () -> Content

    #if os(tvOS)
    @FocusState private var focus: String?
    @State private var lastCard: String?
    @State private var returnTo: String?
    #endif

    var body: some View {
        #if os(tvOS)
        ScrollViewReader { proxy in
            PageScrollView { content() }
                .environment(\.discoveryFocus, $focus)
                .onChange(of: focus) { _, id in
                    if let id { lastCard = id }
                }
                .onDisappear { returnTo = lastCard }
                .onChange(of: firstNewID) { _, id in
                    if let id { returnTo = id }
                }
                .task(id: returnTo) {
                    guard let id = returnTo else { return }
                    // Materialize a lazy row before asking the focus engine to select its link.
                    proxy.scrollTo(id, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    focus = id
                    returnTo = nil
                }
        }
        #else
        PageScrollView { content() }
        #endif
    }
}

#if os(tvOS)
extension EnvironmentValues {
    @Entry var discoveryFocus: FocusState<String?>.Binding?
}
#endif

struct DiscoveryFocus: ViewModifier {
    let id: String?
    #if os(tvOS)
    @Environment(\.discoveryFocus) private var binding
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.modifier(BoundFocus(binding: binding, id: id))
        #else
        content
        #endif
    }
}
