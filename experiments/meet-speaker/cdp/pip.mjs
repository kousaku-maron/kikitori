// Opens fixture/meet.html in a throwaway Chrome profile as https://meet.google.com (mapped to this
// Mac, so nothing reaches Google), moves the call into a document picture-in-picture window the way
// Meet does, and walks through the ways the page can hide, while `watch` reads it the way the app
// does. Prints, for each step, where the call was read and who was lit. The page swaps the speaker
// every second. No Meet, no sound, about 35 s.
//
//   ./build.sh && node cdp/pip.mjs OUT_DIR
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:https";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(process.argv[2]);
mkdirSync(out, { recursive: true });
const sleep = (ms) => new Promise((ok) => setTimeout(ok, ms));
const app = join(here, "..", "build", "MeetSpeaker.app");

// Chrome leaves a plain empty <div> out of the AX tree but keeps a positioned one, as real Meet's is.
// The marker also changes while it is lit, as Meet's level classes do.
const html = readFileSync(join(here, "..", "fixture", "meet.html"), "utf8")
  .replace("</style>", "  .IisKdb { position: absolute; }\n</style>")
  .replace("</body>", `<script>
  let pip, beat = 0;
  const main = document.querySelector("main"), tileBox = document.querySelector(".tiles");
  setInterval(() => { meet.setSpeaking([++beat % 10 < 5 ? 0 : 1]);
    tileBox.querySelectorAll(".IisKdb").forEach((e) => e.classList.toggle("OgVli", beat % 2 && !e.classList.contains("gjg47c"))); }, 200);
  async function openPip() {
    pip = await documentPictureInPicture.requestWindow({ width: 800, height: 400 });
    document.querySelectorAll("style").forEach((s) => pip.document.head.append(s.cloneNode(true)));
    const controls = document.querySelector(".controls").cloneNode(true);
    pip.document.body.append(tileBox, controls);
    pip.addEventListener("pagehide", () => main.prepend(tileBox));
  }
</script></body>`);
const tmp = mkdtempSync(join(tmpdir(), "meet-pip-"));
execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=meet.google.com",
  "-keyout", join(tmp, "key.pem"), "-out", join(tmp, "cert.pem")], { stdio: "ignore" });
const server = createServer({ key: readFileSync(join(tmp, "key.pem")), cert: readFileSync(join(tmp, "cert.pem")) }, (_, res) => {
  res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
  res.end(html);
});
await new Promise((ok) => server.listen(0, "127.0.0.1", ok));

// `open -g` keeps the new window from taking the keyboard focus.
const port = 20000 + (process.pid % 20000);
execFileSync("open", ["-g", "-n", "-a", "Google Chrome", "--args", "--mute-audio", "--no-first-run",
  "--no-default-browser-check", "--disable-extensions", `--remote-debugging-port=${port}`, "--ignore-certificate-errors",
  `--host-resolver-rules=MAP * 127.0.0.1:${server.address().port}`,
  `--user-data-dir=${join(tmp, "profile")}`, "--window-size=900,500", "https://meet.google.com/fixture"]);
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
const quit = async () => {
  await cdp("Browser.close").catch(() => {});
  server.close();
  await sleep(500);
  rmSync(tmp, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
};
try {
  const { targetInfos } = await cdp("Target.getTargets");
  const page = targetInfos.find((t) => t.url.includes("meet.google.com")).targetId;
  const { sessionId } = await cdp("Target.attachToTarget", { targetId: page, flatten: true });
  const { windowId } = await cdp("Browser.getWindowForTarget", { targetId: page });
  const run = async (expression) => {
    const r = await cdp("Runtime.evaluate", { expression, userGesture: true, awaitPromise: true }, sessionId);
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
  };
  for (let i = 0; ; i++) {
    const { result } = await cdp("Runtime.evaluate", { expression: "typeof openPip" }, sessionId);
    if (result.value === "function") break;
    if (i > 40) throw new Error("the page did not load");
    await sleep(250);
  }

  const readings = join(out, "readings.jsonl");
  rmSync(readings, { force: true });
  const watch = spawn("open", ["-g", "-W", "-n", "--stdout", join(out, "stdout.log"), "--stderr", join(out, "stderr.log"),
    app, "--args", "watch", "--out", join(out, "speakers.jsonl"), "--seconds", "28"]);
  for (let i = 0; i < 60 && !existsSync(readings); i++) await sleep(250);
  const steps = [];
  const step = async (name, ms, change) => {
    steps.push({ name, at: Date.now() });
    await change?.();
    await sleep(ms);
  };
  let other;
  await step("page", 3000);
  await step("page and small window", 4000, () => run("openPip()"));
  await step("another tab", 4000, async () => { other = await cdp("Target.createTarget", { url: "about:blank" }); });
  await step("small window closed", 3000, () => run("pip.close()"));
  await step("back to the page", 3000, () => cdp("Target.closeTarget", { targetId: other.targetId }));
  await step("minimized with the small window", 4000, async () => {
    await run("openPip()");
    await cdp("Browser.setWindowBounds", { windowId, bounds: { windowState: "minimized" } });
  });
  await step("restored", 3000, async () => {
    await cdp("Browser.setWindowBounds", { windowId, bounds: { windowState: "normal" } });
    await run("pip.close()");
  });
  await new Promise((ok) => watch.on("exit", ok));

  const lines = readFileSync(readings, "utf8").trim().split("\n").map((l) => JSON.parse(l));
  for (const [i, { name, at }] of steps.entries()) {
    const during = lines.filter((l) => Date.parse(l.t.wall) >= at && Date.parse(l.t.wall) < (steps[i + 1]?.at ?? Infinity));
    const runs = [];
    for (const { reading: r } of during) {
      const what = r ? `${r.place}(${r.tiles.length} tiles)` : "nothing";
      if (runs.at(-1)?.what !== what) runs.push({ what, n: 0, names: [] });
      runs.at(-1).n++;
      const lit = r?.speaking.join("+");
      if (lit && runs.at(-1).names.at(-1) !== lit) runs.at(-1).names.push(lit);
    }
    console.log(`${name}: ${runs.map((r) => `${r.what} x${r.n}${r.names.length ? ` [${r.names.join(", ")}]` : ""}`).join(" -> ")}`);
  }
} finally { await quit(); }
