// Films the call's tab while SigmaFlow records the meeting (Paper Explorations, "Browser
// extension version 1"). Chrome's tab capture gives this one tab's picture, kept while other
// tabs are in front, so another tab is never filmed (the open issue of 12 Nov 2026, when
// SigmaFlow filmed the browser's window and caught whatever tab was showing).
//
// The picture only: the sound is SigmaFlow's own, the microphone and what the Mac plays, as
// in every meeting. MP4 in one-second pieces, each sent to SigmaFlow through the
// background; SigmaFlow lays the film against the sound at Stop. Stills follow the app's
// rule (Meetings/MeetingVideo.swift): once a second a 64 by 40 grey copy is compared with
// the second before and the last still; settled and new is kept as a 1920 px JPEG, which
// becomes a row the transcript and search can show. Every two seconds a small frame goes to
// the side panel and the popup, so you can see what is being filmed.

let stream = null;
let recorder = null;
let video = null;
let port = null;
let chain = Promise.resolve();
let started = 0;
let pausedAt = 0;
let pausedTotal = 0;
let ticker = null;
let ticks = 0;
let previous = null;
let lastStill = null;
let lastStillAt = -Infinity;

// Highest quality first (3 Dec 2026, Gokul: "highest quality possible"). HEVC keeps text sharp
// at half H.264's bits; level 5.1 and 5.2 H.264 are for a Retina sized picture, which level 4
// can't hold. Chrome 147 records HEVC; macOS reads and joins either without re-encoding.
const TYPES = [
  "video/mp4;codecs=hvc1.1.6.L153.B0",
  "video/mp4;codecs=avc1.640034",
  "video/mp4;codecs=avc1.640033",
  "video/mp4;codecs=avc1.640028",
  "video/mp4;codecs=avc1",
  "video/mp4",
];
// The same ceiling as SigmaFlow's own film (MeetingVideo.bitRate); a still screen uses far less.
const BITS_PER_SECOND = 20_000_000;
const SMALL_W = 64, SMALL_H = 40;
const small = new OffscreenCanvas(SMALL_W, SMALL_H);
const smallContext = small.getContext("2d", { willReadFrequently: true });

chrome.runtime.onMessage.addListener((message) => {
  if (!message || message.target !== "offscreen") return false;
  if (message.type === "film.start") start(message.streamId, message.size);
  if (message.type === "film.stop") stop();
  if (message.type === "film.pause") pause(message.paused);
  return false;
});

function post(message) {
  try { port && port.postMessage(message); } catch {}
}

function base64(blob) {
  return new Promise((resolve) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(",")[1] || "");
    reader.onerror = () => resolve("");
    reader.readAsDataURL(blob);
  });
}

// Seconds of film so far, paused time left out, as the recorder counts it.
function filmSeconds() {
  const now = pausedAt || performance.now();
  return Math.max(0, (now - started - pausedTotal) / 1000);
}

// `size` is the tab at twice its page size (background.js, filmSize). Asked for exactly that,
// Chrome draws the page at that scale while filming, as sharp as a Retina screen shows it,
// where a looser limit films the page at its own size (1512 by 948 on a MacBook, 800 by 440
// with none). Tested 3 Dec 2026 in Chrome 147: devicePixelRatio 1 became 2 during the capture.
async function start(streamId, size) {
  if (recorder) return;
  port = chrome.runtime.connect({ name: "film" });
  const fit = size
    ? { minWidth: size.width, maxWidth: size.width, minHeight: size.height, maxHeight: size.height }
    : { maxWidth: 3840, maxHeight: 2160 };
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: false,
      video: { mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: streamId, ...fit, maxFrameRate: 30 } },
    });
  } catch (error) {
    post({ type: "unsupported", reason: String(error) });
    return;
  }
  const type = TYPES.find((t) => MediaRecorder.isTypeSupported(t));
  if (!type) {
    stream.getTracks().forEach((t) => t.stop());
    post({ type: "unsupported", reason: "mp4" });
    return;
  }
  recorder = new MediaRecorder(stream, { mimeType: type, videoBitsPerSecond: BITS_PER_SECOND });
  recorder.onstart = () => {
    started = performance.now();
    post({ type: "begin", at: Date.now() });
  };
  recorder.ondataavailable = (event) => {
    if (!event.data || !event.data.size) return;
    const blob = event.data;
    chain = chain.then(async () => post({ type: "chunk", data: await base64(blob) }));
  };
  recorder.onstop = () => {
    chain = chain.then(() => post({ type: "end" }));
    cleanUp();
  };
  // The tab closed or went elsewhere: the film ends, the meeting goes on as sound.
  stream.getVideoTracks()[0].addEventListener("ended", stop);
  video = document.createElement("video");
  video.muted = true;
  video.srcObject = stream;
  await video.play().catch(() => {});
  recorder.start(1000);
  ticker = setInterval(tick, 1000);
}

function pause(paused) {
  if (!recorder) return;
  if (paused && recorder.state === "recording") {
    recorder.pause();
    pausedAt = performance.now();
  } else if (!paused && recorder.state === "paused") {
    recorder.resume();
    pausedTotal += performance.now() - pausedAt;
    pausedAt = 0;
  }
}

function stop() {
  if (recorder && recorder.state !== "inactive") recorder.stop();
  else cleanUp();
}

function cleanUp() {
  clearInterval(ticker);
  ticker = null;
  if (stream) stream.getTracks().forEach((t) => t.stop());
  stream = null;
  recorder = null;
  if (video) video.srcObject = null;
  video = null;
  previous = null;
  lastStill = null;
  lastStillAt = -Infinity;
  pausedAt = 0;
  pausedTotal = 0;
}

function grey() {
  smallContext.drawImage(video, 0, 0, SMALL_W, SMALL_H);
  const data = smallContext.getImageData(0, 0, SMALL_W, SMALL_H).data;
  const out = new Uint8Array(SMALL_W * SMALL_H);
  for (let i = 0; i < out.length; i++) out[i] = (data[i * 4] * 299 + data[i * 4 + 1] * 587 + data[i * 4 + 2] * 114) / 1000;
  return out;
}

function changed(a, b) {
  let count = 0;
  for (let i = 0; i < a.length; i++) if (Math.abs(a[i] - b[i]) > 12) count++;
  return count / a.length;
}

async function picture(width, quality) {
  const w = Math.min(width, video.videoWidth || width);
  const h = Math.round(w * (video.videoHeight || 9) / (video.videoWidth || 16));
  const canvas = new OffscreenCanvas(w, h);
  canvas.getContext("2d").drawImage(video, 0, 0, w, h);
  return canvas.convertToBlob({ type: "image/jpeg", quality });
}

async function tick() {
  if (!video || !recorder || recorder.state !== "recording" || !video.videoWidth) return;
  ticks++;
  const now = grey();
  const t = filmSeconds();
  if (previous) {
    const settled = changed(now, previous) < 0.03;
    const isNew = !lastStill || changed(now, lastStill) >= 0.06;
    if (settled && isNew && t - lastStillAt >= 5) {
      lastStill = now;
      lastStillAt = t;
      const blob = await picture(1920, 0.85);
      post({ type: "still", t, data: await base64(blob) });
    }
  }
  previous = now;
  if (ticks % 2 === 1) {
    const blob = await picture(320, 0.6);
    post({ type: "frame", data: "data:image/jpeg;base64," + (await base64(blob)) });
  }
}
