import SwiftUI
import UIKit

private let SLOT: TimeInterval = 1800
private func floorSlot(_ d: Date) -> Date { Date(timeIntervalSince1970: floor(d.timeIntervalSince1970 / SLOT) * SLOT) }
private func floorHour(_ d: Date) -> Date { Calendar.current.dateInterval(of: .hour, for: d)?.start ?? d }
private func nextHour(_ d: Date) -> Date { floorHour(d).addingTimeInterval(3600) }

struct GuideBlock: Hashable {
    var start: Date
    var stop: Date
    var title: String
    var desc: String
    var placeholder: Bool
    func isLive(_ t: Date = Date()) -> Bool { start <= t && stop > t }
}

/// TV guide: preview + details on top, 5 rows with the selected channel in the middle.
/// ▲▼ channels · ◀▶ programmes · ◀ on "now" = groups · OK preview, OK again fullscreen · Menu = back to now
struct GuideView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pc: PlayerController
    @EnvironmentObject var epg: EPGStore
    @ObservedObject private var reminders = Reminders.shared
    @State private var group = UserDefaults.standard.string(forKey: "liveGroup") ?? Library.allGroup
    @State private var rows: [Channel] = []
    @State private var rowIdx = 0
    @State private var focusT = Date()
    @State private var viewStart = floorSlot(Date().addingTimeInterval(-1800))
    @State private var showFull = false
    @State private var showGroups = false
    @State private var hasFocus = UserDefaults.standard.string(forKey: "screen") == "guide"   // simulator screenshots
    @State private var clockNow = Date()
    private let span: TimeInterval = 2.5 * 3600
    private let visibleRows = 5

    var body: some View {
        VStack(spacing: 14) {
            header.frame(height: 330)
            grid
        }
        .padding(.horizontal, 50)
        .padding(.bottom, 20)
        .onAppear { reload(keep: pc.current?.id) }
        .onChange(of: lib.version) { reload(keep: rows.indices.contains(rowIdx) ? rows[rowIdx].id : nil) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                followClock()
            }
        }
        .fullScreenCover(isPresented: $showFull) { FullPlayerView() }
        .sheet(isPresented: $showGroups) {
            GroupPicker(groups: lib.groups, selected: group) { g in
                group = g
                UserDefaults.standard.set(g, forKey: "liveGroup")
                reload(keep: nil)
                showGroups = false
            }
        }
    }

    // MARK: data
    private func reload(keep: String?) {
        if !lib.groups.contains(where: { $0.name == group }) { group = Library.allGroup }
        rows = lib.channels(in: group)
        if let k = keep, let i = rows.firstIndex(where: { $0.id == k }) { rowIdx = i } else { rowIdx = min(rowIdx, max(0, rows.count - 1)) }
        if keep == nil { rowIdx = 0 }
        ensureVisible(false)
    }

    /// Programmes between from…to, gaps filled with hourly "No information" blocks
    private func blocks(_ ch: Channel, _ from: Date, _ to: Date) -> [GuideBlock] {
        let a = floorHour(from), b = nextHour(to.addingTimeInterval(-1))
        let ps = epg.programmes(for: ch, from: a.addingTimeInterval(-6 * 3600), to: b.addingTimeInterval(6 * 3600))
        var out: [GuideBlock] = []
        var cur = a
        func gaps(_ x: Date, _ y: Date) {
            var t = x
            while t < y {
                let e = min(y, nextHour(t))
                out.append(GuideBlock(start: t, stop: e, title: "No information", desc: "", placeholder: true))
                t = e
            }
        }
        for p in ps {
            if p.stop <= cur { continue }
            if cur >= b { break }
            if p.start > cur { gaps(cur, min(p.start, b)) }
            out.append(GuideBlock(start: p.start, stop: p.stop, title: p.title, desc: p.desc, placeholder: false))
            cur = max(cur, p.stop)
        }
        if cur < b { gaps(cur, b) }
        return out.filter { $0.stop > from && $0.start < to }
    }
    private func blockAt(_ ch: Channel, _ t: Date) -> GuideBlock? {
        blocks(ch, t, t.addingTimeInterval(1)).first { $0.start <= t && $0.stop > t }
    }
    private var channel: Channel? { rows.indices.contains(rowIdx) ? rows[rowIdx] : nil }
    private var focused: GuideBlock? { channel.flatMap { blockAt($0, focusT) } }

    // MARK: keys
    private func handle(_ type: UIPress.PressType) -> Bool {
        if rows.isEmpty { return false }
        switch type {
        case .upArrow:
            if rowIdx == 0 { return false }        // let focus go up to the tab bar
            rowIdx -= 1; ensureVisible(false); return true
        case .downArrow:
            if rowIdx < rows.count - 1 { rowIdx += 1; ensureVisible(false) }
            return true
        case .rightArrow:
            moveH(1); return true
        case .leftArrow:
            if focused?.isLive() == true || !moveH(-1) { showGroups = true }
            return true
        case .select:
            activate(); return true
        case .playPause:
            if let ch = channel { pc.play(ch, in: rows); showFull = true }
            return true
        case .menu:
            if abs(focusT.timeIntervalSinceNow) > SLOT { jumpNow(); return true }
            return false
        default:
            return false
        }
    }

    @discardableResult
    private func moveH(_ d: Int) -> Bool {
        guard let ch = channel, let p = focused else { return false }
        let minT = floorSlot(Date().addingTimeInterval(-6 * 3600))
        let maxT = Date().addingTimeInterval(4 * 86400)
        if d > 0 {
            if p.stop > maxT { return true }
            focusT = max(p.stop, focusT.addingTimeInterval(1))
            if let np = blockAt(ch, focusT) { focusT = max(np.start, viewStart) }
        } else {
            let t = p.start.addingTimeInterval(-1)
            if t < minT { return false }
            focusT = blockAt(ch, t)?.start ?? floorSlot(t)
        }
        ensureVisible(true)
        return true
    }

    /// Same rules as the Android guide: "now" view on live programmes, highlight kept near the left when
    /// browsing ahead, no sideways jumps when moving between channels.
    private func ensureVisible(_ horizontal: Bool) {
        let now = Date()
        let home = floorSlot(now.addingTimeInterval(-1800))
        guard let p = focused else { viewStart = home; return }
        if p.isLive(now) {
            viewStart = home
        } else if horizontal {
            if p.start < viewStart { viewStart = floorSlot(max(p.start, focusT.addingTimeInterval(-span + SLOT))) }
            else if p.start > viewStart.addingTimeInterval(span * 0.3) { viewStart = floorSlot(p.start) }
        } else {
            if p.start < viewStart && focusT < viewStart { viewStart = floorSlot(max(p.start, focusT.addingTimeInterval(-span + SLOT))) }
            if focusT >= viewStart.addingTimeInterval(span) { viewStart = floorSlot(focusT.addingTimeInterval(-SLOT)) }
        }
    }

    private func jumpNow() { focusT = Date(); ensureVisible(false) }

    private func followClock() {
        let before = clockNow
        clockNow = Date()
        if let p = focused, p.isLive(before) { focusT = clockNow; ensureVisible(false) }
    }

    private func activate() {
        guard let ch = channel, let b = focused else { return }
        if b.isLive() || b.placeholder || b.stop <= Date() {
            if pc.current?.id == ch.id && pc.error == nil { showFull = true } else { pc.play(ch, in: rows) }
        } else {
            let set = reminders.toggle(ch, title: b.title, start: b.start)
            lib.show(set ? "🔔 Reminder set: \(b.title) · \(dayLabel(b.start)) \(clock(b.start)) on \(ch.name)" : "Reminder removed: \(b.title)")
        }
    }

    // MARK: top: preview + details
    private var header: some View {
        HStack(alignment: .top, spacing: 40) {
            ZStack {
                RoundedRectangle(cornerRadius: 22).fill(Color.black)
                if pc.current != nil { VideoSurface(player: pc.player).clipShape(RoundedRectangle(cornerRadius: 22)) }
                else { Image(systemName: "play.tv").font(.system(size: 54)).foregroundStyle(Theme.text2) }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(channel.map { "\($0.num) · \($0.name)" } ?? "").font(.system(size: 26, weight: .heavy)).foregroundStyle(Theme.accent).lineLimit(1)
                    Spacer()
                    Button { showGroups = true } label: {
                        Text("\(lib.active?.name ?? "") · \(displayGroup(group))").font(.system(size: 22, weight: .semibold)).lineLimit(1)
                    }
                    .buttonStyle(PillStyle())
                }
                if let b = focused {
                    HStack(spacing: 16) {
                        if let ch = channel, reminders.has(ch.id, b.start) { Image(systemName: "bell.fill").foregroundStyle(Theme.accent) }
                        Text(b.title).lineLimit(2)
                    }
                    .font(.system(size: 46, weight: .heavy))
                    HStack(spacing: 18) {
                        Text("\(clock(b.start)) – \(clock(b.stop))").font(.system(size: 30, weight: .bold)).monospacedDigit()
                        Text(b.isLive() ? left(b.stop) : dayLabel(b.start)).font(.system(size: 26)).foregroundStyle(Theme.text2)
                    }
                    if b.isLive() && !b.placeholder {
                        ProgressView(value: Date().timeIntervalSince(b.start) / b.stop.timeIntervalSince(b.start)).tint(Theme.accent)
                    }
                    if !b.desc.isEmpty { Text(b.desc).font(.system(size: 24)).foregroundStyle(Theme.text2).lineLimit(3) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 18) {
                    Text("OK preview / fullscreen · OK on a later programme: 🔔 reminder · ◀ on now: groups · Menu: now")
                        .font(.system(size: 18)).foregroundStyle(Theme.muted)
                    Spacer()
                    if let s = epg.status { HStack(spacing: 10) { ProgressView(); Text(s) }.font(.system(size: 18)) }
                }
            }
        }
    }

    private func left(_ stop: Date) -> String {
        let m = max(1, Int(stop.timeIntervalSinceNow / 60))
        return m >= 60 ? "\(m / 60) h \(m % 60) min left" : "\(m) min left"
    }
    private func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f.string(from: d)
    }

    // MARK: grid
    private var grid: some View {
        GeometryReader { geo in
            let chW: CGFloat = 240
            let headH: CGFloat = 54
            let gridW = geo.size.width - chW
            let rowH = (geo.size.height - headH) / CGFloat(visibleRows)
            let ppm = gridW / CGFloat(span / 60)
            let top = max(0, min(rowIdx - visibleRows / 2, rows.count - visibleRows))
            let range = top..<min(rows.count, top + visibleRows)
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    timeline(chW: chW, ppm: ppm).frame(width: geo.size.width, height: headH, alignment: .leading)
                    ForEach(range, id: \.self) { i in
                        GuideRow(channel: rows[i], blocks: blocks(rows[i], viewStart, viewStart.addingTimeInterval(span)),
                                 selected: i == rowIdx, focusedStart: i == rowIdx ? focused?.start : nil,
                                 hasFocus: hasFocus, viewStart: viewStart, ppm: ppm, chW: chW, gridW: gridW, rowH: rowH)
                    }
                    Spacer(minLength: 0)
                }
                nowLine(chW: chW, ppm: ppm, height: geo.size.height, gridW: gridW)
                if rows.isEmpty {
                    Text("No channels in this group").font(.system(size: 28)).foregroundStyle(Theme.text2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                RemoteInput(onPress: handle, onFocus: { hasFocus = $0 }, allowLeave: { $0 == .up && rowIdx == 0 })
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    private func timeline(chW: CGFloat, ppm: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Text(dayLabel(focusT)).font(.system(size: 24, weight: .bold)).padding(.horizontal, 22).padding(.vertical, 8)
                .background(Capsule().fill(Theme.accent.opacity(0.85))).foregroundStyle(Theme.ink)
                .frame(width: chW, alignment: .center)
            ForEach(0..<5, id: \.self) { k in
                Text(clock(viewStart.addingTimeInterval(Double(k) * SLOT))).font(.system(size: 26, weight: .bold)).monospacedDigit()
                    .offset(x: chW + CGFloat(k * 30) * ppm + 12, y: 10)
            }
        }
    }

    @ViewBuilder
    private func nowLine(chW: CGFloat, ppm: CGFloat, height: CGFloat, gridW: CGFloat) -> some View {
        let x = CGFloat(clockNow.timeIntervalSince(viewStart) / 60) * ppm
        if x >= 0 && x <= gridW {
            Rectangle().fill(Color(red: 0.62, green: 0.9, blue: 1)).frame(width: 3, height: height - 40)
                .offset(x: chW + x, y: 40).opacity(0.8)
        }
    }
}

private struct GuideRow: View {
    let channel: Channel
    let blocks: [GuideBlock]
    let selected: Bool
    let focusedStart: Date?
    let hasFocus: Bool
    let viewStart: Date
    let ppm: CGFloat
    let chW: CGFloat
    let gridW: CGFloat
    let rowH: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14).fill(selected ? Theme.accent : Color.white.opacity(0.06)).padding(3)
                Text("\(channel.num)").font(.system(size: 16, weight: .bold)).opacity(0.7).padding(10)
                Group {
                    if channel.logo != nil { ChannelLogo(channel: channel, width: chW - 70, height: rowH - 34) }
                    else { Text(channel.name.uppercased()).font(.system(size: 22, weight: .heavy)).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 14) }
                }
                .frame(width: chW, height: rowH)
            }
            .foregroundStyle(selected ? Theme.ink : .white)
            .frame(width: chW, height: rowH)
            ZStack(alignment: .topLeading) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                    let x = max(0, CGFloat(b.start.timeIntervalSince(viewStart) / 60) * ppm)
                    let x2 = min(gridW, CGFloat(b.stop.timeIntervalSince(viewStart) / 60) * ppm)
                    GuideBlockView(block: b, label: i == firstWide ? channel.name : nil, focused: focusedStart == b.start,
                                   hasFocus: hasFocus, tiny: x2 - x < 44, reminded: !b.placeholder && Reminders.shared.has(channel.id, b.start))
                        .frame(width: max(0, x2 - x - 6), height: rowH - 8)
                        .offset(x: x + 3, y: 4)
                }
            }
            .frame(width: gridW, height: rowH, alignment: .topLeading)
            .clipped()
        }
    }

    /// the first block wide enough carries the channel name
    private var firstWide: Int {
        blocks.firstIndex { b in
            let x = max(0, CGFloat(b.start.timeIntervalSince(viewStart) / 60) * ppm)
            return min(gridW, CGFloat(b.stop.timeIntervalSince(viewStart) / 60) * ppm) - x > 150
        } ?? -1
    }
}

