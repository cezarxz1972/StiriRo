import { extractArticle } from '../lib/extract.js';
import { getText } from '../lib/http.js';
import { sourceOf } from '../lib/sources.js';

// Ad-free reader: /api/article?url=… (only URLs on the six outlets are fetched).
export default async function handler(req, res) {
  const url = String(req.query?.url ?? '');
  let parsed;
  try { parsed = new URL(url); } catch { /* invalid */ }
  if (!parsed || parsed.protocol !== 'https:' && parsed.protocol !== 'http:' || !sourceOf(url)) {
    return res.status(400).json({ error: 'Adresă nepermisă.' });
  }
  try {
    const html = await getText(parsed.href, { timeout: 9000 });
    const article = extractArticle(html, parsed.href);
    res.setHeader('Cache-Control', 'public, s-maxage=3600, stale-while-revalidate=86400');
    res.status(200).json(article);
  } catch (error) {
    res.status(502).json({ error: 'Articolul nu a putut fi încărcat.', detail: String(error?.message ?? error) });
  }
}
