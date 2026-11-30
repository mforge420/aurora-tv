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
    @State private var tab = 0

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
        .task {
            await lib.start()
            portal.start()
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
