// SigmaFlow's extension, the background half (docs/mockups/browser-extension.html).
//
// One native port to SigmaFlow on this Mac, through the small helper the browser starts
// (com.grj.sigmaflow, Contents/MacOS/sigmaflow-browser in the app). SigmaFlow asks, this
// answers from the tab in front:
//
//   field.watch  the box it just typed into: remembered under a token, and its text
//   field.read   that box's text now
//   field.forget the learner has stopped watching
//   page.read    the page's words, for Autowrite, while its key is held
//   settings     whether to fix spelling as you type, and this browser's name
//   reload       SigmaFlow brought a newer copy of this extension
//
// And the page asks, through this, one thing (docs/mockups/browser-autocorrect.html):
//
//   spell.check  the word just typed and the words before it; SigmaFlow answers spell.fix
//   spell.kept   a fix taken back with Delete, so SigmaFlow keeps the word
//
// Every answer goes back down the same port and nowhere else. A site switched off in the
// toolbar card (pick 07) answers nothing and asks nothing.
//
// Since 1.2.0 (30 Nov 2026, Paper Explorations, "Browser extension version 1") it also
// records. Since 1.3.0 everything is in the side panel, which the toolbar icon opens (there
// is no popup): on a call tab it asks With video or Audio only, and SigmaFlow records the
// meeting as it would from the app. With video, this tab's picture comes from Chrome's tab
// capture (offscreen.html), sent to SigmaFlow in pieces. The side panel and the
// recordings tab ask SigmaFlow through here (app.ask) and hear its status (rec.state,
// rec.lines, and Ask's answers as ask.part) through their "ui" ports. SigmaFlow asks one
// more thing:
//
//   call.which  a call started in this browser: its site, whether to record it at once
//               (Always record), and whether to ask at all

// callSite() and the rest the pages share.
importScripts("icons.js", "ui.js");

const HOST = "com.grj.sigmaflow";

let port = null;
let appConnected = false;
// From SigmaFlow's `settings`: off until it says, so nothing is sent before it has.
let fixSpelling = false;
let browserName = "";
// spell.check id -> its answer's resolve.
const spellAsked = new Map();
let spellCount = 0;
const spellWait = 400;
// token -> { tabId, frameId } for the box each watch began on.
const watched = new Map();

function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (error) {
    port = null;
    return;
  }
  port.onMessage.addListener(onMessage);
  port.onDisconnect.addListener(() => {
    port = null;
    appConnected = false;
    fixSpelling = false;
    void chrome.runtime.lastError;
  });
}

function send(message) {
  if (port) port.postMessage(message);
}

async function onMessage(message) {
  if (!message || typeof message !== "object") return;
  if (message.id && uiAsked.has(message.id)) {
    const resolve = uiAsked.get(message.id);
    uiAsked.delete(message.id);
    resolve(message);
    return;
  }
  if (message.type === "status") {
    // From the helper: whether SigmaFlow itself is running and listening.
    appConnected = !!message.app;
    if (appConnected) send({ type: "hello", version: chrome.runtime.getManifest().version });
    else {
      fixSpelling = false;
      recState = { type: "rec.state" };
      showRecording();
    }
    toUI({ type: "conn", app: appConnected });
    return;
  }
  if (message.type === "rec.state") {
    recState = message;
    toUI(message);
    showRecording();
    // The meeting ended some other way (the call ended, Stop in SigmaFlow): so does the film.
    if (filming && message.kind !== "meeting") stopFilm();
    return;
  }
  if (message.type === "rec.lines") {
    recLines = message;
    toUI(message);
    return;
  }
  if (message.type === "ask.part") {
    // An answer to the side panel's Ask, growing; the panel that asked keeps it.
    toUI(message);
    return;
  }
  if (message.type === "settings") {
    fixSpelling = !!message.fixSpelling;
    browserName = typeof message.browser === "string" ? message.browser : "";
    return;
  }
  if (message.type === "spell.fix") {
    const resolve = spellAsked.get(message.id);
    spellAsked.delete(message.id);
    if (resolve) resolve(typeof message.fix === "string" ? message.fix : null);
    return;
  }
  if (message.type === "reload") {
    chrome.runtime.reload();
    return;
  }
  const id = message.id;
  try {
    switch (message.type) {
      case "field.watch":
        send({ id, ...(await watchField(message.token || id)) });
        break;
      case "field.read":
        send({ id, ...(await readField(message.token)) });
        break;
      case "field.forget":
        forgetField(message.token);
        break;
      case "page.read":
        send({ id, ...(await readPage()) });
        break;
      case "call.which":
        send({ id, ...(await whichCall()) });
        break;
      default:
        if (id) send({ id, ok: false, reason: "unknown" });
    }
  } catch (error) {
    if (id) send({ id, ok: false, reason: String(error && error.message || error) });
  }
}

