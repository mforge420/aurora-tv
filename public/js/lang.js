// Works out the language of a movie or series from how providers label them:
// a tag at the start of the title ("EN - Breaking Bad", "|AR| …", "[FR] …", "4K-DE - …")
// or in its category ("EN | Netflix Series", "ARABIC SERIES", "Séries FR").
// Titles with no recognisable tag count as "unknown" and are never hidden.

const CODES = {
  EN: 'English', ENG: 'English', UK: 'English', US: 'English', USA: 'English', GB: 'English', CA: 'English', AU: 'English',
  AR: 'Arabic', ARA: 'Arabic', FR: 'French', FRA: 'French', VF: 'French', VOSTFR: 'French', DE: 'German', GER: 'German', DEU: 'German',
  ES: 'Spanish', ESP: 'Spanish', SPA: 'Spanish', LAT: 'Spanish', LATINO: 'Spanish', IT: 'Italian', ITA: 'Italian',
  PT: 'Portuguese', POR: 'Portuguese', BR: 'Portuguese', NL: 'Dutch', NLD: 'Dutch', TR: 'Turkish', TUR: 'Turkish',
  PL: 'Polish', POL: 'Polish', RU: 'Russian', RUS: 'Russian', HI: 'Hindi', HIN: 'Hindi', UR: 'Urdu', PK: 'Urdu', BN: 'Bengali',
  TA: 'Tamil', TE: 'Telugu', ML: 'Malayalam', PA: 'Punjabi', FA: 'Persian', IR: 'Persian', KU: 'Kurdish', KURD: 'Kurdish',
  SV: 'Swedish', SE: 'Swedish', NO: 'Norwegian', NOR: 'Norwegian', DK: 'Danish', DA: 'Danish', FI: 'Finnish', FIN: 'Finnish',
  GR: 'Greek', EL: 'Greek', AL: 'Albanian', ALB: 'Albanian', RO: 'Romanian', HU: 'Hungarian', CZ: 'Czech', SK: 'Slovak',
  EXYU: 'Balkan', YU: 'Balkan', HR: 'Balkan', RS: 'Balkan', BG: 'Bulgarian', UA: 'Ukrainian', HE: 'Hebrew', IL: 'Hebrew',
  SO: 'Somali', AM: 'Amharic', ZH: 'Chinese', CN: 'Chinese', JP: 'Japanese', JA: 'Japanese', KR: 'Korean', KO: 'Korean',
  TH: 'Thai', VN: 'Vietnamese', VI: 'Vietnamese', PH: 'Filipino', ID: 'Indonesian', MY: 'Malay',
};
// whole words that name a language anywhere in a category or title tag
const WORDS = {
  ENGLISH: 'English', ARABIC: 'Arabic', FRENCH: 'French', FRANCAIS: 'French', FRANÇAIS: 'French', GERMAN: 'German', DEUTSCH: 'German',
  SPANISH: 'Spanish', ESPANOL: 'Spanish', ESPAÑOL: 'Spanish', ITALIAN: 'Italian', ITALIANO: 'Italian', PORTUGUESE: 'Portuguese',
  BRAZIL: 'Portuguese', DUTCH: 'Dutch', TURKISH: 'Turkish', TURK: 'Turkish', POLISH: 'Polish', RUSSIAN: 'Russian', HINDI: 'Hindi',
  INDIAN: 'Hindi', URDU: 'Urdu', BENGALI: 'Bengali', BANGLA: 'Bengali', TAMIL: 'Tamil', TELUGU: 'Telugu', MALAYALAM: 'Malayalam',
  PUNJABI: 'Punjabi', PERSIAN: 'Persian', FARSI: 'Persian', KURDISH: 'Kurdish', SWEDISH: 'Swedish', NORWEGIAN: 'Norwegian',
  DANISH: 'Danish', FINNISH: 'Finnish', GREEK: 'Greek', ALBANIAN: 'Albanian', ROMANIAN: 'Romanian', HUNGARIAN: 'Hungarian',
  CZECH: 'Czech', BULGARIAN: 'Bulgarian', UKRAINIAN: 'Ukrainian', HEBREW: 'Hebrew', SOMALI: 'Somali', CHINESE: 'Chinese',
  JAPANESE: 'Japanese', KOREAN: 'Korean', THAI: 'Thai', VIETNAMESE: 'Vietnamese', FILIPINO: 'Filipino', AFRIKAANS: 'Afrikaans',
};

