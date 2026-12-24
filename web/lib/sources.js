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
