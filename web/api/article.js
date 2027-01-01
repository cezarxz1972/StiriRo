import { extractArticle } from '../lib/extract.js';
import { fetchRaw } from '../lib/http.js';
import { archiveSourceName, archiveSourceOf, isAllowedArticleURL } from '../lib/sources.js';
import { normalize } from '../lib/text.js';
import { fetchWaybackArticle } from '../lib/wayback.js';

const CF_CHALLENGE_RE = /cf-mitigated|just a moment\.\.\.|attention required!\s*\|\s*cloudflare|enable javascript and cookies to continue|want_captcha|checking your browser before accessing/i;
const ERROR_TITLE_RE = /\b(404|403|410|500|502|503)\b|pagina nu a fost gasita|page not found|articolul nu exista|not found|access denied|eroare\s+404/i;

function bodyCharCount(article) {
  if (!article || !Array.isArray(article.blocks)) return 0;
  return article.blocks.reduce((sum, b) => sum + (b?.text ? b.text.length : 0), 0);
}

function isCloudflareOrBotWall(html) {
  if (!html || html.length < 150) return true;
  if (html.length < 16000 && CF_CHALLENGE_RE.test(html)) return true;
  return false;
}

function isSoft404(article) {
  if (!article) return true;
  const titleFolded = normalize(article.title || '').trim();
  if (titleFolded && ERROR_TITLE_RE.test(titleFolded) && bodyCharCount(article) < 400) return true;
  return bodyCharCount(article) < 120;
}

// Ad-free reader with Stage-2 Wayback Machine fallback:
//   GET /api/article?url=…&published=YYYY-MM-DD
// Only URLs on the curated Romanian news archive allowlist are fetched (strict SSRF protection).
export default async function handler(req, res) {
  const url = String(req.query?.url ?? '').trim();
  const published = req.query?.published ? String(req.query.published).trim() : null;

  let parsed;
  try { parsed = new URL(url); } catch { /* invalid */ }
  if (!parsed || !isAllowedArticleURL(parsed.href)) {
    return res.status(400).json({ error: 'Adresă nepermisă.' });
  }

  const source = archiveSourceOf(parsed.href);
  const sourceName = archiveSourceName(source);
  let liveFailureReason = null;

  // 1. Try live fetch first.
  try {
    const raw = await fetchRaw(parsed.href, { timeout: 9000 });
    if (raw.ok) {
      const html = raw.body.toString('utf8');
      if (!isCloudflareOrBotWall(html)) {
        const article = extractArticle(html, parsed.href);
        if (!isSoft404(article)) {
          res.setHeader('Cache-Control', 'public, s-maxage=3600, stale-while-revalidate=86400');
          return res.status(200).json({
            ...article,
            source,
            sourceName,
            archived: false,
            archiveUrl: null,
            archiveSource: null,
          });
        }
        liveFailureReason = 'soft-404';
      } else {
        liveFailureReason = 'challenge';
      }
    } else {
      liveFailureReason = `HTTP ${raw.status}`;
    }
  } catch (error) {
    liveFailureReason = String(error?.message ?? error);
  }

  // 2. Live failed (403/404/410/429/5xx, timeout, Cloudflare challenge, or soft-404) → Wayback fallback.
  try {
    const wb = await fetchWaybackArticle(parsed.href, published, { timeout: 18000 });
    if (wb?.html) {
      const article = extractArticle(wb.html, parsed.href);
      if (article && (bodyCharCount(article) >= 80 || article.title)) {
        res.setHeader('Cache-Control', 'public, s-maxage=2592000, stale-while-revalidate=604800');
        return res.status(200).json({
          ...article,
          source,
          sourceName,
          archived: true,
          archiveUrl: wb.archiveUrl,
          archiveSource: 'wayback',
          waybackTimestamp: wb.timestamp,
        });
      }
    }
  } catch {
    // Fall through to 502 error response below.
  }

  return res.status(502).json({
    error: 'Articolul nu a putut fi încărcat.',
    detail: liveFailureReason || 'Indisponibil live și în Wayback Machine.',
    archived: false,
    archiveUrl: null,
    archiveSource: null,
  });
}
