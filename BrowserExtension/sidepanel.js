// The side panel: SigmaFlow in the browser, opened by the toolbar icon (3 Dec 2026, Gokul:
// "like how TwinMind is opening up"; before 1.3.0 the icon opened a popup). Paper
// Explorations, "Browser extension version 1" (Side panel / ...) and "Browser extension:
// Ask, after version 1" (Ask / Answer).
//
// Ready: on a call tab, Record this meeting? (With video or Audio only, and the site's Always
// record); a meeting or a conversation in the room; your recent recordings, each opening in
// the recordings tab; and at the foot, Ask: a question about your recordings, answered by the
// Styles page's AI model with the moments it came from, each opening its transcript there.
// Recording: the status row, the tab being filmed, and the lines as they are said, in the
// notes card's layout. The icon at the top right hides the panel; the recording goes on, and
// the toolbar icon carries a small red dot meanwhile. The gear holds the browser's settings.

let connected = false;
let rec = { type: "rec.state" };
let lines = [];
let frame = null;
let view = null;
let recent = null;
let followLines = true;
let showingSettings = false;
let tab = null;
let site = null;
let settings = { ...DEFAULTS };
let fixSpelling = false;

$("gear").innerHTML = icon("settings");
$("hide").innerHTML = icon("right-panel--close");
$("hide").onclick = () => window.close();
$("gear").onclick = () => {
  showingSettings = !showingSettings;
  draw();
};

function draw() {
  const next = !connected ? "closed" : rec.folderMissing ? "folder" : rec.kind ? "rec-" + rec.kind + (rec.tabFilm ? "-film" : "")
    : showingSettings ? "settings" : "ready";
  drawStatus();
  if (next !== view) {
    view = next;
    document.body.classList.toggle("card", next.startsWith("rec-"));
    if (next === "closed") drawClosed();
    else if (next === "folder") drawFolder();
    else if (next === "settings") drawSettings();
    else if (next === "ready") drawReady();
    else drawRecording();
  } else if (rec.kind) {
    tick();
  } else if (next === "ready") {
    drawEngine();
  }
}

function drawStatus() {
  const status = $("status");
  status.className = "status " + (connected ? "on" : "off");
  status.title = connected ? "Connected to SigmaFlow" : "SigmaFlow isn’t open";
  $("gear").classList.toggle("on", showingSettings && !rec.kind);
  $("gear").hidden = !!rec.kind;
}

function drawClosed() {
  $("body").innerHTML = `
    <div class="center">
      <div class="note">Recording and your recordings need SigmaFlow open on this Mac.</div>
      <button class="btn inverted" id="launch">Open SigmaFlow</button>
    </div>`;
  $("launch").onclick = () => tell({ type: "openApp" });
}

function drawFolder() {
  $("body").innerHTML = `<div class="center"><div class="note">SigmaFlow can’t find its folder. Open SigmaFlow to find it.</div></div>`;
}

// MARK: Ready

function drawReady() {
  $("body").innerHTML = `
    <div class="top">
      <div id="call"></div>
      <div class="section">
        <div class="eyebrow">In the room</div>
        <button class="btn wide" id="roomMeeting">${icon("microphone")}<span class="grow">Record meeting</span><span class="keys">⌃⌥M</span></button>
        <button class="btn wide" id="roomNotes">${icon("camera")}<span class="grow">Record conversation</span><span class="keys">⌃⌥N</span></button>
      </div>
    </div>
    <div class="middle" id="middle"></div>
    <form class="composer" id="composer">
      <div class="field">
        <textarea id="question" rows="1" placeholder="Ask about your meetings and conversations"></textarea>
        <button class="icon-btn send" id="send" type="submit"></button>
      </div>
      <div class="engine" id="engine"></div>
    </form>`;
  $("roomMeeting").onclick = () => ask({ type: "meeting.start", call: false });
  $("roomNotes").onclick = () => ask({ type: "notes.start" });
  setUpComposer();
  drawCall();
  drawMiddle();
  drawEngine();
}