// MARK: The tab and the site

async function frontTab() {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  return tab || null;
}

function hostOf(url) {
  try {
    const parsed = new URL(url);
    return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.hostname : null;
  } catch {
    return null;
  }
}

async function offSites() {
  const { off } = await chrome.storage.local.get("off");
  return Array.isArray(off) ? off : [];
}

async function isOff(host) {
  return (await offSites()).includes(host);
}

// Runs one of content.js's functions in the frames of `target`. A tab opened before the
// extension arrived has no content.js yet; it is put in, once, and asked again.
async function call(target, name, args) {
  const run = () => chrome.scripting.executeScript({
    target,
    func: (name, args) => globalThis.sigmaflow ? { value: globalThis.sigmaflow[name](...args) } : { missing: true },
    args: [name, args],
  });
  let results = await run();
  if (results.some((r) => r.result && r.result.missing)) {
    await chrome.scripting.executeScript({ target, files: ["content.js"] });
    results = await run();
  }
  return results.map((r) => ({ frameId: r.frameId, value: r.result ? r.result.value : null }));
}

// MARK: The box SigmaFlow typed into

async function watchField(token) {
  const tab = await frontTab();
  const host = tab && hostOf(tab.url);
  if (!host) return { ok: false, reason: "no-site" };
  if (await isOff(host)) return { ok: false, reason: "off" };
  const results = await call({ tabId: tab.id, allFrames: true }, "watch", [token]);
  const hit = results.find((r) => r.value);
  if (!hit) return { ok: false, reason: "no-box" };
  watched.set(token, { tabId: tab.id, frameId: hit.frameId });
  return { ok: true, host, text: hit.value.text };
}

async function readField(token) {
  const entry = watched.get(token);
  if (!entry) return { ok: false, reason: "gone" };
  try {
    const [result] = await call({ tabId: entry.tabId, frameIds: [entry.frameId] }, "read", [token]);
    if (!result || !result.value) {
      watched.delete(token);
      return { ok: false, reason: "gone" };
    }
    return { ok: true, text: result.value.text };
  } catch {
    // The tab closed or went to another page.
    watched.delete(token);
    return { ok: false, reason: "gone" };
  }
}

function forgetField(token) {
  const entry = watched.get(token);
  watched.delete(token);
  if (entry) {
    call({ tabId: entry.tabId, frameIds: [entry.frameId] }, "forget", [token]).catch(() => {});
  }
}

// MARK: The page, for Autowrite

const pageLongest = 400_000;
const frameShortest = 200;

async function readPage() {
  const tab = await frontTab();
  const host = tab && hostOf(tab.url);
  if (!host) return { ok: false, reason: "no-site" };
  if (await isOff(host)) return { ok: false, reason: "off" };
  const results = await call({ tabId: tab.id, allFrames: true }, "page", []);
  const top = results.find((r) => r.frameId === 0 && r.value);
  // The top frame first, then any frame with real text of its own (a mail body, an
  // embedded conversation), skipping what the top frame already holds.
  const pieces = [];
  if (top && top.value.text) pieces.push(top.value.text);
  for (const r of results) {
    if (r.frameId === 0 || !r.value || r.value.text.length < frameShortest) continue;
    if (pieces.some((piece) => piece.includes(r.value.text))) continue;
    pieces.push(r.value.text);
  }
  const text = pieces.join("\n\n").slice(0, pageLongest);
  if (!text) return { ok: false, reason: "empty" };
  return { ok: true, host, title: (top && top.value.title) || tab.title || "", text };
}

