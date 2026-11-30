import Foundation
import SwiftUI

enum Sport: String, CaseIterable, Hashable {
    case football, cricket, f1
    var label: String { switch self { case .football: return "Football"; case .cricket: return "Cricket"; case .f1: return "Formula 1" } }
    var color: Color { switch self { case .football: return hex(0x22C55E); case .cricket: return hex(0xF59E0B); case .f1: return hex(0xEF4444) } }
    var symbol: String { switch self { case .football: return "soccerball"; case .cricket: return "figure.cricket"; case .f1: return "flag.checkered" } }
}

/// A match / race found in the guide (or an "event" channel), merged across channels
struct SportsEvent: Identifiable, Hashable {
    let id: String
    let sport: Sport
    var title: String
    var desc: String
    var start: Date?
    var stop: Date?
    var channels: [Channel]
    var replay = false
    var eventChannel = false
    var time = ""          // kick-off time written in an event channel's name
    func isLive(_ now: Date = Date()) -> Bool {
        if eventChannel { return true }
        guard let a = start, let b = stop else { return false }
        return a <= now && b > now
    }
}

extension NSRegularExpression {
    func test(_ s: String) -> Bool { firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
}
private func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }

/// Same rules as the Android sports hub
enum SportsScanner {
    static let football = rx(#"\b(football|soccer|futbol|fútbol|premier league|epl|champions league|europa (conference )?league|conference league|la ?liga|serie a|bundesliga|ligue 1|eredivisie|primeira liga|scottish premiership|spfl|efl|sky bet championship|fa cup|carabao cup|league cup|copa del rey|coppa italia|dfb[- ]?pokal|mls|saudi pro league|world cup|euro 20\d\d|nations league|super cup|copa am[eé]rica|afcon|africa cup of nations|wsl|isl)\b"#)
    static let cricket = rx(#"\b(cricket|test match|\d(?:st|nd|rd|th) test|odi|t20i?|ipl|indian premier league|big bash|bbl|wbbl|the hundred|ashes|county championship|vitality blast|t20 blast|psl|pakistan super league|cpl|caribbean premier league|sa20|ilt20|wpl|champions trophy|ranji)\b"#)
    static let f1 = rx(#"\b(formula ?1|formula one|f1|grand prix)\b"#)
    static let notFootball = rx(#"\b(rugby|nfl|american football|afl|aussie rules|gaelic|futsal|fantasy|esports|e-?football|fifa \d\d|ea sports fc)\b"#)
    static let notF1 = rx(#"\b(moto ?gp|formula ?e|formula ?[234]|f[234]\b|indycar|nascar|superbikes?|wec|le mans|w series|karting|speedway|greyhound|horse)\b"#)
    static let replay = rx(#"\b(highlights?|review|reloaded|rewind|classics?|replay|best of|preview|magazine|news|podcast|documentary|countdown|build[- ]?up|reaction|weekly|round[- ]?up|goals? of|extra time show|show\b|talk|analysis|archive|retro|delayed|tape|encore|repeat|focus|soccer am|match of the day|motd|sportscentre|sports ?centre|sportsday|transfer|draw|press conference|paddock|chequered flag|pit ?lane|inside line|stumped|tailenders)\b"#)
    static let anySport = rx(#"football|soccer|futbol|fútbol|league|liga|serie a|bundesliga|ligue|cup|epl|mls|copa|cricket|test|odi|t20|ipl|bbl|hundred|ashes|formula|grand prix|\bf1\b|\bv\b|\bvs\b"#)
    static let eventish = rx(#"\b(v|vs\.?|versus|live|race|qualifying|practice|sprint|fp[123]|test|day \d|innings|final|semi|quarter|match|grand prix|derby)\b"#)
    static let liveWord = rx(#"(^|\W)(live|en vivo|en directo|ao vivo|direct)(\W|$)"#)
    static let eventGroup = rx(#"\b(events?|ppv|pay ?per ?view|live sports?|matchday|match ?centre|match ?center|fixtures?)\b"#)
    static let noEvent = rx(#"\b(no event|no events|offline|tba|tbd|coming soon|off ?air|not scheduled|no match)\b"#)
    static let vs = rx(#"\b(v|vs\.?)\b"#)

    static func sportOf(_ t: String) -> Sport? {
        if cricket.test(t) { return .cricket }
        if f1.test(t) && !notF1.test(t) { return .f1 }
        if football.test(t) && !notFootball.test(t) { return .football }
        return nil
    }

    static func eventKey(_ title: String) -> String {
        var t = title.lowercased()
        t = liveWord.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: " ")
        for (p, r) in [(#"\b(hd|fhd|uhd|4k)\b"#, " "), (#"\bversus\b|\bvs\.?\b"#, " v "), (#"[^a-z0-9 ]+"#, " "), (#"\s+"#, " ")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Runs off the main thread on the compact guide; each title is classified once
    static func scan(data: EPGData?, channels: [Channel]) -> (events: [SportsEvent], eventChannels: [SportsEvent]) {
        let now = Date().timeIntervalSince1970
        let nowM = Int32(now / 60), toM = Int32((now + 7 * 86400) / 60)
        var events: [String: SportsEvent] = [:]
        var titleSport: [Int32: Sport?] = [:]
        var descSport: [Int32: Sport?] = [:]
        if let d = data {
            for ch in channels {
                guard let key = d.map[ch.id], let a = d.progs[key] else { continue }
                let isEventCh = eventGroup.test(ch.group) || vs.test(ch.name)
                let chSport = isEventCh ? nil : sportOf(ch.name + " " + ch.group)
                var i = 0
                while i + 3 < a.count {
                    defer { i += 4 }
                    let startM = a[i], stopM = a[i + 1]
                    if stopM <= nowM { continue }
                    if startM >= toM { break }
                    let ti = a[i + 2], di = a[i + 3]
                    let title = d.strings[Int(ti)]
                    var sport: Sport?
                    if let c = titleSport[ti] { sport = c } else {
                        let s: Sport? = anySport.test(title) || chSport != nil || eventish.test(title) ? sportOf(title) : nil
                        titleSport[ti] = s
                        sport = s
                    }
                    if isEventCh && sport == nil { continue }
                    if sport == nil, di != 0, eventish.test(title) {
                        if let c = descSport[di] { sport = c } else {
                            let s = sportOf(String(d.strings[Int(di)].prefix(240)))
                            descSport[di] = s
                            sport = s
                        }
                    }
                    if sport == nil, let cs = chSport, eventish.test(title) { sport = cs }
                    guard let sp = sport else { continue }
                    let k = "\(sp.rawValue)|\(eventKey(title))|\(Int((Double(startM) / 15).rounded()))"
                    if events[k] == nil {
                        let clean = title.replacingOccurrences(of: #"^\s*live\b\s*[:\-|]?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                        events[k] = SportsEvent(id: k, sport: sp, title: clean.trimmingCharacters(in: .whitespaces), desc: d.strings[Int(di)],
                                                start: Date(timeIntervalSince1970: Double(startM) * 60), stop: Date(timeIntervalSince1970: Double(stopM) * 60),
                                                channels: [], replay: replay.test(title) && !liveWord.test(title))
                    }
                    if !(events[k]!.channels.contains { $0.id == ch.id }) { events[k]!.channels.append(ch) }
                }
            }
        }
        // "event" channels: the fixture is in the channel's name
        var evCh: [SportsEvent] = []
        for ch in channels where (eventGroup.test(ch.group) || vs.test(ch.name)) && !noEvent.test(ch.name) {
            let sp = sportOf(ch.name + " " + ch.group) ?? (eventGroup.test(ch.group) && vs.test(ch.name) ? sportOf(ch.group) : nil)
            guard let s = sp else { continue }
            let time = ch.name.range(of: #"\b\d{1,2}[:.]\d{2}\b"#, options: .regularExpression).map { String(ch.name[$0]) } ?? ""
            let name = ch.name
                .replacingOccurrences(of: #"^[^:|]{0,24}(event|ppv)\s*\d*\s*[:|\-]\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"[\s@\-|(]*\d{1,2}[:.]\d{2}\s*(am|pm|uk|gmt|cet|et|est|bst)?\)?\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces)
            evCh.append(SportsEvent(id: "ch|" + ch.id, sport: s, title: name, desc: ch.group, start: nil, stop: nil, channels: [ch], eventChannel: true, time: time))
        }
        let list = events.values.sorted { ($0.start ?? .distantPast, -$0.channels.count) < ($1.start ?? .distantPast, -$1.channels.count) }
        return (list, evCh)
    }
}
