// The recordings tab (Paper Explorations, "Browser extension version 1", Recordings tab /
// Meetings, Transcript playing, Dictations). SigmaFlow's Meetings, Conversations and
// Dictations, read from the SigmaFlow folder on this Mac, in a browser tab: lists, exact-word
// search, and a transcript that plays, the line being heard filled. Read only: renaming,
// deleting and transcribing again stay in the app.
//
// Addresses: #meetings, #conversations, #dictations, and #meetings/<recording> for a
// transcript (optionally ?t=<seconds> to start there).

const KINDS = {
  meetings: {
    title: "Meetings", noun: "meeting", icon: "microphone",
    subtitle: "Record a meeting and get the transcript the moment it ends.",
    record: { label: "Record meeting", icon: "microphone", keys: "⌃⌥M", ask: { type: "meeting.start", call: false } },
    page: "meetings",
  },
  conversations: {
    title: "Conversations", noun: "conversation", icon: "notebook",
    subtitle: "SigmaFlow writes down a conversation in the room as it happens.",
    record: { label: "Record conversation", icon: "camera", keys: "⌃⌥N", ask: { type: "notes.start" } },
    page: "conversations",
  },
  dictations: {
    title: "Dictations", noun: "dictation", icon: "text--align--left",
    subtitle: "Everything you’ve dictated, newest first.",
    page: "transcriptions",
  },
};

let connected = false;
let route = { kind: "meetings", rid: null, t: null };
let searchTimer = null;
let player = null;

function parseRoute() {
  const hash = decodeURIComponent(location.hash.slice(1));
  const [path, query] = hash.split("?");
  const slash = path.indexOf("/");
  const kind = slash < 0 ? path : path.slice(0, slash);
  const rid = slash < 0 ? null : path.slice(slash + 1);
  const t = query && query.startsWith("t=") ? Number(query.slice(2)) : null;
  return { kind: KINDS[kind] ? kind : "meetings", rid: rid || null, t };
}

function go(kind, rid = null, t = null) {
  let hash = "#" + kind;
  if (rid) hash += "/" + encodeURIComponent(rid);
  if (t != null) hash += "?t=" + Math.floor(t);
  if (location.hash === hash) render();
  else location.hash = hash;
}

function drawNav() {
  $("nav").innerHTML = Object.entries(KINDS).map(([kind, k]) =>
    `<div class="nav-item ${route.kind === kind ? "on" : ""}" data-kind="${kind}">${icon(k.icon)}<span>${k.title}</span></div>`).join("");
  $("nav").querySelectorAll(".nav-item").forEach((item) => { item.onclick = () => go(item.dataset.kind); });
}

$("openApp").onclick = () => tell({ type: "openApp" });

function stopPlayer() {
  if (player) {
    player.pause();
    player.removeAttribute("src");
    player.load();
  }
  player = null;
}

async function render() {
  route = parseRoute();
  drawNav();
  stopPlayer();
  $("openApp").onclick = () => ask({ type: "openApp", page: KINDS[route.kind].page }).then(() => {});
  if (!connected) return drawClosed();
  if (route.kind === "dictations") return drawDictations();
  if (route.rid) return drawTranscript();
  return drawList();
}

function drawClosed() {
  $("content").innerHTML = `
    <div class="page-head"><div><h1>${KINDS[route.kind].title}</h1>
      <div class="sub">Your recordings need SigmaFlow open on this Mac.</div></div></div>
    <div><button class="btn inverted" id="launch">Open SigmaFlow</button></div>`;
  $("launch").onclick = () => tell({ type: "openApp" });
}

function head(k, withRecord = true) {
  const record = withRecord && k.record ? `
    <div class="actions">
      <button class="btn" id="record">${icon(k.record.icon)}${k.record.label}</button>
      <div class="press">Press <span class="chip">${k.record.keys}</span></div>
    </div>` : "";
  return `<div class="page-head"><div><h1>${k.title}</h1><div class="sub">${esc(k.subtitle)}</div></div>${record}</div>`;
}

function pathBar(parts) {
  return `<div class="pathbar">${parts.map(esc).join(" › ")}</div>`;
}

// MARK: Meetings and Conversations

async function drawList() {
  const kind = route.kind;
  const k = KINDS[kind];
  $("content").innerHTML = `
    ${head(k)}
    <div class="toolbar">
      <label class="search">${icon("search")}<input id="q" placeholder="Search ${k.title.toLowerCase()}" autocomplete="off"></label>
      <span class="count" id="count"></span>
    </div>
    <div class="card fill"><div class="scroller" id="rows"></div>${pathBar(["Home", "SigmaFlow", k.title])}</div>`;
  $("record").onclick = () => ask(k.record.ask);
  $("q").oninput = () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => drawRows(kind, $("q").value.trim()), 250);
  };
  drawRows(kind, "");
}

