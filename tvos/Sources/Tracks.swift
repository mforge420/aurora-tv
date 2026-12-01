import AVFoundation
import SwiftUI
import VLCKitSPM

/// Audio and subtitle tracks for both engines, plus the remembered language choices.
struct MediaTrack: Identifiable, Hashable {
    let id: String          // Apple: option index; VLC: track index ("-1" = subtitles off)
    let name: String
    var isOff: Bool { id == "off" || id == "-1" }
}

extension PlayerController {
    /// (audio, subtitles, selected audio id, selected subtitle id); subtitles always start with "Off"
    func tracks() async -> (audio: [MediaTrack], subs: [MediaTrack], audioSel: String?, subSel: String?) {
        if engine == .vlc, let v = vlc {
            let aNames = (v.audioTrackNames as? [String]) ?? [], aIdx = (v.audioTrackIndexes as? [NSNumber]) ?? []
            let sNames = (v.videoSubTitlesNames as? [String]) ?? [], sIdx = (v.videoSubTitlesIndexes as? [NSNumber]) ?? []
            let audio = zip(aIdx, aNames).filter { $0.0.intValue >= 0 }.map { MediaTrack(id: "\($0.0.intValue)", name: Self.nice($0.1)) }
            var subs = [MediaTrack(id: "-1", name: "Off")]
            subs += zip(sIdx, sNames).filter { $0.0.intValue >= 0 }.map { MediaTrack(id: "\($0.0.intValue)", name: Self.nice($0.1)) }
            return (audio, subs, "\(v.currentAudioTrackIndex)", v.currentVideoSubTitleIndex < 0 ? "-1" : "\(v.currentVideoSubTitleIndex)")
        }
        guard let item = player.currentItem else { return ([], [MediaTrack(id: "off", name: "Off")], nil, "off") }
        var audio: [MediaTrack] = [], subs = [MediaTrack(id: "off", name: "Off")]
        var aSel: String?, sSel: String? = "off"
        if let g = try? await item.asset.loadMediaSelectionGroup(for: .audible) {
            let cur = item.currentMediaSelection.selectedMediaOption(in: g)
            for (i, o) in g.options.enumerated() {
                audio.append(MediaTrack(id: "\(i)", name: Self.optionName(o)))
                if o == cur { aSel = "\(i)" }
            }
        }
        if let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
            let cur = item.currentMediaSelection.selectedMediaOption(in: g)
            for (i, o) in g.options.enumerated() where !o.hasMediaCharacteristic(.containsOnlyForcedSubtitles) {
                subs.append(MediaTrack(id: "\(i)", name: Self.optionName(o)))
                if o == cur { sSel = "\(i)" }
            }
        }
        return (audio, subs, aSel, sSel)
    }

    func selectAudio(_ t: MediaTrack) async {
        if engine == .vlc { vlc?.currentAudioTrackIndex = Int32(t.id) ?? 0; return }
        guard let item = player.currentItem, let g = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              let i = Int(t.id), g.options.indices.contains(i) else { return }
        item.select(g.options[i], in: g)
    }

    func selectSubtitle(_ t: MediaTrack) async {
        if engine == .vlc { vlc?.currentVideoSubTitleIndex = Int32(t.id) ?? -1; return }
        guard let item = player.currentItem, let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
        if let i = Int(t.id), g.options.indices.contains(i) { item.select(g.options[i], in: g) } else { item.select(nil, in: g) }
    }

    /// Use the languages chosen last time (if this title has them). Returns true once tracks were seen.
    func applyPreferredTracks() async -> Bool {
        let t = await tracks()
        guard !t.audio.isEmpty || t.subs.count > 1 else { return false }
        let d = UserDefaults.standard
        if let want = d.string(forKey: "pref.audio"), t.audio.count > 1,
           let m = t.audio.first(where: { Self.lang($0.name) == want }), m.id != t.audioSel { await selectAudio(m) }
        if let want = d.string(forKey: "pref.subs") {
            if want == "off" { if let off = t.subs.first, t.subSel != off.id { await selectSubtitle(off) } }
            else if let m = t.subs.first(where: { Self.lang($0.name) == want }), m.id != t.subSel { await selectSubtitle(m) }
        }
        return true
    }
    static func remember(audio t: MediaTrack) { UserDefaults.standard.set(lang(t.name), forKey: "pref.audio") }
    static func remember(subtitle t: MediaTrack) { UserDefaults.standard.set(t.isOff ? "off" : lang(t.name), forKey: "pref.subs") }

    /// language part of a track name, for matching across titles ("English - [Dolby]" → "english")
    static func lang(_ name: String) -> String {
        name.lowercased().components(separatedBy: CharacterSet(charactersIn: "-[(,")).first?.trimmingCharacters(in: .whitespaces) ?? name.lowercased()
    }
    private static func optionName(_ o: AVMediaSelectionOption) -> String {
        var n = o.displayName
        if o.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) || o.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility) { n += " (SDH)" }
        return n
    }
    private static func nice(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Track" : t
    }
}