// country flags (🇸🇦 = SA): country → language
const FLAGS = {
  GB: 'English', US: 'English', CA: 'English', AU: 'English', IE: 'English', NZ: 'English',
  FR: 'French', BE: 'French', DE: 'German', AT: 'German', CH: 'German',
  ES: 'Spanish', MX: 'Spanish', AR: 'Spanish', CO: 'Spanish', CL: 'Spanish', PE: 'Spanish', IT: 'Italian', PT: 'Portuguese', BR: 'Portuguese',
  NL: 'Dutch', TR: 'Turkish', PL: 'Polish', RU: 'Russian', IN: 'Hindi', PK: 'Urdu', BD: 'Bengali', IR: 'Persian', GR: 'Greek', AL: 'Albanian',
  RO: 'Romanian', HU: 'Hungarian', CZ: 'Czech', SE: 'Swedish', NO: 'Norwegian', DK: 'Danish', FI: 'Finnish', IL: 'Hebrew', UA: 'Ukrainian',
  CN: 'Chinese', JP: 'Japanese', KR: 'Korean', TH: 'Thai', VN: 'Vietnamese', PH: 'Filipino', ID: 'Indonesian', SO: 'Somali',
  SA: 'Arabic', EG: 'Arabic', AE: 'Arabic', MA: 'Arabic', DZ: 'Arabic', TN: 'Arabic', IQ: 'Arabic', SY: 'Arabic', LB: 'Arabic', JO: 'Arabic',
  KW: 'Arabic', QA: 'Arabic', OM: 'Arabic', YE: 'Arabic', LY: 'Arabic', SD: 'Arabic', BH: 'Arabic', PS: 'Arabic',
};
function fromFlag(text) {
  const m = /([\u{1F1E6}-\u{1F1FF}])([\u{1F1E6}-\u{1F1FF}])/u.exec(text || '');
  if (!m) return '';
  const cc = String.fromCharCode(m[1].codePointAt(0) - 0x1F1E6 + 65, m[2].codePointAt(0) - 0x1F1E6 + 65);
  return FLAGS[cc] || '';
}
// codes that are also common words or numerals at the end of titles ("Rocky VI", "Stephen King's IT")
const NOT_AT_END = new Set(['VI', 'IT', 'ID', 'MY', 'NO', 'SO', 'AM', 'HE', 'PA', 'TA', 'TE', 'EL', 'DA', 'KO', 'JA']);
/** "Elsbeth (AR)", "Elsbeth [FR]", "Elsbeth - AR", "Elsbeth AR" */
function fromMarks(text) {
  const t = text || '';
  const br = /[[(]\s*([A-Z]{2,4})\s*[\])]/.exec(t);
  if (br && CODES[br[1]]) return CODES[br[1]];
  const end = /[\s\-–|]+([A-Z]{2,3})\s*$/.exec(t);
  if (end && CODES[end[1]] && !NOT_AT_END.has(end[1])) return CODES[end[1]];
  return '';
}

// leading tag: "EN - ", "EN: ", "|EN| ", "[EN] ", "(EN) ", "4K-EN - ", "EN-4K | "
const TAG = /^\s*[[(|]?\s*([A-Za-zÀ-ÿ0-9]{1,8}(?:[-_ ][A-Za-zÀ-ÿ0-9]{1,8}){0,2})\s*[\])|:]\s*|^\s*([A-Za-zÀ-ÿ0-9]{1,8}(?:[-_][A-Za-zÀ-ÿ0-9]{1,8}){0,2})\s+[-–|•]\s+/;

