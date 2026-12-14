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
    // movies / series categories hidden or reordered on the website (optional: older saved data has none)
    var hiddenMovies: [String]? = nil
    var hiddenSeries: [String]? = nil
    var orderMovies: [String]? = nil
    var orderSeries: [String]? = nil
    var langs: [String]? = nil          // movie & series languages chosen on the website (nil / [] = all)
    // last load
    var updated: Double? = nil
    var liveCount: Int? = nil
}

/// Live categories hidden or moved on the TV itself, per playlist
struct GroupLayout: Codable, Equatable {
    var hidden: [String] = []
    var order: [String] = []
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

// MARK: movies & series
struct Movie: Codable, Identifiable, Hashable {
    var id: String
    var streamId: Int?
    var name: String
    var group: String
    var poster: String?
    var rating: Double?
    var added: Double?
    var year: String?
    var url: String
    var sourceId: String
}

struct Episode: Codable, Identifiable, Hashable {
    var id: String
    var season: Int
    var number: Int
    var title: String
    var url: String
    var still: String?
    var plot: String?
    var duration: String?
    var aired: String? = nil            // "2023-10-12" as the provider gives it
}

/// "2023-10-12" → "12 Oct 2023" in the TV's language; nil when there's no usable date
func airDateText(_ s: String?) -> String? {
    guard let s, s.count >= 10 else { return nil }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from: String(s.prefix(10))), Calendar.current.component(.year, from: d) > 1900 else { return nil }
    return d.formatted(date: .abbreviated, time: .omitted)
}

/// Provider rating without the placeholder 10s some panels use for "no rating"
func realScore(_ r: Double?) -> Double? { r.flatMap { $0 > 0 && $0 < 10 ? $0 : nil } }

struct Series: Codable, Identifiable, Hashable {
    var id: String
    var seriesId: Int?
    var name: String
    var group: String
    var poster: String?
    var rating: Double?
    var added: Double?
    var year: String?
    var plot: String?
    var sourceId: String
    var episodes: [Episode]? = nil      // M3U playlists carry episodes in the list itself
}

struct VODCatalog: Codable {
    var movies: [Movie]
    var series: [Series]
    var movieOrder: [String]
    var seriesOrder: [String]
    var updated: Double
}

/// Extra details shown on the movie / series pages
struct VODDetail: Hashable {
    var plot: String?
    var backdrop: String?
    var genre: String?
    var cast: String?
    var director: String?
    var year: String?
    var duration: String?
    var rating: String?
    var episodes: [Episode] = []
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