// On a call tab: the popup's question, as it was.
function drawCall() {
  const box = $("call");
  if (!box) return;
  if (!site || !(site.room || (tab && tab.audible))) {
    box.innerHTML = "";
    return;
  }
  const always = settings.always.includes(site.host);
  box.innerHTML = `
    <div class="call">
      <div class="where">${icon("phone")}<span>${esc(site.name)}</span></div>
      <div class="question">Record this meeting?</div>
      <div class="pair">
        <button class="btn inverted" id="withVideo">${icon("video")}With video</button>
        <button class="btn" id="audioOnly">${icon("microphone")}Audio only</button>
      </div>
      <div class="always">
        <span class="grow">Always record ${esc(alwaysName(site.host))}</span>
        <button class="switch" id="always" role="switch" aria-checked="${always}"></button>
      </div>
    </div>`;
  $("withVideo").onclick = () => tell({ type: "record.call", tabId: tab.id, video: true });
  $("audioOnly").onclick = () => tell({ type: "record.call", tabId: tab.id, video: false });
  $("always").onclick = async () => {
    const list = new Set(settings.always);
    if (list.has(site.host)) list.delete(site.host); else list.add(site.host);
    settings.always = [...list];
    await setPref("always", settings.always);
    drawCall();
  };
}

function drawMiddle() {
  const middle = $("middle");
  if (!middle) return;
  if (chat.turns.length) drawThread(middle);
  else drawRecent(middle);
}

function drawRecent(middle) {
  middle.innerHTML = `
    <div class="recent-head">
      <span class="eyebrow">Recent</span>
      <button class="icon-btn" id="allRecordings" title="Your recordings">${icon("launch")}</button>
    </div>
    <div id="recentRows"></div>`;
  $("allRecordings").onclick = () => openRecordings();
  if (recent) drawRecentRows();
  loadRecent();
}

async function loadRecent() {
  const [meetings, conversations] = await Promise.all([
    ask({ type: "library.list", kind: "meetings", limit: 8 }),
    ask({ type: "library.list", kind: "conversations", limit: 8 }),
  ]);
  recent = [
    ...(meetings.items || []).map((m) => ({ ...m, kind: "meetings" })),
    ...(conversations.items || []).map((c) => ({ ...c, kind: "conversations" })),
  ].sort((a, b) => b.date - a.date).slice(0, 8);
  drawRecentRows();
}

function drawRecentRows() {
  const rows = $("recentRows");
  if (!rows) return;
  if (!recent.length) {
    rows.innerHTML = `<div class="empty">Your meetings and conversations show up here.</div>`;
    return;
  }
  rows.innerHTML = recent.map((item, i) => `
    <div class="row" data-i="${i}">
      ${icon(item.kind === "meetings" ? "microphone" : "notebook")}
      <div class="text"><span class="title">${esc(recordingTitle(item))}</span><span class="meta">${esc(recordingMeta(item))}</span></div>
      ${icon("launch", "small go")}
    </div>`).join("");
  rows.querySelectorAll(".row").forEach((row) => {
    row.onclick = () => {
      const item = recent[Number(row.dataset.i)];
      openRecordings(`#${item.kind}/${encodeURIComponent(item.rid)}`);
    };
  });
}

// MARK: Ask

// The chat stays while the browser is open (storage.session), so closing the panel keeps it.
let chat = { turns: [] };
// ask.part messages that came before ask.start's answer named their turn.
const early = new Map();

function writing() {
  return chat.turns.some((turn) => !turn.done);
}

function saveChat() {
  const turns = chat.turns.filter((t) => t.done).map(({ el, ask, ...turn }) => turn);
  chrome.storage.session?.set({ chat: { turns } }).catch(() => {});
}

function drawEngine() {
  const engine = $("engine");
  if (!engine || !rec.askEngine) return;
  engine.textContent = rec.askEngine + (rec.askOnMac ? ", on this Mac" : ", with your key");
}

function setUpComposer() {
  const box = $("question");
  const grow = () => {
    box.style.height = "auto";
    box.style.height = Math.min(box.scrollHeight, 120) + "px";
  };
  box.oninput = grow;
  box.onkeydown = (event) => {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
      event.preventDefault();
      $("composer").requestSubmit();
    }
  };
  $("composer").onsubmit = (event) => {
    event.preventDefault();
    if (writing()) stopAsking();
    else submitQuestion();
  };
  drawSend();
}

function drawSend() {
  const send = $("send");
  if (!send) return;
  const busy = writing();
  send.innerHTML = icon(busy ? "stop" : "send");
  send.title = busy ? "Stop" : "Ask";
}