// MARK: Fixing spelling as you type

// Sites with editors of their own, where a word put in from outside goes wrong: Google Docs,
// Sheets and Slides (their own autocorrect too), Figma, and code editors.
const noFixHosts = [
  "docs.google.com", "figma.com", "vscode.dev", "github.dev", "codesandbox.io", "stackblitz.com",
  "replit.com", "codepen.io", "colab.research.google.com",
];

function isNoFixHost(host) {
  return noFixHosts.some((h) => host === h || host.endsWith("." + h));
}

async function spellCheck(message, sender) {
  if (!port || !appConnected || !fixSpelling) return {};
  const host = sender.tab && hostOf(sender.tab.url || "");
  if (!host || isNoFixHost(host) || await isOff(host)) return {};
  const word = String(message.word || "").slice(0, 40);
  const text = String(message.text || "").slice(-200);
  if (!word) return {};
  const id = `spell-${++spellCount}`;
  const fix = await new Promise((resolve) => {
    spellAsked.set(id, resolve);
    send({ type: "spell.check", id, word, text });
    setTimeout(() => {
      if (spellAsked.delete(id)) resolve(null);
    }, spellWait);
  });
  return fix ? { fix } : {};
}

async function spellKept(message, sender) {
  if (!port || !appConnected || !fixSpelling) return;
  const host = sender.tab && hostOf(sender.tab.url || "");
  if (!host || await isOff(host)) return;
  const word = String(message.word || "").slice(0, 40);
  if (word) send({ type: "spell.kept", word });
}

// MARK: The toolbar card

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!message || sender.id !== chrome.runtime.id) return false;
  if (message.type === "spell.check") {
    spellCheck(message, sender).then(reply, () => reply({}));
    return true;
  }
  if (message.type === "spell.kept") {
    spellKept(message, sender).catch(() => {});
    reply({});
    return false;
  }
  if (message.type === "status") {
    connect();
    reply({ app: appConnected, fixSpelling, browser: browserName });
    return false;
  }
  if (message.type === "fixSpelling.set") {
    // The toolbar card's switch (pick 06): the same setting as SigmaFlow's Settings.
    if (port && appConnected) {
      fixSpelling = !!message.on;
      send({ type: "settings.set", fixSpelling });
    }
    reply({ fixSpelling });
    return false;
  }
  if (message.type === "openApp") {
    connect();
    // SigmaFlow running: its window comes forward. Not running: the helper starts it.
    send({ type: appConnected ? "openApp" : "launch" });
    reply({ sent: !!port });
    return false;
  }
  return false;
});

// MARK: Recording (1.2.0)

let recState = { type: "rec.state" };
let recLines = { type: "rec.lines", lines: [] };
let lastFrame = null;
const uiPorts = new Set();
// Questions from the extension's pages to SigmaFlow: id -> resolve.
const uiAsked = new Map();
let uiCount = 0;

function toUI(message) {
  for (const port of uiPorts) {
    try { port.postMessage(message); } catch {}
  }
}

function askApp(msg, wait = 6000) {
  if (!port || !appConnected) return Promise.resolve({ ok: false, reason: "app" });
  const id = `ui-${++uiCount}`;
  return new Promise((resolve) => {
    uiAsked.set(id, resolve);
    send({ ...msg, id });
    setTimeout(() => {
      if (uiAsked.delete(id)) resolve({ ok: false, reason: "no-answer" });
    }, wait);
  });
}

// A call started in this browser (SigmaFlow's CallWatcher heard it take the microphone).
async function whichCall() {
  const { always = [], askCalls = true } = await chrome.storage.local.get(["always", "askCalls"]);
  const tabs = await chrome.tabs.query({});
  const sites = tabs.map((tab) => ({ tab, site: callSite(tab.url || "") })).filter((t) => t.site);
  const pick = sites.find((t) => t.site.room && t.tab.audible) || sites.find((t) => t.site.room) || sites.find((t) => t.tab.audible);
  if (!pick) return { ok: true, ask: askCalls, always: false };
  return { ok: true, ask: askCalls, site: pick.site.name, host: pick.site.host, always: always.includes(pick.site.host) };
}

