// The toolbar popup (Paper Explorations, "Browser extension version 1", Popup / Call found,
// No call, Recording a tab, Settings, SigmaFlow not open).
//
// On a call tab it asks Record this meeting?, With video or Audio only, with the site's
// Always record switch. Anywhere else it offers a meeting or a conversation in the room.
// While anything records it shows the recording, with Pause and Stop. Under it, Your
// recordings opens the recordings tab, and the quiet footer is the old site switch: off
// means SigmaFlow never reads that site (spelling, Autowrite).

let connected = false;
let rec = { type: "rec.state" };
let frame = null;
let tab = null;
let site = null;
let fixSpelling = false;
let settings = { ...DEFAULTS };

$("panel").innerHTML = icon("open-panel--right");
$("gear").innerHTML = icon("settings");
$("back").innerHTML = icon("arrow--left");
$("folderIcon").innerHTML = icon("folder");

async function offSites() {
  const { off } = await chrome.storage.local.get("off");
  return Array.isArray(off) ? off : [];
}

// MARK: Drawing

function drawStatus() {
  const status = $("status");
  status.textContent = connected ? "Connected" : "SigmaFlow isn’t open";
  status.className = "status " + (connected ? "on" : "off");
  $("panel").hidden = !connected;
  $("goto").hidden = !connected;
}

function drawBox() {
  const box = $("box");
  if (!connected) {
    box.innerHTML = `
      <div style="display:flex;flex-direction:column;gap:12px;padding:4px">
        <div class="note">Recording and your recordings need SigmaFlow open on this Mac.</div>
        <button class="btn inverted" id="launch">Open SigmaFlow</button>
      </div>`;
    $("launch").onclick = () => tell({ type: "openApp" }).then(() => window.close());
    return;
  }
  if (rec.folderMissing) {
    box.innerHTML = `<div class="note">SigmaFlow can’t find its folder. Open SigmaFlow to find it.</div>`;
    return;
  }
  if (rec.kind) return drawRecording(box);
  if (site && (site.room || (tab && tab.audible))) return drawAsk(box);
  drawRoom(box);
}