async function submitQuestion() {
  const box = $("question");
  const question = box.value.trim();
  if (!question) return;
  const history = chat.turns.filter((t) => t.done && !t.error && t.a).slice(-4).map((t) => ({ q: t.q, a: withoutRefs(t.a) }));
  const turn = { q: question, a: "", moments: [], done: false };
  chat.turns.push(turn);
  box.value = "";
  box.style.height = "auto";
  drawMiddle();
  drawSend();
  const answer = await ask({ type: "ask.start", question, history }, 8000);
  if (!answer.ok) {
    turn.done = true;
    turn.error = answer.reason === "app" ? "SigmaFlow isn’t open on this Mac." : "SigmaFlow didn’t answer. Try again.";
    drawTurn(turn);
    drawSend();
    return;
  }
  turn.ask = answer.ask;
  if (early.has(turn.ask)) {
    onPart(early.get(turn.ask));
    early.delete(turn.ask);
  }
}

function stopAsking() {
  for (const turn of chat.turns) {
    if (turn.done) continue;
    if (turn.ask) ask({ type: "ask.stop", ask: turn.ask });
    turn.done = true;
    if (!turn.a) turn.error = "Stopped.";
    drawTurn(turn);
  }
  drawSend();
  saveChat();
}

function onPart(message) {
  const turn = chat.turns.find((t) => t.ask === message.ask);
  if (!turn) {
    early.set(message.ask, message);
    return;
  }
  if (turn.done) return;
  if (typeof message.text === "string") turn.a = message.text;
  if (message.done) {
    turn.done = true;
    turn.moments = message.moments || [];
    if (message.error) turn.error = message.error;
    saveChat();
    drawSend();
  }
  drawTurn(turn);
}

// [R2 12:02] marks where each fact came from; the moments under the answer say it instead.
function withoutRefs(text) {
  return String(text || "")
    .replace(/\s*[\[(][^\[\]()]*\bR\d+[^\[\]()]*[\])]/g, "")
    .replace(/\s*[\[(]\s*R?\d*[^\])]*$/, "")
    .replace(/\s+([.,;:])/g, "$1");
}

// The answer's words: paragraphs, and a list where the model wrote one.
function answerHTML(text) {
  const clean = withoutRefs(text).replace(/\*\*|__/g, "").trim();
  let html = "";
  let list = false;
  for (const raw of clean.split("\n")) {
    const line = raw.trim();
    const item = line.match(/^(?:[-*•]|\d+[.)])\s+(.*)$/);
    if (item) {
      if (!list) { html += "<ul>"; list = true; }
      html += `<li>${esc(item[1])}</li>`;
      continue;
    }
    if (list) { html += "</ul>"; list = false; }
    if (line) html += `<p>${esc(line.replace(/^#+\s*/, ""))}</p>`;
  }
  if (list) html += "</ul>";
  return html;
}

function shortDay(ms) {
  const date = new Date(ms);
  return `${date.getDate()} ${MONTHS[date.getMonth()]}`;
}

function drawThread(middle) {
  middle.innerHTML = `
    <div class="recent-head">
      <span class="eyebrow">Ask</span>
      <span class="head-tools">
        <button class="icon-btn" id="newChat" title="New chat">${icon("add")}</button>
        <button class="icon-btn" id="allRecordings" title="Your recordings">${icon("launch")}</button>
      </span>
    </div>
    <div class="thread" id="thread"></div>`;
  $("newChat").onclick = () => {
    if (writing()) stopAsking();
    chat = { turns: [] };
    saveChat();
    drawMiddle();
    $("question")?.focus();
  };
  $("allRecordings").onclick = () => openRecordings();
  const thread = $("thread");
  chat.turns.forEach((turn, i) => {
    const el = document.createElement("div");
    el.className = "turn";
    el.dataset.i = i;
    thread.append(el);
    turn.el = el;
    drawTurn(turn, true);
  });
  middle.scrollTop = middle.scrollHeight;
}

