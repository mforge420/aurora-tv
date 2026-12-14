import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var portal: Portal
    @State private var showAdd = false
    @State private var confirmRemove: Source?
    @ObservedObject private var shelf = TopShelf.shared
    @ObservedObject private var reminders = Reminders.shared
    @ObservedObject private var vod = VODLibrary.shared
    @State private var syncing = false
    @State private var syncResult: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                section("Playlists") {
                    ForEach(lib.sources) { s in playlistRow(s) }
                    Button { showAdd = true } label: { Label("Add playlist", systemImage: "plus") }.buttonStyle(PillStyle(primary: true))
                }
                section("Remote management") {
                    Text("Manage this Apple TV's playlists from the Lumora website, from anywhere.").font(.system(size: 26)).foregroundStyle(Theme.text2)
                    PairingStatus()
                    HStack(spacing: 20) {
                        if portal.enabled {
                            Button("Check now") { Task { await portal.sync() } }.buttonStyle(PillStyle())
                            Button("Turn off") { portal.disable() }.buttonStyle(PillStyle())
                        } else {
                            Button("Pair with the website") { Task { await portal.enable() } }.buttonStyle(PillStyle(primary: true))
                        }
                    }
                }
                section("Channel categories") {
                    Text("On the Live tab, hold OK on a category to move or hide it, and hold OK on a favorite to reorder it. These changes are kept on this Apple TV, for \(lib.active?.name ?? "this playlist").")
                        .font(.system(size: 24)).foregroundStyle(Theme.text2)
                    if lib.layout.hidden.isEmpty {
                        Text("No categories hidden on this TV.").font(.system(size: 24)).foregroundStyle(Theme.muted)
                    } else {
                        ForEach(lib.layout.hidden, id: \.self) { g in
                            HStack(spacing: 20) {
                                Image(systemName: "eye.slash").foregroundStyle(Theme.muted)
                                Text(displayGroup(g)).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                                Spacer()
                                Button("Show again") { lib.showGroup(g) }.buttonStyle(PillStyle())
                            }
                            .focusSection()
                        }
                    }
                    HStack(spacing: 20) {
                        Button("Show all categories") { lib.showAllGroups() }.buttonStyle(PillStyle()).disabled(lib.layout.hidden.isEmpty)
                        Button("Reset category order") { lib.resetGroupOrder(); lib.show("Category order reset") }.buttonStyle(PillStyle()).disabled(lib.layout.order.isEmpty)
                    }
                    if let n = lib.active?.hiddenLive.count, n > 0 {
                        Text("\(n) more hidden on the Lumora website (change those there).").font(.system(size: 22)).foregroundStyle(Theme.muted)
                    }
                }
                section("Movie & series language") {
                    Text("Which movies and series show (in search, lists, categories and Top Shelf). Choose the languages for each playlist on the Lumora website, or override it on this TV. Titles without a language label always show.")
                        .font(.system(size: 24)).foregroundStyle(Theme.text2)
                    let found = vod.languages
                    let picked = vod.lang != "playlist" && vod.lang != "all"
                    let options = Array(found.prefix(6)) + (!picked || found.prefix(6).contains { $0.0 == vod.lang } ? [] : [(vod.lang, 0)])
                    let plLangs = lib.active?.langs ?? []
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 20) {
                            Button { vod.lang = "playlist" } label: {
                                Label(plLangs.isEmpty ? "Playlist setting · all" : "Playlist setting · \(plLangs.joined(separator: " + "))",
                                      systemImage: vod.lang == "playlist" ? "checkmark" : "list.bullet")
                            }
                            .buttonStyle(PillStyle(primary: vod.lang == "playlist"))
                            Button { vod.lang = "all" } label: { Label("All languages", systemImage: vod.lang == "all" ? "checkmark" : "globe") }
                                .buttonStyle(PillStyle(primary: vod.lang == "all"))
                            ForEach(options, id: \.0) { l, n in
                                Button { vod.lang = l } label: {
                                    Label(n > 0 ? "\(l) only · \(n.formatted())" : "\(l) only", systemImage: vod.lang == l ? "checkmark" : "character.bubble")
                                }
                                .buttonStyle(PillStyle(primary: vod.lang == l))
                            }
                        }
                        .padding(.vertical, 12).padding(.horizontal, 6)
                    }
                    if found.isEmpty { Text("Open Movies or Series once so Lumora can see which languages your playlist has.").font(.system(size: 22)).foregroundStyle(Theme.muted) }
                }
                section("Watch history") {
                    Text("Watched episodes, resume points and favourites are shared with your other TVs automatically. Use Sync now if something is missing: it reads everything again and sends what only this TV has.")
                        .font(.system(size: 24)).foregroundStyle(Theme.text2)
                    HStack(spacing: 20) {
                        Button {
                            syncing = true; syncResult = nil
                            Task {
                                let n = await History.shared.resync()
                                syncing = false
                                syncResult = n == nil ? "Link this TV to the Lumora website first." : n! > 0 ? "Synced · sent \(n!) item\(n! == 1 ? "" : "s") from this TV" : "Synced · everything was already up to date"
                            }
                        } label: { Label(syncing ? "Syncing…" : "Sync now", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(PillStyle()).disabled(syncing)
                        if let r = syncResult { Text(r).font(.system(size: 24)).foregroundStyle(Theme.text2) }
                    }
                }
                section("Recently watched") {
                    HStack(spacing: 20) {
                        Text(lib.recents.isEmpty ? "The list is empty" : "\(lib.recents.count) channel\(lib.recents.count == 1 ? "" : "s") in the list").font(.system(size: 26)).foregroundStyle(Theme.text2)
                        Button("Clear") { lib.clearRecents() }.buttonStyle(PillStyle()).disabled(lib.recents.isEmpty)
                    }
                }
                section("Reminders") {
                    if reminders.list.isEmpty {
                        Text("No reminders. In the TV guide, select a later programme and press OK to set one.").font(.system(size: 26)).foregroundStyle(Theme.text2)
                    } else {
                        ForEach(reminders.list) { r in
                            HStack(spacing: 24) {
                                Image(systemName: "bell.fill").foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(r.title).font(.system(size: 28, weight: .bold)).lineLimit(1)
                                    Text("\(r.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) · \(clock(r.start)) · \(r.channelName)")
                                        .font(.system(size: 22)).foregroundStyle(Theme.text2)
                                }
                                Spacer()
                                Button("Remove") { reminders.remove(r) }.buttonStyle(PillStyle())
                            }
                            .padding(20)
                            .background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
                        }
                    }
                    Text("Reminders pop up a minute before the start while Lumora is open.").font(.system(size: 22)).foregroundStyle(Theme.muted)
                }
                section("Top Shelf") {
                    Text("Continue watching, Recently added movies and New series above the Lumora icon on the Home Screen (keep Lumora in the top row).")
                        .font(.system(size: 26)).foregroundStyle(Theme.text2)
                    Text(shelf.diagnosis).font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(TopShelf.fileURL == nil ? Color.orange : Theme.accent)
                    Text(shelf.extensionNote).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text2)
                    Button("Update Top Shelf now") { shelf.publish(now: true) }.buttonStyle(PillStyle())
                }
                section("About") {
                    // a selectable row, so the screen can scroll down to it
                    Button {} label: {
                        Text("Lumora TV for Apple TV · version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")) · early preview")
                            .font(.system(size: 24))
                    }
                    .buttonStyle(RowStyle(height: 64))
                }
            }
            .padding(.horizontal, 90).padding(.vertical, 30)
        }
        .sheet(isPresented: $showAdd) { AddPlaylistView() }
        .alert("Remove “\(confirmRemove?.name ?? "")”?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove", role: .destructive) { if let s = confirmRemove { lib.remove(s.id) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.system(size: 40, weight: .heavy))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()        // ▼ from anywhere in a section moves into the next one
    }

    private func playlistRow(_ s: Source) -> some View {
        let isActive = s.id == lib.active?.id
        return HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    Text(s.name).font(.system(size: 30, weight: .bold))
                    if isActive { Text("ACTIVE").font(.system(size: 16, weight: .heavy)).padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(Theme.accent)).foregroundStyle(Theme.ink) }
                    if s.remoteId != nil { Text("Managed online").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.accent) }
                }
                Text(s.type == .xtream ? "Xtream · \(s.server)" : "M3U · \(s.url)").font(.system(size: 22)).foregroundStyle(Theme.text2).lineLimit(1)
                Text("\(s.liveCount ?? 0) channels" + (s.hiddenLive.isEmpty ? "" : " · \(s.hiddenLive.count) categories hidden online"))
                    .font(.system(size: 22)).foregroundStyle(Theme.muted)
            }
            Spacer()
            HStack(spacing: 20) {
            if !isActive { Button("Use") { lib.setActive(s.id) }.buttonStyle(PillStyle(primary: true)) }
            Button("Refresh") { Task { do { try await lib.refresh(s); lib.show("\(s.name) updated") } catch { lib.show(error.localizedDescription) } } }.buttonStyle(PillStyle())
            if s.remoteId == nil { Button("Remove") { confirmRemove = s }.buttonStyle(PillStyle()) }
            }
            .focusSection()
        }
        .padding(26)
        .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
    }
}
