// The pace stirileprotv.ro allows: 16 pages in any 62 seconds, at most 2 at the same time.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createPacer, Paused } from '../lib/pace.js';

/** A clock that only moves when somebody sleeps. */
function fakeClock() {
  let now = 1_000_000;
  return { now: () => now, sleep: async (ms) => { now += ms; } };
}

test('never more than 16 pages in 62 seconds', async () => {
  const clock = fakeClock(), starts = [];
  const pacer = createPacer(clock);
  for (let i = 0; i < 40; i++) await pacer.run(async () => starts.push(clock.now()), { maxWait: 1e9 });
  for (let i = 16; i < starts.length; i++) assert.ok(starts[i] - starts[i - 16] >= 62_000, `page ${i}`);
});

test('a page whose turn comes too late is not asked for', async () => {
  const pacer = createPacer(fakeClock());
  for (let i = 0; i < 16; i++) await pacer.run(async () => {}, { maxWait: 1e9 });
  let asked = false;
  await assert.rejects(pacer.run(async () => { asked = true; }, { maxWait: 3000 }), Paused);
  assert.equal(asked, false);
});

test('two pages at a time', async () => {
  const pacer = createPacer({ breath: 0 });
  let open = 0, most = 0;
  await Promise.all(Array.from({ length: 6 }, () => pacer.run(async () => { most = Math.max(most, ++open); await new Promise((r) => setTimeout(r, 5)); open--; })));
  assert.equal(most, 2);
});

test('after a refusal the site is left alone', async () => {
  const clock = fakeClock(), pacer = createPacer(clock);
  pacer.rest(360_000);
  await assert.rejects(pacer.run(async () => {}, { maxWait: 5000 }), Paused);
  await clock.sleep(360_001);
  assert.equal(await pacer.run(async () => 'ok', { maxWait: 5000 }), 'ok');
});
