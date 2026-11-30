import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject var portal: Portal
    @State private var showAdd = false

    var body: some View {
        VStack(spacing: 46) {
            VStack(spacing: 14) {
                Text("Lumora TV").font(.system(size: 84, weight: .heavy))
                Text("Add a playlist to get started").font(.system(size: 32)).foregroundStyle(Theme.text2)
            }
            HStack(spacing: 50) {
                Button { Task { await portal.enable() } } label: {
                    choice("Pair with the Lumora website", "Add and manage playlists from your phone or computer. No typing on the TV.", "qrcode")
                }
                Button { showAdd = true } label: {
                    choice("Enter playlist details", "Type an Xtream Codes login or an M3U link with the remote.", "keyboard")
                }
            }
            .buttonStyle(.card)
            PairingStatus()
        }
        .padding(80)
        .sheet(isPresented: $showAdd) { AddPlaylistView() }
    }

    private func choice(_ title: String, _ sub: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: icon).font(.system(size: 56)).foregroundStyle(Theme.accent)
            Text(title).font(.system(size: 34, weight: .bold))
            Text(sub).font(.system(size: 24)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(40)
        .frame(width: 620, height: 330, alignment: .topLeading)
    }
}

/// Pairing code / state, shared by Welcome and Settings
struct PairingStatus: View {
    @EnvironmentObject var portal: Portal
    var body: some View {
        switch portal.status {
        case .off: EmptyView()
        case .connecting: HStack(spacing: 16) { ProgressView(); Text("Connecting to the website…").font(.system(size: 28)) }
        case .pairing(let code):
            VStack(spacing: 14) {
                Text("Pairing code").font(.system(size: 26)).foregroundStyle(Theme.text2)
                Text(code.isEmpty ? "······" : code).font(.system(size: 96, weight: .heavy, design: .monospaced)).kerning(14)
                Text("On your phone or computer open \(portal.base.replacingOccurrences(of: "https://", with: "")), choose Add a TV and enter this code.")
                    .font(.system(size: 26)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
            }
            .padding(36)
            .background(RoundedRectangle(cornerRadius: 30).fill(Theme.card))
        case .paired(let name): Label("Paired with the website as “\(name)”", systemImage: "checkmark.circle.fill").font(.system(size: 28)).foregroundStyle(Theme.accent)
        case .error(let m): Label(m, systemImage: "exclamationmark.triangle.fill").font(.system(size: 28)).foregroundStyle(.orange)
        }
    }
}

struct AddPlaylistView: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @State private var type: SourceType = .xtream
    @State private var name = ""
    @State private var server = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var url = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 26) {
                Text("Add playlist").font(.system(size: 56, weight: .heavy))
                HStack(spacing: 20) {
                    Button("Xtream Codes") { type = .xtream }.buttonStyle(PillStyle(primary: type == .xtream))
                    Button("M3U link") { type = .m3u }.buttonStyle(PillStyle(primary: type == .m3u))
                }
                TextField("Name (optional)", text: $name)
                if type == .xtream {
                    TextField("Server, e.g. http://provider.com:8080", text: $server).textContentType(.URL).autocorrectionDisabled()
                    TextField("Username", text: $user).autocorrectionDisabled()
                    SecureField("Password", text: $pass)
                } else {
                    TextField("Playlist link (http://…)", text: $url).textContentType(.URL).autocorrectionDisabled()
                }
                if let e = error { Text(e).foregroundStyle(.orange).font(.system(size: 26)) }
                HStack(spacing: 20) {
                    Button(busy ? "Loading…" : "Add playlist") { save() }.buttonStyle(PillStyle(primary: true)).disabled(busy)
                    Button("Cancel") { dismiss() }.buttonStyle(PillStyle())
                }
            }
            .font(.system(size: 30))
            .frame(maxWidth: 1100)
            .padding(80)
        }
    }

    private func save() {
        let s = Source(id: Library.newId(),
                       name: name.isEmpty ? hostOf(type == .xtream ? server : url) : name,
                       type: type, server: server, user: user, pass: pass, url: url)
        if type == .xtream && (server.isEmpty || user.isEmpty) { error = "Enter the server and username"; return }
        if type == .m3u && !url.lowercased().hasPrefix("http") { error = "Enter a link starting with http:// or https://"; return }
        busy = true; error = nil
        Task {
            do { try await lib.add(s, activate: true); dismiss() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
