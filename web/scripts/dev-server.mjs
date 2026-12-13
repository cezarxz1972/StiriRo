// Local server that mimics Vercel: serves public/ and runs api/*.js handlers.
// FIXTURES=1 answers outlet requests from the Swift test fixtures (useful where the news sites are unreachable).
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const port = Number(process.env.PORT ?? 3000);
const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png', '.svg': 'image/svg+xml', '.webmanifest': 'application/manifest+json', '.json': 'application/json' };

if (process.env.FIXTURES) {
  const dir = path.join(root, '..', 'Tests', 'StiriCoreTests', 'Fixtures');
  const map = {
    'https://www.digi24.ro/rss': 'feed_digi.xml', 'https://rss.stirileprotv.ro/': 'feed_protv.xml',
    'https://observatornews.ro/rss/': 'feed_obs.xml', 'https://www.kanald.ro/feed': 'feed_kanald.xml', 'https://hotnews.ro/feed': 'feed_hotnews.xml',
    'https://www.digi24.ro': 'home_digi.html', 'https://stirileprotv.ro': 'home_protv.html', 'https://observatornews.ro': 'home_obs.html',
    'https://agerpres.ro': 'home_agerpres.html', 'https://www.kanald.ro': 'home_kanald.html', 'https://hotnews.ro': 'home_hotnews.html',
    'https://stirileprotv.ro/ultimele-stiri/': 'home_protv.html',
  };
  const articleFor = (u) => {
    const host = new URL(u).hostname.replace(/^www\./, '');
    return { 'digi24.ro': 'article_digi.html', 'stirileprotv.ro': 'article_protv_video.html', 'observatornews.ro': 'article_obs.html', 'agerpres.ro': 'article_agerpres.html', 'kanald.ro': 'article_kanald.html', 'hotnews.ro': 'article_hotnews.html' }[host];
  };
  globalThis.fetch = async (url) => {
    const u = String(url);
    let file = map[u];
    if (!file && u.includes('digi24.ro/stiri/') && /video/.test(u)) file = 'article_digi_video.html';
    if (!file && !u.includes('wp-json') && !u.includes('cautare') && !u.includes('search') && !u.includes('?s=') && !u.includes('articole-despre')) file = articleFor(u);
    if (u.includes('cautare') || u.includes('articole-despre')) file = u.includes('digi24') ? 'home_digi.html' : 'home_obs.html';
    if (!file) return new Response('not found', { status: 404 });
    return new Response(fs.readFileSync(path.join(dir, file)), { status: 200 });
  };
}

http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://localhost:${port}`);
  if (url.pathname.startsWith('/api/')) {
    const file = path.join(root, 'api', path.basename(url.pathname) + '.js');
    if (!fs.existsSync(file)) { res.writeHead(404).end(); return; }
    const { default: handler } = await import(pathToFileURL(file).href);
    req.query = Object.fromEntries(url.searchParams);
    res.status = (code) => { res.statusCode = code; return res; };
    res.json = (body) => { res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify(body)); return res; };
    try { await handler(req, res); } catch (e) { res.statusCode = 500; res.end(String(e)); }
    return;
  }
  let file = path.join(root, 'public', decodeURIComponent(url.pathname));
  if (!file.startsWith(path.join(root, 'public'))) { res.writeHead(403).end(); return; }
  if (fs.existsSync(file) && fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
  if (!fs.existsSync(file)) { res.writeHead(404).end('Not found'); return; }
  res.writeHead(200, { 'Content-Type': types[path.extname(file)] ?? 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
}).listen(port, () => console.log(`NewsRo on http://localhost:${port}`));
