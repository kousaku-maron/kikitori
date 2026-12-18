#!/usr/bin/env node
// Watches the Meet, Zoom, and Teams markers that Vexa and Anarlog keep in step with real meetings.
// Everything here is mechanical: git ls-remote for the commit, a fetch for each file, a bracket
// scanner or a regex for each row of upstream-map.json, and fixed conversion rules. A change that
// no rule converts goes to a person (an Issue), never to a guess.
//
//   node upstream/watch.mjs check [--from DIR] [--out DIR]   compare upstream main with the map
//   node upstream/watch.mjs update [--from DIR] [--accept ID,...|--accept-all]
//                                                           write convertible changes (and the
//                                                           accepted ones) to the map and Swift
//   node upstream/watch.mjs generate [--check]              rewrite (or verify) the Swift table
//
// --from DIR reads DIR/<source>/<path> and DIR/<source>/SHA instead of the network.

import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdirSync, appendFileSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isDeepStrictEqual } from 'node:util';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
export const mapPath = join(root, 'upstream-map.json');
export const swiftPath = join(root, '../../Packages/MeetingSpeakers/Sources/MeetModel/UpstreamMarkers.swift');

// ---- extraction ---------------------------------------------------------------------------

/** Index just past the bracket that closes the one at `open`, skipping strings and comments. */
function closeOf(text, open) {
  const pairs = { '[': ']', '{': '}', '(': ')' };
  const stack = [pairs[text[open]]];
  for (let i = open + 1; i < text.length; i++) {
    const c = text[i];
    if (c === '/' && text[i + 1] === '/') { i = text.indexOf('\n', i); if (i < 0) return -1; continue; }
    if (c === '/' && text[i + 1] === '*') { i = text.indexOf('*/', i + 2); if (i < 0) return -1; i++; continue; }
    if (c === '"' || c === "'" || c === '`') { i = stringEnd(text, i); if (i < 0) return -1; continue; }
    if (pairs[c]) stack.push(pairs[c]);
    else if (c === stack[stack.length - 1]) { stack.pop(); if (!stack.length) return i + 1; }
  }
  return -1;
}

/** Index of the quote that closes the string opening at `i`. */
function stringEnd(text, i) {
  const q = text[i];
  for (let j = i + 1; j < text.length; j++) {
    if (text[j] === '\\') { j++; continue; }
    if (text[j] === q) return j;
    if (text[j] === '\n' && q !== '`') return -1;
  }
  return -1;
}

/** The string literals of a TypeScript array literal, in order, comments dropped. */
function stringsIn(text) {
  const out = [];
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === '/' && text[i + 1] === '/') { i = text.indexOf('\n', i); if (i < 0) break; continue; }
    if (c === '/' && text[i + 1] === '*') { i = text.indexOf('*/', i + 2) + 1; if (i <= 0) break; continue; }
    if (c === '"' || c === "'" || c === '`') {
      const end = stringEnd(text, i);
      if (end < 0) break;
      const raw = text.slice(i + 1, end);
      if (c === '`' && raw.includes('${')) throw new Error('template literal with a substitution');
      out.push(raw.replace(/\\(.)/g, '$1'));
      i = end;
    }
  }
  return out;
}

const escapeRegExp = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/** The values a row's extract spec finds in `text`. Throws with the reason when it finds none. */
export function extract(text, spec) {
  if (spec.kind === 'ts-array') {
    const head = new RegExp(`\\b(?:const|let|var)\\s+${escapeRegExp(spec.name)}\\b[^=;]*=\\s*\\[`).exec(text);
    if (!head) throw new Error(`key not found: ${spec.name}`);
    const open = head.index + head[0].length - 1;
    const end = closeOf(text, open);
    if (end < 0) throw new Error(`unclosed array: ${spec.name}`);
    const values = stringsIn(text.slice(open + 1, end - 1));
    if (!values.length) throw new Error(`empty array: ${spec.name}`);
    return values;
  }
  if (spec.kind === 'regex') {
    let scope = text;
    // within: a regex for the head of the brace block the pattern must sit in.
    if (spec.within) {
      const head = new RegExp(spec.within).exec(text);
      if (!head) throw new Error(`anchor not found: /${spec.within}/`);
      const open = text.indexOf('{', head.index);
      const end = open < 0 ? -1 : closeOf(text, open);
      if (end < 0) throw new Error(`unclosed block after: /${spec.within}/`);
      scope = text.slice(head.index, end);
    }
    const values = [...scope.matchAll(new RegExp(spec.pattern, 'g'))].map((m) => m[1]);
    if (!values.length) throw new Error(`key not found: /${spec.pattern}/`);
    return values;
  }
  throw new Error(`unknown extract kind: ${spec.kind}`);
}

