import { searchArchive2008, normalizeDateBounds } from '../lib/archive-2008.js';
import { searchArchives } from '../lib/archive.js';
import { ARCHIVE_SOURCE_IDS, SOURCE_IDS } from '../lib/sources.js';

function isArchive2008Request(req) {
  const mode = String(req.query?.mode ?? '').trim().toLowerCase();
  const rawSources = String(req.query?.sources ?? '').trim().toLowerCase();
  if (mode === 'archive2008' || rawSources === 'archive2008') return true;
  if (rawSources.split(',').includes('archive2008')) return true;

  const rawFrom = String(req.query?.from ?? '').trim();
  const rawTo = String(req.query?.to ?? '').trim();
  if (rawFrom || rawTo) {
    const { from, to } = normalizeDateBounds(rawFrom, rawTo);
    const fromYear = parseInt(from.slice(0, 4), 10);
    const toYear = parseInt(to.slice(0, 4), 10);
    if (fromYear <= 2017 || toYear <= 2017) return true;
  }
  return false;
}

// Full-archive search across the outlets:
//   Legacy/current: /api/search?q=…&page=1&mode=author&sources=digi24,hotnews
//   2008–2017 online archive: /api/search?q=…&from=2008-01-01&to=2017-12-31&mode=archive2008&page=1
export default async function handler(req, res) {
  const q = String(req.query?.q ?? '').trim().slice(0, 180);
  if (!q) return res.status(400).json({ error: 'Lipsește termenul de căutare.' });
  const page = Math.min(50, Math.max(1, parseInt(req.query?.page ?? '1', 10) || 1));

  if (isArchive2008Request(req)) {
    const rawSources = String(req.query?.sources ?? '')
      .split(',')
      .map((s) => s.trim().toLowerCase())
      .filter((s) => s && s !== 'archive2008' && ARCHIVE_SOURCE_IDS.includes(s));

    try {
      const data = await searchArchive2008(q, {
        from: req.query?.from,
        to: req.query?.to,
        page,
        sourceIds: rawSources.length ? rawSources : null,
      });

      const failed = data.providers.filter((p) => p.status === 'error' || p.status === 'timeout').map((p) => p.id);
      const refused = data.providers.filter((p) => p.status === 'refused').map((p) => p.id);
      const withMore = data.providers.filter((p) => p.hasMore).map((p) => p.id);
      const anyOk = data.providers.some((p) => p.status === 'ok');
      const isImmutableArchive = data.to <= '2017-12-31';

      if (anyOk && isImmutableArchive) {
        res.setHeader('Cache-Control', 'public, s-maxage=86400, stale-while-revalidate=604800');
      } else {
        res.setHeader('Cache-Control', anyOk ? 'public, s-maxage=300, stale-while-revalidate=900' : 'no-store');
      }

      return res.status(200).json({
        mode: 'archive2008',
        query: q,
        page,
        from: data.from,
        to: data.to,
        items: data.items,
        articles: data.items,
        providers: data.providers,
        hasMore: data.hasMore,
        failed,
        refused,
        paused: [],
        withMore,
        notes: {},
      });
    } catch (error) {
      return res.status(500).json({ error: String(error?.message ?? error) });
    }
  }

  const wanted = String(req.query?.sources ?? '').split(',').filter((s) => SOURCE_IDS.includes(s));
  const mode = req.query?.mode === 'author' ? 'author' : 'all';
  try {
    const data = await searchArchives(q, { page, mode, sources: wanted.length ? wanted : SOURCE_IDS });
    // An answer with something missing is not kept for the next person who asks.
    const isWhole = !data.failed.length && !data.refused.length && !data.paused.length;
    res.setHeader('Cache-Control', isWhole ? 'public, s-maxage=300, stale-while-revalidate=900' : 'no-store');
    res.status(200).json(data);
  } catch (error) {
    res.status(500).json({ error: String(error?.message ?? error) });
  }
}