// MARK: The toolbar icon while recording: a small red dot (Paper, "Hidden while recording")

let iconImages = null;

async function plainIcons() {
  if (iconImages) return iconImages;
  const images = {};
  for (const size of [16, 32]) {
    const blob = await (await fetch(chrome.runtime.getURL(`icons/${size}.png`))).blob();
    images[size] = await createImageBitmap(blob);
  }
  iconImages = images;
  return images;
}

let showingDot = null;

async function showRecording() {
  const recording = !!recState.kind;
  if (showingDot === recording) return;
  showingDot = recording;
  if (!recording) {
    chrome.action.setIcon({ path: { 16: "icons/16.png", 32: "icons/32.png" } }).catch(() => {});
    return;
  }
  try {
    const images = await plainIcons();
    const imageData = {};
    for (const size of [16, 32]) {
      const canvas = new OffscreenCanvas(size, size);
      const g = canvas.getContext("2d");
      g.drawImage(images[size], 0, 0, size, size);
      const r = size * 0.19;
      g.beginPath();
      g.arc(size - r - size * 0.02, r + size * 0.02, r, 0, Math.PI * 2);
      g.fillStyle = "#e5484d";
      g.fill();
      imageData[size] = g.getImageData(0, 0, size, size);
    }
    await chrome.action.setIcon({ imageData });
  } catch {}
}

// MARK: Filming the call's tab (offscreen.html)

let filming = false;
let filmPort = null;

async function ensureOffscreen() {
  const has = chrome.offscreen.hasDocument ? await chrome.offscreen.hasDocument() : false;
  if (has) return;
  await chrome.offscreen.createDocument({
    url: "offscreen.html",
    reasons: ["USER_MEDIA"],
    justification: "Films the call's tab while SigmaFlow records the meeting.",
  });
}

async function startFilm(streamId, size) {
  await ensureOffscreen();
  filming = true;
  lastFrame = null;
  chrome.runtime.sendMessage({ target: "offscreen", type: "film.start", streamId, size }).catch(() => {});
}

// The size to film a tab at: twice its page size, so it is as sharp as a Retina screen shows
// it (on a plain screen, sharper than shown), at most 4K, in even numbers as encoders want.
function filmSize(tab) {
  if (!tab || !tab.width || !tab.height) return null;
  const scale = Math.min(2, 3840 / tab.width, 2160 / tab.height);
  const even = (n) => Math.max(2, Math.floor(n * scale) & ~1);
  return { width: even(tab.width), height: even(tab.height) };
}

function stopFilm() {
  if (!filming) return;
  filming = false;
  chrome.runtime.sendMessage({ target: "offscreen", type: "film.stop" }).catch(() => {});
}

function pauseFilm(paused) {
  if (filming) chrome.runtime.sendMessage({ target: "offscreen", type: "film.pause", paused }).catch(() => {});
}

function onFilm(message) {
  switch (message.type) {
    case "begin":
      send({ type: "film.begin", at: message.at });
      break;
    case "chunk":
      send({ type: "film.chunk", data: message.data });
      break;
    case "still":
      send({ type: "film.still", t: message.t, data: message.data });
      break;
    case "frame":
      lastFrame = { type: "film.frame", data: message.data };
      toUI(lastFrame);
      break;
    case "end":
      send({ type: "film.end" });
      filming = false;
      lastFrame = null;
      toUI({ type: "film.frame", data: null });
      chrome.offscreen.closeDocument().catch(() => {});
      break;
    case "unsupported":
      send({ type: "film.end" });
      filming = false;
      break;
  }
}

// MARK: The toolbar icon opens the side panel (3 Dec 2026, Gokul: like TwinMind's)
//
// There is no popup any more: a click opens SigmaFlow's side panel in that window, and a
// click while it is open closes it. Opened here rather than by Chrome's openPanelOnActionClick
// because this click is what lets the extension film the tab (tab capture needs the
// extension invoked on that page; a click inside the side panel alone doesn't count).