// ---- conversion ---------------------------------------------------------------------------

/** What kikitori takes from a row's upstream values. null means a person has to decide. */
export function convert(conversion, values) {
  switch (conversion) {
    // Meet's compiled class names mix case or carry digits (gjg47c, HX2H7); the hand-written
    // generic names next to them (speaking, active-speaker) are lowercase words and are dropped,
    // as are selectors other than a bare `.class`.
    case 'class-token':
      return values
        .map((v) => v.replace(/^\.(?=[A-Za-z0-9]+$)/, ''))
        .filter((v) => /^[A-Za-z0-9]+$/.test(v) && /[A-Z0-9]/.test(v));
    // CSS [aria-label=…] keeps its operator: = whole, *= contains, ^= prefix, $= suffix.
    // macOS AX shows a button's aria-label as its AXDescription.
    case 'aria-label':
      return values.flatMap((v) =>
        [...v.matchAll(/aria-label([*^$]?)="([^"]*)"/g)].map(([, op, label]) => {
          const body = escapeRegExp(label);
          return op === '*' ? body : op === '^' ? `^${body}` : op === '$' ? `${body}$` : `^${body}$`;
        }));
    // An AX label compared whole.
    case 'ax-label':
      return values.map((v) => `^${escapeRegExp(v)}$`);
    // AX text or identifier used as is.
    case 'ax-text':
      return values;
    case 'not-convertible':
      return null;
    default:
      throw new Error(`unknown conversion: ${conversion}`);
  }
}

/** kikitori's table: per target, converted upstream values in row order, then kikitori's own. */
export function table(map) {
  const out = {};
  for (const [key, target] of Object.entries(map.targets)) {
    const values = [];
    for (const row of map.rows.filter((r) => r.target === key)) values.push(...(convert(row.conversion, row.value ?? []) ?? []));
    values.push(...target.kikitori);
    out[key] = [...new Set(values)];
  }
  return out;
}

// ---- comparison ---------------------------------------------------------------------------

/** Reads upstream files from the network (git ls-remote and raw.githubusercontent.com). */
export function networkSource() {
  const shas = new Map();
  return {
    sha(source) {
      if (!shas.has(source.repo)) {
        const line = execFileSync('git', ['ls-remote', `https://github.com/${source.repo}`, `refs/heads/${source.branch}`], { encoding: 'utf8', timeout: 60_000 });
        const sha = line.split(/\s/)[0];
        if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error(`no ${source.branch} branch in ${source.repo}`);
        shas.set(source.repo, sha);
      }
      return shas.get(source.repo);
    },
    async file(source, sha, path) {
      const url = `https://raw.githubusercontent.com/${source.repo}/${sha}/${path}`;
      const res = await fetch(url, { signal: AbortSignal.timeout(60_000) });
      if (!res.ok) throw new Error(`HTTP ${res.status} for ${path}`);
      return res.text();
    },
  };
}

/** Reads upstream files from DIR/<source>/<path>, with the commit in DIR/<source>/SHA. */
export function directorySource(dir) {
  return {
    sha: (_source, name) => readFileSync(join(dir, name, 'SHA'), 'utf8').trim(),
    async file(_source, _sha, path, name) {
      const file = join(dir, name, path);
      if (!existsSync(file)) throw new Error(`HTTP 404 for ${path}`);
      return readFileSync(file, 'utf8');
    },
  };
}

/**
 * One result per row: same, changed, or broken. A changed row is convertible when a rule turns its
 * value into kikitori's table; the others, and every broken row, need a person.
 */
export async function compare(map, upstream) {
  const files = new Map();
  const results = [];
  for (const row of map.rows) {
    const source = map.sources[row.source];
    const result = { id: row.id, source: row.source, path: row.path, upstreamKey: row.upstreamKey, conversion: row.conversion, target: row.target ?? null, old: row.value, oldSha: row.sha };
    try {
      if (!source) throw new Error(`unknown source: ${row.source}`);
      if (row.path.startsWith('enterprise/')) throw new Error('enterprise/ is commercially licensed and must not be read');
      const sha = upstream.sha(source, row.source);
      result.sha = sha;
      const fileKey = `${row.source}:${row.path}`;
      if (!files.has(fileKey)) files.set(fileKey, upstream.file(source, sha, row.path, row.source).then((t) => ({ t }), (e) => ({ e })));
      const file = await files.get(fileKey);
      if (file.e) throw file.e;
      result.value = extract(file.t, row.extract);
      result.status = isDeepStrictEqual(result.value, row.value) ? 'same' : 'changed';
      result.convertible = row.conversion !== 'not-convertible';
    } catch (e) {
      result.status = 'broken';
      result.error = e.message;
    }
    results.push(result);
  }
  return results;
}