function drawTurn(turn, quiet) {
  const el = turn.el && turn.el.isConnected ? turn.el : null;
  if (!el) return drawMiddle();
  const middle = $("middle");
  const atEnd = middle && middle.scrollHeight - middle.scrollTop - middle.clientHeight < 60;
  el.innerHTML = `
    <div class="q">${esc(turn.q)}</div>
    <div class="a">
      <div class="a-text"></div>
      ${turn.moments.length ? `<div class="moments">${turn.moments.map((m, j) => `
        <div class="moment" data-j="${j}">${icon("play", "small")}<span class="t">${clock(m.t)}</span><span class="title">[ ${esc(shortDay(m.date))} ] ${esc(m.title)}</span></div>`).join("")}</div>` : ""}
      ${turn.error ? `<div class="a-error">${esc(turn.error)}</div>` : ""}
    </div>`;
  const text = el.querySelector(".a-text");
  if (turn.a) text.innerHTML = answerHTML(turn.a);
  else if (!turn.done) text.append(orbCanvas());
  else text.remove();
  el.querySelectorAll(".moment").forEach((row) => {
    row.onclick = () => {
      const m = turn.moments[Number(row.dataset.j)];
      openRecordings(`#${m.kind}/${encodeURIComponent(m.rid)}?t=${Math.floor(m.t)}`);
    };
  });
  if (!quiet && atEnd && middle) middle.scrollTop = middle.scrollHeight;
}

// MARK: Settings (the popup's, as they were)

async function offSites() {
  const { off } = await chrome.storage.local.get("off");
  return Array.isArray(off) ? off : [];
}

async function drawSettings() {
  const hosts = [...ALWAYS_SITES.map((s) => s.host), ...settings.always.filter((h) => !ALWAYS_SITES.some((s) => s.host === h))];
  const host = tab && hostOf(tab.url || "");
  const siteOn = host ? !(await offSites()).includes(host) : false;
  if (view !== "settings") return;
  const sw = (id, on) => `<button class="switch" id="${id}" role="switch" aria-checked="${!!on}"></button>`;
  $("body").innerHTML = `
    <div class="settings">
      <div class="settings-head">
        <button class="icon-btn" id="back" title="Back">${icon("arrow--left")}</button>
        <span>Settings</span>
      </div>
      <div class="setting"><span class="grow">Ask to record calls in this browser</span>${sw("askCalls", settings.askCalls)}</div>
      <div class="group">
        <div>
          <div class="eyebrow">Always record</div>
          <div class="sub">Audio starts by itself. Video needs one click on SigmaFlow.</div>
        </div>
        ${hosts.map((h, i) => `<div class="setting"><span class="grow">${esc(alwaysName(h))}</span>${sw("always" + i, settings.always.includes(h))}</div>`).join("")}
      </div>
      <div class="setting"><span class="grow">Fix my spelling as I type</span>${sw("fixSpelling", fixSpelling)}</div>
      ${host ? `<div class="setting"><span class="grow">Fix spelling and Autowrite on ${esc(host)}</span>${sw("siteSwitch", siteOn)}</div>` : ""}
      <div class="setting link" id="more"><span class="grow">More settings in SigmaFlow</span><span>→</span></div>
    </div>`;
  const redraw = () => { view = null; draw(); };
  $("back").onclick = () => { showingSettings = false; draw(); };
  $("askCalls").onclick = async () => {
    settings.askCalls = !settings.askCalls;
    await setPref("askCalls", settings.askCalls);
    redraw();
  };
  hosts.forEach((h, i) => {
    $("always" + i).onclick = async () => {
      const set = new Set(settings.always);
      if (set.has(h)) set.delete(h); else set.add(h);
      settings.always = [...set];
      await setPref("always", settings.always);
      redraw();
    };
  });
  $("fixSpelling").onclick = async () => {
    const reply = await tell({ type: "fixSpelling.set", on: !fixSpelling });
    fixSpelling = !!reply.fixSpelling;
    redraw();
  };
  if ($("siteSwitch")) {
    $("siteSwitch").onclick = async () => {
      const off = new Set(await offSites());
      if (off.has(host)) off.delete(host); else off.add(host);
      await chrome.storage.local.set({ off: [...off] });
      redraw();
    };
  }
  $("more").onclick = () => tell({ type: "openApp" });
}

// MARK: The tab in front, for the call question

async function refreshTab() {
  const [front] = await chrome.tabs.query({ active: true, currentWindow: true }).catch(() => []);
  tab = front || null;
  site = tab ? callSite(tab.url || "") : null;
  if (view === "ready") drawCall();
  else if (view === "settings") { view = null; draw(); }
}

chrome.tabs.onActivated.addListener(refreshTab);
chrome.windows.onFocusChanged.addListener(refreshTab);
chrome.tabs.onUpdated.addListener((id, info) => {
  if (tab && id === tab.id && (info.url || "audible" in info)) refreshTab();
});

