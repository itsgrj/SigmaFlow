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

// MARK: Recording

function drawRecording() {
  const notes = rec.kind === "notes";
  const filmed = rec.kind === "meeting" && rec.tabFilm;
  $("body").innerHTML = `
    <div class="head">
      <div class="rec ${rec.paused ? "paused" : ""}" id="recRow">
        <span class="dot"></span><span class="label">REC</span>
        <span class="clock" id="clock">${clock(rec.elapsed)}</span>
        <span id="meter">${meterHTML(rec.paused ? 0 : rec.level)}</span>
        <span class="tools">
          ${notes ? `<button class="btn compact square ${rec.screens ? "on" : "off"}" id="screens" title="Screenshots">${icon("laptop")}</button>
          <button class="btn compact square ${rec.camera ? "on" : "off"}" id="camera" title="Camera">${icon("camera")}</button>` : ""}
          <button class="btn compact square" id="pause" title="${rec.paused ? "Resume" : "Pause"}">${icon(rec.paused ? "play" : "pause")}</button>
          <button class="btn compact" id="stop">${icon("stop")}Stop</button>
        </span>
      </div>
      ${filmed ? `<div class="live"><div class="thumb" id="thumb"></div><span class="site">${esc(rec.source || "")}</span></div>` : ""}
    </div>
    <div class="scroll" id="scroll"><div class="lines" id="lines"></div></div>`;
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
  drawFrame();
  drawLines();
}

function tick() {
  if (!$("clock")) return;
  $("clock").textContent = clock(rec.elapsed);
  $("meter").innerHTML = meterHTML(rec.paused ? 0 : rec.level);
  $("recRow").classList.toggle("paused", !!rec.paused);
  const pause = $("pause");
  if (pause) {
    pause.innerHTML = icon(rec.paused ? "play" : "pause");
    pause.title = rec.paused ? "Resume" : "Pause";
  }
  if ($("screens")) $("screens").className = `btn compact square ${rec.screens ? "on" : "off"}`;
  if ($("camera")) $("camera").className = `btn compact square ${rec.camera ? "on" : "off"}`;
}

function drawFrame() {
  const thumb = $("thumb");
  if (thumb) thumb.style.backgroundImage = frame ? `url("${frame}")` : "";
}

function lineWords(line) {
  if (line.tamil === "pending") {
    const count = Math.max(1, Math.min(40, line.length || 1));
    return `<span class="blocks">${"<i></i>".repeat(count)}</span>`;
  }
  return esc(line.text);
}

function drawLines() {
  const box = $("lines");
  if (!box) return;
  box.innerHTML = lines.map((line, i) => `
    <div class="line ${i === lines.length - 1 ? "speaking" : ""}">
      <div class="t">${clock(line.t)}${line.photos ? `<div class="shots">${line.photos.map((p) => `<img src="${esc(p)}" alt="">`).join("")}</div>` : ""}</div>
      <div class="words">${lineWords(line)}</div>
    </div>`).join("");
  if (followLines) {
    const scroll = $("scroll");
    scroll.scrollTop = scroll.scrollHeight;
  }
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
      drawLines();
    } else if (message.type === "film.frame") {
      frame = message.data;
      drawFrame();
    }
  });
}

main();
