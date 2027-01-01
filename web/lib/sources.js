// The six outlets, ported from StiriCore/Models/NewsSource.swift (endpoints verified December 2026).

export const SOURCES = {
  digi24: { name: 'Digi24', rss: 'https://www.digi24.ro/rss', home: 'https://www.digi24.ro',
    // The feed's dates are last edits; this sitemap has the publication times.
    dates: 'https://www.digi24.ro/rss_files/google_news.xml' },
  protv: { name: 'Știrile ProTV', rss: 'https://rss.stirileprotv.ro/', home: 'https://stirileprotv.ro' },
  observator: { name: 'Observator', rss: 'https://observatornews.ro/rss/', home: 'https://observatornews.ro' },
  // agerpres.ro/rss redirects to a third-party proxy, so the article list comes from the homepage.
  agerpres: { name: 'Agerpres', rss: null, home: 'https://agerpres.ro' },
  kanald: { name: 'Kanal D', rss: 'https://www.kanald.ro/feed', home: 'https://www.kanald.ro' },
  hotnews: { name: 'HotNews', rss: 'https://hotnews.ro/feed', home: 'https://hotnews.ro' },
};

export const SOURCE_IDS = Object.keys(SOURCES);

/** Regex (global) whose first capture is an article URL for the outlet. */
export function articleLinkPattern(source) {
  switch (source) {
    case 'digi24': return /href="((?:https:\/\/www\.digi24\.ro)?\/stiri\/[^"#?]+-\d{6,})"/g;
    case 'protv': return /href="(https:\/\/stirileprotv\.ro\/[a-z0-9\-/]+\/[a-z0-9-]{12,}\.html)"/g;
    case 'observator': return /href="((?:https:\/\/observatornews\.ro)?\/[a-z-]+\/[^"#?]+-\d{5,}\.html)"/g;
    case 'agerpres': return /href="(https:\/\/(?:www\.)?agerpres\.ro\/[a-z-]+\/\d{4}\/\d{2}\/\d{2}\/[^"#?]+--\d{5,})"/g;
    case 'kanald': return /href="(https:\/\/www\.kanald\.ro\/[a-z0-9-]{12,}-\d{7,})"/g;
    case 'hotnews': return /href="(https:\/\/hotnews\.ro\/[a-z0-9-]{12,}-\d{6,})"/g;
    default: return /$^/g;
  }
}

/** Source of an article URL by host, or null. Used to keep the article proxy limited to the six outlets. */
export function sourceOf(url) {
  let host;
  try {
    host = new URL(url).hostname.toLowerCase();
  } catch {
    return null;
  }
  for (const [id, s] of Object.entries(SOURCES)) {
    const bare = new URL(s.home).hostname.replace(/^www\./, '');
    if (host === bare || host.endsWith('.' + bare)) return id;
  }
  return null;
}

export const CATEGORIES = {
  actualitate: 'Actualitate',
  politica: 'Politică',
  economie: 'Economie',
  extern: 'Extern',
  sport: 'Sport',
  techStiinta: 'Tech & Știință',
  divers: 'Diverse',
};

/**
 * Curated 2008–2017 Romanian news archive outlets (built-in 6 + major historical RO domains).
 * Used as the strict SSRF allowlist for /api/article and metadata lookup for archive search.
 */