private struct GuideBlockView: View {
    let block: GuideBlock
    let label: String?
    let focused: Bool
    let hasFocus: Bool
    let tiny: Bool
    var reminded = false

    var body: some View {
        let on = focused && hasFocus
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 14).fill(fill(on))
            if focused && !hasFocus { RoundedRectangle(cornerRadius: 14).stroke(Theme.accent, lineWidth: 3) }
            if !tiny {
                VStack(alignment: .leading, spacing: 2) {
                    if let l = label {
                        Text(l.uppercased()).font(.system(size: 15, weight: .heavy)).foregroundStyle(on ? Theme.ink.opacity(0.75) : Theme.accent).lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if reminded { Image(systemName: "bell.fill").font(.system(size: 18)).foregroundStyle(on ? Theme.ink : Theme.accent) }
                        Text(block.title).font(.system(size: 23, weight: block.placeholder ? .medium : .semibold)).lineLimit(1)
                    }
                    Text("\(clock(block.start)) – \(clock(block.stop))").font(.system(size: 17)).monospacedDigit().opacity(0.75)
                }
                .padding(.horizontal, 14)
                .foregroundStyle(on ? Theme.ink : .white)
            }
        }
        .scaleEffect(on ? 1.02 : 1)
        .shadow(color: .black.opacity(on ? 0.35 : 0), radius: 12, y: 6)
    }

    private func fill(_ on: Bool) -> Color {
        if on { return Theme.accent }
        if block.isLive() { return hex(0x3C78FF, 0.42) }
        if block.stop <= Date() { return hex(0x04105C, 0.35) }
        return hex(0x04105C, 0.58)
    }
}

/// Group chooser (Left on "now")
private struct GroupPicker: View {
    let groups: [GroupInfo]
    let selected: String
    let pick: (String) -> Void

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                Text("Groups").font(.system(size: 48, weight: .heavy))
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(groups) { g in
                            Button { pick(g.name) } label: {
                                HStack {
                                    Text(displayGroup(g.name)).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                                    Spacer()
                                    if g.name == selected { Image(systemName: "checkmark") }
                                    Text("\(g.count)").opacity(0.7)
                                }
                            }
                            .buttonStyle(RowStyle(selected: g.name == selected, height: 70))
                        }
                    }
                    .padding(20)
                }
            }
            .frame(width: 900)
            .padding(60)
        }
    }
}
