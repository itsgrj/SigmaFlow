// The side panel (Paper Explorations, "Browser extension version 1", Side panel / No call /
// Ready, Call tab / Recording, Hidden while recording, In the room / Recording conversation).
//
// Ready: a meeting or a conversation in the room, and your recent recordings, each opening
// in the recordings tab. Recording: the status row, the tab being filmed, and the lines as
// they are said, in the notes card's layout. The icon at the top right hides the panel; the
// recording goes on, and the toolbar icon carries a small red dot meanwhile.

let connected = false;
let rec = { type: "rec.state" };
let lines = [];
let frame = null;
let view = null;
let recent = null;
let followLines = true;

$("hide").innerHTML = icon("right-panel--close");
$("hide").onclick = () => window.close();

function draw() {
  const next = !connected ? "closed" : rec.folderMissing ? "folder" : rec.kind ? "rec-" + rec.kind + (rec.tabFilm ? "-film" : "") : "ready";
  if (next !== view) {
    view = next;
    document.body.classList.toggle("card", next.startsWith("rec-"));
    if (next === "closed") drawClosed();
    else if (next === "folder") drawFolder();
    else if (next === "ready") drawReady();
    else drawRecording();
  } else if (rec.kind) {
    tick();
  }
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
    <div class="section">
      <div class="eyebrow">In the room</div>
      <button class="btn wide" id="roomMeeting">${icon("microphone")}<span class="grow">Record meeting</span><span class="keys">⌃⌥M</span></button>
      <button class="btn wide" id="roomNotes">${icon("camera")}<span class="grow">Record conversation</span><span class="keys">⌃⌥N</span></button>
    </div>
    <div class="recent">
      <div class="recent-head">
        <span class="eyebrow">Recent</span>
        <button class="icon-btn" id="allRecordings" title="Your recordings">${icon("launch")}</button>
      </div>
      <div id="recentRows"></div>
    </div>`;
  $("roomMeeting").onclick = () => ask({ type: "meeting.start", call: false });
  $("roomNotes").onclick = () => ask({ type: "notes.start" });
  $("allRecordings").onclick = () => openRecordings();
  loadRecent();
}

async function loadRecent() {
  const [meetings, conversations] = await Promise.all([
    ask({ type: "library.list", kind: "meetings", limit: 6 }),
    ask({ type: "library.list", kind: "conversations", limit: 6 }),
  ]);
  const items = [
    ...(meetings.items || []).map((m) => ({ ...m, kind: "meetings" })),
    ...(conversations.items || []).map((c) => ({ ...c, kind: "conversations" })),
  ].sort((a, b) => b.date - a.date).slice(0, 6);
  recent = items;
  const rows = $("recentRows");
  if (!rows) return;
  if (!items.length) {
    rows.innerHTML = "";
    return;
  }
  rows.innerHTML = items.map((item, i) => `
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
  const status = await tell({ type: "status" });
  connected = !!status.app;
  draw();
  listen((message) => {
    if (message.type === "conn") {
      connected = !!message.app;
      draw();
    } else if (message.type === "rec.state") {
      const wasKind = rec.kind;
      rec = message;
      // A recording just ended: the recent list has it now (once filed).
      if (wasKind && !rec.kind) setTimeout(() => view === "ready" && loadRecent(), 1500);
      draw();
    } else if (message.type === "rec.lines") {
      lines = message.lines || [];
      screens = message.screens || [];
      drawLines();
    } else if (message.type === "film.frame") {
      frame = message.data;
      drawFrame();
    }
  });
}

main();