// The toolbar icon, clicked while this is open, closes it (background.js).
async function watchToolbar() {
  const win = await chrome.windows.getCurrent().catch(() => null);
  if (!win) return;
  const open = () => {
    const port = chrome.runtime.connect({ name: "panel:" + win.id });
    port.onMessage.addListener((message) => {
      if (message.type === "panel.close") window.close();
    });
    port.onDisconnect.addListener(() => setTimeout(open, 300));
  };
  open();
}

// MARK: Recording: the Mac app's live notes card (UI/NotesPanel.swift)

const BLOCK_WIDTHS = [38, 52, 30, 64, 44, 58, 36, 70, 48]; // DS.Material.notesBlockWidths
const WORD_PACE = 130;                                       // DS.Motion.wordPace
let screens = [];
let rows = new Map();   // line id -> what is on screen for it
let shotRows = new Map(); // screenshot address -> its row

function drawRecording() {
  const notes = rec.kind === "notes";
  const filmed = rec.kind === "meeting" && rec.tabFilm;
  rows = new Map();
  shotRows = new Map();
  $("body").innerHTML = `
    <div class="${filmed ? "n-head-filmed" : ""}">
      <div class="n-status">
        <span class="n-glyph" id="glyph"><i></i></span>
        <span class="n-label" id="label">REC</span>
        <span class="n-clock" id="clock">${clock(rec.elapsed)}</span>
        <canvas class="n-meter" id="meter"></canvas>
        <span class="n-tools">
          ${notes ? `<button class="n-btn" id="screens" title="Screenshots">${icon("laptop")}</button>
          <button class="n-btn" id="camera" title="Camera">${icon("camera")}</button>` : ""}
          <button class="n-btn" id="pause"></button>
          <button class="n-btn" id="stop">${icon("stop")}Stop</button>
        </span>
      </div>
      ${filmed ? `<div class="n-film"><div class="thumb" id="thumb"></div><span class="site">${esc(rec.source || "")}</span></div>` : ""}
    </div>
    <div class="n-scroll" id="scroll"><div class="n-lines" id="lines"></div></div>`;
  $("pause").onclick = () => tell({ type: "record.pause" });
  $("stop").onclick = () => tell({ type: "record.stop" });
  if (notes) {
    $("screens").onclick = () => ask({ type: "notes.screens" });
    $("camera").onclick = () => ask({ type: "notes.camera" });
  }
  const scroll = $("scroll");
  scroll.onscroll = () => {
    followLines = scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 40;
  };
  followLines = true;
  startMeter();
  tick();
  drawFrame();
  drawLines();
}

// The status row: the steady dot, hollow while paused, then the time, the meter and the buttons.
function tick() {
  if (!$("clock")) return;
  $("clock").textContent = clock(rec.elapsed);
  $("glyph").classList.toggle("paused", !!rec.paused);
  $("label").textContent = rec.paused ? "PAUSED" : "REC";
  const pause = $("pause");
  pause.innerHTML = icon(rec.paused ? "play" : "pause");
  pause.title = rec.paused ? "Resume" : "Pause";
  // Faint while off, as on the card.
  if ($("screens")) $("screens").classList.toggle("dimmed", !rec.screens);
  if ($("camera")) $("camera").classList.toggle("dimmed", !rec.camera);
}

// VUMeter: six dots of 5 px, 3 px apart, the needle rising in 0.12 s and falling in 0.30 s.
let meterPosition = 0;
let meterLoop = 0;
function startMeter() {
  if (meterLoop) return;
  let last = performance.now();
  const step = (now) => {
    const canvas = $("meter");
    if (!canvas) { meterLoop = 0; return; }
    const dt = Math.min(0.1, (now - last) / 1000);
    last = now;
    const target = rec.paused ? 0 : Math.min(1, Math.max(0, rec.level || 0));
    const time = target > meterPosition ? 0.12 : 0.30;
    const delta = target - meterPosition;
    meterPosition = Math.min(1, Math.max(0, meterPosition + Math.max(-dt / time, Math.min(dt / time, delta))));
    paintMeter(canvas, meterPosition);
    meterLoop = requestAnimationFrame(step);
  };
  meterLoop = requestAnimationFrame(step);
}