function fromTag(text) {
  const m = TAG.exec(text || '');
  if (!m) return '';
  for (const raw of (m[1] || m[2]).split(/[-_ ]/)) {
    const t = raw.toUpperCase();
    if (CODES[t] && raw === t) return CODES[t];   // codes only in capitals, so "It: Chapter Two" stays a title
    if (WORDS[t]) return WORDS[t];
  }
  return '';
}

// extra codes that only mean a language inside a category label ("|IN| KANNADA", "QC║ QUÉBEC", "|SCA| NORDIC")
const GROUP_CODES = { IN: 'Hindi', IS: 'Icelandic', QC: 'French', SCA: 'Nordic', SC: 'Nordic', LA: 'Spanish', BE: 'Dutch', MT: 'Maltese', AF: 'African' };
// countries, regions and languages named in category labels ("SRS - ITALY", "SRS | RAMADAN EGYPT 26", "|IN| KANNADA MOVIES")
const PLACES = {
  INDIA: 'Hindi', BOLLYWOOD: 'Hindi', KANNADA: 'Kannada', GUJARATI: 'Gujarati', MARATHI: 'Marathi', MAHARATI: 'Marathi', TELEGU: 'Telugu',
  PAKISTAN: 'Urdu', IRAN: 'Persian', SPAIN: 'Spanish', LATINO: 'Spanish', MEXICO: 'Spanish', ITALY: 'Italian', GERMANY: 'German',
  FRANCE: 'French', QUEBEC: 'French', QUÉBEC: 'French', QUEBECOIS: 'French', QUÉBÉCOIS: 'French', NETHERLAND: 'Dutch', NETHERLANDS: 'Dutch', HOLLAND: 'Dutch',
  PORTUGAL: 'Portuguese', GREECE: 'Greek', ALBANIA: 'Albanian', KOSOVA: 'Albanian', KOSOVO: 'Albanian', SWEDEN: 'Swedish', NORWAY: 'Norwegian',
  DENMARK: 'Danish', DANMARK: 'Danish', FINLAND: 'Finnish', NORDIC: 'Nordic', SCANDINAVIA: 'Nordic', POLAND: 'Polish', POLSKA: 'Polish', POLSKIE: 'Polish',
  HUNGARY: 'Hungarian', HUNGARIA: 'Hungarian', ROMANIA: 'Romanian', BULGARIA: 'Bulgarian', RUSSIA: 'Russian', UKRAINE: 'Ukrainian',
  TURKEY: 'Turkish', TURKIYE: 'Turkish', MALAYSIA: 'Malay', INDONESIA: 'Indonesian', THAILAND: 'Thai', JAPAN: 'Japanese', KOREA: 'Korean',
  CHINA: 'Chinese', PHILIPPINES: 'Filipino', PINOY: 'Filipino', VIETNAM: 'Vietnamese', MALTA: 'Maltese', AFRICA: 'African', AFRICAN: 'African',
  SVENSKA: 'Swedish', SVENSK: 'Swedish', DANSKE: 'Danish', DANSK: 'Danish', NORGE: 'Norwegian', NORSK: 'Norwegian', SUOMEN: 'Finnish', SUOMI: 'Finnish',
  ICELAND: 'Icelandic', ÍSLANDS: 'Icelandic', ISLANDS: 'Icelandic', ESPAÑA: 'Spanish', ESPANA: 'Spanish', ITALIA: 'Italian', TURKSIH: 'Turkish',
  SOMALIA: 'Somali', ODIA: 'Odia', MARATHIA: 'Marathi', DEUTSCHLAND: 'German', JOYN: 'German', VIAPLAY: 'Nordic',
  RAMADAN: 'Arabic', ARABIA: 'Arabic', MENA: 'Arabic', KHALIJI: 'Arabic', MAGHREB: 'Arabic', EGYPT: 'Arabic', SHAHID: 'Arabic',
};
// a script other than Latin says it outright
const SCRIPTS = [
  [/\p{Script=Arabic}/u, 'Arabic'], [/\p{Script=Cyrillic}/u, 'Russian'], [/\p{Script=Greek}/u, 'Greek'], [/\p{Script=Hebrew}/u, 'Hebrew'],
  [/\p{Script=Devanagari}/u, 'Hindi'], [/\p{Script=Thai}/u, 'Thai'], [/\p{Script=Hangul}/u, 'Korean'],
  [/[\p{Script=Hiragana}\p{Script=Katakana}]/u, 'Japanese'], [/\p{Script=Han}/u, 'Chinese'],
];
const fromScript = (t) => { for (const [re, l] of SCRIPTS) if (re.test(t)) return l; return ''; };
const groupCode = (c) => CODES[c] || GROUP_CODES[c] || '';
const OPEN = '[(|║/', CLOSE = '])|║:-–/';
/** capitalised codes set off by brackets or separators: "[EN]", "|IN|", "EN║", "SRS | EN - …" */
function markedCodes(g) {
  const out = [];
  for (const m of g.matchAll(/[A-Za-zÀ-ÿ]+/g)) {
    const c = m[0];
    if (!/^[A-Z]{2,5}$/.test(c)) continue;
    const before = g.slice(0, m.index).trimEnd(), after = g.slice(m.index + c.length).trimStart();
    const b = before.slice(-1), a = after.charAt(0);
    if ((!b || OPEN.includes(b) || (b === '-' && !after)) && (!a || CLOSE.includes(a))) out.push(c);
  }
  return out;
}
function fromPlaces(g) {
  for (const t of g.toUpperCase().split(/[^A-ZÀ-ÿ]+/)) if (WORDS[t] || PLACES[t]) return WORDS[t] || PLACES[t];
  return '';
}

