// NewsRo for iPhone: home-screen web app. Mirrors the macOS app (feed, reader, video, search, Latest, authors).
import { fold, hasAllWords, isHistoricalRange, mergeFound, normalizeDateBound, parseDateRange, parseQuery, sortFound, stripStandaloneYear, terms, wordMatches } from './search-core.js';

const SOURCES = {
  digi24: { name: 'Digi24', logo: 'digi24.png', mark: 'digi24.png', square: true, h: 28, markFit: 'bleed', color: '#2B3FC4' },
  protv: { name: 'Știrile ProTV', logo: 'protv.png', mark: 'protv.png', square: true, h: 28, markFit: 'bleed', color: '#C8102E' },
  observator: { name: 'Observator', logo: 'observator.png', mark: 'observator-mark.png', h: 15, plate: true, markFit: 'pad', color: '#E2231A' },
  agerpres: { name: 'Agerpres', logo: 'agerpres.png', dark: 'agerpres-dark.png', mark: 'agerpres-mark.png', h: 25, markFit: 'pad', color: '#1F3A8A' },
  kanald: { name: 'Kanal D', logo: 'kanald.png', mark: 'kanald.png', square: true, h: 28, plate: true, markFit: 'bleed', color: '#5A5A5A' },
  hotnews: { name: 'HotNews', logo: 'hotnews.png', mark: 'hotnews-mark.png', h: 17, plate: true, markFit: 'pad', color: '#2145AC' },
};
const SOURCE_IDS = Object.keys(SOURCES);
const ARCHIVE_SOURCES = {
  mediafax: { name: 'Mediafax', color: '#0066B3' },
  gandul: { name: 'Gândul', color: '#B91C1C' },
  economica: { name: 'Economica.net', color: '#0F766E' },
  ziuaveche: { name: 'Ziua Veche', color: '#4338CA' },
  prosport: { name: 'ProSport', color: '#D97706' },
  adevarul: { name: 'Adevărul', color: '#DC2626' },
  ziare: { name: 'Ziare.com', color: '#2563EB' },
  zf: { name: 'Ziarul Financiar', color: '#1D4ED8' },
  antena3: { name: 'Antena 3', color: '#991B1B' },
  jurnalul: { name: 'Jurnalul', color: '#7C2D12' },
  realitatea: { name: 'Realitatea', color: '#0369A1' },
  evz: { name: 'EVZ', color: '#B45309' },
  libertatea: { name: 'Libertatea', color: '#E11D48' },
  romanialibera: { name: 'România Liberă', color: '#1E3A8A' },
  wallstreet: { name: 'Wall-Street.ro', color: '#047857' },
  'wall-street': { name: 'Wall-Street.ro', color: '#047857' },
  capital: { name: 'Capital', color: '#334155' },
  cotidianul: { name: 'Cotidianul', color: '#475569' },
  profit: { name: 'Profit.ro', color: '#15803D' },
  dcnews: { name: 'DCNews', color: '#6D28D9' },
  b1tv: { name: 'B1 TV', color: '#1E40AF' },
  stiripesurse: { name: 'Știripesurse', color: '#0E7490' },
  cursdeguvernare: { name: 'CursDeGuvernare', color: '#3730A3' },
  a1: { name: 'Antena 1', color: '#DC2626' },
  news: { name: 'News.ro', color: '#0284C7' },
  g4media: { name: 'G4Media', color: '#111827' },
  spotmedia: { name: 'SpotMedia', color: '#EA580C' },
  romaniatv: { name: 'România TV', color: '#9A3412' },
};
const CATEGORIES = { politica: 'Politică', economie: 'Economie', extern: 'Extern', actualitate: 'Actualitate', sport: 'Sport', techStiinta: 'Tech & Știință' };

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

const store = {
  get(key, fallback) { try { return JSON.parse(localStorage.getItem('newsro.' + key)) ?? fallback; } catch { return fallback; } },
  set(key, value) { try { localStorage.setItem('newsro.' + key, JSON.stringify(value)); } catch { /* storage full */ } },
};

const state = {
  feed: null,
  filter: 'today',
  index: new Map(), // article id → { article, story }
  latest: null,
  latestPrev: new Set(store.get('latestSeen', [])),
  readerArticle: null,
  readerStory: null,
  library: 'saved',
};

// ---------- Formatting ----------

