// Cross-source importance ranking, ported from StiriCore/Ranking (dedup → cluster → score).
import { stems, slug } from './text.js';

export const CONFIG = {
  clusterWindow: 12 * 3600e3,
  clusterThreshold: 0.30,
  duplicateThreshold: 0.80,
  convergenceTwoSources: 4.0,
  convergencePerExtraSource: 2.0,
  convergencePerExtraArticle: 0.3,
  convergenceExtraArticleCap: 1.0,
  prominenceMax: 3.0,
  prominenceDecay: 6.0,
  prominenceSecondSourceFactor: 0.5,
  recencyMax: 4.0,
  recencyHalfLife: 6 * 3600e3,
  noisePenalty: 8.0,
};

function fingerprint(article) {
  const title = stems(article.title);
  const lead = article.summary.split(' ').slice(0, 40).join(' ');
  const full = new Set([...title, ...stems(lead)]);
  return { title, full };
}

function similarityModel(fps) {
  const df = new Map();
  for (const fp of fps) for (const t of fp.full) df.set(t, (df.get(t) ?? 0) + 1);
  const n = Math.max(fps.length, 1);
  const idf = new Map();
  for (const [t, c] of df) idf.set(t, Math.log((n + 1) / (c + 0.5)));
  const fallback = Math.log(n + 1);
  const w = (t) => idf.get(t) ?? fallback;
  const weightOf = (set) => { let s = 0; for (const t of set) s += w(t); return s; };
  const inter = (a, b) => { const r = new Set(); for (const t of a) if (b.has(t)) r.add(t); return r; };
  const union = (a, b) => new Set([...a, ...b]);
  return {
    similarity(a, b) {
      const titleMin = Math.min(weightOf(a.title), weightOf(b.title));
      const titleScore = titleMin > 0 ? weightOf(inter(a.title, b.title)) / titleMin : 0;
      const fullUnion = weightOf(union(a.full, b.full));
      const fullScore = fullUnion > 0 ? weightOf(inter(a.full, b.full)) / fullUnion : 0;
      return 0.55 * titleScore + 0.45 * Math.min(1, fullScore * 2);
    },
    titleSimilarity(a, b) {
      const u = weightOf(union(a.title, b.title));
      return u > 0 ? weightOf(inter(a.title, b.title)) / u : 0;
    },
  };
}

/** Removes same-URL items and near-identical headlines from the same outlet (keeps the newest). */
export function deduplicate(input, config = CONFIG) {
  const byID = new Map();
  for (const a of input) {
    const e = byID.get(a.id);
    if (e && e.publishedAt >= a.publishedAt) continue;
    byID.set(a.id, a);
  }
  const unique = [...byID.values()].sort((a, b) => b.publishedAt - a.publishedAt);
  const fps = unique.map(fingerprint);
  const model = similarityModel(fps);
  const kept = [];
  unique.forEach((a, i) => {
    const dup = kept.some((k) => unique[k].source === a.source && model.titleSimilarity(fps[k], fps[i]) >= config.duplicateThreshold);
    if (!dup) kept.push(i);
  });
  return kept.map((i) => unique[i]);
}

export function cluster(input, config = CONFIG) {
  const articles = deduplicate(input, config);
  if (!articles.length) return [];
  const fps = articles.map(fingerprint);
  const model = similarityModel(fps);
  const order = articles.map((_, i) => i).sort((a, b) => articles[a].publishedAt - articles[b].publishedAt);
  const parent = articles.map((_, i) => i);
  const find = (x) => { while (parent[x] !== x) { parent[x] = parent[parent[x]]; x = parent[x]; } return x; };
  for (let p = 0; p < order.length; p++) {
    const i = order[p];
    for (let q = p + 1; q < order.length; q++) {
      const j = order[q];
      if (articles[j].publishedAt - articles[i].publishedAt > config.clusterWindow) break;
      if (articles[i].source !== articles[j].source && !articles[i].isNoise && !articles[j].isNoise
        && model.similarity(fps[i], fps[j]) >= config.clusterThreshold) {
        const ri = find(i), rj = find(j);
        if (ri !== rj) parent[rj] = ri;
      }
    }
  }
  const groups = new Map();
  articles.forEach((a, i) => {
    const r = find(i);
    if (!groups.has(r)) groups.set(r, []);
    groups.get(r).push(a);
  });
  return [...groups.values()];
}

function convergence(cl, config) {
  const sources = new Set(cl.map((a) => a.source)).size;
  if (sources < 2) return 0;
  const base = config.convergenceTwoSources + (sources - 2) * config.convergencePerExtraSource;
  return base + Math.min((cl.length - sources) * config.convergencePerExtraArticle, config.convergenceExtraArticleCap);
}

function prominence(ranks, config) {
  const best = new Map();
  for (const [a, r] of ranks) best.set(a.source, Math.min(best.get(a.source) ?? Infinity, r));
  const scores = [...best.values()].map((r) => config.prominenceMax * Math.exp(-r / config.prominenceDecay)).sort((a, b) => b - a);
  if (!scores.length) return 0;
  return scores[0] + (scores[1] ?? 0) * config.prominenceSecondSourceFactor;
}

function chooseLead(cl, ranks) {
  const top = ranks.length ? ranks.reduce((m, x) => (x[1] < m[1] ? x : m))[0] : null;
  if (top?.imageURL) return top;
  return cl.reduce((best, a) => {
    const bi = !!best.imageURL, ai = !!a.imageURL;
    if (ai !== bi) return ai ? a : best;
    return a.publishedAt > best.publishedAt ? a : best;
  });
}

/**
 * Ranks articles into stories.
 * @param homepageSlugs { source: [slug, …] } in homepage order (index 0 = lead story)
 */
export function rank(articles, homepageSlugs, now = Date.now(), config = CONFIG) {
  const positions = {};
  for (const [s, slugs] of Object.entries(homepageSlugs)) {
    positions[s] = new Map();
    slugs.forEach((slug, i) => { if (!positions[s].has(slug)) positions[s].set(slug, i); });
  }
  const slugOf = (a) => slug(a.url);
  return cluster(articles, config)
    .map((cl) => {
      const ranks = cl.flatMap((a) => {
        const r = positions[a.source]?.get(slugOf(a));
        return r == null ? [] : [[a, r]];
      });
      const lead = chooseLead(cl, ranks);
      const related = cl.filter((a) => a.id !== lead.id).sort((a, b) => b.publishedAt - a.publishedAt);
      const newest = Math.max(...cl.map((a) => a.publishedAt));
      const age = Math.max(0, now - newest);
      const breakdown = {
        convergence: convergence(cl, config),
        prominence: prominence(ranks, config),
        recency: config.recencyMax * Math.pow(0.5, age / config.recencyHalfLife),
        noisePenalty: lead.isNoise ? config.noisePenalty : 0,
      };
      const score = breakdown.convergence + breakdown.prominence + breakdown.recency - breakdown.noisePenalty;
      return {
        lead,
        related,
        score: Math.round(score * 100) / 100,
        breakdown,
        sourceCount: new Set(cl.map((a) => a.source)).size,
        homepageRank: ranks.length ? Math.min(...ranks.map((r) => r[1])) : null,
      };
    })
    .sort((a, b) => (a.score !== b.score ? b.score - a.score : b.lead.publishedAt - a.lead.publishedAt));
}
