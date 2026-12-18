// Turns one moment of a MeetSpeaker trace into a test fixture with the names replaced.
//
//   node fixture/from-trace.mjs TRACE WALL_TIME LABEL NOTE EXPECTED_JSON "Real Name=Participant A" ...
//
// WALL_TIME is a prefix of the sample's ISO time. Writes Packages/MeetingSpeakers/Tests/MeetModelTests/Fixtures/real-ax/LABEL.json
// and prints every text left in it, to be read before committing. Refuses a file that still holds
// a given name in any letter case, a meeting code, an address, or a home path.
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const [trace, wall, label, note, expected, ...pairs] = process.argv.slice(2);
if (!pairs.length) { console.error("see the usage at the top of this file"); process.exit(2); }
const names = pairs.map((p) => p.split("="));

let state = new Map(), found = false;
for (const raw of readFileSync(trace, "utf8").trim().split("\n")) {
  const l = JSON.parse(raw);
  if (l.k === "full") state = new Map(l.nodes.map((n) => [n.path, n]));
  else if (l.k === "diff") {
    for (const p of l.removed ?? []) state.delete(p);
    for (const n of l.nodes ?? []) state.set(n.path, n);
  } else continue;
  if (l.t.wall.startsWith(wall)) { found = true; break; }
}
if (!found) { console.error(`no sample at ${wall}`); process.exit(1); }

const index = (p) => p.split(".").map(Number);
const order = (a, b) => {
  const x = index(a.path), y = index(b.path);
  for (let i = 0; i < Math.min(x.length, y.length); i++) if (x[i] !== y[i]) return x[i] - y[i];
  return a.path.length - b.path.length;
};
const texts = new Set();
const nodes = [...state.values()].sort(order).map((n) => {
  const c = { ...n };
  for (const k of ["title", "desc", "value", "help"]) {
    if (c[k] === undefined) continue;
    for (const [real, fake] of names) c[k] = c[k].replaceAll(real, fake);
    texts.add(c[k]);
  }
  return c;
});
const json = JSON.stringify({ label, note, expected: JSON.parse(expected), nodes }, null, 1) + "\n";
const words = names.flatMap(([real]) => real.split(/\s+/)).filter((w) => w.length > 1);
const leak = [...words.map((w) => new RegExp(w.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "i")),
  /\b[a-z]{3}-[a-z]{4}-[a-z]{3}\b/, /\S@\S+\.\S/, /\/Users\//].find((re) => re.test(json));
if (leak) { console.error(`refused: ${leak} still matches`); process.exit(1); }
writeFileSync(join(dirname(fileURLToPath(import.meta.url)), "../../..", "Packages/MeetingSpeakers/Tests/MeetModelTests/Fixtures/real-ax", `${label}.json`), json);
console.log([...texts].join("\n"));
