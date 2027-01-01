// Results printed on an outlet's own list page, and nothing else the page carries (menus, banners, "Ultimele știri").
import * as cheerio from 'cheerio';
import { hasAllWords } from '../public/search-core.js';
import { parseRomanianDate } from './dates.js';
import { listingItems, makeArticle } from './parse.js';
import { SOURCES, sourceOf } from './sources.js';
import { collapseWhitespace, normalizeAuthor, resolveURL } from './text.js';

/** The outlet answered with its front page: it has no such list. Its canonical link says so. */
export function isFrontPage(html, source) {
  const tag = String(html).match(/<link\b[^>]*rel=["']canonical["'][^>]*>/i)?.[0] ?? '';
  const href = tag.match(/href=["']([^"']+)["']/i)?.[1];
  const url = href && resolveURL(href, SOURCES[source].home);
  return Boolean(url) && sourceOf(url) === source && new URL(url).pathname.length <= 1;
}

const CARDS = {
  protv: { card: 'article.article-card', title: 'h2, h3', link: 'a[href$=".html"]', date: 'time', summary: '.article-lead, p' },
  observator: { card: '.stiri .stire, .stire', title: 'h3, h2', link: 'a.full-link, h3 a', date: '.data-publicare', summary: 'p', outside: '[class*=ultimele-stiri], [class*=latest-trending]' },
  agerpres: { card: '.card', title: 'h3', link: 'h3 a', date: '.news-description', summary: 'p', within: '[class*=zone-category_left_top]' },
};

function cards(html, source) {
  const rule = CARDS[source];
  if (!rule) return [];
  const $ = cheerio.load(html);
  if (rule.outside) $(rule.outside).remove();
  const found = rule.within ? $(rule.within).find(rule.card) : $(rule.card);
  return found.toArray().flatMap((el) => {
    const card = $(el);
    const url = resolveURL(card.find(rule.link).first().attr('href') ?? '', SOURCES[source].home);
    const title = collapseWhitespace(card.find(rule.title).first().text());
    if (!url || sourceOf(url) !== source || title.length < 5) return [];
    const date = card.find(rule.date).first();
    const stamp = date.attr('datetime') ?? date.clone().children('h3, p').remove().end().text();
    const image = card.find('img').first();
    return [{
      url, title,
      summary: collapseWhitespace(card.find(rule.summary).first().text()),
      imageURL: resolveURL(image.attr('data-src') ?? image.attr('src') ?? 'x:', SOURCES[source].home),
      author: null,
      published: parseRomanianDate(collapseWhitespace(stamp).slice(0, 120)),
      video: card.find('.video-icon').length > 0,
    }];
  });
}

/**
 * The stories a list page gives as results. Without a date printed on its card a story has none (`publishedAt: null`).
 * @param words the words searched. On a front page, or on a page whose cards are not recognised, only the stories with
 *   all of them in the headline count.
 */
export function resultsOnPage(html, source, { words = [], now = Date.now() } = {}) {
  let items = isFrontPage(html, source) ? null : cards(html, source);
  if (!items?.length) {
    const isOwnList = items != null && !CARDS[source];
    items = listingItems(html, source).filter((i) => isOwnList || hasAllWords(i.title, words));
  }
  return items.map((i) => {
    const article = makeArticle({
      url: i.url, title: i.title, summary: i.summary, source, author: normalizeAuthor(i.author),
      imageURL: i.imageURL?.startsWith('http') ? i.imageURL : null,
      publishedAt: i.published && i.published.date <= now + 3600e3 ? Math.min(i.published.date, now) : null,
    });
    return { ...article, video: article.video || Boolean(i.video), datePrecision: i.published?.precision ?? 0 };
  });
}

/** The highest page of this list its links name; 1 when there are none. */
export function lastPageOf(html, path) {
  let last = 1;
  for (const [, href] of String(html).matchAll(/href="([^"]*[?&](?:amp;)?(?:page|p)=\d+[^"]*)"/g)) {
    if (href.includes(path)) last = Math.max(last, +href.match(/[?&;](?:page|p)=(\d+)/)[1]);
  }
  return last;
}
