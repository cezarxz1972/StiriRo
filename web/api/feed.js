import { loadFeed } from '../lib/services.js';

// Ranked stories from all six outlets. Cached at Vercel's edge for 2 minutes.
export default async function handler(req, res) {
  try {
    const force = req.query?.force === '1';
    const data = await loadFeed({ force });
    res.setHeader('Cache-Control', force ? 'no-store' : 'public, s-maxage=120, stale-while-revalidate=600');
    res.status(200).json(data);
  } catch (error) {
    res.status(500).json({ error: String(error?.message ?? error) });
  }
}
