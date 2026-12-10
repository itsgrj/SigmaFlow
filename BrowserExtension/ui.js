// What the side panel and the recordings tab share: drawing, talking to the
// background (and through it to SigmaFlow), the call sites, and how times and dates read.

function icon(name, extra = "") {
  return `<svg class="i ${extra}" viewBox="0 0 32 32" aria-hidden="true">${ICONS[name] || ""}</svg>`;
}

function esc(text) {
  return String(text ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

function $(id) { return document.getElementById(id); }

// MARK: Talking to SigmaFlow

// One question to SigmaFlow through the background; the answer, or {ok:false} after `wait`.
function ask(msg, wait = 6000) {
  return new Promise((resolve) => {
    chrome.runtime.sendMessage({ type: "app.ask", msg, wait }, (answer) => {
      void chrome.runtime.lastError;
      resolve(answer || { ok: false, reason: "no-answer" });
    });
  });
}

// To the background itself (recording a tab, settings).
function tell(message) {
  return new Promise((resolve) => {
    chrome.runtime.sendMessage(message, (answer) => {
      void chrome.runtime.lastError;
      resolve(answer || {});
    });
  });
}

// Everything SigmaFlow pushes: {type:"conn", app}, "rec.state", "rec.lines", "film.frame".
function listen(handler) {
  let port;
  const open = () => {
    port = chrome.runtime.connect({ name: "ui" });
    port.onMessage.addListener(handler);
    // The worker can be stopped and started again; the page stays.
    port.onDisconnect.addListener(() => setTimeout(open, 300));
  };
  open();
}

// MARK: Settings kept in this browser

const DEFAULTS = {
  askCalls: true,
  // Hosts recorded at once, sound only, when a call starts there.
  always: [],
};

async function prefs() {
  const stored = await chrome.storage.local.get(Object.keys(DEFAULTS));
  return { ...DEFAULTS, ...stored };
}

async function setPref(key, value) {
  await chrome.storage.local.set({ [key]: value });
}

// MARK: Call sites (the same list as the app's Meetings/CallSite.swift)

const ALWAYS_SITES = [
  { name: "Google Meet", host: "meet.google.com" },
  { name: "Zoho Meeting", host: "meeting.zoho.com" },
  { name: "Zoom on the web", host: "app.zoom.us" },
];

function hostOf(url) {
  try {
    const parsed = new URL(url);
    return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.hostname : null;
  } catch {
    return null;
  }
}

// {name, host, room} for a call site's address; room is a page that is the call itself.
function callSite(url) {
  let parsed;
  try { parsed = new URL(url); } catch { return null; }
  const host = parsed.hostname.toLowerCase();
  const path = parsed.pathname;
  const on = (domain) => host === domain || host.endsWith("." + domain);
  const zoho = (service) => host.startsWith(service + ".zoho");
  if (on("meet.google.com")) return { name: "Google Meet", host, room: /^\/[a-z]{3}-[a-z]{4}-[a-z]{3}\/?$/.test(path) };
  if (on("zoom.us")) return { name: "Zoom", host, room: path.startsWith("/wc/") || path.startsWith("/j/") };
  if (on("meet.jit.si")) return { name: "Jitsi Meet", host, room: path.length > 1 };
  if (zoho("meeting")) return { name: "Zoho Meeting", host, room: /\/(meeting|join|meet)/.test(path) };
  if (zoho("cliq")) return { name: "Zoho Cliq", host, room: false };
  if (on("webex.com")) return { name: "Webex", host, room: false };
  if (on("whereby.com")) return { name: "Whereby", host, room: path.length > 1 };
  if (on("teams.microsoft.com") || on("teams.live.com") || on("teams.cloud.microsoft")) return { name: "Microsoft Teams", host, room: false };
  if (on("app.slack.com")) return { name: "Slack", host, room: false };
  if (on("discord.com")) return { name: "Discord", host, room: false };
  return null;
}

// The name "Always record" uses for a host.
function alwaysName(host) {
  const known = ALWAYS_SITES.find((s) => s.host === host);
  if (known) return known.name;
  const site = callSite("https://" + host + "/");
  return site ? site.name : host;
}

// MARK: How times read

// A number that changes while it shows, in a box that doesn't (10 Dec 2026, as the app's
// SteadyNumber): Geist Pixel has no tabular figures, its "1" 494 units wide and its "4" 684,
// so every tick of a clock resized it and pushed the meter beside it. The box (.steady in
// ui.css) is as wide as the same text with every digit a "4".
function steadyText(el, text) {
  el.classList.add("steady");
  el.dataset.widest = String(text).replace(/[0-9]/g, "4");
  el.textContent = text;
}

function clock(seconds) {
  const total = Math.max(0, Math.floor(seconds || 0));
  const two = (n) => String(n).padStart(2, "0");
  if (total >= 3600) return `${two(Math.floor(total / 3600))}:${two(Math.floor(total / 60) % 60)}:${two(total % 60)}`;
  return `${two(Math.floor(total / 60))}:${two(total % 60)}`;
}

const DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const LONG_MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

function timeOfDay(date) {
  const h = date.getHours();
  const m = String(date.getMinutes()).padStart(2, "0");
  return `${h % 12 || 12}.${m} ${h < 12 ? "am" : "pm"}`;
}

function sameDay(a, b) {
  return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
}

// "Today", "Yesterday", "Thu 26 Nov"
function dayName(date) {
  const now = new Date();
  if (sameDay(date, now)) return "Today";
  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (sameDay(date, yesterday)) return "Yesterday";
  return `${DAYS[date.getDay()]} ${date.getDate()} ${MONTHS[date.getMonth()]}`;
}

function minutes(seconds) {
  return `${Math.max(1, Math.round((seconds || 0) / 60))} min`;
}

// "Today, 11.00 am, 41 min"
function recordingMeta(item) {
  const date = new Date(item.date);
  return `${dayName(date)}, ${timeOfDay(date)}, ${minutes(item.duration)}`;
}

// The recording's title, or its date name when it has none yet.
function recordingTitle(item) {
  return item.title || item.name;
}

function meterHTML(level, count = 6) {
  const lit = Math.round(Math.min(1, Math.max(0, level || 0)) * count);
  let html = '<span class="meter">';
  for (let i = 0; i < count; i++) html += `<i class="${i < lit ? "on" : ""}"></i>`;
  return html + "</span>";
}

// The recordings tab: brought forward if open, opened if not.
async function openRecordings(hash = "") {
  const url = chrome.runtime.getURL("recordings.html");
  const [open] = await chrome.tabs.query({ url: url + "*" }).catch(() => []);
  if (open) {
    await chrome.tabs.update(open.id, { active: true, url: url + hash });
    await chrome.windows.update(open.windowId, { focused: true });
  } else {
    await chrome.tabs.create({ url: url + hash });
  }
}
