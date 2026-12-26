import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmSignOut = false
    @State private var showJellyfin = false
    @AppStorage("autoplayPreviews") private var autoplayPreviews = true
    @AppStorage("autoplayNext") private var autoplayNext = true
    #if os(visionOS)
    @AppStorage(CurvedPlayerViewController.setting) private var curvedScreen = false
    #endif
    @AppStorage("previewsMuted") private var previewsMuted = false

    var body: some View {
        Form {
            Section("Account") {
                InfoRow("Signed in as", value: app.me?.name ?? "")
                Button("Sign out", role: .destructive) { confirmSignOut = true }
            }
            Section("Server") {
                InfoRow("Address", value: app.serverURL)
                InfoRow("HolyArrs version", value: app.serverVersion ?? "…")
                InfoRow("Role", value: (app.me?.role ?? "").capitalized)
                InfoRow("Signed in with", value: signedInWith)
                if app.readOnly {
                    Label("Debug read-only mode: changes are blocked.", systemImage: "lock").foregroundStyle(.orange)
                }
            }
            Section("Jellyfin (for playback)") {
                if let j = app.jellyfin {
                    InfoRow("Server", value: j.server)
                    InfoRow("User", value: j.userName ?? j.userID)
                }
                Button(app.jellyfin == nil ? "Connect Jellyfin…" : "Connect a different Jellyfin user…") { showJellyfin = true }
            }
            Section("Playback") {
                Toggle("Autoplay trailer previews", isOn: $autoplayPreviews)
                Toggle("Play previews muted", isOn: $previewsMuted)
                    .disabled(!autoplayPreviews)
                Toggle("Autoplay next episode", isOn: $autoplayNext)
                #if os(visionOS)
                Toggle("Curved screen", isOn: $curvedScreen)
                #endif
            }
            Section("Messages") {
                NavigationLink("Messages", value: Route.messages)
            }
            Section("App") {
                InfoRow("Version", value: appVersion)
                #if os(visionOS)
                InfoRow("Device", value: "Apple Vision Pro")
                #elseif os(tvOS)
                InfoRow("Device", value: "Apple TV")
                #else
                InfoRow("Device", value: UIDevice.current.model)
                #endif
            }
        }
        .confirmationDialog("Sign out of HolyArrs?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showJellyfin) { JellyfinConnectSheet { showJellyfin = false } }
    }

    private var signedInWith: String {
        switch app.client?.credential {
        case .apiKey: app.client?.usingAppSignIn == true ? "App sign-in" : "API key"
        case .session: app.me?.auth_method?.isEmpty == false ? (app.me?.auth_method ?? "").capitalized : "Password"
        case nil: ""
        }
    }

    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// A line that only tells something. On Apple TV it can be selected all the same: the remote scrolls by moving the
/// selection, so lines that cannot be selected were jumped over and could stay off the screen.
private struct InfoRow: View {
    let title: String
    let value: String
    @FocusState private var focused: Bool

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        #if os(tvOS)
        LabeledContent(title, value: value)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(.white.opacity(focused ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .focusable()
            .focused($focused)
            .accessibilityElement(children: .combine)
        #else
        LabeledContent(title, value: value)
        #endif
    }
}

/// Connects a Jellyfin user for playback when HolyArrs was signed in another way (for example with an API key).
struct JellyfinConnectSheet: View {
    @Environment(AppModel.self) private var app
    let done: () -> Void
    @AppStorage("lastJellyfinServer") private var server = JellyfinAuth.defaultServer
    @State private var name = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Jellyfin") {
                    TextField("Address", text: $server).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("User name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }
                if let error { Section { Text(error).foregroundStyle(.yellow) } }
                Section {
                    Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }
                        .disabled(busy || name.isEmpty)
                }
            }
            .navigationTitle("Connect Jellyfin")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) } }
        }
        #if os(visionOS)
        .frame(minWidth: 560, minHeight: 460)
        #endif
    }

    private func connect() async {
        busy = true
        defer { busy = false }
        do {
            app.saveJellyfin(try await JellyfinAuth.signIn(server: server, name: name, password: password))
            done()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// My messages (`/messages`). Marking read is an explicit button, never automatic.
struct MessagesView: View {
    @Environment(AppModel.self) private var app
    @State private var state: Loadable<MessagesAnswer> = .loading
    @State private var actionError: String?

    var body: some View {
        PageScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeading(text: "Messages", padded: false)
                ActionErrorBanner(message: $actionError)
                LoadView(state: state, retry: load) { m in
                    let msgs = m.messages ?? []
                    if msgs.isEmpty {
                        EmptyNote(title: "No messages", systemImage: "bell")
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(msgs) { msg in
                                if let id = msg.title_id {
                                    NavigationLink(value: Route.libraryTitle(id)) { MessageLine(msg: msg) }
                                        .rowButton(corner: 18)
                                } else {
                                    MessageLine(msg: msg).readable()
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 20)
        }
        .toolbar {
            if (state.value?.unread ?? 0) > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button("Mark all read") { Task { await markRead() } }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let c = app.client else { return }
        do { state = .loaded(try await c.get("/messages?limit=100")) }
        catch is CancellationError {}
        catch { state = .failed(error.localizedDescription) }
    }

    private func markRead() async {
        guard let c = app.client else { return }
        do { try await c.post("/messages/read"); await load() } catch { actionError = error.localizedDescription }
    }
}

private struct MessageLine: View {
    let msg: Message

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Circle().fill(msg.read_at == nil ? Color.accentColor : .clear).frame(width: 12, height: 12).padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                Text(msg.text ?? "").font(.xCallout).frame(maxWidth: .infinity, alignment: .leading)
                Text([HADate.parse(msg.created_at)?.relative, msg.kind?.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.joined(separator: " · "))
                    .font(.xCaption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }
}

private extension View {
    /// Lets the Apple TV remote stop at text that does nothing when clicked.
    func readable() -> some View { modifier(Readable()) }
}

private struct Readable: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .background(.white.opacity(focused ? 0.2 : 0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .focusable()
            .focused($focused)
        #else
        content
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        #endif
    }
}
