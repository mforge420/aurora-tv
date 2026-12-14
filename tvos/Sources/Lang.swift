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

    /// Country flags (🇸🇦 = SA): country → language
    static let flags: [String: String] = [
        "GB": "English", "US": "English", "CA": "English", "AU": "English", "IE": "English", "NZ": "English",
        "FR": "French", "BE": "French", "DE": "German", "AT": "German", "CH": "German",
        "ES": "Spanish", "MX": "Spanish", "AR": "Spanish", "CO": "Spanish", "CL": "Spanish", "PE": "Spanish", "IT": "Italian", "PT": "Portuguese", "BR": "Portuguese",
        "NL": "Dutch", "TR": "Turkish", "PL": "Polish", "RU": "Russian", "IN": "Hindi", "PK": "Urdu", "BD": "Bengali", "IR": "Persian", "GR": "Greek", "AL": "Albanian",
        "RO": "Romanian", "HU": "Hungarian", "CZ": "Czech", "SE": "Swedish", "NO": "Norwegian", "DK": "Danish", "FI": "Finnish", "IL": "Hebrew", "UA": "Ukrainian",
        "CN": "Chinese", "JP": "Japanese", "KR": "Korean", "TH": "Thai", "VN": "Vietnamese", "PH": "Filipino", "ID": "Indonesian", "SO": "Somali",
        "SA": "Arabic", "EG": "Arabic", "AE": "Arabic", "MA": "Arabic", "DZ": "Arabic", "TN": "Arabic", "IQ": "Arabic", "SY": "Arabic", "LB": "Arabic", "JO": "Arabic",
        "KW": "Arabic", "QA": "Arabic", "OM": "Arabic", "YE": "Arabic", "LY": "Arabic", "SD": "Arabic", "BH": "Arabic", "PS": "Arabic",
    ]
    private static func fromFlag(_ text: String) -> String? {
        let ri = text.unicodeScalars.filter { (0x1F1E6...0x1F1FF).contains($0.value) }
        guard ri.count >= 2 else { return nil }
        let a = ri[ri.startIndex], b = ri[ri.index(after: ri.startIndex)]
        let cc = String(UnicodeScalar(a.value - 0x1F1E6 + 65)!) + String(UnicodeScalar(b.value - 0x1F1E6 + 65)!)
        return flags[cc]
    }
    /// codes that are also words or numerals at the end of titles ("Rocky VI", "Stephen King's IT")
    private static let notAtEnd: Set<String> = ["VI", "IT", "ID", "MY", "NO", "SO", "AM", "HE", "PA", "TA", "TE", "EL", "DA", "KO", "JA"]
    private static let bracketCode = try! NSRegularExpression(pattern: #"[\[(]\s*([A-Z]{2,4})\s*[\])]"#)
    private static let endCode = try! NSRegularExpression(pattern: #"[\s\-–|]+([A-Z]{2,3})\s*$"#)
    private static let leadCode = try! NSRegularExpression(pattern: #"^\s*([A-Z]{2,4})\s+\S"#)
    private static func capture(_ re: NSRegularExpression, _ text: String) -> String? {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
    /// "Elsbeth (AR)", "Elsbeth [FR]", "Elsbeth - AR", "Elsbeth AR"
    private static func fromMarks(_ text: String) -> String? {
        if let c = capture(bracketCode, text), let l = codes[c] { return l }
        if let c = capture(endCode, text), let l = codes[c], !notAtEnd.contains(c) { return l }
        return nil
    }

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

    /// Extra codes that only mean a language inside a category label ("|IN| KANNADA", "QC║ QUÉBEC", "|SCA| NORDIC")
    static let groupCodes: [String: String] = [
        "IN": "Hindi", "IS": "Icelandic", "QC": "French", "SCA": "Nordic", "SC": "Nordic", "LA": "Spanish", "BE": "Dutch", "MT": "Maltese", "AF": "African",
    ]
    /// Countries, regions and languages named in category labels ("SRS - ITALY", "SRS | RAMADAN EGYPT 26", "|IN| KANNADA MOVIES")
    static let places: [String: String] = [
        "INDIA": "Hindi", "BOLLYWOOD": "Hindi", "KANNADA": "Kannada", "GUJARATI": "Gujarati", "MARATHI": "Marathi", "MAHARATI": "Marathi", "TELEGU": "Telugu",
        "PAKISTAN": "Urdu", "IRAN": "Persian", "SPAIN": "Spanish", "LATINO": "Spanish", "MEXICO": "Spanish", "ITALY": "Italian", "GERMANY": "German",
        "FRANCE": "French", "QUEBEC": "French", "QUÉBEC": "French", "QUEBECOIS": "French", "QUÉBÉCOIS": "French", "NETHERLAND": "Dutch", "NETHERLANDS": "Dutch", "HOLLAND": "Dutch",
        "PORTUGAL": "Portuguese", "GREECE": "Greek", "ALBANIA": "Albanian", "KOSOVA": "Albanian", "KOSOVO": "Albanian", "SWEDEN": "Swedish", "NORWAY": "Norwegian",
        "DENMARK": "Danish", "DANMARK": "Danish", "FINLAND": "Finnish", "NORDIC": "Nordic", "SCANDINAVIA": "Nordic", "POLAND": "Polish", "POLSKA": "Polish", "POLSKIE": "Polish",
        "HUNGARY": "Hungarian", "HUNGARIA": "Hungarian", "ROMANIA": "Romanian", "BULGARIA": "Bulgarian", "RUSSIA": "Russian", "UKRAINE": "Ukrainian",
        "TURKEY": "Turkish", "TURKIYE": "Turkish", "MALAYSIA": "Malay", "INDONESIA": "Indonesian", "THAILAND": "Thai", "JAPAN": "Japanese", "KOREA": "Korean",
        "CHINA": "Chinese", "PHILIPPINES": "Filipino", "PINOY": "Filipino", "VIETNAM": "Vietnamese", "MALTA": "Maltese", "AFRICA": "African", "AFRICAN": "African",
        "SVENSKA": "Swedish", "SVENSK": "Swedish", "DANSKE": "Danish", "DANSK": "Danish", "NORGE": "Norwegian", "NORSK": "Norwegian", "SUOMEN": "Finnish", "SUOMI": "Finnish",
        "ICELAND": "Icelandic", "ÍSLANDS": "Icelandic", "ISLANDS": "Icelandic", "ESPAÑA": "Spanish", "ESPANA": "Spanish", "ITALIA": "Italian", "TURKSIH": "Turkish",
        "SOMALIA": "Somali", "ODIA": "Odia", "MARATHIA": "Marathi", "DEUTSCHLAND": "German", "JOYN": "German", "VIAPLAY": "Nordic",
        "RAMADAN": "Arabic", "ARABIA": "Arabic", "MENA": "Arabic", "KHALIJI": "Arabic", "MAGHREB": "Arabic", "EGYPT": "Arabic", "SHAHID": "Arabic",
    ]
    /// A script other than Latin says it outright
    private static let scripts: [(NSRegularExpression, String)] = ([
        (#"\p{Script=Arabic}"#, "Arabic"), (#"\p{Script=Cyrillic}"#, "Russian"), (#"\p{Script=Greek}"#, "Greek"), (#"\p{Script=Hebrew}"#, "Hebrew"),
        (#"\p{Script=Devanagari}"#, "Hindi"), (#"\p{Script=Thai}"#, "Thai"), (#"\p{Script=Hangul}"#, "Korean"),
        (#"[\p{Script=Hiragana}\p{Script=Katakana}]"#, "Japanese"), (#"\p{Script=Han}"#, "Chinese"),
    ] as [(String, String)]).map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    private static func fromScript(_ g: String) -> String? {
        let r = NSRange(location: 0, length: (g as NSString).length)
        return scripts.first { $0.0.firstMatch(in: g, range: r) != nil }?.1
    }
    private static func groupCode(_ c: String) -> String? { codes[c] ?? groupCodes[c] }
    private static let token = try! NSRegularExpression(pattern: "[A-Za-zÀ-ÿ]+")
    private static let codeLike = try! NSRegularExpression(pattern: "^[A-Z]{2,5}$")
    private static let openers = Set("[(|║/"), closers = Set("])|║:-–/")
    /// Capitalised codes set off by brackets or separators: "[EN]", "|IN|", "EN║", "SRS | EN - …"
    private static func markedCodes(_ g: String) -> [String] {
        let ns = g as NSString
        var out: [String] = []
        for m in token.matches(in: g, range: NSRange(location: 0, length: ns.length)) {
            let c = ns.substring(with: m.range)
            guard codeLike.firstMatch(in: c, range: NSRange(location: 0, length: (c as NSString).length)) != nil else { continue }
            let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
            let after = ns.substring(from: m.range.location + m.range.length).trimmingCharacters(in: .whitespaces)
            let b = before.last, a = after.first
            let okBefore = b == nil || openers.contains(b!) || (b == "-" && after.isEmpty)
            let okAfter = a == nil || closers.contains(a!)
            if okBefore && okAfter { out.append(c) }
        }
        return out
    }
    private static func fromPlaces(_ g: String) -> String? {
        for w in g.uppercased().split(whereSeparator: { !$0.isLetter }) { let t = String(w); if let l = words[t] ?? places[t] { return l } }
        return nil
    }
    private static let multi = try! NSRegularExpression(pattern: "MULTI", options: .caseInsensitive)

    private static var groupCache: [String: String] = [:]
    private static let lock = NSLock()

    /// Language of a category ("" when it doesn't say, or says it's mixed)
    static func group(_ g: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let l = groupCache[g] { return l }
        let l = detectGroup(g)
        groupCache[g] = l
        return l
    }
    private static func detectGroup(_ g: String) -> String {
        let ns = g as NSString, all = NSRange(location: 0, length: ns.length)
        let marked = markedCodes(g)
        let first = token.firstMatch(in: g, range: all).map { ns.substring(with: $0.range) }
        // a code at the very start: "EN - …", "|IN| …", "EN║ …", "EN ✪ MULTI-SUB", "AR NETFLIX"
        if let l = fromTag(g)?.0 { return l }
        if let f = first, marked.first == f, let l = groupCode(f) { return l }
        if let c = capture(leadCode, g), let l = groupCode(c) { return l }
        // "[MULTISUB]", "MULTI║ NETFLIX", "MULTI-LANG": mixed, each title decides
        if multi.firstMatch(in: g, range: all) != nil { return "" }
        if let l = fromFlag(g) ?? fromScript(g) ?? fromPlaces(g) { return l }
        for c in marked { if let l = groupCode(c) { return l } }
        // a trailing code: "Séries FR", "Netflix | EN"
        if let m = trailing.firstMatch(in: g, range: all), let l = groupCode(ns.substring(with: m.range(at: 1))) { return l }
        return ""
    }

    /// Language of a movie or series: its title's tag first, then its category ("" = unknown)
    static func of(name: String, group g: String) -> String { fromTag(name)?.0 ?? fromFlag(name) ?? fromMarks(name) ?? group(g) }

    /// Title without its language tag ("EN - Breaking Bad" → "Breaking Bad")
    static func strip(_ name: String) -> String {
        guard let (_, n) = fromTag(name) else { return name }
        let t = (name as NSString).substring(from: n).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? name : t
    }
}