function paintMeter(canvas, position) {
  const count = 6, dot = 5, gap = 3;
  const width = count * dot + (count - 1) * gap, height = dot * 2;
  const ratio = window.devicePixelRatio || 1;
  if (canvas.width !== width * ratio) {
    canvas.width = width * ratio; canvas.height = height * ratio;
    canvas.style.width = width + "px"; canvas.style.height = height + "px";
  }
  const ctx = canvas.getContext("2d");
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  ctx.clearRect(0, 0, width, height);
  const lit = Math.round(position * count);
  for (let i = 0; i < count; i++) {
    ctx.fillStyle = i < lit ? "#32d74b" : "rgba(255,255,255,.18)";
    ctx.beginPath();
    ctx.arc(i * (dot + gap) + dot / 2, height / 2, dot / 2, 0, Math.PI * 2);
    ctx.fill();
  }
}

function drawFrame() {
  const thumb = $("thumb");
  if (thumb) thumb.style.backgroundImage = frame ? `url("${frame}")` : "";
}

function wordsOf(text) {
  return String(text || "").split(/\s+/).filter(Boolean);
}

function shotImage(src, kind) {
  const img = document.createElement("img");
  img.className = `n-shot ${kind}`;
  img.alt = "";
  img.src = src;
  return img;
}

// One line: its time, the photos taken while it was said under the time, then the words.
function makeRow(line) {
  const el = document.createElement("div");
  el.className = "n-line";
  el.innerHTML = `<div class="n-time"><span class="t"></span></div><div class="n-body"></div>`;
  return { el, time: el.querySelector(".t"), timeCol: el.firstElementChild, body: el.lastElementChild,
    mode: null, words: null, shown: [], queue: [], photos: "", blocks: 0 };
}

function setPhotos(row, photos) {
  const key = (photos || []).join("|");
  if (key === row.photos) return;
  row.photos = key;
  row.timeCol.querySelectorAll(".n-shot").forEach((img) => img.remove());
  for (const src of photos || []) row.timeCol.append(shotImage(src, "photo"));
}

// The words flow in a word at a time with a blur, 130 ms apart, while the line is being said
// (WordFlowText). A line that is not being said shows its words at once and settled; words the
// engine revised are swapped in place without a sound.
function setWords(row, text, live, landing) {
  if (row.mode !== "words") {
    row.mode = "words";
    row.body.className = "n-words";
    row.body.replaceChildren();
    row.shown = [];
    row.queue = [];
    row.fresh = true;
  }
  const words = wordsOf(text);
  if (words.length < row.shown.length) {
    row.shown.splice(words.length).forEach((span) => span.remove());
  }
  row.shown.forEach((span, i) => { if (span.textContent !== words[i]) span.textContent = words[i]; });
  row.queue = words.slice(row.shown.length);
  row.paced = live || landing;
  if (!row.paced) {
    // A line drawn already said (the panel just opened) is in place and settled; the rest of
    // a line that has stopped being said drifts in quickly.
    flushWords(row, row.fresh);
  }
  row.fresh = false;
}

function addWord(row, word, settled, flush) {
  const span = document.createElement("span");
  span.textContent = word;
  if (!settled) {
    span.className = "hidden" + (flush ? " flush" : "");
    requestAnimationFrame(() => requestAnimationFrame(() => span.classList.remove("hidden")));
  }
  row.body.append(span);
  row.shown.push(span);
}

function flushWords(row, settled) {
  for (const word of row.queue) addWord(row, word, settled, true);
  row.queue = [];
}

function dripWords() {
  let grew = false;
  for (const row of rows.values()) {
    if (row.mode === "words" && row.paced && row.queue.length) {
      addWord(row, row.queue.shift(), false, false);
      grew = true;
    }
  }
  if (grew) keepNewestInView();
}
setInterval(dripWords, WORD_PACE);

