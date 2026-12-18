// Measures, on macOS, how Chrome's AX tree follows a page in front, behind another tab, covered,
// and minimized. Opens fixture/meet.html in a throwaway Chrome profile, toggles the speaker over
// CDP at logged times, and lets MeetSpeaker.app trace it. No Meet, no sound, about 40 s.
//
//   ./build.sh && node cdp/ax-latency.mjs OUT_DIR [none|enhanced|force]
import { spawn, execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(process.argv[2]);
const mode = process.argv[3] ?? "none";
mkdirSync(out, { recursive: true });
const sleep = (ms) => new Promise((ok) => setTimeout(ok, ms));

// Chrome leaves a plain empty <div> out of the AX tree but keeps a positioned one, as real Meet's is.
const html = readFileSync(join(here, "..", "fixture", "meet.html"), "utf8")
  .replace("</style>", "  .IisKdb { position: absolute; }\n</style>");
for (const f of ["trace.jsonl", "stdout.log", "stderr.log"]) rmSync(join(out, f), { force: true });
const server = createServer((_, res) => {
  res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
  res.end(html);
});
await new Promise((ok) => server.listen(0, "127.0.0.1", ok));
const host = `127.0.0.1:${server.address().port}`;
const profile = mkdtempSync(join(tmpdir(), "meet-ax-"));

// `open -g` keeps the new window from taking the keyboard focus.
const port = 20000 + (process.pid % 20000);
execFileSync("open", ["-g", "-n", "-a", "Google Chrome", "--args", "--mute-audio", "--no-first-run",
  "--no-default-browser-check", "--disable-extensions", `--remote-debugging-port=${port}`,
  `--user-data-dir=${profile}`, "--window-size=900,500",
  ...(mode === "force" ? ["--force-renderer-accessibility"] : []), `http://${host}/meet.html`]);
let version;
for (let i = 0; i < 60 && !version; i++) {
  await sleep(250);
  version = await fetch(`http://127.0.0.1:${port}/json/version`).then((r) => r.json(), () => undefined);
}
if (!version) throw new Error("Chrome did not open its DevTools port");
const ws = new WebSocket(version.webSocketDebuggerUrl);
await new Promise((ok) => { ws.onopen = ok; });
let id = 0;
const waiting = new Map();
ws.onmessage = (m) => { const d = JSON.parse(m.data); waiting.get(d.id)?.(d); waiting.delete(d.id); };
const cdp = (method, params = {}, sessionId) => new Promise((ok, fail) => {
  waiting.set(++id, (d) => (d.error ? fail(new Error(`${method}: ${d.error.message}`)) : ok(d.result)));
  ws.send(JSON.stringify({ id, method, params, sessionId }));
});

const pid = (await cdp("SystemInfo.getProcessInfo")).processInfo.find((p) => p.type === "browser").id;
const { targetInfos } = await cdp("Target.getTargets");
const page = targetInfos.find((t) => t.url.includes(host)).targetId;
const { sessionId } = await cdp("Target.attachToTarget", { targetId: page, flatten: true });
const { windowId } = await cdp("Browser.getWindowForTarget", { targetId: page });

const trace = spawn("open", ["-g", "-W", "-n", "--stdout", join(out, "stdout.log"), "--stderr", join(out, "stderr.log"),
  join(here, "..", "build", "MeetSpeaker.app"), "--args", "trace", "--out", out, "--pid", String(pid),
  "--host", host, "--seconds", "36", "--interval-ms", "100", ...(mode === "enhanced" ? [] : ["--no-switch"])]);
async function quit(code) {
  await cdp("Browser.close").catch(() => {});
  server.close();
  await sleep(500);
  rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
  process.exit(code);
}
for (let i = 0; i < 60 && !existsSync(join(out, "trace.jsonl")); i++) await sleep(250);
if (!existsSync(join(out, "trace.jsonl"))) {
  console.log(`${mode}: the page never appeared in the AX tree (15 s)`);
  execFileSync("pkill", ["-f", `MeetSpeaker trace --out ${out} `]);
  await quit(0);
}
await sleep(500);

const log = [];
async function toggles(phase) {
  for (let i = 0; i < 6; i++) {
    const on = i % 2 === 0;
    await cdp("Runtime.evaluate", { expression: `meet.setSpeaking(${on ? "[1]" : "[]"})` }, sessionId);
    log.push({ phase, on, wall: new Date().toISOString() });
    await sleep(900);
  }
}
await toggles("front");
// A second window right on top, larger on every side.
const { bounds } = await cdp("Browser.getWindowForTarget", { targetId: page });
const cover = await cdp("Target.createTarget", { url: "about:blank", newWindow: true });
const top = await cdp("Browser.getWindowForTarget", { targetId: cover.targetId });
await cdp("Browser.setWindowBounds", { windowId: top.windowId, bounds: {
  left: bounds.left - 10, top: Math.max(0, bounds.top - 10), width: bounds.width + 20, height: bounds.height + 20 } });
await sleep(1500);
await toggles("covered");
await cdp("Target.closeTarget", { targetId: cover.targetId });
await sleep(800);
await toggles("uncovered");
const other = await cdp("Target.createTarget", { url: "about:blank" });
await sleep(800);
await toggles("othertab");
await cdp("Target.closeTarget", { targetId: other.targetId });
await cdp("Target.activateTarget", { targetId: page });
await cdp("Browser.setWindowBounds", { windowId, bounds: { windowState: "minimized" } });
await sleep(1500);
await toggles("minimized");
writeFileSync(join(out, "truth.json"), JSON.stringify(log, null, 1));
await new Promise((ok) => trace.on("exit", ok));

// Replay the trace and find when the AX reading followed each toggle.
const lines = execFileSync(join(here, "..", "build", "MeetSpeaker.app", "Contents", "MacOS", "MeetSpeaker"),
  ["replay", join(out, "trace.jsonl")], { maxBuffer: 1 << 28 }).toString().trim().split("\n").map((l) => JSON.parse(l));
console.log(readFileSync(join(out, "stdout.log"), "utf8").trim());
for (const [i, c] of log.entries()) {
  const t = Date.parse(c.wall);
  const end = Math.min(t + 900, log[i + 1] ? Date.parse(log[i + 1].wall) : Infinity);
  const during = lines.filter((l) => Date.parse(l.t.wall) >= t && Date.parse(l.t.wall) < end);
  const hit = during.find((l) => l.reading && (l.reading.speaking.length > 0) === c.on);
  console.log(mode, c.phase, c.on ? "on " : "off", hit ? `${Date.parse(hit.t.wall) - t} ms` : "MISSED",
    `samples ${during.length} tabs ${during[0]?.window?.meetTabs} tree ${during.filter((l) => l.reading).length}`);
}
await quit(0);