/// Audio / Subtitles panel over the player (driven by the remote, no focus engine)
struct TrackPanel: View {
    let audio: [MediaTrack]
    let subs: [MediaTrack]
    let audioSel: String?
    let subSel: String?
    let column: Int          // 0 audio, 1 subtitles
    let row: Int

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            list("Audio", icon: "speaker.wave.2.fill", audio.isEmpty ? [MediaTrack(id: "none", name: "Only one track")] : audio, sel: audioSel, active: column == 0)
            list("Subtitles", icon: "captions.bubble.fill", subs, sel: subSel, active: column == 1)
        }
        .padding(50)
        .background(RoundedRectangle(cornerRadius: 34).fill(hex(0x04103C, 0.94)))
        .overlay(alignment: .bottom) {
            Text("▲▼ choose · ◀▶ audio / subtitles · OK select · Menu close").font(.system(size: 19)).foregroundStyle(Theme.muted).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(60)
    }

    private func list(_ title: String, icon: String, _ items: [MediaTrack], sel: String?, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.system(size: 30, weight: .heavy)).foregroundStyle(active ? .white : Theme.text2)
                .padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                            let focused = active && i == row
                            HStack(spacing: 14) {
                                Image(systemName: "checkmark").frame(width: 28).foregroundStyle(Theme.accent).opacity(t.id == sel ? 1 : 0)
                                Text(t.name).font(.system(size: 26, weight: focused ? .bold : .medium)).lineLimit(1)
                            }
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .frame(width: 440, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 14).fill(focused ? Theme.accent.opacity(0.35) : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(focused ? Theme.accent : .clear, lineWidth: 3))
                            .id(i)
                        }
                    }
                }
                .frame(maxHeight: 520)
                .onChange(of: row) { _, r in if active { withAnimation { proxy.scrollTo(r, anchor: .center) } } }
            }
        }
    }
}

/// State of the Audio / Subtitles panel, shared by the live and movie players
@MainActor
final class TrackMenu: ObservableObject {
    @Published var open = false
    @Published var audio: [MediaTrack] = []
    @Published var subs: [MediaTrack] = []
    @Published var audioSel: String?
    @Published var subSel: String?
    @Published var column = 0
    @Published var row = 0

    func show(_ pc: PlayerController) async {
        await reload(pc)
        column = audio.count > 1 ? 0 : 1
        row = selectedRow()
        open = true
    }
    private func reload(_ pc: PlayerController) async {
        let t = await pc.tracks()
        audio = t.audio; subs = t.subs; audioSel = t.audioSel; subSel = t.subSel
    }
    private func selectedRow() -> Int {
        let items = column == 0 ? audio : subs, sel = column == 0 ? audioSel : subSel
        return items.firstIndex { $0.id == sel } ?? 0
    }

    /// remote presses while the panel is open
    func handle(_ type: UIPress.PressType, _ pc: PlayerController) -> Bool {
        let count = column == 0 ? max(1, audio.count) : subs.count
        switch type {
        case .upArrow: row = max(0, row - 1)
        case .downArrow: row = min(count - 1, row + 1)
        case .leftArrow: if column == 1 && !audio.isEmpty { column = 0; row = selectedRow() }
        case .rightArrow: if column == 0 { column = 1; row = selectedRow() }
        case .select:
            if column == 0, audio.indices.contains(row) {
                let t = audio[row]
                Task { await pc.selectAudio(t); PlayerController.remember(audio: t); await reload(pc) }
            } else if column == 1, subs.indices.contains(row) {
                let t = subs[row]
                Task { await pc.selectSubtitle(t); PlayerController.remember(subtitle: t); await reload(pc) }
            }
        case .menu, .playPause: open = false
        default: return false
        }
        return true
    }
}
