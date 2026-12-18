// Opens fixture/meet.html in headless Chrome, switches who is speaking, and saves Chromium's
// accessibility tree (CDP Accessibility.getFullAXTree) with DOM classes and frame styles for each
// state. The same capture steps are meant to run against real Meet later.
//
//   node cdp/capture.mjs OUT_DIR
//
// CHROME selects the browser binary. Chrome runs headless with audio muted; the page plays nothing.
// Needs Node 22 or later (built-in WebSocket).
import { spawn } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const outDir = process.argv[2];
if (!outDir) {
  console.error("usage: node cdp/capture.mjs OUT_DIR");
  process.exit(2);
}
mkdirSync(outDir, { recursive: true });

// Each scenario is a page query and the indexes of who speaks (0 is the local user).
const scenarios = [];
for (const signal of ["accessibleText", "frame", "domClass"]) {
  for (const lang of ["en", "ja"]) {
    const q = `signal=${signal}&lang=${lang}`;
    scenarios.push({ label: `${signal}-${lang}-nobody`, query: q, speaking: [] });
    scenarios.push({ label: `${signal}-${lang}-one`, query: q, speaking: [1] });
    scenarios.push({ label: `${signal}-${lang}-panel-two`, query: `${q}&panel=1`, speaking: [0, 2] });
  }
}

function chromePath() {
  if (process.env.CHROME) return process.env.CHROME;
  if (process.platform === "darwin") return "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
  return "google-chrome";
}

const html = readFileSync(join(here, "..", "fixture", "meet.html"));
const server = createServer((req, res) => {
  res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
  res.end(html);
});
await new Promise((ok) => server.listen(0, "127.0.0.1", ok));
const base = `http://127.0.0.1:${server.address().port}/meet.html`;

const profile = mkdtempSync(join(tmpdir(), "meet-cdp-"));
const chrome = spawn(chromePath(), [
  "--headless=new", "--mute-audio", "--no-first-run", "--no-default-browser-check",
  "--disable-gpu", "--disable-extensions", "--remote-debugging-port=0",
  `--user-data-dir=${profile}`, "about:blank",
], { stdio: ["ignore", "ignore", "pipe"] });

const wsUrl = await new Promise((ok, fail) => {
  let buf = "";
  const timer = setTimeout(() => fail(new Error("Chrome did not print its DevTools URL")), 30000);
  chrome.stderr.on("data", (d) => {
    buf += d;
    const m = /DevTools listening on (ws:\/\/\S+)/.exec(buf);
    if (m) { clearTimeout(timer); ok(m[1]); }
  });
  chrome.on("exit", (code) => fail(new Error(`Chrome exited (${code}): ${buf.slice(-500)}`)));
});

const ws = new WebSocket(wsUrl);
await new Promise((ok, fail) => { ws.onopen = ok; ws.onerror = fail; });
let nextId = 1;
const pending = new Map();
ws.onmessage = (e) => {
  const msg = JSON.parse(e.data);
  if (msg.id && pending.has(msg.id)) {
    const { ok, fail } = pending.get(msg.id);
    pending.delete(msg.id);
    msg.error ? fail(new Error(JSON.stringify(msg.error))) : ok(msg.result);
  }
};
function send(method, params = {}, sessionId) {
  const id = nextId++;
  ws.send(JSON.stringify({ id, method, params, sessionId }));
  return new Promise((ok, fail) => pending.set(id, { ok, fail }));
}
const sleep = (ms) => new Promise((ok) => setTimeout(ok, ms));

try {
  const { targetId } = await send("Target.createTarget", { url: "about:blank" });
  const { sessionId } = await send("Target.attachToTarget", { targetId, flatten: true });
  const call = (m, p) => send(m, p, sessionId);
  const evaluate = async (expression) =>
    (await call("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true })).result.value;

  for (const s of scenarios) {
    await call("Page.navigate", { url: `${base}?${s.query}` });
    for (let i = 0; i < 100 && !(await evaluate("!!window.meet")); i++) await sleep(50);
    await evaluate(`window.meet.setSpeaking(${JSON.stringify(s.speaking)})`);
    await sleep(200); // let Chromium update its accessibility tree

    await call("Accessibility.enable");
    const { nodes } = await call("Accessibility.getFullAXTree");
    const { root } = await call("DOM.getDocument", { depth: -1, pierce: true });
    const classes = {};
    (function walk(n) {
      const attrs = n.attributes || [];
      for (let i = 0; i < attrs.length; i += 2) {
        if (attrs[i] === "class" && attrs[i + 1].trim()) classes[n.backendNodeId] = attrs[i + 1].trim().split(/\s+/);
      }
      for (const c of [...(n.children || []), ...(n.shadowRoots || [])]) walk(c);
    })(root);

    // Keep only what the converter reads, so fixtures stay small and carry no page URL.
    const axNodes = nodes.map((n) => ({
      nodeId: n.nodeId, parentId: n.parentId, ignored: n.ignored,
      role: n.role && { value: n.role.value }, name: n.name && { value: n.name.value },
      description: n.description && { value: n.description.value },
      childIds: n.childIds, backendDOMNodeId: n.backendDOMNodeId,
    }));
    // Computed frame styles, for the "colored frame around the speaking tile" signal.
    const props = ["border-top-width", "border-top-color", "outline-width", "outline-color"];
    const snap = await call("DOMSnapshot.captureSnapshot", { computedStyles: props });
    const styles = {};
    for (const doc of snap.documents) {
      doc.layout.nodeIndex.forEach((nodeIndex, i) => {
        const values = doc.layout.styles[i].map((k) => snap.strings[k]);
        const style = Object.fromEntries(props.map((p, j) => [p, values[j]]));
        if (parseFloat(style["border-top-width"]) > 0 || parseFloat(style["outline-width"]) > 0) {
          styles[doc.nodes.backendNodeId[nodeIndex]] = style;
        }
      });
    }

    const expected = await evaluate("window.meet.expected()");
    const body = { label: s.label, axNodes, classes, styles, expected };
    writeFileSync(join(outDir, `${s.label}.json`), JSON.stringify(body, null, 1) + "\n");
    console.log(`${s.label}: ${axNodes.length} AX nodes, expected ${JSON.stringify(expected)}`);
  }
} finally {
  ws.close();
  chrome.kill();
  server.close();
  await sleep(200);
  rmSync(profile, { recursive: true, force: true });
}