export const ARCHIVE_SOURCES = {
  digi24: { name: 'Digi24', home: 'https://www.digi24.ro', hosts: ['digi24.ro'] },
  protv: { name: 'Știrile ProTV', home: 'https://stirileprotv.ro', hosts: ['stirileprotv.ro'] },
  observator: { name: 'Observator', home: 'https://observatornews.ro', hosts: ['observatornews.ro'] },
  agerpres: { name: 'Agerpres', home: 'https://agerpres.ro', hosts: ['agerpres.ro'] },
  kanald: { name: 'Kanal D', home: 'https://www.kanald.ro', hosts: ['kanald.ro', 'stirilekanald.ro'] },
  hotnews: { name: 'HotNews', home: 'https://hotnews.ro', hosts: ['hotnews.ro'] },
  mediafax: { name: 'Mediafax', home: 'https://www.mediafax.ro', hosts: ['mediafax.ro'] },
  gandul: { name: 'Gândul', home: 'https://www.gandul.ro', hosts: ['gandul.ro', 'gandul.info'] },
  economica: { name: 'Economica.net', home: 'https://www.economica.net', hosts: ['economica.net'] },
  ziuaveche: { name: 'Ziua Veche', home: 'https://www.ziuaveche.ro', hosts: ['ziuaveche.ro'] },
  prosport: { name: 'ProSport', home: 'https://www.prosport.ro', hosts: ['prosport.ro'] },
  adevarul: { name: 'Adevărul', home: 'https://adevarul.ro', hosts: ['adevarul.ro'] },
  ziare: { name: 'Ziare.com', home: 'https://ziare.com', hosts: ['ziare.com'] },
  zf: { name: 'Ziarul Financiar', home: 'https://www.zf.ro', hosts: ['zf.ro'] },
  antena3: { name: 'Antena 3', home: 'https://www.antena3.ro', hosts: ['antena3.ro'] },
  jurnalul: { name: 'Jurnalul', home: 'https://jurnalul.ro', hosts: ['jurnalul.ro', 'jurnalul.antena3.ro'] },
  realitatea: { name: 'Realitatea', home: 'https://www.realitatea.net', hosts: ['realitatea.net'] },
  evz: { name: 'Evenimentul Zilei', home: 'https://evz.ro', hosts: ['evz.ro'] },
  libertatea: { name: 'Libertatea', home: 'https://www.libertatea.ro', hosts: ['libertatea.ro'] },
  romanialibera: { name: 'România Liberă', home: 'https://romanialibera.ro', hosts: ['romanialibera.ro'] },
  wallstreet: { name: 'Wall-Street.ro', home: 'https://www.wall-street.ro', hosts: ['wall-street.ro'] },
  capital: { name: 'Capital', home: 'https://www.capital.ro', hosts: ['capital.ro'] },
  cotidianul: { name: 'Cotidianul', home: 'https://www.cotidianul.ro', hosts: ['cotidianul.ro'] },
  profit: { name: 'Profit.ro', home: 'https://www.profit.ro', hosts: ['profit.ro'] },
  dcnews: { name: 'DCNews', home: 'https://www.dcnews.ro', hosts: ['dcnews.ro'] },
  b1tv: { name: 'B1TV', home: 'https://www.b1tv.ro', hosts: ['b1tv.ro'] },
  stiripesurse: { name: 'Știripesurse', home: 'https://www.stiripesurse.ro', hosts: ['stiripesurse.ro'] },
  cursdeguvernare: { name: 'CursDeGuvernare', home: 'https://cursdeguvernare.ro', hosts: ['cursdeguvernare.ro'] },
  a1: { name: 'Antena 1', home: 'https://a1.ro', hosts: ['a1.ro'] },
  newsro: { name: 'News.ro', home: 'https://www.news.ro', hosts: ['news.ro'] },
  g4media: { name: 'G4Media', home: 'https://www.g4media.ro', hosts: ['g4media.ro'] },
  spotmedia: { name: 'SpotMedia', home: 'https://spotmedia.ro', hosts: ['spotmedia.ro'] },
  romaniatv: { name: 'România TV', home: 'https://www.romaniatv.net', hosts: ['romaniatv.net'] },
};

export const ARCHIVE_SOURCE_IDS = Object.keys(ARCHIVE_SOURCES);

const IP_LITERAL_RE = /^(\d{1,3}(\.\d{1,3}){3}|\[?[0-9a-f:]+\]?|0x[0-9a-f]+|\d+)$/i;

/**
 * Matches a URL against the curated Romanian news archive allowlist with strict SSRF checks.
 * Rejects non-http(s), credentials, non-standard ports, IP literals, and unlisted hosts.
 */
export function archiveSourceOf(url) {
  let u;
  try {
    u = new URL(url);
  } catch {
    return null;
  }
  if (u.protocol !== 'https:' && u.protocol !== 'http:') return null;
  if (u.username || u.password) return null;
  if (u.port && u.port !== '80' && u.port !== '443') return null;
  const host = u.hostname.toLowerCase().replace(/\.$/, '');
  if (!host || host === 'localhost' || host.endsWith('.local') || host.endsWith('.internal') || IP_LITERAL_RE.test(host)) {
    return null;
  }
  for (const [id, entry] of Object.entries(ARCHIVE_SOURCES)) {
    for (const bare of entry.hosts) {
      if (host === bare || host.endsWith('.' + bare)) return id;
    }
  }
  return null;
}

export function isAllowedArticleURL(url) {
  return archiveSourceOf(url) !== null;
}

export function archiveSourceName(idOrUrl) {
  if (!idOrUrl) return '';
  if (ARCHIVE_SOURCES[idOrUrl]) return ARCHIVE_SOURCES[idOrUrl].name;
  const id = archiveSourceOf(idOrUrl);
  return id ? ARCHIVE_SOURCES[id].name : '';
}