async function drawRows(kind, query) {
  const k = KINDS[kind];
  const answer = query
    ? await ask({ type: "library.search", kind, query })
    : await ask({ type: "library.list", kind });
  if (route.kind !== kind || route.rid) return;
  const rows = $("rows");
  if (!answer.ok) {
    rows.innerHTML = `<div class="empty">${answer.reason === "folder" ? "SigmaFlow can’t find its folder. Open SigmaFlow to find it." : "SigmaFlow didn’t answer."}</div>`;
    return;
  }
  const items = answer.items || [];
  $("count").textContent = `${items.length.toLocaleString()} ${k.noun}${items.length === 1 ? "" : "s"}`;
  if (!items.length) {
    rows.innerHTML = `<div class="empty">${query ? `Nothing found for “${esc(query)}”.` : `No ${k.noun}s yet.`}</div>`;
    return;
  }
  let html = "";
  let month = null;
  items.forEach((item, i) => {
    const date = new Date(item.date);
    const label = `${LONG_MONTHS[date.getMonth()]} ${date.getFullYear()}`;
    if (label !== month && !query) {
      month = label;
      html += `<div class="month eyebrow">${label}</div>`;
    }
    const right = item.progress != null
      ? `<span class="busy">Transcribing <span class="steady end" data-widest="444%">${Math.round(item.progress * 100)}%</span></span>`
      : item.failed ? `<span class="busy">Couldn’t transcribe</span>`
      : item.transcript ? `<span class="open">Open transcript ${icon("arrow--right", "small")}</span>`
      : `<span class="busy">Waiting to be transcribed</span>`;
    html += `<div class="item" data-i="${i}">
      <span class="name">${esc(item.name)}</span>
      ${item.source ? `<span class="from">${icon("phone", "small")}${esc(item.source)}</span>` : ""}
      ${right}
    </div>`;
    for (const moment of item.moments || []) {
      html += `<div class="moment" data-i="${i}" data-t="${moment.t}"><span class="t">${clock(moment.t)}</span><span class="words">${esc(moment.text)}</span></div>`;
    }
    if (item.more) html += `<div class="more">${item.more} more</div>`;
  });
  rows.innerHTML = html;
  rows.querySelectorAll(".item").forEach((row) => {
    row.onclick = () => {
      const item = items[Number(row.dataset.i)];
      if (item.transcript) go(kind, item.rid);
    };
  });
  rows.querySelectorAll(".moment").forEach((row) => {
    row.onclick = () => go(kind, items[Number(row.dataset.i)].rid, Number(row.dataset.t));
  });
}

// MARK: A transcript

