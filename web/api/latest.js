import { loadLatest } from '../lib/services.js';

// Chronological wire (RSS + listing pages, newest first). Short edge cache.
export default async function handler(req, res) {
  try {
    const data = await loadLatest();
    res.setHeader('Cache-Control', 'public, s-maxage=30, stale-while-revalidate=120');
    res.status(200).json(data);
  } catch (error) {
    res.status(500).json({ error: String(error?.message ?? error) });
  }
}
