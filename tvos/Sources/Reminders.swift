import SwiftUI

/// A programme the viewer wants to be told about (set with OK on a later programme in the TV guide)
struct Reminder: Codable, Identifiable, Hashable {
    var channelId: String
    var channelName: String
    var title: String
    var start: Date
    var id: String { channelId + "|" + String(Int(start.timeIntervalSince1970)) }
}

/// Programme reminders: a minute before the start, an alert offers to switch to the channel.
/// (tvOS can't show notifications from closed apps, so reminders appear while Lumora is open.)
@MainActor
final class Reminders: ObservableObject {
    static let shared = Reminders()
    @Published private(set) var list: [Reminder] = []
    /// the reminder being shown right now
    @Published var due: Reminder?
    /// the live player is on screen (it just switches channel); otherwise the app opens it
    var liveVisible = false
    @Published var openLive = false
    @Published var closeVOD = false
    /// channel to start once a movie has closed (closing the movie stops playback)
    var pendingChannel: (Channel, [Channel])?
    private let key = "reminders"

    private init() {
        if let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode([Reminder].self, from: d) {
            list = v.filter { $0.start > Date().addingTimeInterval(-600) }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func has(_ channelId: String, _ start: Date) -> Bool { list.contains { $0.channelId == channelId && $0.start == start } }

    /// OK on a later programme: set or remove its reminder; true = now set
    @discardableResult
    func toggle(_ ch: Channel, title: String, start: Date) -> Bool {
        if has(ch.id, start) {
            list.removeAll { $0.channelId == ch.id && $0.start == start }
            save(); return false
        }
        list.append(Reminder(channelId: ch.id, channelName: ch.name, title: title, start: start))
        list.sort { $0.start < $1.start }
        save(); return true
    }

    func remove(_ r: Reminder) { list.removeAll { $0.id == r.id }; save() }

    private func save() {
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: key) }
    }

    private func check() {
        let now = Date()
        list.removeAll { $0.start < now.addingTimeInterval(-600) }       // missed by more than 10 minutes
        guard due == nil, let r = list.first(where: { $0.start.timeIntervalSince(now) <= 60 }) else { return }
        remove(r)
        due = r
    }

    /// "Watch now" on the alert
    func watch(_ r: Reminder) {
        due = nil
        let lib = Library.shared, all = lib.channels(in: Library.allGroup)
        guard let ch = all.first(where: { $0.id == r.channelId }) else { lib.show("\(r.channelName) isn't in the current playlist"); return }
        let pc = PlayerController.shared
        if pc.kind == .vod && pc.current == nil {             // in a movie: close it first, then start the channel
            pendingChannel = (ch, all)
            closeVOD = true
            openLive = true
            return
        }
        pc.play(ch, in: all)
        if !liveVisible { openLive = true }
    }
}

extension View {
    /// The reminder alert; attached to the main screen and to the full-screen players
    func reminderAlert() -> some View { modifier(ReminderAlert()) }
}

private struct ReminderAlert: ViewModifier {
    @ObservedObject private var rem = Reminders.shared
    func body(content: Content) -> some View {
        content.alert(rem.due.map { "“\($0.title)” is starting" } ?? "", isPresented: Binding(get: { rem.due != nil }, set: { if !$0 { rem.due = nil } }), presenting: rem.due) { r in
            Button("Watch now") { rem.watch(r) }
            Button("Not now", role: .cancel) { rem.due = nil }
        } message: { r in
            Text("\(clock(r.start)) on \(r.channelName)")
        }
    }
}
