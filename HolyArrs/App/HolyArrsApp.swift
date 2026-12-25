import SwiftUI

@main
struct HolyArrsApp: App {
    @UIApplicationDelegateAdaptor(OfflineAppDelegate.self) private var offlineDelegate
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(.dark)
                #if os(tvOS)
                .font(.xBody)
                #endif
                .tint(Color(red: 0.95, green: 0.23, blue: 0.18))
                .onOpenURL { url in
                    guard let link = AppLink(url) else { return }
                    Player.closeForLink { app.pendingLink = link }
                }
                .task {
                    OfflineHooks.attach(app)
                    if app.phase == .starting { await app.start() } // closing a full-screen player runs this task again
                }
        }
        #if os(visionOS)
        .windowStyle(.plain)
        .defaultSize(width: 1680, height: 1050)
        #endif
        #if os(tvOS)
        .onChange(of: scenePhase) { _, p in if p == .background { TopShelf.scheduleRefresh() } }
        .backgroundTask(.appRefresh(TopShelf.refreshID)) {
            await TopShelf.scheduleRefresh() // the next one
            await app.refreshTopShelf()
        }
        #endif

    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            switch app.phase {
            case .starting:
                ProgressView("Connecting to HolyArrs").controlSize(.large)
            case .signedOut:
                SignInView()
            case .signedIn:
                MainTabs()
            case .offline:
                OfflineRoot()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AmbientBackground() }
        #if os(visionOS)
        .clipShape(RoundedRectangle(cornerRadius: 46, style: .continuous))
        #endif
    }
}

enum AppTab: String, Hashable, CaseIterable {
    case home, library, explore, search, requests, downloads, calendar, settings
}

struct MainTabs: View {
    @Environment(AppModel.self) private var app
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            #if os(tvOS)
            // First and as an icon: the bar has room for about six tabs, and the last ones scroll out of sight.
            Tab(value: AppTab.settings) { stack { SettingsView() } } label: {
                Image(systemName: "person.crop.circle").accessibilityLabel("Settings and sign out")
            }
            #endif
            Tab("Home", systemImage: "house", value: AppTab.home) { DebugStack(root: HomeView(), takesLinks: true) }
            Tab("Library", systemImage: "film.stack", value: AppTab.library) { stack { LibraryView() } }
            Tab("Explore", systemImage: "sparkles.tv", value: AppTab.explore) { stack { ExploreView() } }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) { stack { SearchView() } }
            Tab("Requests", systemImage: "tray.full", value: AppTab.requests) { stack { RequestsView() } }
            if app.me?.can("manage_library") == true {
                Tab("Downloads", systemImage: "arrow.down.circle", value: AppTab.downloads) { stack { DownloadsView() } }
            }
            Tab("Calendar", systemImage: "calendar", value: AppTab.calendar) { stack { CalendarView() } }
            #if !os(tvOS)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) { stack { SettingsView() } }
            #endif
        }
        #if os(iOS)
        .tabViewStyle(.sidebarAdaptable)
        #endif
        .onAppear {
            if let t = app.debugStartTab.flatMap(AppTab.init(rawValue:)) { tab = t }
            if app.pendingLink != nil { tab = .home }
        }
        .onChange(of: app.pendingLink) { _, link in if link != nil { tab = .home } }
    }

    @ViewBuilder
    private func stack<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        DebugStack(root: content())
    }
}

/// A NavigationStack that can open a debug route once (for simulator screenshots), and for Home the links from the Apple TV home screen.
struct DebugStack<Root: View>: View {
    @Environment(AppModel.self) private var app
    let root: Root
    var takesLinks = false
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            root.withRoutes()
                .environment(\.episodeNavigationPath, $path)
        }
        .onAppear {
            if let r = app.debugRoute {
                app.debugRoute = nil
                path.append(r)
            }
        }
        // The app may have just started, or be open on any page.
        .onChange(of: app.pendingLink, initial: true) { _, link in
            guard takesLinks, let link else { return }
            path = NavigationPath()
            // HomeView starts what has to play.
            if case let .open(route) = link { path.append(route); app.pendingLink = nil }
        }
    }
}
