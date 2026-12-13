import { searchArchives } from '../lib/services.js';
import { SOURCE_IDS } from '../lib/sources.js';

// Full-archive search across the outlets: /api/search?q=…&page=1&sources=digi24,hotnews
export default async function handler(req, res) {
  const q = String(req.query?.q ?? '').trim().slice(0, 120);
  if (!q) return res.status(400).json({ error: 'Lipsește termenul de căutare.' });
  const page = Math.min(50, Math.max(1, parseInt(req.query?.page ?? '1', 10) || 1));
  const wanted = String(req.query?.sources ?? '').split(',').filter((s) => SOURCE_IDS.includes(s));
  try {
    const data = await searchArchives(q, { page, sources: wanted.length ? wanted : SOURCE_IDS });
    res.setHeader('Cache-Control', 'public, s-maxage=300, stale-while-revalidate=900');
    res.status(200).json(data);
  } catch (error) {
    res.status(500).json({ error: String(error?.message ?? error) });
  }
}
