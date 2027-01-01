// NewsRo for iPhone: home-screen web app. Mirrors the macOS app (feed, reader, video, search, Latest, authors).
import { fold, hasAllWords, mergeFound, parseQuery, sortFound, terms, wordMatches } from './search-core.js';

const SOURCES = {
  digi24: { name: 'Digi24', logo: 'digi24.png', mark: 'digi24.png', square: true, h: 28, markFit: 'bleed', color: '#2B3FC4' },
  protv: { name: 'Știrile ProTV', logo: 'protv.png', mark: 'protv.png', square: true, h: 28, markFit: 'bleed', color: '#C8102E' },
  observator: { name: 'Observator', logo: 'observator.png', mark: 'observator-mark.png', h: 15, plate: true, markFit: 'pad', color: '#E2231A' },
  agerpres: { name: 'Agerpres', logo: 'agerpres.png', dark: 'agerpres-dark.png', mark: 'agerpres-mark.png', h: 25, markFit: 'pad', color: '#1F3A8A' },
  kanald: { name: 'Kanal D', logo: 'kanald.png', mark: 'kanald.png', square: true, h: 28, plate: true, markFit: 'bleed', color: '#5A5A5A' },
  hotnews: { name: 'HotNews', logo: 'hotnews.png', mark: 'hotnews-mark.png', h: 17, plate: true, markFit: 'pad', color: '#2145AC' },
};
const SOURCE_IDS = Object.keys(SOURCES);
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
    <div>${logo(a.source, 0.75)}<h3 class="title">${title}</h3>${metaLine(a, story)}</div>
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
  const pools = [state.latest?.items ?? [], searchState.results, store.get('saved', []), store.get('history', [])];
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
  $('#reader-logo').innerHTML = logo(article.source, 0.9);
  updateSaveButton();
  $('#reader-scroll').scrollTop = 0;
  renderReader(article, story, null);
  loadArticle(article).then((content) => {
    if (state.readerArticle?.id === article.id) renderReader(article, story, content);
  });
}

async function loadArticle(article) {
  if (articleCache.has(article.url)) return articleCache.get(article.url);
  try {
    const res = await fetch(`/api/article?url=${encodeURIComponent(article.url)}`);
    const data = await res.json();
    if (!res.ok) throw new Error(data.error);
    articleCache.set(article.url, data);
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

  $('#reader-body').innerHTML = `${media}
    <div class="reader-text">
      <h1>${esc(title)}</h1>
      <div class="reader-byline">${author ? `<span class="author">${esc(author)}</span>` : ''}<span>${published ? esc(capitalize(longFmt.format(new Date(published)))) : ''}</span></div>
      ${body}
    </div>
    <div class="reader-actions"><a class="btn" href="${esc(article.url)}" target="_blank" rel="noopener">Deschide pe ${esc(SOURCES[article.source]?.name ?? 'site')} ↗</a></div>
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

const searchState = { query: '', page: 1, results: [], remote: [], local: [], withMore: [], trouble: {}, notes: {}, waiting: new Set(), sources: new Set(), asked: 'all', controller: null };
let searchDebounce = null;

function highlightTerms(text, query) {
  const t = terms(query);
  if (!t.length) return esc(text);
  return String(text).split(/(\s+)/).map((w) => (terms(w).some((p) => t.some((term) => wordMatches(p, term))) ? `<mark class="hl">${esc(w)}</mark>` : esc(w))).join('');
}

function matches(a, query, mode) {
  const { words } = parseQuery(query);
  if (mode === 'title') return hasAllWords(a.title, words);
  if (mode === 'author') return hasAllWords(a.author, words);
  return hasAllWords(`${a.title} ${a.summary} ${a.author ?? ''} ${SOURCES[a.source]?.name ?? ''}`, query);
}

function renderSearchSources() {
  $('#search-sources').innerHTML = `<button class="chip ${searchState.sources.size ? '' : 'active'}" data-ssrc="all">Toate sursele</button>` +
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

function runSearch() {
  const q = $('#search-input').value.trim();
  Object.assign(searchState, { query: q, page: 1, remote: [], withMore: [], trouble: {}, notes: {}, asked: askedMode() });
  searchState.waiting.clear();
  searchState.controller?.abort();
  clearTimeout(searchDebounce);
  if (!fold(q)) { renderSearch(); return; }
  wantedSources().forEach((s) => searchState.waiting.add(s));
  renderSearch();
  // ProTV answers only so many pages a minute: half-typed words should not spend them.
  searchDebounce = setTimeout(() => fetchRemote(1), 700);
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

function renderSearch() {
  const el = $('#search-content');
  const q = searchState.query;
  if (!fold(q)) {
    el.innerHTML = `<div class="empty"><strong>Caută în arhive</strong>Digi24, Știrile ProTV, Observator, Agerpres, Kanal D și HotNews. Poți scrie și un an („buget în 2023”) sau poți căuta după autor.</div>`;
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
  if (tab === 'search') { renderSearchSources(); renderSearch(); }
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
    const seg = e.target.closest('[data-lib]');
    if (seg) { state.library = seg.dataset.lib; renderLibrary(); return; }
    if (e.target.closest('#search-more')) { fetchRemote(searchState.page + 1); return; }
    if (e.target.closest('#clear-history')) { store.set('history', []); renderLibrary(); return; }
    if (!e.target.closest('.text-menu') && !e.target.closest('#reader-text')) $('.text-menu')?.remove();
  });
  $('#refresh-btn').addEventListener('click', () => loadFeed({ force: true }));
  $('#latest-refresh').addEventListener('click', loadLatest);
  $('#reader-back').addEventListener('click', () => closeReader());
  $('#reader-save').addEventListener('click', toggleSave);
  $('#reader-share').addEventListener('click', share);
  $('#reader-text').addEventListener('click', toggleTextMenu);
  $('#search-input').addEventListener('input', runSearch);
  $('#search-form').addEventListener('submit', (e) => { e.preventDefault(); $('#search-input').blur(); });
  $('#search-mode').addEventListener('change', () => (askedMode() === searchState.asked ? renderSearch() : runSearch()));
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
