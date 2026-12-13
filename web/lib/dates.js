// Date parsing ported from StiriCore/Text/RomanianDateParser and Parsing/RSSDateParser.
import { normalize } from './text.js';

export const PRECISION = { day: 0, minute: 1, second: 2 };

const MONTHS = {
  ianuarie: 1, ian: 1, februarie: 2, feb: 2, martie: 3, mar: 3, aprilie: 4, apr: 4,
  mai: 5, iunie: 6, iun: 6, iulie: 7, iul: 7, august: 8, aug: 8,
  septembrie: 9, sep: 9, sept: 9, octombrie: 10, oct: 10, noiembrie: 11, noi: 11, nov: 11,
  decembrie: 12, dec: 12,
};

const offsetFormatter = new Intl.DateTimeFormat('en-US', {
  timeZone: 'Europe/Bucharest', hourCycle: 'h23',
  year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit',
});

/** Bucharest's UTC offset in minutes at the given instant. */
export function bucharestOffset(ms) {
  const parts = Object.fromEntries(offsetFormatter.formatToParts(new Date(ms)).map((p) => [p.type, p.value]));
  const asUTC = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour, +parts.minute, +parts.second);
  return Math.round((asUTC - Math.floor(ms / 1000) * 1000) / 60000);
}

/** Wall-clock time in Bucharest → epoch ms. */
export function bucharestTime(y, mo, d, h = 0, mi = 0, s = 0) {
  const guess = Date.UTC(y, mo - 1, d, h, mi, s);
  let ms = guess - bucharestOffset(guess) * 60000;
  ms = guess - bucharestOffset(ms) * 60000;
  return ms;
}

function make(y, mo, d, h, mi, s, precision, offsetMinutes) {
  if (!(y >= 1990 && y <= 2100 && mo >= 1 && mo <= 12 && d >= 1 && d <= 31)) return null;
  if (h != null && !(h >= 0 && h <= 23)) return null;
  if (mi != null && !(mi >= 0 && mi <= 59)) return null;
  const hour = h ?? (precision === PRECISION.day ? 12 : 0);
  const date = offsetMinutes == null
    ? bucharestTime(y, mo, d, hour, mi ?? 0, s ?? 0)
    : Date.UTC(y, mo - 1, d, hour, mi ?? 0, s ?? 0) - offsetMinutes * 60000;
  return Number.isFinite(date) ? { date, precision } : null;
}

const num = (v) => (v == null ? undefined : parseInt(v, 10));

function iso(text) {
  const m = text.match(/(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|[+-]\d{2}:?\d{2})?/);
  if (!m) {
    const day = text.match(/^(\d{4})-(\d{2})-(\d{2})$/);
    return day ? make(+day[1], +day[2], +day[3], undefined, undefined, undefined, PRECISION.day) : null;
  }
  let offset;
  if (m[7]) {
    if (m[7] === 'Z') offset = 0;
    else {
      const digits = m[7].slice(1).replace(':', '');
      offset = (m[7][0] === '-' ? -1 : 1) * (parseInt(digits.slice(0, 2), 10) * 60 + parseInt(digits.slice(-2), 10));
    }
  }
  return make(+m[1], +m[2], +m[3], +m[4], +m[5], num(m[6]), m[6] == null ? PRECISION.minute : PRECISION.second, offset);
}

function numeric(text) {
  const m = text.match(/(\d{1,2})[.\-/](\d{1,2})[.\-/](\d{4})(?:[^\d]{1,12}?(\d{1,2}):(\d{2})(?::(\d{2}))?)?/);
  if (!m) return null;
  const precision = m[6] != null ? PRECISION.second : m[4] != null ? PRECISION.minute : PRECISION.day;
  return make(+m[3], +m[2], +m[1], num(m[4]), num(m[5]), num(m[6]), precision);
}

function longForm(text) {
  const folded = normalize(text);
  const re = /(\d{1,2})\s+([a-z]{3,10})\s+(\d{4})(?:\s+(?:ora\s+|la\s+)?(\d{1,2})\s+(\d{2})(?:\s+(\d{2}))?)?/g;
  for (const m of folded.matchAll(re)) {
    const month = MONTHS[m[2]];
    if (!month) continue;
    const precision = m[6] != null ? PRECISION.second : m[4] != null ? PRECISION.minute : PRECISION.day;
    return make(+m[3], month, +m[1], num(m[4]), num(m[5]), num(m[6]), precision);
  }
  return null;
}

/** Romanian date formats (ISO, numeric, long form) → { date: ms, precision } or null. */
export function parseRomanianDate(raw) {
  const text = String(raw ?? '').trim();
  if (!text || text.length >= 300) return null;
  return iso(text) ?? numeric(text) ?? longForm(text);
}

/** RFC 822 or ISO 8601 feed dates → ms or null. */
export function parseFeedDate(raw) {
  const text = String(raw ?? '').trim();
  if (!text) return null;
  const ms = Date.parse(text);
  if (Number.isFinite(ms)) return ms;
  return parseRomanianDate(text)?.date ?? null;
}

export const feedDateHasSeconds = (raw) => /\d{1,2}:\d{2}:\d{2}/.test(String(raw ?? ''));