/** The map with the given changed rows written in (value and the commit they came from). */
export function applied(map, results, accept) {
  const byId = new Map(results.map((r) => [r.id, r]));
  return {
    ...map,
    rows: map.rows.map((row) => {
      const r = byId.get(row.id);
      if (!r || r.status !== 'changed' || !accept(r)) return row;
      return { ...row, sha: r.sha, value: r.value };
    }),
  };
}

// ---- output -------------------------------------------------------------------------------

const code = (v) => (v == null ? '—' : '`' + JSON.stringify(v).replace(/`/g, "'") + '`');
const fileLink = (map, r) => {
  const repo = map.sources[r.source]?.repo;
  return repo && r.sha ? `[${r.path}](https://github.com/${repo}/blob/${r.sha}/${r.path})` : '`' + r.path + '`';
};

/** Upstream compare links for the commit ranges that the given rows span. */
function compareLinks(map, rows) {
  return [...new Set(rows.filter((r) => r.sha).map((r) => {
    const repo = map.sources[r.source].repo;
    return r.oldSha && r.oldSha !== r.sha
      ? `https://github.com/${repo}/compare/${r.oldSha}...${r.sha}`
      : `https://github.com/${repo}/commit/${r.sha}`;
  }))];
}

/**
 * The Issue body (Japanese, per AGENTS.md), empty when nothing changed or broke. A convertible
 * change carries what a PR needs: upstream compare links, each changed key with its old and new
 * value, the conversion, and kikitori's table before and after. github.sh adds the branch it pushed.
 */
export function reports(map, results) {
  const convertible = results.filter((r) => r.status === 'changed' && r.convertible);
  const manual = results.filter((r) => r.status === 'changed' && !r.convertible);
  const broken = results.filter((r) => r.status === 'broken');
  const shas = [...new Set(results.filter((r) => r.sha).map((r) => `${map.sources[r.source].repo}@${r.sha.slice(0, 12)}`))];
  const header = '| 行 | 上流のキー | 上流ファイル | 変換 | 対応表の値（前） | 上流 main の値（後） | kikitori のキー |\n|---|---|---|---|---|---|---|';
  const changeRows = (rows) => rows.map((r) => `| \`${r.id}\` | ${r.upstreamKey.replace(/\|/g, '\\|')} | ${fileLink(map, r)} | \`${r.conversion}\` | ${code(r.old)} | ${code(r.value)} | ${r.target ? '`' + r.target + '`' : '—'} |`).join('\n');
  const links = (rows) => ['上流の比較:', '', ...compareLinks(map, rows).map((u) => `- ${u}`)];

  const before = table(map);
  const after = table(applied(map, results, (r) => r.convertible));
  const tableChanges = Object.keys(after).filter((k) => !isDeepStrictEqual(before[k], after[k]))
    .map((k) => `| \`${k}\` | ${code(before[k])} | ${code(after[k])} |`);

  const issue = convertible.length || manual.length || broken.length ? [
    '## Why',
    '',
    '上流の目印の見張りで、Vexa か Anarlog の main に変化か抜き出しの失敗が見つかりました。自動では PR を作らないので、この Issue をもとに PR を作るか、人が確認してください。',
    '',
    `上流: ${shas.join(', ') || '（取得できず）'}`,
    ...(convertible.length ? [
      '',
      '## 変換できる変化',
      '',
      '対応表 `experiments/meet-speaker/upstream-map.json` の変換規則で kikitori の表（`Packages/MeetingSpeakers/Sources/MeetModel/UpstreamMarkers.swift`）に反映できる行です。見張りは、`node upstream/watch.mjs update` で直したものを下のブランチに push しています。PR を作ったら、既存の CI（実機フィクスチャの目印テストを含む）が通るかを確かめてください。',
      '',
      ...links(convertible),
      '',
      header,
      changeRows(convertible),
      ...(tableChanges.length ? [
        '',
        'kikitori の表で変わる値:',
        '',
        '| kikitori のキー | 前 | 後 |\n|---|---|---|',
        ...tableChanges,
      ] : ['', 'kikitori の表の値は変わりません（対応表の値と SHA だけが変わります）。']),
    ] : []),
    ...(manual.length ? [
      '',
      '## 変換できない変化',
      '',
      'kikitori の表に対応する変換規則がない行です（チャットなど、まだ kikitori が使っていない目印を含みます）。中身を見て、必要なら kikitori 側を直してから `node upstream/watch.mjs update --accept <行>` で対応表に取り込んでください。',
      '',
      ...links(manual),
      '',
      header,
      changeRows(manual),
    ] : []),
    ...(broken.length ? [
      '',
      '## 抜き出しの失敗',
      '',
      'ファイルが無い（404）か、キーが見つからない行です。上流でファイルの移動や名前の変更があったと考えられます。`upstream-map.json` の `path` と `extract` を直してください。',
      '',
      '| 行 | 上流ファイル | 理由 |\n|---|---|---|',
      broken.map((r) => `| \`${r.id}\` | ${fileLink(map, r)} | ${(r.error ?? '').replace(/\|/g, '\\|')} |`).join('\n'),
    ] : []),
  ].join('\n') : '';

  return { convertible, manual, broken, issue };
}

// ---- Swift table --------------------------------------------------------------------------

const swiftString = (s) => (s.includes('"#') ? JSON.stringify(s) : `#"${s}"#`);

export function swift(map) {
  const groups = {};
  for (const [key, values] of Object.entries(table(map))) {
    const [platform, name] = key.split('.');
    (groups[platform] ??= []).push([name, values]);
  }
  const lines = [
    '// Generated by upstream/watch.mjs from upstream-map.json. Do not edit; change the map and run',
    '// `node upstream/watch.mjs generate`. Values come from Vexa (Apache-2.0) and Anarlog (MIT);',
    '// see THIRD_PARTY_NOTICES.md. Patterns are regular expressions; strings compare whole.',
    '',
    '// swiftlint:disable all',
    'public enum UpstreamMarkers {',
  ];
  for (const [platform, entries] of Object.entries(groups)) {
    lines.push(`    public enum ${platform[0].toUpperCase()}${platform.slice(1)} {`);
    for (const [name, values] of entries) {
      lines.push(`        public static let ${name}: [String] = [`);
      for (const v of values) lines.push(`            ${swiftString(v)},`);
      lines.push('        ]');
    }
    lines.push('    }');
  }
  lines.push('}', '');
  return lines.join('\n');
}

// ---- command line -------------------------------------------------------------------------

const writeMap = (map) => writeFileSync(mapPath, JSON.stringify(map, null, 2) + '\n');

async function main(argv) {
  const [command, ...rest] = argv;
  const flag = (name) => { const i = rest.indexOf(name); return i < 0 ? undefined : rest[i + 1]; };
  const map = JSON.parse(readFileSync(mapPath, 'utf8'));
  const from = flag('--from');
  const upstream = from ? directorySource(from) : networkSource();

  if (command === 'generate') {
    const text = swift(map);
    if (rest.includes('--check')) {
      if (readFileSync(swiftPath, 'utf8') !== text) { console.error('UpstreamMarkers.swift is stale; run node upstream/watch.mjs generate'); return 1; }
      console.log('UpstreamMarkers.swift matches upstream-map.json');
      return 0;
    }
    writeFileSync(swiftPath, text);
    return 0;
  }

  const results = await compare(map, upstream);
  const r = reports(map, results);
  for (const x of results) console.log(`${x.status.padEnd(7)} ${x.id}${x.error ? '  ' + x.error : ''}`);

  if (command === 'check') {
    const out = flag('--out');
    if (out) {
      mkdirSync(out, { recursive: true });
      writeFileSync(join(out, 'results.json'), JSON.stringify(results, null, 2) + '\n');
      writeFileSync(join(out, 'convertible'), String(r.convertible.length));
      writeFileSync(join(out, 'issue.md'), r.issue);
    }
    if (process.env.GITHUB_OUTPUT) {
      appendFileSync(process.env.GITHUB_OUTPUT, `convertible=${r.convertible.length > 0}\nattention=${r.convertible.length + r.manual.length + r.broken.length > 0}\n`);
    }
    console.log(`convertible ${r.convertible.length}, needs a person ${r.manual.length}, broken ${r.broken.length}`);
    return 0;
  }

  if (command === 'update') {
    const ids = new Set((flag('--accept') ?? '').split(',').filter(Boolean));
    const all = rest.includes('--accept-all');
    const next = applied(map, results, (x) => x.convertible || all || ids.has(x.id));
    writeMap(next);
    writeFileSync(swiftPath, swift(next));
    return 0;
  }

  console.error('usage: watch.mjs check|update|generate (see the head of this file)');
  return 2;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  process.exitCode = await main(process.argv.slice(2));
}
