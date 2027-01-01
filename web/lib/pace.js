// The pace of stirileprotv.ro's pages, ported from ProTVRequestPacer: never more than 16 in 62 seconds and 2 at a
// time. Above some 20 a minute the site refuses the address for minutes. Each server instance counts its own pages.

/** The page's turn would come later than its reader can wait. */
export class Paused extends Error {}

const sleepFor = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export function createPacer({ burst = 16, window = 62_000, concurrent = 2, breath = 400, now = Date.now, sleep = sleepFor } = {}) {
  let starts = [], restsUntil = 0, open = 0;
  const waiting = [];
  const nextStart = () => Math.max(now(), restsUntil, (starts.at(-1) ?? -Infinity) + breath, starts.length >= burst ? starts.at(-burst) + window : 0);
  const release = () => { open--; waiting.shift()?.(); };
  return {
    /** Runs `page` when its turn comes; throws `Paused` when that is more than `maxWait` away. */
    async run(page, { maxWait = 3000 } = {}) {
      const start = nextStart();
      if (start - now() > maxWait) throw new Paused();
      starts = [...starts.slice(-burst), start];
      if (start > now()) await sleep(start - now());
      if (open >= concurrent) await new Promise((resolve) => waiting.push(resolve));
      open++;
      try { return await page(); } finally { release(); }
    },
    /** A page that left without waiting (the news) counts as well. */
    note() { starts = [...starts.slice(-burst), now()].sort((a, b) => a - b); },
    /** The site refused: nothing is asked for until then. */
    rest(ms) { restsUntil = Math.max(restsUntil, now() + ms); },
    /** Milliseconds until half of the pages may leave again, enough for a search. */
    wait: () => Math.max(0, restsUntil - now(), (starts.at(-Math.ceil(burst / 2)) ?? -Infinity) + window - now()),
    /** Pages that may still leave now. */
    left: () => (restsUntil > now() ? 0 : burst - starts.filter((t) => t > now() - window).length),
  };
}

export const protvPacer = createPacer();
