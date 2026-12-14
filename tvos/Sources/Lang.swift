import Foundation

/// Works out the language of a movie or series from how providers label them: a tag at the start
/// of the title ("EN - Breaking Bad", "|AR| …", "[FR] …", "4K-DE - …") or in its category
/// ("EN | Netflix Series", "ARABIC SERIES", "Séries FR"). Same rules as the Android app (lang.js).
/// Titles with no recognisable tag are "unknown" and are never hidden.
enum Lang {
    static let codes: [String: String] = [
        "EN": "English", "ENG": "English", "UK": "English", "US": "English", "USA": "English", "GB": "English", "CA": "English", "AU": "English",
        "AR": "Arabic", "ARA": "Arabic", "FR": "French", "FRA": "French", "VF": "French", "VOSTFR": "French", "DE": "German", "GER": "German", "DEU": "German",
        "ES": "Spanish", "ESP": "Spanish", "SPA": "Spanish", "LAT": "Spanish", "LATINO": "Spanish", "IT": "Italian", "ITA": "Italian",
        "PT": "Portuguese", "POR": "Portuguese", "BR": "Portuguese", "NL": "Dutch", "NLD": "Dutch", "TR": "Turkish", "TUR": "Turkish",
        "PL": "Polish", "POL": "Polish", "RU": "Russian", "RUS": "Russian", "HI": "Hindi", "HIN": "Hindi", "UR": "Urdu", "PK": "Urdu", "BN": "Bengali",
        "TA": "Tamil", "TE": "Telugu", "ML": "Malayalam", "PA": "Punjabi", "FA": "Persian", "IR": "Persian", "KU": "Kurdish", "KURD": "Kurdish",
        "SV": "Swedish", "SE": "Swedish", "NO": "Norwegian", "NOR": "Norwegian", "DK": "Danish", "DA": "Danish", "FI": "Finnish", "FIN": "Finnish",
        "GR": "Greek", "EL": "Greek", "AL": "Albanian", "ALB": "Albanian", "RO": "Romanian", "HU": "Hungarian", "CZ": "Czech", "SK": "Slovak",
        "EXYU": "Balkan", "YU": "Balkan", "HR": "Balkan", "RS": "Balkan", "BG": "Bulgarian", "UA": "Ukrainian", "HE": "Hebrew", "IL": "Hebrew",
        "SO": "Somali", "AM": "Amharic", "ZH": "Chinese", "CN": "Chinese", "JP": "Japanese", "JA": "Japanese", "KR": "Korean", "KO": "Korean",
        "TH": "Thai", "VN": "Vietnamese", "VI": "Vietnamese", "PH": "Filipino", "ID": "Indonesian", "MY": "Malay",
    ]
    static let words: [String: String] = [
        "ENGLISH": "English", "ARABIC": "Arabic", "FRENCH": "French", "FRANCAIS": "French", "FRANÇAIS": "French", "GERMAN": "German", "DEUTSCH": "German",
        "SPANISH": "Spanish", "ESPANOL": "Spanish", "ESPAÑOL": "Spanish", "ITALIAN": "Italian", "ITALIANO": "Italian", "PORTUGUESE": "Portuguese",
        "BRAZIL": "Portuguese", "DUTCH": "Dutch", "TURKISH": "Turkish", "TURK": "Turkish", "POLISH": "Polish", "RUSSIAN": "Russian", "HINDI": "Hindi",
        "INDIAN": "Hindi", "URDU": "Urdu", "BENGALI": "Bengali", "BANGLA": "Bengali", "TAMIL": "Tamil", "TELUGU": "Telugu", "MALAYALAM": "Malayalam",
        "PUNJABI": "Punjabi", "PERSIAN": "Persian", "FARSI": "Persian", "KURDISH": "Kurdish", "SWEDISH": "Swedish", "NORWEGIAN": "Norwegian",
        "DANISH": "Danish", "FINNISH": "Finnish", "GREEK": "Greek", "ALBANIAN": "Albanian", "ROMANIAN": "Romanian", "HUNGARIAN": "Hungarian",
        "CZECH": "Czech", "BULGARIAN": "Bulgarian", "UKRAINIAN": "Ukrainian", "HEBREW": "Hebrew", "SOMALI": "Somali", "CHINESE": "Chinese",
        "JAPANESE": "Japanese", "KOREAN": "Korean", "THAI": "Thai", "VIETNAMESE": "Vietnamese", "FILIPINO": "Filipino", "AFRIKAANS": "Afrikaans",
    ]

    // leading tag: "EN - ", "EN: ", "|EN| ", "[EN] ", "(EN) ", "4K-EN - ", "EN-4K | "
    private static let tag = try! NSRegularExpression(pattern:
        #"^\s*[\[(|]?\s*([A-Za-zÀ-ÿ0-9]{1,8}(?:[-_ ][A-Za-zÀ-ÿ0-9]{1,8}){0,2})\s*[\])|:]\s*|^\s*([A-Za-zÀ-ÿ0-9]{1,8}(?:[-_][A-Za-zÀ-ÿ0-9]{1,8}){0,2})\s+[-–|•]\s+"#)
    private static let trailing = try! NSRegularExpression(pattern: #"[\s|\-–:]([A-Z]{2,3})\s*$"#)

    /// (language, length of the tag) for a title or category that starts with a language tag
    private static func fromTag(_ text: String) -> (String, Int)? {
        let ns = text as NSString
        guard let m = tag.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
        guard r.location != NSNotFound else { return nil }
        for raw in ns.substring(with: r).split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }) {
            let s = String(raw), t = s.uppercased()
            if let l = codes[t], s == t { return (l, m.range.length) }   // codes only in capitals: "It: Chapter Two" stays a title
            if let l = words[t] { return (l, m.range.length) }
        }
        return nil
    }
    private static func fromWords(_ text: String) -> String? {
        for w in text.uppercased().split(whereSeparator: { !$0.isLetter }) { if let l = words[String(w)] { return l } }
        return nil
    }

    private static var groupCache: [String: String] = [:]
    private static let lock = NSLock()

    /// Language of a category ("" when it doesn't say)
    static func group(_ g: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let l = groupCache[g] { return l }
        var l = fromTag(g)?.0 ?? fromWords(g) ?? ""
        if l.isEmpty, let m = trailing.firstMatch(in: g, range: NSRange(location: 0, length: (g as NSString).length)) {
            l = codes[(g as NSString).substring(with: m.range(at: 1))] ?? ""
        }
        groupCache[g] = l
        return l
    }

    /// Language of a movie or series: its title's tag first, then its category ("" = unknown)
    static func of(name: String, group g: String) -> String { fromTag(name)?.0 ?? group(g) }

    /// Title without its language tag ("EN - Breaking Bad" → "Breaking Bad")
    static func strip(_ name: String) -> String {
        guard let (_, n) = fromTag(name) else { return name }
        let t = (name as NSString).substring(from: n).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? name : t
    }
}