const panels = new Map(); // windowId -> the side panel's port in that window

chrome.sidePanel?.setPanelBehavior?.({ openPanelOnActionClick: false }).catch(() => {});

chrome.action.onClicked.addListener((tab) => {
  const open = panels.get(tab.windowId);
  if (open) {
    try { open.postMessage({ type: "panel.close" }); } catch {}
    panels.delete(tab.windowId);
    return;
  }
  // Inside the click, with nothing awaited first: Chrome opens a side panel only then.
  chrome.sidePanel.open({ windowId: tab.windowId }).catch(() => {});
});

chrome.runtime.onConnect.addListener((p) => {
  if (p.name.startsWith("panel:")) {
    const windowId = Number(p.name.slice(6));
    panels.set(windowId, p);
    p.onDisconnect.addListener(() => {
      if (panels.get(windowId) === p) panels.delete(windowId);
    });
    return;
  }
  if (p.name === "ui") {
    uiPorts.add(p);
    p.onDisconnect.addListener(() => uiPorts.delete(p));
    connect();
    p.postMessage({ type: "conn", app: appConnected });
    p.postMessage(recState);
    p.postMessage(recLines);
    if (lastFrame) p.postMessage(lastFrame);
  } else if (p.name === "film") {
    filmPort = p;
    p.onMessage.addListener(onFilm);
    p.onDisconnect.addListener(() => {
      if (filmPort === p) filmPort = null;
    });
  }
});

// Record the meeting on a call tab: the side panel's With video or Audio only. `streamId` is
// the tab's picture from Chrome's tab capture.
async function recordCall({ tabId, video, streamId }) {
  const tab = await chrome.tabs.get(tabId).catch(() => null);
  const site = tab ? callSite(tab.url || "") : null;
  // Allowed on a tab the toolbar icon was clicked on (the side panel opened there); on any
  // other tab Chrome refuses, and SigmaFlow films the call's window instead.
  if (video && !streamId) {
    try { streamId = await chrome.tabCapture.getMediaStreamId({ targetTabId: tabId }); } catch { streamId = null; }
  }
  const tabFilm = !!(video && streamId);
  const answer = await askApp({ type: "meeting.start", site: site ? site.name : null, video: !!video, tabFilm, call: true });
  if (answer.ok && tabFilm) await startFilm(streamId, filmSize(tab));
  return answer;
}

async function stopRecording() {
  if (recState.kind === "meeting") {
    stopFilm();
    return askApp({ type: "meeting.stop" });
  }
  if (recState.kind === "notes") return askApp({ type: "notes.stop" });
  return { ok: true };
}

async function pauseRecording() {
  if (recState.kind === "meeting") {
    pauseFilm(!recState.paused);
    return askApp({ type: "meeting.pause" });
  }
  if (recState.kind === "notes") return askApp({ type: "notes.pause" });
  return { ok: true };
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (!message || sender.id !== chrome.runtime.id || message.target === "offscreen") return false;
  switch (message.type) {
    case "app.ask":
      connect();
      askApp(message.msg || {}, message.wait || 6000).then(reply);
      return true;
    case "record.call":
      recordCall(message).then(reply, () => reply({ ok: false }));
      return true;
    case "record.stop":
      stopRecording().then(reply, () => reply({ ok: false }));
      return true;
    case "record.pause":
      pauseRecording().then(reply, () => reply({ ok: false }));
      return true;
    default:
      return false;
  }
});

// MARK: Staying connected

// Tabs open before the extension arrived get content.js now rather than at their next load.
chrome.runtime.onInstalled.addListener(async () => {
  const tabs = await chrome.tabs.query({});
  for (const tab of tabs) {
    if (!hostOf(tab.url || "")) continue;
    chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, files: ["content.js"] }).catch(() => {});
  }
});

chrome.runtime.onStartup.addListener(connect);
// The open port keeps this worker alive. Should the helper ever be missing (SigmaFlow
// moved or deleted), the alarm tries again each minute instead of spinning.
chrome.alarms?.create("reconnect", { periodInMinutes: 1 });
chrome.alarms?.onAlarm.addListener(connect);
connect();
