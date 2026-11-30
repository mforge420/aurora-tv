import Foundation

enum SourceType: String, Codable { case xtream, m3u }

/// A playlist (provider login or M3U link). Small, kept in UserDefaults.
struct Source: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var type: SourceType
    var server: String = ""
    var user: String = ""
    var pass: String = ""
    var url: String = ""
    var epgUrl: String = ""
    // managed from the Lumora website
    var remoteId: String? = nil
    var remoteUpdated: Double? = nil
    var hiddenLive: [String] = []
    var orderLive: [String] = []
    // last load
    var updated: Double? = nil
    var liveCount: Int? = nil
}

struct Channel: Codable, Identifiable, Hashable {
    var id: String          // "<sourceId>:<stream id or index>"
    var num: Int
    var name: String
    var group: String
    var logo: String?
    var url: String
    var epgId: String?
    var streamId: Int?
    var sourceId: String
}

/// Live channels of one playlist. Big; cached as a file.
struct Catalog: Codable {
    var channels: [Channel]
    var groupOrder: [String]
    var epgUrl: String? = nil     // guide link from the M3U header (url-tvg / x-tvg-url)
}

struct GroupInfo: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let count: Int
}

struct Programme: Hashable {
    var title: String
    var start: Date
    var stop: Date
    var desc: String
    var isLive: Bool { let n = Date(); return start <= n && stop > n }
    var progress: Double { max(0, min(1, Date().timeIntervalSince(start) / max(1, stop.timeIntervalSince(start)))) }
}

struct AppError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// JSON values from providers come as strings or numbers
func jstr(_ v: Any?) -> String {
    switch v {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    default: return ""
    }
}
func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }
func hostOf(_ s: String) -> String {
    let u = s.lowercased().hasPrefix("http") ? s : "http://" + s
    return URL(string: u)?.host ?? "Playlist"
}
