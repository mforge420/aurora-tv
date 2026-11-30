import SwiftUI

/// IMDb / Rotten Tomatoes / Metacritic scores, looked up through the Lumora website (its OMDb key)
/// when a title's page is opened, and remembered on the TV for 30 days.
struct ExtRatings: Codable, Hashable {
    var found: Bool
    var imdb: Double?
    var rt: Int?
    var mc: Int?
    var rta: Int?        // Rotten Tomatoes audience (🍿)
    var lb: Double?      // Letterboxd, out of 5
    var at: Double
    var v: Int?          // 2 = includes MDBList fields; older entries are looked up again
    var isEmpty: Bool { imdb == nil && rt == nil && mc == nil && rta == nil && lb == nil }
}

@MainActor
final class RatingsStore: ObservableObject {
    static let shared = RatingsStore()
    @Published private(set) var cache: [String: ExtRatings] = [:]
    /// false once the website says no OMDb key is set (re-checked every hour)
    @Published private(set) var configured = true
    private var checked = Date.distantPast
    private var inFlight: Set<String> = []
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ratings.json")

    private init() {
        if let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode([String: ExtRatings].self, from: d) {
            let cutoff = Date().timeIntervalSince1970 - 30 * 86400
            cache = c.filter { $0.value.at > cutoff }
        }
    }

    func get(_ id: String) -> ExtRatings? { cache[id] }

    func load(id: String, title: String, year: String?, type: String) async {
        // the website keeps answers for a month, so asking it again after 3 days costs nothing
        if let c = cache[id], c.v == 2, Date().timeIntervalSince1970 - c.at < 3 * 86400 { return }
        if !configured && Date().timeIntervalSince(checked) < 3600 { return }
        guard !inFlight.contains(id) else { return }
        inFlight.insert(id); defer { inFlight.remove(id) }
        guard let j = await Portal.shared.ratings(title: title, year: year, type: type) else { return }
        checked = Date()
        configured = (j["configured"] as? Bool) ?? false
        guard configured, j["error"] == nil else { return }
        func num(_ k: String) -> Double? { (j[k] as? NSNumber)?.doubleValue }
        cache[id] = ExtRatings(found: (j["found"] as? Bool) ?? false, imdb: num("imdb"), rt: num("rt").map { Int($0) }, mc: num("mc").map { Int($0) },
                               rta: num("rta").map { Int($0) }, lb: num("lb"), at: Date().timeIntervalSince1970, v: 2)
        save()
    }

    private func save() {
        let snapshot = cache, url = file
        Task.detached(priority: .utility) { if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) } }
    }
}

/// "IMDb 7.8   🍅 92%   Metacritic 81" row on the detail pages
struct ExternalRatingsRow: View {
    let r: ExtRatings
    var body: some View {
        HStack(spacing: 28) {
            if let v = r.imdb {
                HStack(spacing: 10) {
                    Text("IMDb").font(.system(size: 20, weight: .black)).foregroundStyle(.black)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(RoundedRectangle(cornerRadius: 5).fill(hex(0xF5C518)))
                    Text(String(format: "%.1f", v)).font(.system(size: 26, weight: .bold)).monospacedDigit()
                }
            }
            if let v = r.rt {
                HStack(spacing: 8) {
                    Text(v >= 60 ? "🍅" : "🟢").font(.system(size: 26))
                    Text("\(v)%").font(.system(size: 26, weight: .bold)).monospacedDigit()
                    Text(v >= 60 ? "Fresh" : "Rotten").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text2)
                }
            }
            if let v = r.rta {
                HStack(spacing: 8) {
                    Text("🍿").font(.system(size: 26))
                    Text("\(v)%").font(.system(size: 26, weight: .bold)).monospacedDigit()
                    Text("Audience").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text2)
                }
            }
            if let v = r.mc {
                HStack(spacing: 10) {
                    Text("\(v)").font(.system(size: 22, weight: .black)).monospacedDigit().foregroundStyle(.white)
                        .frame(minWidth: 40).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(v >= 61 ? hex(0x00B04F) : v >= 40 ? hex(0xE6A100) : hex(0xE0303A)))
                    Text("Metacritic").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text2)
                }
            }
            if let v = r.lb {
                HStack(spacing: 8) {
                    Text("Letterboxd").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text2)
                    Text(String(format: "%.1f", v)).font(.system(size: 26, weight: .bold)).monospacedDigit()
                    Text("/ 5").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text2)
                }
            }
        }
    }
}