async function drawTranscript() {
  const { kind, rid, t } = route;
  const k = KINDS[kind];
  $("content").innerHTML = `<div><button class="btn back" id="back">${icon("arrow--left")}${k.title}</button></div>`;
  $("back").onclick = () => go(kind);
  const r = await ask({ type: "library.read", kind, rid });
  if (route.rid !== rid) return;
  if (!r.ok) {
    $("content").insertAdjacentHTML("beforeend", `<div class="note">This ${k.noun} isn’t there any more.</div>`);
    return;
  }
  const date = new Date(r.date);
  const meta = [
    `${dayName(date)}, ${timeOfDay(date)}`,
    minutes(r.duration),
    r.source,
    r.language,
  ].filter(Boolean);
  const media = r.videoURL || r.audio;
  $("content").innerHTML = `
    <div class="page-head">
      <div>
        <button class="btn back" id="back">${icon("arrow--left")}${k.title}</button>
        <h1 style="margin-top:20px">${esc(recordingTitle(r))}</h1>
        <div class="meta-line">${meta.map((m) => `<span>${esc(m)}</span>`).join("")}</div>
        ${r.speakers && r.speakers.length ? `<div class="speakers">${r.speakers.map((s) => `<span>${esc(s)}</span>`).join("")}</div>` : ""}
      </div>
      <div class="actions">
        ${media ? `<button class="btn" id="play">${icon("play")}<span id="playLabel">Play</span><span class="mono" id="playTime">${clock(0)}</span></button>` : ""}
        <button class="btn" id="reveal">${icon("folder")}Show in Finder</button>
      </div>
    </div>
    <div class="transcript">
      ${r.videoURL ? `<div class="video-col"><video id="media" src="${esc(r.videoURL)}" preload="metadata" playsinline></video></div>` : ""}
      <div class="card fill"><div class="scroller" id="tlines"></div>${pathBar([r.path || ""])}</div>
    </div>
    ${!r.videoURL && r.audio ? `<audio id="media" src="${esc(r.audio)}" preload="metadata"></audio>` : ""}`;
  $("back").onclick = () => go(kind);
  $("reveal").onclick = () => ask({ type: "library.reveal", kind, rid });

  const lines = r.lines || [];
  $("tlines").innerHTML = lines.length ? lines.map((line, i) => {
    if (line.screens && !line.text) {
      return `<div class="tline" data-i="${i}"><span class="t">${clock(line.t)}</span><div class="words shot">${line.screens.map((s) => `<img src="${esc(s)}" alt="">`).join("")}</div></div>`;
    }
    return `<div class="tline" data-i="${i}">
      <span class="t">${clock(line.t)}</span>
      <div class="words">${line.speaker ? `<span class="who">${esc(line.speaker)}:</span> ` : ""}${esc(line.text)}
        ${line.photos ? `<div class="pics">${line.photos.map((p) => `<img src="${esc(p)}" alt="">`).join("")}</div>` : ""}
      </div>
    </div>`;
  }).join("") : `<div class="empty">No words were heard in this ${k.noun}.</div>`;

  player = $("media");
  if (!player) return;
  const rows = [...$("tlines").querySelectorAll(".tline")];
  let shown = -1;
  const follow = () => {
    const now = player.currentTime;
    $("playTime").textContent = clock(now);
    let index = -1;
    for (let i = 0; i < lines.length; i++) { if (lines[i].t <= now + 0.05) index = i; else break; }
    if (index !== shown) {
      if (rows[shown]) rows[shown].classList.remove("now");
      shown = index;
      if (rows[index] && !player.paused) {
        rows[index].classList.add("now");
        rows[index].scrollIntoView({ block: "nearest", behavior: "smooth" });
      }
    }
  };
  const label = () => {
    $("play").querySelector("svg").outerHTML = icon(player.paused ? "play" : "pause");
    $("playLabel").textContent = player.paused ? "Play" : "Pause";
  };
  player.ontimeupdate = follow;
  player.onplay = () => { label(); shown = -1; follow(); };
  player.onpause = label;
  $("play").onclick = () => { if (player.paused) player.play().catch(() => {}); else player.pause(); };
  rows.forEach((row) => {
    row.onclick = () => {
      if (window.getSelection().toString()) return;
      player.currentTime = lines[Number(row.dataset.i)].t;
      player.play().catch(() => {});
    };
  });
  if (t != null) {
    const start = () => { player.currentTime = t; player.play().catch(() => {}); };
    if (player.readyState >= 1) start(); else player.addEventListener("loadedmetadata", start, { once: true });
  }
}

// MARK: Dictations

let dictations = [];

async function drawDictations() {
  const k = KINDS.dictations;
  $("content").innerHTML = `
    ${head(k, false)}
    <div class="toolbar">
      <label class="search">${icon("search")}<input id="q" placeholder="Search dictations" autocomplete="off"></label>
      <span class="count" id="count"></span>
    </div>
    <div class="card fill"><div class="scroller" id="rows"></div>${pathBar(["Home", "SigmaFlow", "Dictations"])}</div>`;
  const answer = await ask({ type: "dictations.list", limit: 500 });
  if (route.kind !== "dictations") return;
  dictations = answer.items || [];
  $("q").oninput = () => drawDictationRows($("q").value.trim().toLowerCase());
  drawDictationRows("");
}

function drawDictationRows(query) {
  const words = query.split(/\s+/).filter(Boolean);
  const shown = dictations.filter((d) => words.every((w) => d.text.toLowerCase().includes(w)));
  $("count").textContent = `${shown.length.toLocaleString()} dictation${shown.length === 1 ? "" : "s"}`;
  if (!shown.length) {
    $("rows").innerHTML = `<div class="empty">${query ? `Nothing found for “${esc(query)}”.` : "No dictations yet."}</div>`;
    return;
  }
  let html = "";
  let day = null;
  shown.forEach((d, i) => {
    const date = new Date(d.date);
    const label = dayName(date);
    if (label !== day) {
      day = label;
      html += `<div class="day eyebrow">${label}</div>`;
    }
    html += `<div class="dictation"><span class="t">${timeOfDay(date)}</span><span class="words">${esc(d.text)}</span>
      <button class="icon-btn copy" data-i="${i}" title="Copy">${icon("copy")}</button></div>`;
  });
  $("rows").innerHTML = html;
  $("rows").querySelectorAll(".copy").forEach((button) => {
    button.onclick = async () => {
      await navigator.clipboard.writeText(shown[Number(button.dataset.i)].text);
      button.innerHTML = icon("checkmark");
      setTimeout(() => { button.innerHTML = icon("copy"); }, 1500);
    };
  });
}

// MARK: Start

window.addEventListener("hashchange", render);

async function main() {
  if (!location.hash) history.replaceState(null, "", "#meetings");
  const status = await tell({ type: "status" });
  connected = !!status.app;
  render();
  listen((message) => {
    if (message.type === "conn" && connected !== !!message.app) {
      connected = !!message.app;
      render();
    }
  });
}

main();
