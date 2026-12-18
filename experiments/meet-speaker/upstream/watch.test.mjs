// node --test upstream/watch.test.mjs  (from experiments/meet-speaker)
// The fixtures are the upstream files as fetched at the commits in fixtures/<source>/SHA.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compare, directorySource, applied, reports, swift, table, mapPath, swiftPath } from './watch.mjs';

const fixtures = join(dirname(fileURLToPath(import.meta.url)), 'fixtures');
const live = JSON.parse(readFileSync(mapPath, 'utf8'));
const selectors = 'core/meetings/modules/join/src/googlemeet/selectors.ts';
const adapter = 'tools/meeting-capture/Sources/MeetingAccessibility/MeetingAdapter.swift';

/** The fixtures, with some files rewritten (a string) or gone (null). */
function upstream(edits = {}) {
  const base = directorySource(fixtures);
  return {
    sha: (source, name) => (edits.sha ?? base.sha(source, name)),
    async file(source, sha, path, name) {
      const edit = edits[path];
      if (edit === null) throw new Error(`HTTP 404 for ${path}`);
      const text = await base.file(source, sha, path, name);
      return typeof edit === 'function' ? edit(text) : text;
    },
  };
}

const byId = (results) => Object.fromEntries(results.map((r) => [r.id, r]));

// The live map moves with upstream (the daily PR rewrites it) while the fixtures stay put, so the
// cases below run on the live map's rows with the values the fixtures hold.
const pinned = await compare(live, upstream());
const map = applied(live, pinned, () => true);

test('no diff: every row of the map is found in the fixtures and nothing is reported', async () => {
  assert.deepEqual(pinned.filter((r) => r.status === 'broken').map((r) => `${r.id}: ${r.error}`), []);
  const results = await compare(map, upstream());
  assert.deepEqual(results.filter((r) => r.status !== 'same').map((r) => `${r.id}: ${r.error}`), []);
  const r = reports(map, results);
  assert.equal(r.pr, '');
  assert.equal(r.issue, '');
});

test('the Swift table is generated from the map', () => {
  assert.equal(readFileSync(swiftPath, 'utf8'), swift(live));
});

test('diff in a convertible row: the PR rewrites the map and the kikitori table', async () => {
  const sha = 'f'.repeat(40);
  const results = await compare(map, upstream({
    sha,
    [selectors]: (t) => t.replace("'gjg47c', // Google Meet silence class", "'Zq9xk', // Google Meet silence class")
      .replace("'speaking-highlight'", "'speaking-highlight', 'glow-pulse'"),
    [adapter]: (t) => t.replace('$0.labels.contains("Leave call")', '$0.labels.contains("Leave meeting")'),
  }));
  const rows = byId(results);
  assert.equal(rows['vexa.googleSilenceClassNames'].status, 'changed');
  assert.equal(rows['vexa.googleSilenceClassNames'].convertible, true);
  assert.equal(rows['vexa.googleSpeakingClassNames'].status, 'changed');
  assert.equal(rows['anarlog.meet.leaveCall'].status, 'changed');
  assert.equal(rows['vexa.googleNameSelectors'].status, 'same');

  const r = reports(map, results);
  assert.equal(r.convertible.length, 3);
  assert.equal(r.issue, '');
  assert.match(r.pr, /vexa\.googleSilenceClassNames/);
  // The body links the upstream range and names the changed keys.
  assert.match(r.pr, new RegExp(`https://github\\.com/Vexa-ai/vexa/compare/[0-9a-f]{40}\\.\\.\\.${sha}`));
  assert.match(r.pr, /`googleSilenceClassNames`/);
  assert.match(r.pr, /<!-- upstream-watch:diff=[0-9a-f]{16} -->/);
  // The same diff gives the same fingerprint, another diff another one.
  assert.equal(reports(map, results).fingerprint, r.fingerprint);
  const other = await compare(map, upstream({ sha, [selectors]: (t) => t.replace("'gjg47c',", "'Yy7aa',") }));
  assert.notEqual(reports(map, other).fingerprint, r.fingerprint);

  const next = applied(map, results, (x) => x.convertible);
  const silence = next.rows.find((x) => x.id === 'vexa.googleSilenceClassNames');
  assert.equal(silence.sha, sha);
  assert.equal(next.rows.find((x) => x.id === 'vexa.googleNameSelectors').sha, map.rows.find((x) => x.id === 'vexa.googleNameSelectors').sha);
  const t = table(next);
  assert.deepEqual(t['meet.silentClasses'], ['Zq9xk']);
  // A new generic word changes the map's value but not kikitori's classes.
  assert.deepEqual(t['meet.activeClasses'], table(map)['meet.activeClasses']);
  // Japanese labels are kikitori's own and stay.
  assert.deepEqual(t['meet.leaveCallPatterns'], ['^Leave call$', '^Leave meeting$', '^通話から退出$']);
  assert.match(swift(next), /#"\^Leave meeting\$"#/);
});

test('diff in a not-convertible row goes to the Issue, not the PR', async () => {
  const results = await compare(map, upstream({
    'core/meetings/modules/gmeet-capture/src/gmeet-chat.ts': (t) => t.replace("'[data-message-id]'", "'[data-msg-id]'"),
  }));
  const r = reports(map, results);
  assert.deepEqual(r.manual.map((x) => x.id), ['vexa.gmeetChatMessageSelectors']);
  assert.equal(r.pr, '');
  assert.match(r.issue, /変換できない変化/);
  // update leaves it alone unless a person accepts it.
  assert.deepEqual(applied(map, results, (x) => x.convertible), map);
});

test('key missing or file gone: the row is broken and goes to the Issue', async () => {
  const results = await compare(map, upstream({
    [selectors]: (t) => t.replace('googleSilenceClassNames', 'googleQuietClassNames'),
    'core/meetings/modules/gmeet-capture/src/gmeet-speakers.ts': null,
    [adapter]: (t) => t.replace('if chromiumBrowsers.contains(bundleID) {', 'if isChromium(bundleID) {'),
  }));
  const rows = byId(results);
  assert.equal(rows['vexa.googleSilenceClassNames'].status, 'broken');
  assert.match(rows['vexa.googleSilenceClassNames'].error, /key not found: googleSilenceClassNames/);
  assert.match(rows['vexa.KNOWN_SPEAKING_CLASSES'].error, /HTTP 404/);
  assert.match(rows['anarlog.meet.leaveCall'].error, /anchor not found/);
  assert.equal(rows['anarlog.zoom.meetingWindow'].status, 'same');

  const r = reports(map, results);
  assert.equal(r.broken.length, 7);
  assert.equal(r.pr, '');
  assert.match(r.issue, /抜き出しの失敗/);
  // A broken row keeps its last good value, so kikitori's table does not lose markers.
  assert.deepEqual(table(applied(map, results, () => true)), table(map));
});

test('no row may read Anarlog enterprise/', async () => {
  const bad = { ...map, rows: [{ ...map.rows[0], id: 'x', source: 'anarlog', path: 'enterprise/x.swift' }] };
  const [r] = await compare(bad, upstream());
  assert.equal(r.status, 'broken');
  assert.match(r.error, /commercially licensed/);
});
