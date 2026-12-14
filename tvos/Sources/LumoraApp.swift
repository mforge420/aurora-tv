import SwiftUI

@main
struct LumoraApp: App {
    @StateObject private var lib = Library.shared
    @StateObject private var pc = PlayerController.shared
    @StateObject private var portal = Portal.shared
    @StateObject private var epg = EPGStore.shared
    @StateObject private var vod = VODLibrary.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(lib)
                .environmentObject(pc)
                .environmentObject(portal)
                .environmentObject(epg)
                .environmentObject(vod)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var portal: Portal
    @EnvironmentObject var pc: PlayerController
    @EnvironmentObject var vod: VODLibrary
    @ObservedObject private var reminders = Reminders.shared
    @State private var tab = 0
    @State private var link: URL?              // lumoratv:// link from the Top Shelf, handled once the app is ready
    @State private var showLive = false
    @State private var vodItem: PlayItem?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if !lib.ready {
                ProgressView().scaleEffect(1.6)
            } else if lib.sources.isEmpty {
                WelcomeView()
            } else {
                TabView(selection: $tab) {
                    LiveView().tag(0).tabItem { Text("Live TV") }
                    GuideView().tag(1).tabItem { Text("TV Guide") }
                    SportsView().tag(2).tabItem { Text("Sports") }
                    VODBrowser(kind: .movies).tag(3).tabItem { Text("Movies") }
                    VODBrowser(kind: .series).tag(4).tabItem { Text("Series") }
                    SearchView().tag(5).tabItem { Image(systemName: "magnifyingglass") }
                    SettingsView().tag(6).tabItem { Text("Settings") }
                }
            }
            VStack {
                Spacer()
                if let l = lib.loading { Badge(text: l, spinner: true) }
                if let t = lib.toast { Badge(text: t, spinner: false) }
            }
            .padding(.bottom, 50)
            .animation(.easeOut(duration: 0.2), value: lib.toast)
        }
        .onOpenURL { link = $0; openLink() }
        .reminderAlert()
        .onChange(of: reminders.openLive) { _, o in
            guard o else { return }
            reminders.openLive = false
            // a movie may be closing first
            let pending = reminders.pendingChannel
            Task {
                try? await Task.sleep(for: .milliseconds(pending != nil ? 1000 : 100))
                if let p = pending { reminders.pendingChannel = nil; pc.play(p.0, in: p.1) }
                vodItem = nil; tab = 0; showLive = true
            }
        }
        .fullScreenCover(isPresented: $showLive) { FullPlayerView() }
        .fullScreenCover(isPresented: Binding(get: { vodItem != nil }, set: { if !$0 { vodItem = nil } })) {
            if let it = vodItem { VODPlayerView(items: [it], index: 0, fromStart: false) }
        }
        .task {
            await lib.start()
            portal.start()
            openLink()
            // the Top Shelf shows movies & series: have the catalog ready (from the cache when possible)
            Task { await vod.ensureLoaded(); TopShelf.shared.publish() }
            History.shared.start()
            switch UserDefaults.standard.string(forKey: "screen") {
            case "guide": tab = 1
            case "sports": tab = 2
            case "movies", "moviedetail", "movieplay": tab = 3
            case "series", "seriesdetail", "episodeplay": tab = 4
            case "search": tab = 5
            case "settings": tab = 6
            default: break
            }
        }
    }
}

extension RootView {
    /// lumoratv://channel?id=… plays a channel; lumoratv://play?id=… resumes a movie / episode
    @MainActor func openLink() {
        guard lib.ready, let u = link, let c = URLComponents(url: u, resolvingAgainstBaseURL: false),
              let id = c.queryItems?.first(where: { $0.name == "id" })?.value else { return }
        link = nil
        switch u.host {
        case "channel":
            let all = lib.channels(in: Library.allGroup)
            guard let ch = all.first(where: { $0.id == id }) else { lib.show("That channel isn't in the current playlist"); return }
            vodItem = nil
            tab = 0
            pc.play(ch, in: all)
            showLive = true
        case "play":       // resume a movie / episode
            Task {
                if TopShelf.shared.item(id) == nil { await vod.ensureLoaded() }
                guard let it = TopShelf.shared.item(id) else { return }
                showLive = false
                vodItem = it
            }
        case "movie", "series":    // open the title's page
            let host = u.host ?? ""
            Task {
                await vod.ensureLoaded()
                guard let c = vod.catalog else { return }
                if host == "movie", let m = c.movies.first(where: { $0.id == id }) { showLive = false; vodItem = nil; tab = 3; vod.openRequest = .movie(m) }
                if host == "series", let s = c.series.first(where: { $0.id == id }) { showLive = false; vodItem = nil; tab = 4; vod.openRequest = .series(s) }
            }
        default: break
        }
    }
}

struct Badge: View {
    let text: String
    let spinner: Bool
    var body: some View {
        HStack(spacing: 16) {
            if spinner { ProgressView() }
            Text(text).font(.system(size: 26, weight: .medium))
        }
        .padding(.horizontal, 30).padding(.vertical, 18)
        .background(Capsule().fill(Theme.panel.opacity(0.95)))
        .shadow(radius: 20)
    }
}