const dayFmt = new Intl.DateTimeFormat('ro-RO', { day: 'numeric', month: 'long' });
const timeFmt = new Intl.DateTimeFormat('ro-RO', { hour: '2-digit', minute: '2-digit' });
const fullFmt = new Intl.DateTimeFormat('ro-RO', { day: 'numeric', month: 'short', year: 'numeric' });
const longFmt = new Intl.DateTimeFormat('ro-RO', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit' });
const capitalize = (s) => s.charAt(0).toUpperCase() + s.slice(1);

function ago(ms) {
  if (ms == null) return 'fără dată';
  const diff = Date.now() - ms;
  const min = Math.round(diff / 60000);
  if (min < 1) return 'acum';
  if (min < 60) return `acum ${min} min`;
  const h = Math.floor(min / 60);
  if (h < 24) return h === 1 ? 'acum o oră' : `acum ${h} ${h < 20 ? 'ore' : 'de ore'}`;
  const d = new Date(ms), y = new Date(); y.setDate(y.getDate() - 1);
  if (d.toDateString() === y.toDateString()) return `ieri, ${timeFmt.format(d)}`;
  return fullFmt.format(d);
}

// ---------- Logos ----------

function logo(source, scale = 1) {
  const s = SOURCES[source];
  if (!s) return '';
  const h = Math.round(s.h * scale);
  const img = `<img src="/logos/${s.logo}" alt="${esc(s.name)}" style="height:${h}px" loading="lazy">`;
  const pic = s.dark ? `<picture><source srcset="/logos/${s.dark}" media="(prefers-color-scheme: dark)">${img}</picture>` : img;
  return `<span class="logo ${s.square ? 'square' : ''} ${s.plate ? 'plate' : ''}" style="height:${h + (s.plate ? 4 : 0)}px">${pic}</span>`;
}

function sourceName(source, fallback = '') {
  return SOURCES[source]?.name ?? ARCHIVE_SOURCES[source]?.name ?? (fallback || source || 'site');
}

function sourceBadge(source, fallbackName = '', scale = 1) {
  if (SOURCES[source]) return logo(source, scale);
  const info = ARCHIVE_SOURCES[source];
  const label = info?.name ?? (fallbackName || source || 'Arhivă');
  const color = info?.color ?? '#64748b';
  return `<span class="source-badge" style="--src-color:${esc(color)}">${esc(label)}</span>`;
}

function isoDateOf(value) {
  if (value == null) return '';
  if (typeof value === 'string') {
    const m = value.match(/^(\d{4}-\d{2}-\d{2})/);
    if (m) return m[1];
  }
  const ms = typeof value === 'number' ? value : Date.parse(value);
  if (!Number.isFinite(ms)) return '';
  return new Date(ms).toISOString().slice(0, 10);
}

function mark(source, cls = '') {
  const s = SOURCES[source];
  return s ? `<span class="mark ${s.markFit} ${cls}" role="img" aria-label="${esc(s.name)}" style="background-image:url(/logos/${s.mark})"></span>` : '';
}

function coverageChip(story) {
  if (!story || story.sourceCount < 2) return '';
  const sources = [...new Set([story.lead, ...story.related].map((a) => a.source))].slice(0, 6);
  return `<span class="coverage"><span class="stack">${sources.map((s) => mark(s)).join('')}</span>${story.sourceCount} surse</span>`;
}

const PLAY = '<svg viewBox="0 0 24 24"><path fill="currentColor" d="M8 5v14l11-7z"/></svg>';
const videoBadge = (a) => (a.video ? `<span class="video-badge">${PLAY}Video</span>` : '');

function image(url, source, cls = '') {
  const color = SOURCES[source]?.color ?? '#888';
  if (!url) return `<div class="${cls}" style="background:${color}22"></div>`;
  return `<img class="${cls}" src="${esc(url)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onerror="this.style.visibility='hidden';this.parentElement.style.background='${color}22'">`;
}

// ---------- Cards ----------

function metaLine(a, story) {
  return `<div class="meta"><span>${ago(a.publishedAt)}</span>${a.author ? `<span class="dot"></span><span>${esc(a.author)}</span>` : ''}${coverageChip(story)}</div>`;
}

function card(a, story, hero = false) {
  return `<button class="card ${hero ? 'hero' : ''}" data-id="${esc(a.id)}">
    ${a.imageURL ? `<div class="media">${image(a.imageURL, a.source)}${videoBadge(a)}</div>` : ''}
    <div class="body">${logo(a.source, hero ? 1 : 0.9)}
      <h2 class="title">${esc(a.title)}</h2>
      ${hero && a.summary ? `<p class="summary">${esc(a.summary)}</p>` : ''}
      ${metaLine(a, story)}
    </div></button>`;
}

function row(a, story, highlight) {
  const title = highlight ? highlightTerms(a.title, highlight) : esc(a.title);
  return `<button class="row ${a.imageURL ? '' : 'no-thumb'}" data-id="${esc(a.id)}">
    <div>${sourceBadge(a.source, a.sourceName, 0.75)}<h3 class="title">${title}</h3>${metaLine(a, story)}</div>
    ${a.imageURL ? `<div class="thumb">${image(a.imageURL, a.source)}${a.video ? `<span class="video-badge">${PLAY}</span>` : ''}</div>` : ''}
  </button>`;
}

const group = (html) => (html ? `<div class="group">${html}</div>` : '');

// ---------- Feed ----------

function indexFeed(feed) {
  state.index.clear();
  for (const story of feed.stories) {
    for (const a of [story.lead, ...story.related]) state.index.set(a.id, { article: a, story });
  }
}

function setFeed(feed) {
  state.feed = feed;
  indexFeed(feed);
  renderToday();
}

async function loadFeed({ force = false } = {}) {
  const btn = $('#refresh-btn');
  btn.classList.add('spinning');
  try {
    const res = await fetch(`/api/feed${force ? '?force=1' : ''}`, { cache: force ? 'no-store' : 'default' });
    if (!res.ok) throw new Error(res.status);
    const feed = await res.json();
    store.set('feed', feed);
    setFeed(feed);
    if (feed.failed?.length) toast(`Nu s-au putut încărca: ${feed.failed.map((s) => SOURCES[s]?.name ?? s).join(', ')}`);
  } catch {
    if (!state.feed) $('#today-content').innerHTML = `<div class="empty"><strong>Nu există conexiune</strong>Știrile nu au putut fi încărcate. Trage în jos pentru a încerca din nou.</div>`;
    else toast('Fără conexiune. Afișez ultimele știri salvate.');
  } finally {
    btn.classList.remove('spinning');
    $('.ptr').classList.remove('loading');
    $('.ptr').style.height = '0';
  }
}

function renderChips() {
  const chips = [['today', 'Astăzi', ''], ...Object.entries(CATEGORIES).map(([k, v]) => [k, v, '']),
    ...SOURCE_IDS.map((s) => [s, SOURCES[s].name, mark(s)])];
  $('#filter-chips').innerHTML = chips.map(([k, label, icon]) =>
    `<button class="chip ${state.filter === k ? 'active' : ''}" data-filter="${k}">${icon}${esc(label)}</button>`).join('');
}

function renderToday() {
  renderChips();
  $('#today-date').textContent = capitalize(dayFmt.format(new Date()).replace(/^(\d+) (\w)/, (m, d, c) => `${d} ${c.toUpperCase()}`));
  const el = $('#today-content');
  if (!state.feed) {
    el.innerHTML = '<div class="skeleton sk-card"></div><div class="skeleton sk-card"></div>';
    return;
  }
  const stories = state.feed.stories.filter((s) => !s.lead.isNoise);
  const f = state.filter;
  let html = '';
  if (f === 'today') {
    const top = stories.slice(0, 6);
    const used = new Set(top);
    html += `<h2 class="section-title accent">Cele mai importante</h2>`;
    if (top[0]) html += card(top[0].lead, top[0], true);
    html += `<div class="grid-2">${top.slice(1, 3).map((s) => card(s.lead, s)).join('')}</div>`;
    if (top.length > 3) html += `<div style="height:14px"></div>` + group(top.slice(3).map((s) => row(s.lead, s)).join(''));
    for (const [cat, label] of Object.entries(CATEGORIES)) {
      const list = stories.filter((s) => !used.has(s) && s.lead.category === cat).slice(0, 4);
      if (!list.length) continue;
      list.forEach((s) => used.add(s));
      html += `<h2 class="section-title">${esc(label)}</h2>` + group(list.map((s) => row(s.lead, s)).join(''));
    }
    const rest = stories.filter((s) => !used.has(s)).slice(0, 25);
    if (rest.length) html += `<h2 class="section-title">Mai multe știri</h2>` + group(rest.map((s) => row(s.lead, s)).join(''));
  } else if (CATEGORIES[f]) {
    const list = stories.filter((s) => s.lead.category === f);
    html += `<h2 class="section-title accent">${esc(CATEGORIES[f])}</h2>`;
    if (list[0]) html += card(list[0].lead, list[0], true);
    html += group(list.slice(1, 60).map((s) => row(s.lead, s)).join(''));
    if (!list.length) html += `<div class="empty">Nicio știre în această categorie acum.</div>`;
  } else if (SOURCES[f]) {
    const list = stories.flatMap((s) => {
      const a = [s.lead, ...s.related].find((x) => x.source === f);
      return a ? [{ a, s }] : [];
    });
    html += `<div style="margin:18px 0 12px">${logo(f, 1.3)}</div>`;
    if (state.feed.failed?.includes(f)) html += `<div class="notice">${esc(SOURCES[f].name)} nu a putut fi încărcată acum.</div>`;
    if (list[0]) html += card(list[0].a, list[0].s, true);
    html += group(list.slice(1, 80).map(({ a, s }) => row(a, s)).join(''));
  }
  const updated = new Date(state.feed.generatedAt);
  html += `<p class="notice" style="text-align:center;margin-top:18px">Actualizat la ${timeFmt.format(updated)}</p>`;
  el.innerHTML = html;
}

// ---------- Reader ----------

const articleCache = new Map();

function lookup(id) {
  return state.index.get(id) ?? findInLists(id);
}

function findInLists(id) {
  const pools = [state.latest?.items ?? [], searchState.results, searchState.archiveItems, store.get('saved', []), store.get('history', [])];
  for (const pool of pools) {
    const a = pool.find((x) => x.id === id);
    if (a) return { article: a, story: state.index.get(id)?.story ?? null };
  }
  return null;
}

function openArticle(id, { push = true } = {}) {
  const found = lookup(id);
  if (!found) return;
  const { article, story } = found;
  state.readerArticle = article;
  state.readerStory = story;
  addHistory(article);
  const reader = $('#reader');
  reader.hidden = false;
  requestAnimationFrame(() => requestAnimationFrame(() => reader.classList.add('open')));
  if (push) history.pushState({ reader: id }, '');
  $('#reader-logo').innerHTML = sourceBadge(article.source, article.sourceName, 0.9);
  updateSaveButton();
  $('#reader-scroll').scrollTop = 0;
  renderReader(article, story, null);
  loadArticle(article).then((content) => {
    if (state.readerArticle?.id === article.id) renderReader(article, story, content);
  });
}

async function loadArticle(article) {
  const published = article.publishedDate || isoDateOf(article.publishedAt);
  const cacheKey = published ? `${article.url}|${published}` : article.url;
  if (articleCache.has(cacheKey)) return articleCache.get(cacheKey);
  try {
    const qs = `url=${encodeURIComponent(article.url)}${published ? `&published=${encodeURIComponent(published)}` : ''}`;
    const res = await fetch(`/api/article?${qs}`);
    const data = await res.json();
    if (!res.ok) throw new Error(data.error);
    articleCache.set(cacheKey, data);
    return data;
  } catch {
    return { error: true };
  }
}

function playerHTML(video, fallbackPoster, article) {
  const poster = video.posterURL || fallbackPoster;
  return `<div class="player" id="player">
    ${poster ? `<img class="poster" src="${esc(poster)}" alt="" referrerpolicy="no-referrer" onerror="this.remove()">` : ''}
    <button class="play-btn" id="play-btn" aria-label="Redă videoclipul"><span>${PLAY}</span></button>
    <div class="video-fallback"><a href="${esc(article.url)}" target="_blank" rel="noopener">Deschide videoclipul pe site ↗</a></div>
  </div>`;
}

function startVideo(video) {
  const player = $('#player');
  if (!player) return;
  const embed = (url) => {
    player.innerHTML = `<iframe src="${esc(url)}" allow="autoplay; fullscreen; picture-in-picture; encrypted-media" allowfullscreen referrerpolicy="no-referrer"></iframe>`;
  };
  if (video.kind === 'stream') {
    const v = document.createElement('video');
    v.src = video.url;
    v.controls = true;
    v.playsInline = true;
    v.autoplay = true;
    v.setAttribute('playsinline', '');
    if (video.posterURL) v.poster = video.posterURL;
    v.addEventListener('error', () => {
      if (video.embedURL) embed(video.embedURL);
      else player.querySelector('.video-fallback')?.removeAttribute('hidden');
    }, { once: true });
    $('#play-btn')?.remove();
    player.appendChild(v);
    v.play().catch(() => { /* user can press play in the controls */ });
  } else {
    embed(video.url);
  }
}

function stopVideo() {
  const player = $('#player');
  if (!player) return;
  player.querySelectorAll('video').forEach((v) => { v.pause(); v.removeAttribute('src'); v.load(); });
  player.querySelectorAll('iframe').forEach((f) => { f.src = 'about:blank'; });
}

function renderReader(article, story, content) {
  const loading = content == null;
  const failed = content?.error || content?.method === 'feedSummary' && !content.blocks?.length;
  const title = content?.title || article.title;
  const author = content?.author && !(article.author && !isDeskName(article.author) && isDeskName(content.author)) ? content.author : article.author;
  const published = content?.publishedAt || article.publishedAt;
  const lead = content?.leadImage || article.imageURL;
  let media = '';
  if (content?.video) media = playerHTML(content.video, lead, article);
  else if (lead) media = `<img class="reader-hero" src="${esc(lead)}" alt="" referrerpolicy="no-referrer" onerror="this.remove()">`;

  const archiveUrl = content?.archiveUrl || article.waybackUrl || null;
  const waybackBanner = content?.archived
    ? `<div class="wayback-banner" role="note"><span><strong>Recuperat din Wayback Machine</strong> · versiune istorică arhivată</span>${archiveUrl ? `<a href="${esc(archiveUrl)}" target="_blank" rel="noopener">Vezi captura ↗</a>` : ''}</div>`
    : '';

  let body = '';
  if (loading) {
    body = (article.summary ? `<p class="lead">${esc(article.summary)}</p>` : '') +
      '<div class="skeleton sk-line"></div><div class="skeleton sk-line"></div><div class="skeleton sk-line" style="width:70%"></div>';
  } else if (failed) {
    body = (article.summary ? `<p class="lead">${esc(article.summary)}</p>` : '') +
      `<p style="color:var(--text-3);font-size:15px">${content?.error ? 'Articolul complet nu a putut fi încărcat.' : 'Acest articol are doar un rezumat.'}</p>`;
  } else {
    let first = true;
    body = content.blocks.map((b) => {
      switch (b.type) {
        case 'paragraph': { const cls = first ? ' class="lead"' : ''; first = false; return `<p${cls}>${esc(b.text)}</p>`; }
        case 'heading': return `<h2>${esc(b.text)}</h2>`;
        case 'quote': return `<blockquote>${esc(b.text)}</blockquote>`;
        case 'listItem': return `<li>${esc(b.text)}</li>`;
        case 'image': return `<figure><img src="${esc(b.url)}" alt="" loading="lazy" referrerpolicy="no-referrer" onerror="this.parentElement.remove()">${b.caption ? `<figcaption>${esc(b.caption)}</figcaption>` : ''}</figure>`;
        default: return '';
      }
    }).join('');
  }

  const others = story ? [story.lead, ...story.related].filter((a) => a.id !== article.id) : [];
  const coverage = others.length ? `<section class="coverage-list"><h3>Acoperire: ${story.sourceCount} surse</h3>
    ${others.map((a) => `<button class="coverage-item" data-id="${esc(a.id)}">${mark(a.source)}<div><div class="t">${esc(a.title)}</div><div class="m">${esc(SOURCES[a.source]?.name)} · ${ago(a.publishedAt)}${a.author ? ' · ' + esc(a.author) : ''}</div></div></button>`).join('')}
  </section>` : '';

  const outletLabel = sourceName(article.source, article.sourceName);
  $('#reader-body').innerHTML = `${media}
    <div class="reader-text">
      <h1>${esc(title)}</h1>
      <div class="reader-byline">${author ? `<span class="author">${esc(author)}</span>` : ''}<span>${published ? esc(capitalize(longFmt.format(new Date(published)))) : ''}</span></div>
      ${waybackBanner}
      ${body}
    </div>
    <div class="reader-actions">
      <a class="btn" href="${esc(article.url)}" target="_blank" rel="noopener">Deschide pe ${esc(outletLabel)} ↗</a>
      ${archiveUrl ? `<a class="btn" href="${esc(archiveUrl)}" target="_blank" rel="noopener">Wayback Machine ↗</a>` : ''}
    </div>
    ${coverage}`;
  $('#play-btn')?.addEventListener('click', () => startVideo(content.video));
  // Show the byline in cards once the reader has found it.
  if (content?.author && !article.author) article.author = content.author;
}

const isDeskName = (n) => /redac|agerpres|digi24|hotnews|observator|kanal d|protv|desk/.test(fold(n));

function closeReader({ fromPop = false } = {}) {
  const reader = $('#reader');
  if (reader.hidden) return;
  stopVideo();
  reader.classList.remove('open');
  reader.style.transform = '';
  $('.text-menu')?.remove();
  setTimeout(() => { if (!reader.classList.contains('open')) { reader.hidden = true; $('#reader-body').innerHTML = ''; } }, 330);
  state.readerArticle = null;
  if (!fromPop && history.state?.reader) history.back();
}

// Swipe from the left edge to close, like a native navigation stack.
function enableEdgeSwipe() {
  const reader = $('#reader');
  let startX = null, startY = 0, dx = 0, tracking = false;
  reader.addEventListener('touchstart', (e) => {
    const t = e.touches[0];
    if (t.clientX > 28) return;
    startX = t.clientX; startY = t.clientY; dx = 0; tracking = false;
  }, { passive: true });
  reader.addEventListener('touchmove', (e) => {
    if (startX == null) return;
    const t = e.touches[0];
    dx = t.clientX - startX;
    if (!tracking && Math.abs(t.clientY - startY) > Math.abs(dx)) { startX = null; return; }
    tracking = true;
    reader.style.transition = 'none';
    reader.style.transform = `translateX(${Math.max(0, dx)}px)`;
  }, { passive: true });
  reader.addEventListener('touchend', () => {
    if (startX == null) return;
    reader.style.transition = '';
    if (tracking && dx > window.innerWidth * 0.3) closeReader();
    else reader.style.transform = '';
    startX = null;
  });
}

function updateSaveButton() {
  const saved = state.readerArticle && store.get('saved', []).some((a) => a.id === state.readerArticle.id);
  $('#reader-save').classList.toggle('on', !!saved);
  $('#reader-save .bm').setAttribute('d', saved
    ? 'M6 3h12a1 1 0 0 1 1 1v17l-7-4-7 4V4a1 1 0 0 1 1-1Z'
    : 'M6 3h12a1 1 0 0 1 1 1v17l-7-4-7 4V4a1 1 0 0 1 1-1Zm1 2v12.6l5-2.9 5 2.9V5H7Z');
  $('#reader-save').setAttribute('aria-label', saved ? 'Elimină din salvate' : 'Salvează');
}

function toggleSave() {
  const a = state.readerArticle;
  if (!a) return;
  let saved = store.get('saved', []);
  if (saved.some((x) => x.id === a.id)) {
    saved = saved.filter((x) => x.id !== a.id);
    toast('Eliminat din salvate');
  } else {
    saved.unshift({ ...a, savedAt: Date.now() });
    toast('Salvat în Bibliotecă');
  }
  store.set('saved', saved.slice(0, 300));
  updateSaveButton();
  if (!$('#view-saved').hidden) renderLibrary();
}

function addHistory(a) {
  const list = store.get('history', []).filter((x) => x.id !== a.id);
  list.unshift({ ...a, readAt: Date.now() });
  store.set('history', list.slice(0, 150));
}

function setTextSize(delta) {
  const size = Math.min(26, Math.max(15, store.get('readerSize', 19) + delta));
  store.set('readerSize', size);
  document.documentElement.style.setProperty('--reader-size', size + 'px');
}

function toggleTextMenu() {
  const existing = $('.text-menu');
  if (existing) { existing.remove(); return; }
  const menu = document.createElement('div');
  menu.className = 'text-menu';
  menu.innerHTML = '<button data-size="-1" aria-label="Text mai mic">A−</button><button data-size="1" aria-label="Text mai mare" style="font-size:20px">A+</button>';
  menu.addEventListener('click', (e) => { const b = e.target.closest('button'); if (b) setTextSize(+b.dataset.size); });
  $('#reader').appendChild(menu);
}

async function share() {
  const a = state.readerArticle;
  if (!a) return;
  if (navigator.share) {
    try { await navigator.share({ title: a.title, url: a.url }); } catch { /* cancelled */ }
  } else {
    await navigator.clipboard?.writeText(a.url);
    toast('Link copiat');
  }
}

// ---------- Latest ----------

let latestTimer = null;

async function loadLatest() {
  const btn = $('#latest-refresh');
  btn.classList.add('spinning');
  if (!state.latest) $('#latest-content').innerHTML = '<div class="skeleton sk-line"></div>'.repeat(8);
  try {
    const res = await fetch('/api/latest', { cache: 'no-store' });
    const data = await res.json();
    const prev = state.latestPrev;
    data.items.forEach((a) => { a.isNew = prev.size > 0 && !prev.has(a.id); });
    state.latestPrev = new Set(data.items.map((a) => a.id));
    store.set('latestSeen', [...state.latestPrev]);
    state.latest = data;
    renderLatest();
  } catch {
    if (!state.latest) $('#latest-content').innerHTML = '<div class="empty"><strong>Nu există conexiune</strong>Încearcă din nou în câteva momente.</div>';
  } finally {
    btn.classList.remove('spinning');
  }
}

function renderLatest() {
  const data = state.latest;
  const newCount = data.items.filter((a) => a.isNew).length;
  $('#latest-status').textContent = `Actualizat la ${timeFmt.format(new Date(data.generatedAt))}` +
    (newCount ? ` · ${newCount} noi` : '') +
    (data.failed.length ? ` · indisponibil: ${data.failed.map((s) => SOURCES[s]?.name).join(', ')}` : '');
  let html = '', lastDay = '';
  const today = new Date().toDateString();
  html += '<div class="wire">';
  for (const a of data.items) {
    const d = new Date(a.publishedAt);
    const day = d.toDateString();
    if (day !== lastDay && day !== today) {
      html += `</div><div class="wire-day">${esc(capitalize(new Intl.DateTimeFormat('ro-RO', { weekday: 'long', day: 'numeric', month: 'long' }).format(d)))}</div><div class="wire">`;
    }
    lastDay = day;
    const seconds = a.precision === 2 ? `<small>:${String(d.getSeconds()).padStart(2, '0')}</small>` : '';
    // Edits in the first five minutes are still publishing.
    const edited = a.updatedAt && a.updatedAt - a.publishedAt >= 300000 ? new Date(a.updatedAt) : null;
    const editedText = edited ? `Actualizat ${edited.toDateString() === day ? '' : new Intl.DateTimeFormat('ro-RO', { day: 'numeric', month: 'short' }).format(edited) + ', '}${timeFmt.format(edited)}` : '';
    html += `<button class="wire-item" data-id="${esc(a.id)}">
      <div class="wire-time">${a.precision === 0 ? '<small>fără oră</small>' : timeFmt.format(d) + seconds}</div>
      <div><p class="wire-title">${esc(a.title)}</p>
        <div class="wire-meta">${mark(a.source)}<span>${esc(SOURCES[a.source]?.name)}</span>${a.author ? `<span>· ${esc(a.author)}</span>` : ''}${editedText ? `<span class="wire-edited">· ${esc(editedText)}</span>` : ''}${a.video ? '<span>· ▶︎ Video</span>' : ''}${a.isNew ? '<span class="new-badge">NOU</span>' : ''}</div>
      </div></button>`;
  }
  html += '</div>';
  $('#latest-content').innerHTML = html.replace('<div class="wire"></div>', '');
}

function scheduleLatest() {
  clearInterval(latestTimer);
  latestTimer = setInterval(() => {
    if (document.visibilityState === 'visible' && !$('#view-latest').hidden) loadLatest();
  }, 60000);
}

// ---------- Search ----------

const ARCHIVE_DEFAULT_FROM = '2008-01-01';
const ARCHIVE_DEFAULT_TO = '2017-12-31';

const PROVIDER_LABELS = {
  turso: 'Turso FTS5',
  mediafax: 'Mediafax',
  hotnews: 'HotNews',
  gandul: 'Gândul',
  economica: 'Economica.net',
  ziuaveche: 'Ziua Veche',
  prosport: 'ProSport',
  serper: 'Serper',
  wp: 'WP REST',
};

const searchState = {
  query: '',
  page: 1,
  results: [],
  remote: [],
  local: [],
  withMore: [],
  trouble: {},
  notes: {},
  waiting: new Set(),
  sources: new Set(),
  asked: 'all',
  controller: null,
  archiveMode: false,
  archiveAuto: false,
  from: ARCHIVE_DEFAULT_FROM,
  to: ARCHIVE_DEFAULT_TO,
  archiveLoading: false,
  archiveItems: [],
  archiveProviders: [],
  archiveHasMore: false,
  archiveError: null,
  archiveSourceFilter: '',
};
let searchDebounce = null;

const isArchiveActive = () => searchState.archiveMode || searchState.archiveAuto;

function highlightTerms(text, query) {
  const t = terms(query);
  if (!t.length) return esc(text);
  return String(text).split(/(\s+)/).map((w) => (terms(w).some((p) => t.some((term) => wordMatches(p, term))) ? `<mark class="hl">${esc(w)}</mark>` : esc(w))).join('');
}

function matches(a, query, mode) {
  const { words } = parseQuery(query);
  if (mode === 'title') return hasAllWords(a.title, words);
  if (mode === 'author') return hasAllWords(a.author, words);
  return hasAllWords(`${a.title} ${a.summary} ${a.author ?? ''} ${sourceName(a.source, a.sourceName)}`, query);
}

function syncArchiveUI() {
  const active = isArchiveActive();
  const toggle = $('#archive-toggle');
  const panel = $('#archive-panel');
  const fromInput = $('#archive-from');
  const toInput = $('#archive-to');
  const input = $('#search-input');
  if (toggle) {
    toggle.classList.toggle('active', active);
    toggle.setAttribute('aria-pressed', String(active));
  }
  if (panel) panel.hidden = !active;
  if (fromInput && fromInput.value !== searchState.from) fromInput.value = searchState.from;
  if (toInput && toInput.value !== searchState.to) toInput.value = searchState.to;
  $$('.preset-chip').forEach((btn) => {
    const [y1, y2] = String(btn.dataset.preset ?? '').split(':');
    const isMatch = searchState.from === `${y1}-01-01` && searchState.to === `${y2}-12-31`;
    btn.classList.toggle('active', isMatch);
  });
  if (input) {
    input.placeholder = active
      ? 'Caută în presa 2008–2017 (ex: „Legea 1/2011”, forfetar)'
      : 'Subiect, persoană sau autor';
  }
}

function renderSearchSources() {
  const nav = $('#search-sources');
  if (!nav) return;
  if (isArchiveActive()) {
    const counts = new Map();
    for (const a of searchState.archiveItems) {
      const id = a.source || 'archive';
      counts.set(id, (counts.get(id) ?? 0) + 1);
    }
    if (!counts.size) {
      nav.innerHTML = '';
      return;
    }
    const entries = [...counts.entries()].sort((a, b) => b[1] - a[1]);
    nav.innerHTML = `<button class="chip ${searchState.archiveSourceFilter ? '' : 'active'}" data-asrc="">Toate (${searchState.archiveItems.length})</button>` +
      entries.map(([id, count]) => {
        const label = sourceName(id);
        return `<button class="chip ${searchState.archiveSourceFilter === id ? 'active' : ''}" data-asrc="${esc(id)}">${SOURCES[id] ? mark(id) : ''}${esc(label)} · ${count}</button>`;
      }).join('');
    return;
  }
  nav.innerHTML = `<button class="chip ${searchState.sources.size ? '' : 'active'}" data-ssrc="all">Toate sursele</button>` +
    SOURCE_IDS.map((s) => `<button class="chip ${searchState.sources.has(s) ? 'active' : ''}" data-ssrc="${s}">${mark(s)}${esc(SOURCES[s].name)}</button>`).join('');
}

function localPool() {
  const map = new Map();
  for (const { article } of state.index.values()) map.set(article.id, article);
  for (const a of [...store.get('saved', []), ...store.get('history', []), ...(state.latest?.items ?? [])]) if (!map.has(a.id)) map.set(a.id, a);
  return [...map.values()];
}

/** What the server is asked: a reporter's own pages, or everything. */
const askedMode = () => ($('#search-mode').value === 'author' ? 'author' : 'all');

function runSearch({ immediate = false } = {}) {
  const q = $('#search-input').value.trim();
  const parsed = parseQuery(q);
  const inlineRange = parseDateRange(q);

  if (!searchState.archiveMode) {
    if (fold(q) && isHistoricalRange(inlineRange.from, inlineRange.to, parsed.year)) {
      searchState.archiveAuto = true;
      if (inlineRange.from && inlineRange.to) {
        searchState.from = inlineRange.from;
        searchState.to = inlineRange.to;
      } else if (parsed.year) {
        searchState.from = `${parsed.year}-01-01`;
        searchState.to = `${parsed.year}-12-31`;
      }
    } else {
      searchState.archiveAuto = false;
    }
  } else if (inlineRange.inline && inlineRange.from && inlineRange.to) {
    searchState.from = inlineRange.from;
    searchState.to = inlineRange.to;
  }

  syncArchiveUI();
  Object.assign(searchState, {
    query: q,
    page: 1,
    remote: [],
    withMore: [],
    trouble: {},
    notes: {},
    asked: askedMode(),
    archiveItems: [],
    archiveProviders: [],
    archiveHasMore: false,
    archiveError: null,
    archiveSourceFilter: '',
  });
  searchState.waiting.clear();
  searchState.controller?.abort();
  clearTimeout(searchDebounce);

  if (!fold(q)) {
    searchState.archiveLoading = false;
    renderSearchSources();
    renderSearch();
    return;
  }

  if (isArchiveActive()) {
    searchState.archiveLoading = true;
    renderSearchSources();
    renderSearch();
    if (immediate) fetchArchive(1);
    else searchDebounce = setTimeout(() => fetchArchive(1), 500);
    return;
  }

  wantedSources().forEach((s) => searchState.waiting.add(s));
  renderSearchSources();
  renderSearch();
  // ProTV answers only so many pages a minute: half-typed words should not spend them.
  if (immediate) fetchRemote(1);
  else searchDebounce = setTimeout(() => fetchRemote(1), 700);
}

function normalizeArchiveItem(raw) {
  const url = raw.url || raw.link || raw.id || '';
  const source = String(raw.source || raw.sourceId || raw.source_id || 'archive').toLowerCase();
  const sName = raw.sourceName || raw.source_name || sourceName(source);
  const pubRaw = raw.publishedAt ?? raw.published_at ?? raw.published ?? raw.date ?? null;
  let publishedAt = null;
  if (typeof pubRaw === 'number' && Number.isFinite(pubRaw)) publishedAt = pubRaw;
  else if (typeof pubRaw === 'string' && pubRaw) {
    const parsed = Date.parse(pubRaw);
    if (Number.isFinite(parsed)) publishedAt = parsed;
  }
  const publishedDate = isoDateOf(raw.published) || isoDateOf(pubRaw) || isoDateOf(publishedAt);
  return {
    id: raw.id || url,
    url,
    source,
    sourceName: sName,
    title: raw.title || '',
    summary: raw.summary || raw.snippet || '',
    author: raw.author || null,
    publishedAt,
    publishedDate,
    imageURL: raw.imageURL || raw.image || null,
    origin: raw.origin || raw.provider || null,
    waybackUrl: raw.waybackUrl || raw.wayback_url || null,
  };
}

function normalizeProviders(raw) {
  if (!raw) return [];
  const list = Array.isArray(raw)
    ? raw
    : Object.entries(raw).map(([id, info]) => ({ id, ...(typeof info === 'object' && info ? info : { count: Number(info) || 0 }) }));
  return list.map((p) => {
    const id = String(p.id || p.name || '').toLowerCase();
    const label = p.label || PROVIDER_LABELS[id] || sourceName(id, p.name || id);
    const status = String(p.status || '').toLowerCase() || (p.error ? 'error' : p.configured === false ? 'unconfigured' : 'ok');
    const configured = p.configured !== false && status !== 'unconfigured' && status !== 'disabled';
    const optional = Boolean(p.optional || (!configured && (id === 'turso' || id === 'serper')));
    const count = typeof p.count === 'number' ? p.count : (typeof p.hits === 'number' ? p.hits : 0);
    const error = p.error || (status === 'error' || status === 'timeout' || status === 'refused' ? (p.note || status) : null);
    return { id, label, configured, optional, count, error, status, note: p.note || '' };
  });
}

function archiveQueryText(q) {
  const inlineRange = parseDateRange(q);
  if (inlineRange.inline && inlineRange.stripped) return inlineRange.stripped;
  const parsed = parseQuery(q);
  if (parsed.year && isHistoricalRange(null, null, parsed.year)) {
    const matchesBounds = searchState.archiveAuto ||
      (searchState.from === `${parsed.year}-01-01` && searchState.to === `${parsed.year}-12-31`);
    if (matchesBounds) {
      const stripped = stripStandaloneYear(q, parsed.year);
      if (stripped) return stripped;
    }
  }
  return q;
}

async function fetchArchive(page) {
  const q = searchState.query;
  if (!q) return;
  searchState.controller?.abort();
  const controller = new AbortController();
  searchState.controller = controller;
  searchState.page = page;
  searchState.archiveLoading = true;
  searchState.archiveError = null;
  renderSearch();

  const sendQ = archiveQueryText(q);
  const from = normalizeDateBound(searchState.from, 'start') || ARCHIVE_DEFAULT_FROM;
  const to = normalizeDateBound(searchState.to, 'end') || ARCHIVE_DEFAULT_TO;

  try {
    const qs = new URLSearchParams({ q: sendQ, from, to, mode: 'archive2008', page: String(page) });
    const res = await fetch(`/api/search?${qs.toString()}`, { signal: controller.signal });
    const data = await res.json();
    if (!res.ok) throw new Error(data?.error || `HTTP ${res.status}`);
    if (controller.signal.aborted) return;

    const incoming = (data.items ?? data.articles ?? []).map(normalizeArchiveItem).filter((a) => a.url && a.title);
    const mergedMap = new Map((page > 1 ? searchState.archiveItems : []).map((a) => [a.url, a]));
    for (const item of incoming) {
      if (!mergedMap.has(item.url)) mergedMap.set(item.url, item);
    }
    searchState.archiveItems = [...mergedMap.values()];
    searchState.archiveProviders = normalizeProviders(data.providers);
    searchState.archiveHasMore = Boolean(data.hasMore ?? (data.withMore?.length > 0));
  } catch (err) {
    if (controller.signal.aborted) return;
    searchState.archiveError = err?.message || 'Căutarea în arhivă nu a putut fi finalizată.';
  } finally {
    if (!controller.signal.aborted) {
      searchState.archiveLoading = false;
      renderSearchSources();
      renderSearch();
    }
  }
}

const wantedSources = () => (searchState.sources.size ? [...searchState.sources] : SOURCE_IDS);

/** One request per outlet, each shown as soon as it answers. */
async function fetchRemote(page) {
  const q = searchState.query;
  if (!q) return;
  searchState.controller?.abort();
  const controller = new AbortController();
  searchState.controller = controller;
  const targets = page > 1 ? wantedSources().filter((s) => searchState.withMore.includes(s)) : wantedSources();
  searchState.page = page;
  searchState.waiting = new Set(targets);
  searchState.withMore = [];
  renderSearch();
  await Promise.all(targets.map((source) => fetchSource(source, page, controller.signal)));
}

async function fetchSource(source, page, signal, tries = 2) {
  let data;
  try {
    const res = await fetch(`/api/search?q=${encodeURIComponent(searchState.query)}&page=${page}&mode=${searchState.asked}&sources=${source}`, { signal });
    if (!res.ok) throw new Error(res.status);
    data = await res.json();
  } catch {
    data = { failed: [source] };
  }
  if (signal.aborted) return;
  searchState.waiting.delete(source);
  searchState.remote = mergeFound([...searchState.remote, ...(data.articles ?? [])]);
  searchState.withMore = [...new Set([...searchState.withMore, ...(data.withMore ?? [])])];
  searchState.trouble[source] = ['failed', 'refused', 'paused'].find((kind) => data[kind]?.length) ?? null;
  if (data.notes?.[source]) searchState.notes[source] = data.notes[source];
  renderSearch();
  // The outlet's pages of this minute are spent: the rest comes by itself when it answers again.
  if (searchState.trouble[source] === 'paused' && data.retryIn <= 120 && tries > 0) {
    setTimeout(() => { if (!signal.aborted && document.visibilityState === 'visible') fetchSource(source, page, signal, tries - 1); }, (data.retryIn + 1) * 1000);
  }
}

const TROUBLE = {
  failed: 'Nu au răspuns complet',
  refused: 'Au refuzat cererea (nu insist)',
  paused: 'Limitează paginile pe minut, completez singur în cel mult un minut',
};

/** What is missing from the results, and which part of each archive was read. */
function searchNotes() {
  const names = (list) => list.map((s) => SOURCES[s]?.name).join(', ');
  const lines = Object.entries(TROUBLE).flatMap(([kind, label]) => {
    const list = Object.keys(searchState.trouble).filter((s) => searchState.trouble[s] === kind);
    return list.length ? [`${label}: ${names(list)}`] : [];
  });
  const covered = Object.entries(searchState.notes).map(([s, note]) => `${SOURCES[s]?.name}: ${note}`);
  return [...lines, ...covered].map((line) => `<div class="notice">${esc(line)}.</div>`).join('');
}

function renderProviderChips() {
  if (!searchState.archiveProviders.length) return '';
  return `<div class="provider-chips" aria-label="Status furnizori arhivă">${searchState.archiveProviders.map((p) => {
    let cls = 'provider-chip';
    let meta = '';
    if (!p.configured) {
      cls += ' unconfigured';
      meta = p.optional ? 'opțional' : 'neconfigurat';
    } else if (p.status === 'skipped') {
      cls += ' unconfigured';
      meta = 'omis';
    } else if (p.error) {
      cls += ' error';
      meta = p.status === 'timeout' ? 'timeout' : (p.status === 'refused' ? 'refuzat' : 'indisponibil');
    } else if (p.count > 0) {
      cls += ' has-hits';
      meta = String(p.count);
    } else {
      meta = '0';
    }
    const tip = p.note || (typeof p.error === 'string' ? p.error : '');
    return `<span class="${cls}"${tip ? ` title="${esc(tip)}"` : ''}><span class="p-dot" aria-hidden="true"></span><span>${esc(p.label)}</span><span class="p-meta">${esc(meta)}</span></span>`;
  }).join('')}</div>`;
}

function archiveRow(a, query) {
  const cleanQuery = archiveQueryText(query);
  const title = cleanQuery ? highlightTerms(a.title, cleanQuery) : esc(a.title);
  const snippet = a.summary ? `<p class="snippet">${cleanQuery ? highlightTerms(a.summary, cleanQuery) : esc(a.summary)}</p>` : '';
  const dateLabel = a.publishedAt ? fullFmt.format(new Date(a.publishedAt)) : (a.publishedDate || 'fără dată');
  const originLabel = a.origin ? (PROVIDER_LABELS[String(a.origin).toLowerCase()] || a.origin) : '';
  return `<button class="row no-thumb" data-id="${esc(a.id)}">
    <div>
      ${sourceBadge(a.source, a.sourceName, 0.75)}
      <h3 class="title">${title}</h3>
      ${snippet}
      <div class="meta">
        <span>${esc(dateLabel)}</span>
        ${a.author ? `<span class="dot"></span><span>${esc(a.author)}</span>` : ''}
        ${originLabel ? `<span class="origin-tag">${esc(originLabel)}</span>` : ''}
      </div>
    </div>
  </button>`;
}

function filteredArchiveResults() {
  const mode = $('#search-mode').value;
  const sort = $('#search-sort').value;
  const q = searchState.query;
  const cleanQ = archiveQueryText(q);
  const list = searchState.archiveItems.filter((a) => {
    if (searchState.archiveSourceFilter && a.source !== searchState.archiveSourceFilter) return false;
    if (mode === 'title') return hasAllWords(a.title, cleanQ);
    if (mode === 'author') return hasAllWords(a.author, cleanQ);
    return true;
  });
  return sortFound(list, cleanQ, sort);
}

function csvCell(val) {
  const s = String(val ?? '').replace(/\r?\n/g, ' ');
  return /[",;\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

function downloadBlob(filename, content, mime) {
  const blob = new Blob([content], { type: mime });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

async function exportArchiveResults(format) {
  const items = filteredArchiveResults();
  if (!items.length) { toast('Nu există rezultate de exportat'); return; }
  const y1 = (searchState.from || ARCHIVE_DEFAULT_FROM).slice(0, 4);
  const y2 = (searchState.to || ARCHIVE_DEFAULT_TO).slice(0, 4);
  const slug = fold(searchState.query).replace(/\s+/g, '-').slice(0, 32) || 'arhiva';
  const baseName = `stiri-arhiva-${y1}-${y2}-${slug}`;

  if (format === 'json') {
    const payload = {
      query: searchState.query,
      from: searchState.from,
      to: searchState.to,
      exportedAt: new Date().toISOString(),
      count: items.length,
      items: items.map((a) => ({
        date: a.publishedDate || isoDateOf(a.publishedAt),
        source: a.source,
        sourceName: sourceName(a.source, a.sourceName),
        title: a.title,
        author: a.author || '',
        snippet: a.summary || '',
        url: a.url,
        origin: a.origin || '',
        waybackUrl: a.waybackUrl || '',
      })),
    };
    downloadBlob(`${baseName}.json`, JSON.stringify(payload, null, 2), 'application/json;charset=utf-8');
    toast(`Exportat ${items.length} rezultate (JSON)`);
  } else if (format === 'csv') {
    const header = ['data', 'sursa', 'titlu', 'autor', 'fragment', 'url', 'origine'];
    const rows = items.map((a) => [
      a.publishedDate || isoDateOf(a.publishedAt),
      sourceName(a.source, a.sourceName),
      a.title,
      a.author || '',
      a.summary || '',
      a.url,
      a.origin || '',
    ].map(csvCell).join(','));
    downloadBlob(`${baseName}.csv`, '\uFEFF' + [header.join(','), ...rows].join('\r\n'), 'text/csv;charset=utf-8');
    toast(`Exportat ${items.length} rezultate (CSV)`);
  } else if (format === 'copy') {
    const text = items.map((a) => `${a.publishedDate || isoDateOf(a.publishedAt) || '-'} | ${sourceName(a.source, a.sourceName)} | ${a.title} | ${a.url}`).join('\n');
    try {
      await navigator.clipboard?.writeText(text);
      toast(`Copiat ${items.length} rezultate`);
    } catch {
      toast('Nu s-a putut copia în clipboard');
    }
  }
}

function renderArchiveSearch() {
  const el = $('#search-content');
  const q = searchState.query;
  if (!fold(q)) {
    el.innerHTML = `<div class="empty"><strong>Arhivă presa românească 2008–2017</strong>Caută cuvinte cheie sau fraze exacte (ex: „Legea 1/2011”, „OUG 34/2009”, „impozit forfetar”) în Mediafax, HotNews, Gândul, Economica, Ziua Veche și indexul cloud. Articolele dispărute se recuperează automat din Wayback Machine.</div>`;
    searchState.results = [];
    return;
  }

  const loading = searchState.archiveLoading;
  const items = filteredArchiveResults();
  searchState.results = items;

  const y1 = (searchState.from || ARCHIVE_DEFAULT_FROM).slice(0, 4);
  const y2 = (searchState.to || ARCHIVE_DEFAULT_TO).slice(0, 4);
  const rangeLabel = y1 === y2 ? y1 : `${y1}–${y2}`;

  let html = renderProviderChips();
  html += `<div class="search-section">
    <span>Arhivă ${esc(rangeLabel)} · ${loading ? 'se caută…' : `${items.length} rezultate`}</span>
    ${items.length ? `<span class="export-actions">
      <button type="button" class="export-btn" data-export="json">JSON</button>
      <button type="button" class="export-btn" data-export="csv">CSV</button>
      <button type="button" class="export-btn" data-export="copy">Copiază</button>
    </span>` : ''}
  </div>`;

  if (searchState.archiveError) {
    html += `<div class="notice">${esc(searchState.archiveError)}</div>`;
  }
  if (items.length) {
    html += group(items.map((a) => archiveRow(a, q)).join(''));
  } else if (!loading && !searchState.archiveError) {
    html += `<div class="notice">Niciun rezultat în arhiva ${esc(rangeLabel)} pentru această căutare. Încearcă un interval mai larg sau termeni fără ghilimele.</div>`;
  }
  if (loading) {
    html += '<div class="skeleton sk-line"></div><div class="skeleton sk-line"></div><div class="skeleton sk-line" style="width:75%"></div>';
  }
  if (!loading && searchState.archiveHasMore) {
    html += `<button type="button" class="more-btn" id="archive-more">Mai multe rezultate din arhivă</button>`;
  }
  el.innerHTML = html;
}

function renderSearch() {
  if (isArchiveActive()) {
    renderArchiveSearch();
    return;
  }
  const el = $('#search-content');
  const q = searchState.query;
  if (!fold(q)) {
    el.innerHTML = `<div class="empty"><strong>Caută în arhive</strong>Digi24, Știrile ProTV, Observator, Agerpres, Kanal D și HotNews. Poți scrie un an sau un interval („buget 2009-2012”), ori activează <strong>Arhivă 2008–2017</strong>.</div>`;
    searchState.results = [];
    return;
  }
  const mode = $('#search-mode').value, sort = $('#search-sort').value;
  const loading = searchState.waiting.size > 0;
  const inSources = (a) => !searchState.sources.size || searchState.sources.has(a.source);
  const local = sortFound(localPool().filter((a) => inSources(a) && matches(a, q, mode)), q, sort).slice(0, 30);
  const localIds = new Set(local.map((a) => a.id));
  const remote = sortFound(searchState.remote.filter((a) => inSources(a) && !localIds.has(a.id) && (mode === 'all' || matches(a, q, mode))), q, sort);
  searchState.results = [...local, ...remote];
  let html = '';
  if (local.length) html += `<div class="search-section"><span>Din știrile de azi și Bibliotecă</span><span>${local.length}</span></div>` + group(local.map((a) => row(a, state.index.get(a.id)?.story, q)).join(''));
  html += `<div class="search-section"><span>Din arhivele publicațiilor</span><span>${loading ? 'se caută…' : remote.length}</span></div>`;
  if (remote.length) html += group(remote.map((a) => row(a, null, q)).join(''));
  else if (!loading) html += `<div class="notice">Niciun rezultat în arhive${mode !== 'all' ? ' pentru acest filtru' : ''}.</div>`;
  if (loading) html += '<div class="skeleton sk-line"></div><div class="skeleton sk-line"></div>';
  if (!loading && searchState.withMore.length) html += `<button class="more-btn" id="search-more">${remote.length ? 'Mai multe rezultate' : 'Caută mai departe în arhivă'}</button>`;
  if (!loading) html += searchNotes();
  el.innerHTML = html;
}

// ---------- Library ----------

function renderLibrary() {
  $$('.seg').forEach((b) => b.classList.toggle('active', b.dataset.lib === state.library));
  const list = store.get(state.library, []);
  const el = $('#saved-content');
  if (!list.length) {
    el.innerHTML = state.library === 'saved'
      ? '<div class="empty"><strong>Niciun articol salvat</strong>Apasă pe semnul de carte din articol pentru a-l păstra aici.</div>'
      : '<div class="empty"><strong>Istoricul este gol</strong>Articolele citite apar aici.</div>';
    return;
  }
  el.innerHTML = group(list.map((a) => row(a, state.index.get(a.id)?.story)).join('')) +
    (state.library === 'history' ? '<button class="more-btn" id="clear-history">Șterge istoricul</button>' : '');
}

// ---------- Navigation ----------

function showTab(tab) {
  $$('.tab').forEach((b) => b.classList.toggle('active', b.dataset.tab === tab));
  $$('.view').forEach((v) => { v.hidden = v.dataset.view !== tab; });
  if (tab === 'latest') { if (!state.latest || Date.now() - state.latest.generatedAt > 30000) loadLatest(); }
  if (tab === 'search') { syncArchiveUI(); renderSearchSources(); renderSearch(); }
  if (tab === 'saved') renderLibrary();
}

function toast(message) {
  const t = $('#toast');
  t.textContent = message;
  t.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => { t.hidden = true; }, 2600);
}

function enablePullToRefresh() {
  const view = $('#view-today');
  const ptr = $('.ptr');
  let startY = null, dy = 0;
  view.addEventListener('touchstart', (e) => { if (view.scrollTop <= 0) { startY = e.touches[0].clientY; dy = 0; } }, { passive: true });
  view.addEventListener('touchmove', (e) => {
    if (startY == null) return;
    dy = e.touches[0].clientY - startY;
    if (dy > 0 && view.scrollTop <= 0) ptr.style.height = Math.min(70, dy / 2.2) + 'px';
  }, { passive: true });
  view.addEventListener('touchend', () => {
    if (startY == null) return;
    startY = null;
    if (dy / 2.2 > 55) { ptr.classList.add('loading'); ptr.style.height = '48px'; loadFeed({ force: true }); }
    else ptr.style.height = '0';
  });
}

function bind() {
  document.addEventListener('click', (e) => {
    const item = e.target.closest('[data-id]');
    if (item && !e.target.closest('a')) { openArticle(item.dataset.id); return; }
    const chip = e.target.closest('[data-filter]');
    if (chip) { state.filter = chip.dataset.filter; renderToday(); $('#view-today').scrollTo({ top: 0 }); return; }
    const tab = e.target.closest('[data-tab]');
    if (tab) {
      if (!$(`#view-${tab.dataset.tab}`).hidden) $(`#view-${tab.dataset.tab}`).scrollTo({ top: 0, behavior: 'smooth' });
      showTab(tab.dataset.tab);
      return;
    }
    const src = e.target.closest('[data-ssrc]');
    if (src) {
      const s = src.dataset.ssrc;
      if (s === 'all') searchState.sources.clear();
      else if (searchState.sources.has(s)) searchState.sources.delete(s);
      else searchState.sources.add(s);
      renderSearchSources();
      runSearch();
      return;
    }
    const asrc = e.target.closest('[data-asrc]');
    if (asrc) {
      searchState.archiveSourceFilter = asrc.dataset.asrc;
      renderSearchSources();
      renderSearch();
      return;
    }
    const preset = e.target.closest('[data-preset]');
    if (preset) {
      const [y1, y2] = String(preset.dataset.preset).split(':');
      searchState.archiveMode = true;
      searchState.archiveAuto = false;
      searchState.from = `${y1}-01-01`;
      searchState.to = `${y2}-12-31`;
      syncArchiveUI();
      if (fold($('#search-input').value)) runSearch({ immediate: true });
      else renderSearch();
      return;
    }
    const exp = e.target.closest('[data-export]');
    if (exp) { exportArchiveResults(exp.dataset.export); return; }
    const seg = e.target.closest('[data-lib]');
    if (seg) { state.library = seg.dataset.lib; renderLibrary(); return; }
    if (e.target.closest('#search-more')) { fetchRemote(searchState.page + 1); return; }
    if (e.target.closest('#archive-more')) { fetchArchive(searchState.page + 1); return; }
    if (e.target.closest('#clear-history')) { store.set('history', []); renderLibrary(); return; }
    if (!e.target.closest('.text-menu') && !e.target.closest('#reader-text')) $('.text-menu')?.remove();
  });
  $('#refresh-btn').addEventListener('click', () => loadFeed({ force: true }));
  $('#latest-refresh').addEventListener('click', loadLatest);
  $('#reader-back').addEventListener('click', () => closeReader());
  $('#reader-save').addEventListener('click', toggleSave);
  $('#reader-share').addEventListener('click', share);
  $('#reader-text').addEventListener('click', toggleTextMenu);
  $('#archive-toggle').addEventListener('click', () => {
    const next = !isArchiveActive();
    searchState.archiveMode = next;
    searchState.archiveAuto = false;
    if (next) {
      if (!searchState.from) searchState.from = ARCHIVE_DEFAULT_FROM;
      if (!searchState.to) searchState.to = ARCHIVE_DEFAULT_TO;
    }
    syncArchiveUI();
    renderSearchSources();
    if (fold($('#search-input').value)) runSearch({ immediate: true });
    else renderSearch();
  });
  const onArchiveDateChange = () => {
    const f = normalizeDateBound($('#archive-from').value, 'start') || ARCHIVE_DEFAULT_FROM;
    const t = normalizeDateBound($('#archive-to').value, 'end') || ARCHIVE_DEFAULT_TO;
    searchState.archiveMode = true;
    searchState.archiveAuto = false;
    searchState.from = f <= t ? f : t;
    searchState.to = f <= t ? t : f;
    syncArchiveUI();
    if (fold($('#search-input').value)) runSearch({ immediate: true });
  };
  $('#archive-from').addEventListener('change', onArchiveDateChange);
  $('#archive-to').addEventListener('change', onArchiveDateChange);
  $('#search-input').addEventListener('input', () => runSearch());
  $('#search-form').addEventListener('submit', (e) => {
    e.preventDefault();
    $('#search-input').blur();
    if (fold($('#search-input').value)) runSearch({ immediate: true });
  });
  $('#search-mode').addEventListener('change', () => (isArchiveActive() || askedMode() === searchState.asked ? renderSearch() : runSearch()));
  $('#search-sort').addEventListener('change', renderSearch);
  window.addEventListener('popstate', () => closeReader({ fromPop: true }));
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') return;
    if (state.feed && Date.now() - state.feed.generatedAt > 5 * 60000) loadFeed();
  });
  enableEdgeSwipe();
  enablePullToRefresh();
}

function init() {
  document.documentElement.style.setProperty('--reader-size', store.get('readerSize', 19) + 'px');
  bind();
  const cached = store.get('feed', null);
  if (cached?.stories) setFeed(cached);
  else renderToday();
  loadFeed();
  scheduleLatest();
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
}

init();