// A Tamil line still being heard: the orb turning beside TRANSCRIBING TAMIL, over a grey block
// for every second or so of speech. Each block fades in; none moves after.
function setWaiting(row, length) {
  if (row.mode !== "tamil") {
    row.mode = "tamil";
    row.body.className = "n-tamil";
    row.body.replaceChildren();
    const head = document.createElement("div");
    head.className = "n-wait";
    const label = document.createElement("span");
    label.className = "eyebrow";
    label.textContent = "Transcribing Tamil";
    head.append(orbCanvas(), label);
    row.blockBox = document.createElement("div");
    row.blockBox.className = "n-blocks";
    row.body.append(head, row.blockBox);
    row.blocks = 0;
    row.shown = [];
    row.queue = [];
  }
  const count = Math.floor((length || 0) / 1.0) + 1;
  while (row.blocks < count) {
    const block = document.createElement("i");
    block.style.width = BLOCK_WIDTHS[row.blocks % BLOCK_WIDTHS.length] + "px";
    block.className = "hidden";
    requestAnimationFrame(() => requestAnimationFrame(() => block.classList.remove("hidden")));
    row.blockBox.append(block);
    row.blocks++;
  }
  while (row.blocks > count) {
    row.blockBox.lastElementChild.remove();
    row.blocks--;
  }
}

function screenRow(shot) {
  let row = shotRows.get(shot.src);
  if (!row) {
    const el = document.createElement("div");
    el.className = "n-line screen";
    el.innerHTML = `<div class="n-time"><span class="t"></span></div>`;
    el.querySelector(".t").textContent = clock(shot.t);
    el.append(shotImage(shot.src, "screen"));
    row = { el };
    shotRows.set(shot.src, row);
  }
  return row.el;
}

function drawLines() {
  const box = $("lines");
  if (!box) return;
  const seen = new Set();
  const order = [];
  const shots = [...screens].sort((a, b) => a.t - b.t);
  const firstStart = lines.length ? lines[0].t : Infinity;
  // Screenshots taken before anyone spoke come first.
  for (const shot of shots.filter((s) => s.t < firstStart)) order.push(screenRow(shot));
  lines.forEach((line, i) => {
    const key = String(line.id ?? line.t + ":" + i);
    seen.add(key);
    let row = rows.get(key);
    if (!row) { row = makeRow(line); rows.set(key, row); }
    row.time.textContent = clock(line.t);
    setPhotos(row, line.photos);
    const live = i === lines.length - 1 && !rec.paused;
    if (line.tamil === "pending") {
      setWaiting(row, line.length);
    } else {
      // A Tamil line that has just landed drips in a word at a time, like a spoken one: long
      // enough for every word at the pace, and the last one's entrance.
      if (row.mode === "tamil") row.landingUntil = Date.now() + wordsOf(line.text).length * WORD_PACE + 680;
      setWords(row, line.text, live, Date.now() < (row.landingUntil || 0));
    }
    order.push(row.el);
    // Then each screenshot on a row of its own, after the line it was taken in.
    const next = i + 1 < lines.length ? lines[i + 1].t : Infinity;
    for (const shot of shots.filter((s) => s.t >= line.t && s.t < next)) order.push(screenRow(shot));
  });
  for (const [key, row] of rows) if (!seen.has(key)) { row.el.remove(); rows.delete(key); }
  const wanted = new Set(order);
  for (const [src, row] of shotRows) if (!wanted.has(row.el)) { row.el.remove(); shotRows.delete(src); }
  // Put everything in order, moving only what is out of place.
  order.forEach((el, i) => { if (box.children[i] !== el) box.insertBefore(el, box.children[i] || null); });
  keepNewestInView();
}

function keepNewestInView() {
  const scroll = $("scroll");
  if (scroll && followLines) scroll.scrollTop = scroll.scrollHeight;
}

// MARK: Start

async function main() {
  settings = await prefs();
  const stored = await chrome.storage.session?.get("chat").catch(() => null);
  if (stored && stored.chat && Array.isArray(stored.chat.turns)) chat = { turns: stored.chat.turns };
  await refreshTab();
  const status = await tell({ type: "status" });
  connected = !!status.app;
  fixSpelling = !!status.fixSpelling;
  draw();
  watchToolbar();
  listen((message) => {
    if (message.type === "conn") {
      connected = !!message.app;
      draw();
    } else if (message.type === "rec.state") {
      const wasKind = rec.kind;
      rec = message;
      // A recording just ended: the recent list has it now (once filed).
      if (wasKind && !rec.kind) setTimeout(() => view === "ready" && !chat.turns.length && loadRecent(), 1500);
      draw();
    } else if (message.type === "rec.lines") {
      lines = message.lines || [];
      screens = message.screens || [];
      drawLines();
    } else if (message.type === "film.frame") {
      frame = message.data;
      drawFrame();
    } else if (message.type === "ask.part") {
      onPart(message);
    }
  });
}

main();
