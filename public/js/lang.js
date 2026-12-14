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
function fromWords(text) {
  for (const t of (text || '').toUpperCase().split(/[^A-ZÀ-ÿ]+/)) if (WORDS[t]) return WORDS[t];
  return '';
}

const groupCache = new Map();
/** Language of a category ('' when it doesn't say) */
export function groupLang(g) {
  let l = groupCache.get(g);
  if (l === undefined) {
    l = fromTag(g) || fromFlag(g) || fromWords(g);
    // a leading code without a separator: "AR NETFLIX", "FR FILMS"
    if (!l) { const t = /^\s*([A-Z]{2,4})\s+\S/.exec(g || ''); if (t && CODES[t[1]]) l = CODES[t[1]]; }
    // a trailing code: "Séries FR", "Netflix | EN"
    if (!l) { const t = /[\s|\-–:]([A-Z]{2,3})\s*$/.exec(g || ''); if (t && CODES[t[1]]) l = CODES[t[1]]; }
    groupCache.set(g, l);
  }
  return l;
}
/** Language of a movie or series: its title's tag first, then its category */
export const itemLang = (m) => fromTag(m.name) || fromFlag(m.name) || fromMarks(m.name) || groupLang(m.group);

/** Title without the language tag ("EN - Breaking Bad" → "Breaking Bad") */
export function stripLangTag(name) {
  const m = TAG.exec(name || '');
  return m && fromTag(name) ? name.slice(m[0].length).trim() || name : name;
}
