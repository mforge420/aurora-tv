import SwiftUI

func hex(_ v: UInt32, _ a: Double = 1) -> Color {
    Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255, opacity: a)
}

/// The Azure look of the Android app
enum Theme {
    static let accent = hex(0x6EC6FF)
    static let ink = hex(0x04205C)
    static let card = hex(0x04105C, 0.55)
    static let panel = hex(0x1E42CD)
    static let text2 = hex(0xD9E4FF)
    static let muted = hex(0xA9BDF2)
    static let background = LinearGradient(colors: [hex(0x06186E), hex(0x0B2FB8), hex(0x1A4FF0), hex(0x2A6BFF)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// List rows: light-blue when focused (instead of tvOS's default lift)
struct RowStyle: ButtonStyle {
    var selected = false
    var height: CGFloat = 70
    func makeBody(configuration: Configuration) -> some View {
        RowBody(label: configuration.label, selected: selected, pressed: configuration.isPressed, height: height)
    }
}
private struct RowBody<L: View>: View {
    let label: L
    let selected: Bool
    let pressed: Bool
    let height: CGFloat
    @Environment(\.isFocused) private var focused
    var body: some View {
        label
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .foregroundStyle(focused ? Theme.ink : Color.white)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(focused ? Theme.accent : (selected ? Color.white.opacity(0.16) : Theme.card.opacity(0.5))))
            .scaleEffect(focused ? (pressed ? 0.99 : 1.03) : 1)
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 16, y: 8)
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// Big pill buttons (Settings, Welcome)
struct PillStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View { PillBody(label: configuration.label, primary: primary) }
}
private struct PillBody<L: View>: View {
    let label: L
    let primary: Bool
    @Environment(\.isFocused) private var focused
    var body: some View {
        label
            .font(.system(size: 28, weight: .semibold))
            .padding(.horizontal, 34).padding(.vertical, 18)
            .foregroundStyle(focused ? Theme.ink : .white)
            .background(Capsule().fill(focused ? Color.white : (primary ? Theme.accent.opacity(0.85) : Color.white.opacity(0.16))))
            .scaleEffect(focused ? 1.05 : 1)
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

struct ChannelLogo: View {
    let channel: Channel
    var width: CGFloat = 90
    var height: CGFloat = 54
    var body: some View {
        ZStack {
            if let s = channel.logo, let u = URL(string: s) {
                AsyncImage(url: u) { phase in
                    if let img = phase.image { img.resizable().scaledToFit() } else { initials }
                }
            } else { initials }
        }
        .frame(width: width, height: height)
    }
    private var initials: some View {
        Text(String(channel.name.filter { $0.isLetter || $0.isNumber }.prefix(3)).uppercased())
            .font(.system(size: height * 0.38, weight: .heavy))
            .foregroundStyle(Theme.text2)
            .frame(width: width, height: height)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)))
    }
}

func displayGroup(_ g: String) -> String {
    g.replacingOccurrences(of: "★ ", with: "").replacingOccurrences(of: "⟲ ", with: "")
}
func clock(_ d: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
}