const groupCache = new Map();
/** Language of a category ('' when it doesn't say, or says it's mixed) */
export function groupLang(g) {
  let l = groupCache.get(g);
  if (l === undefined) { l = detectGroup(g || ''); groupCache.set(g, l); }
  return l;
}
function detectGroup(g) {
  const marked = markedCodes(g);
  const first = g.match(/[A-Za-zÀ-ÿ]+/)?.[0];
  // a code at the very start: "EN - …", "|IN| …", "EN║ …", "EN ✪ MULTI-SUB", "AR NETFLIX"
  let l = fromTag(g) || (marked[0] === first && groupCode(first)) || '';
  if (!l) { const t = /^\s*([A-Z]{2,4})\s+\S/.exec(g); if (t) l = groupCode(t[1]); }
  if (l) return l;
  if (/MULTI/i.test(g)) return '';              // "[MULTISUB]", "MULTI║ NETFLIX", "MULTI-LANG": mixed, each title decides
  l = fromFlag(g) || fromScript(g) || fromPlaces(g);
  if (l) return l;
  for (const c of marked) if ((l = groupCode(c))) return l;
  // a trailing code: "Séries FR", "Netflix | EN"
  const t = /[\s|\-–:]([A-Z]{2,3})\s*$/.exec(g); if (t && groupCode(t[1])) return groupCode(t[1]);
  return '';
}
/** Language of a movie or series: its title's tag first, then its category */
export const itemLang = (m) => fromTag(m.name) || fromFlag(m.name) || fromMarks(m.name) || groupLang(m.group);

/** Title without the language tag ("EN - Breaking Bad" → "Breaking Bad") */
export function stripLangTag(name) {
  const m = TAG.exec(name || '');
  return m && fromTag(name) ? name.slice(m[0].length).trim() || name : name;
}