function drawAsk(box) {
  const always = settings.always.includes(site.host);
  box.innerHTML = `
    <div class="box">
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
  $("withVideo").onclick = () => recordCall(true);
  $("audioOnly").onclick = () => recordCall(false);
  $("always").onclick = async () => {
    const list = new Set(settings.always);
    if (list.has(site.host)) list.delete(site.host); else list.add(site.host);
    settings.always = [...list];
    await setPref("always", settings.always);
    drawBox();
  };
}

function drawRoom(box) {
  box.innerHTML = `
    <div class="box room">
      <div class="eyebrow">In the room</div>
      <button class="btn wide" id="roomMeeting">${icon("microphone")}<span class="grow">Record meeting</span><span class="keys">⌃⌥M</span></button>
      <button class="btn wide" id="roomNotes">${icon("camera")}<span class="grow">Record conversation</span><span class="keys">⌃⌥N</span></button>
    </div>`;
  $("roomMeeting").onclick = () => recordRoom("meeting");
  $("roomNotes").onclick = () => recordRoom("notes");
}

function drawRecording(box) {
  const filmed = rec.kind === "meeting" && rec.tabFilm;
  box.innerHTML = `
    <div class="box">
      <div class="rec ${rec.paused ? "paused" : ""}">
        <span class="dot"></span><span class="label">REC</span>
        <span class="clock" id="clock">${clock(rec.elapsed)}</span>
        <span id="meter">${meterHTML(rec.paused ? 0 : rec.level)}</span>
      </div>
      ${filmed ? `<div class="live"><div class="thumb" id="thumb"></div><span class="name">${esc(rec.source || "")}</span></div>` : ""}
      <div class="pair">
        <button class="btn" id="pause">${icon(rec.paused ? "play" : "pause")}${rec.paused ? "Resume" : "Pause"}</button>
        <button class="btn" id="stop">${icon("stop")}Stop</button>
      </div>
    </div>`;
  drawFrame();
  $("pause").onclick = () => tell({ type: "record.pause" });
  $("stop").onclick = () => tell({ type: "record.stop" });
}

// Only the parts that move, between redraws.
function tickRecording() {
  if (!$("clock")) return drawBox();
  $("clock").textContent = clock(rec.elapsed);
  $("meter").innerHTML = meterHTML(rec.paused ? 0 : rec.level);
}

function drawFrame() {
  const thumb = $("thumb");
  if (thumb) thumb.style.backgroundImage = frame ? `url("${frame}")` : "";
}

async function drawSite() {
  const host = tab && hostOf(tab.url || "");
  const row = $("site");
  if (!connected || !host) {
    row.hidden = true;
    return;
  }
  row.hidden = false;
  const on = !(await offSites()).includes(host);
  $("siteText").textContent = `Fix spelling and Autowrite on ${host}`;
  $("siteSwitch").setAttribute("aria-checked", String(on));
  $("siteSwitch").onclick = async () => {
    const off = new Set(await offSites());
    if (off.has(host)) off.delete(host); else off.add(host);
    await chrome.storage.local.set({ off: [...off] });
    drawSite();
  };
}

function drawSettings() {
  const list = $("settingsList");
  const hosts = [...ALWAYS_SITES.map((s) => s.host), ...settings.always.filter((h) => !ALWAYS_SITES.some((s) => s.host === h))];
  const sw = (id, on) => `<button class="switch" id="${id}" role="switch" aria-checked="${!!on}"></button>`;
  list.innerHTML = `
    <div class="setting"><span class="grow">Ask to record calls in this browser</span>${sw("askCalls", settings.askCalls)}</div>
    <div class="group">
      <div>
        <div class="eyebrow">Always record</div>
        <div class="sub">Audio starts by itself. Video needs one click on SigmaFlow.</div>
      </div>
      ${hosts.map((h, i) => `<div class="setting"><span class="grow">${esc(alwaysName(h))}</span>${sw("always" + i, settings.always.includes(h))}</div>`).join("")}
    </div>
    <div class="setting"><span class="grow">Open the side panel when recording starts</span>${sw("openPanel", settings.openPanel)}</div>
    ${connected ? `<div class="setting"><span class="grow">Fix my spelling as I type</span>${sw("fixSpelling", fixSpelling)}</div>` : ""}
    <div class="setting link" id="more"><span class="grow">More settings in SigmaFlow</span><span>→</span></div>`;
  $("askCalls").onclick = async () => {
    settings.askCalls = !settings.askCalls;
    await setPref("askCalls", settings.askCalls);
    drawSettings();
  };
  hosts.forEach((h, i) => {
    $("always" + i).onclick = async () => {
      const set = new Set(settings.always);
      if (set.has(h)) set.delete(h); else set.add(h);
      settings.always = [...set];
      await setPref("always", settings.always);
      drawSettings();
    };
  });
  $("openPanel").onclick = async () => {
    settings.openPanel = !settings.openPanel;
    await setPref("openPanel", settings.openPanel);
    drawSettings();
  };
  if ($("fixSpelling")) {
    $("fixSpelling").onclick = async () => {
      const reply = await tell({ type: "fixSpelling.set", on: !fixSpelling });
      fixSpelling = !!reply.fixSpelling;
      drawSettings();
    };
  }
  $("more").onclick = () => tell({ type: "openApp" }).then(() => window.close());
}

function showSettings(show) {
  $("main").hidden = show;
  $("settings").hidden = !show;
  if (show) drawSettings();
}

// MARK: Doing

function openPanel() {
  if (!tab) return;
  // Must run inside the click: Chrome opens the side panel only for a user's gesture.
  chrome.sidePanel.open({ tabId: tab.id }).catch(() => {});
}

function recordCall(video) {
  if (!tab) return;
  tell({ type: "record.call", tabId: tab.id, video });
  if (settings.openPanel) openPanel();
}

function recordRoom(kind) {
  ask({ type: kind === "meeting" ? "meeting.start" : "notes.start", call: false });
  if (settings.openPanel) openPanel();
}

$("panel").onclick = () => {
  openPanel();
  window.close();
};
$("gear").onclick = () => showSettings(true);
$("back").onclick = () => showSettings(false);
$("recordings").onclick = () => openRecordings().then(() => window.close());

// MARK: Start

async function main() {
  const [front] = await chrome.tabs.query({ active: true, currentWindow: true });
  tab = front || null;
  site = tab ? callSite(tab.url || "") : null;
  settings = await prefs();
  const status = await tell({ type: "status" });
  fixSpelling = !!status.fixSpelling;
  connected = !!status.app;
  drawStatus();
  drawBox();
  drawSite();
  let lastKind = rec.kind;
  let lastPaused = rec.paused;
  let lastFilm = rec.tabFilm;
  let lastFolder = rec.folderMissing;
  listen((message) => {
    if (message.type === "conn") {
      if (connected !== !!message.app) {
        connected = !!message.app;
        drawStatus();
        drawBox();
        drawSite();
      }
    } else if (message.type === "rec.state") {
      rec = message;
      const changed = rec.kind !== lastKind || rec.paused !== lastPaused || rec.tabFilm !== lastFilm || rec.folderMissing !== lastFolder;
      lastKind = rec.kind;
      lastPaused = rec.paused;
      lastFilm = rec.tabFilm;
      lastFolder = rec.folderMissing;
      if (changed) drawBox();
      else if (rec.kind) tickRecording();
    } else if (message.type === "film.frame") {
      frame = message.data;
      drawFrame();
    }
  });
}

main();
