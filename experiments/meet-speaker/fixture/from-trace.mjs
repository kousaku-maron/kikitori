// Turns one moment of a MeetSpeaker trace into a test fixture. The trace has letters for names already.
//
//   node fixture/from-trace.mjs TRACE WALL_TIME LABEL NOTE EXPECTED_JSON
//
// WALL_TIME is a prefix of the sample's ISO time. Writes Packages/MeetingSpeakers/Tests/MeetModelTests/Fixtures/real-ax/LABEL.json.
// Refuses a trace with a meeting code, an address, a home path, or anything that scripts/check-names.py
// finds. Then TestDataTests says which texts are not in Scenes/allowed-texts.txt.
import { execFileSync } from "node:child_process";
import { readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const [trace, wall, label, note, expected] = process.argv.slice(2);
if (!expected || process.argv.length > 7) { console.error("see the usage at the top of this file"); process.exit(2); }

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
const nodes = [...state.values()].sort(order);
const json = JSON.stringify({ label, note, expected: JSON.parse(expected), nodes }, null, 1) + "\n";
const leak = [/\b[a-z]{3}-[a-z]{4}-[a-z]{3}\b/, /\S@\S+\.\S/, /\/Users\//].find((re) => re.test(json));
if (leak) { console.error(`refused: ${leak} still matches`); process.exit(1); }
const root = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const file = join(root, "Packages/MeetingSpeakers/Tests/MeetModelTests/Fixtures/real-ax", `${label}.json`);
writeFileSync(file, json);
try {
  execFileSync(join(root, "scripts/check-names.py"), ["files", file], { stdio: "inherit" });
} catch { rmSync(file); console.error("refused"); process.exit(1); }
console.log(`wrote ${label}.json`);
