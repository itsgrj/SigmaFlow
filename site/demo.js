// The try-it on the page: hold Right ⌘ and talk, and the words are typed into the headline field,
// with SigmaFlow's own HUD showing what it hears. It follows the app's key grammar
// (Core/HotkeyMonitor.swift, DictationController): a hold types on release; a press under 300 ms
// is a tap and two taps within 350 ms latch hands free until the next tap; Right ⌥ held as Right ⌘
// comes up (or let go of in the last 250 ms) is Power mode, which also presses Return; Esc cancels.
// After each step the line under the field asks for the next key and the pointer moves to it.
//
// Speech comes from the browser's own recognition (Web Speech API): the page cannot run
// SigmaFlow's on-device models. PRIVACY.md says what that means. Nothing is stored or sent by
// the page itself; only the theme choice is kept, in this browser.
//
// With SigmaFlow running on this Mac, the app takes Right ⌘ before the page sees it and types into
// whatever has focus. So an unseen text box lies over the headline and keeps the focus: the app's
// words land there, the page draws them as the headline and moves on a step, and the Return Power
// mode presses sends them. The page's own try-it writes into the same box.
//
// ?demo=STATE draws one state of the Paper boards without a microphone, for checking the build:
// idle, listening, holding, writing, typed, handsfree, typed2, power, sent, blocked, unsupported, nothing.

(function () {
  const $ = (s) => document.querySelector(s);
  const root = document.documentElement;
  const params = new URLSearchParams(location.search);
  const phoneQuery = matchMedia('(max-width: 880px), (hover: none) and (pointer: coarse)');
  const phone = () => phoneQuery.matches;
  const escapeHTML = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

  /* ---------- theme ---------- */
  const themeButton = $('.theme');
  function setTheme(theme, save) {
    root.dataset.theme = theme;
    themeButton.setAttribute('aria-label', theme === 'dark' ? 'Switch to the light theme' : 'Switch to the dark theme');
    $('meta[name="theme-color"]').content = theme === 'dark' ? '#000000' : '#FFFFFF';
    if (save) try { localStorage.setItem('theme', theme); } catch (e) {}
  }
  setTheme(params.get('theme') || root.dataset.theme);
  themeButton.addEventListener('click', () => setTheme(root.dataset.theme === 'dark' ? 'light' : 'dark', true));

  /* ---------- background trail (Gokul's asciiTrail, standard strength, idle on) ---------- */
  window.asciiTrail(document.querySelector('.ascii-trail'));
  // The trail rebuilds its keep-clear mask on scroll; text that changes size asks for the same.
  const remask = () => dispatchEvent(new Event('scroll'));

  /* ---------- keyboard ---------- */
  const board = MacKeyboard.mount($('.board'));
  const phoneKey = MacKeyboard.mount($('.phone-key'), {
    onlyKeys: [{ width: 1.5, keyCode: 'MetaRight', cls: 'mk-mod-right', children: MacKeyboard.icon('Command', 'mk-i4 mk-tr') }],
  });

  /* ---------- the HUD, as the app draws it ---------- */
  const glyphs = {
    dot: '<span class="hud-dot"></span>',
    lock: '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M2.88 4.08 A3.12 3.12 0 0 1 9.12 4.08 M2.88 4.08 V6 M9.12 4.08 V6" fill="none" stroke="#EDEDED" stroke-width="1.4"/><rect x="1.2" y="5.76" width="9.6" height="6.24" rx="2" fill="#EDEDED"/></svg>',
    busy: '<svg viewBox="0 0 32 32" aria-hidden="true"><path fill="#EDEDED" d="M7.7,4.7a14.7,14.7,0,0,0-3,3.1L6.3,9A13.26,13.26,0,0,1,8.9,6.3Z M4.6,12.3l-1.9-.6A12.51,12.51,0,0,0,2,16H4A11.48,11.48,0,0,1,4.6,12.3Z M2.7,20.4a14.4,14.4,0,0,0,2,3.9l1.6-1.2a12.89,12.89,0,0,1-1.7-3.3Z M7.8,27.3a14.4,14.4,0,0,0,3.9,2l.6-1.9A12.89,12.89,0,0,1,9,25.7Z M11.7,2.7l.6,1.9A11.48,11.48,0,0,1,16,4V2A12.51,12.51,0,0,0,11.7,2.7Z M24.2,27.3a15.18,15.18,0,0,0,3.1-3.1L25.7,23A11.53,11.53,0,0,1,23,25.7Z M27.4,19.7l1.9.6A15.47,15.47,0,0,0,30,16H28A11.48,11.48,0,0,1,27.4,19.7Z M29.2,11.6a14.4,14.4,0,0,0-2-3.9L25.6,8.9a12.89,12.89,0,0,1,1.7,3.3Z M24.1,4.6a14.4,14.4,0,0,0-3.9-2l-.6,1.9a12.89,12.89,0,0,1,3.3,1.7Z M20.3,29.3l-.6-1.9A11.48,11.48,0,0,1,16,28v2A21.42,21.42,0,0,0,20.3,29.3Z"/></svg>',
    warning: '<svg viewBox="0 0 32 32" aria-hidden="true"><path fill="#EDEDED" d="M16,2A14,14,0,1,0,30,16,14,14,0,0,0,16,2Zm0,26A12,12,0,1,1,28,16,12,12,0,0,1,16,28Z M15 8H17V19H15z M16,22a1.5,1.5,0,1,0,1.5,1.5A1.5,1.5,0,0,0,16,22Z"/></svg>',
  };
  $('.hud-slot').innerHTML =
    '<div class="hud" role="status" aria-live="polite"><div class="hud-row"><div class="hud-glyph"><span class="hud-g"></span>' +
    '<span class="hud-label"></span></div><span class="hud-time"></span><div class="hud-meter">' + '<i></i>'.repeat(14) +
    '</div></div><div class="hud-words"></div></div>';
  const hud = {
    el: $('.hud'), glyph: $('.hud-g'), label: $('.hud-label'), time: $('.hud-time'),
    dots: [...document.querySelectorAll('.hud-meter i')], words: $('.hud-words'), shown: '',
  };
  let noticeTimer = 0;
  function showHUD(state, words, label) {
    clearTimeout(noticeTimer);
    hud.el.className = 'hud on ' + state;
    root.classList.add('hud-on');
    hud.glyph.innerHTML = { listening: glyphs.dot, power: glyphs.dot, locked: glyphs.lock, writing: glyphs.busy, notice: glyphs.warning }[state];
    hud.label.textContent = label || { listening: 'REC', power: 'REC IN POWER MODE', locked: 'LOCKED', writing: 'WRITING' }[state];
    if (state === 'writing' || state === 'notice') setMeter(0);
    setWords(words);
  }
  function setWords(text) {
    // New words blur in, as the app's word flow does; words already shown stay still.
    const old = hud.shown.split(' ').filter(Boolean), now = text.split(' ').filter(Boolean);
    let same = 0;
    while (same < old.length && same < now.length && old[same] === now[same]) same++;
    hud.words.innerHTML = escapeHTML(now.slice(0, same).join(' ')) + (same && same < now.length ? ' ' : '') +
      now.slice(same).map((w) => `<span class="new">${escapeHTML(w)}</span>`).join(' ');
    hud.shown = text;
  }
  function setMeter(level) {
    const lit = Math.round(Math.min(1, level) * 14);
    hud.dots.forEach((d, i) => d.classList.toggle('on', i < lit));
  }
  function hideHUD() { clearTimeout(noticeTimer); hud.el.classList.remove('on'); root.classList.remove('hud-on'); hud.shown = ''; }
  function notice(label, words) {
    showHUD('notice', words, label);
    noticeTimer = setTimeout(hideHUD, 4000);
  }
  const clock = (ms) => { const s = Math.floor(ms / 1000); return String(Math.floor(s / 60)).padStart(2, '0') + ':' + String(s % 60).padStart(2, '0'); };

  /* ---------- the field and the steps ---------- */
  const field = $('.field'), box = $('.field-input'), sub = $('.sub'), sent = $('.sent'), cta = $('.cta'), words = $('.words');
  let typed = '';
  let step = 1; // 1 hold, 2 tap twice, 3 Power mode, 4 done
  const placeholders = { desk: 'Hold Right ⌘ and talk.', phone: 'Hold the key and talk.', end: 'Now try it in every app.' };
  function renderField() {
    const placeholder = step === 4 ? placeholders.end : phone() ? placeholders.phone : placeholders.desk;
    if (box.value !== typed) box.value = typed;
    field.classList.toggle('long', typed.length > 40);
    field.innerHTML = typed
      ? `<span class="typed">${escapeHTML(typed)}</span><span class="caret"></span>`
      : `<span class="caret"></span><span class="placeholder">${placeholder}</span>`;
    remask();
  }
  const subs = {
    1: 'SigmaFlow types what you say, wherever your cursor is. Try it here with your own keyboard.',
    2: 'Now tap Right ⌘ twice and keep talking. Tap it once more when you’re done.',
    3: 'One more. Hold Right ⌘ and talk, then press Right ⌥ too just before you let go. SigmaFlow types it and presses Return.',
    phone1: 'SigmaFlow types what you say, wherever your cursor is. Try it here: press and hold the key below.',
    phone2: 'On a Mac, SigmaFlow does this in every app. Open this page on your Mac to download it.',
  };
  const pointerSets = {
    1: [['MetaRight', 'Right ⌘']],
    2: [['MetaRight', 'Tap twice']],
    latched: [['MetaRight', 'Tap once to finish']],
    3: [['MetaRight', 'Hold'], ['AltRight', 'Then this']],
    4: [],
  };
  let pointerKey = 1;
  function renderStep() {
    const onPhone = phone();
    sub.textContent = onPhone ? (typed || step > 1 ? subs.phone2 : subs.phone1) : subs[Math.min(step, 3)];
    sub.classList.toggle('next', !onPhone && step > 1 && step < 4 || onPhone && step > 1);
    sub.hidden = step === 4;
    cta.classList.toggle('on', step === 4);
    root.classList.toggle('end', step === 4);
    $('.pointer.phone span').textContent = run && run.started ? 'Talk, then let go' : 'Press and hold';
    renderField();
    placePointers();
  }
  const stage = $('.stage');
  function placePointers() {
    document.querySelectorAll('.pointer.desk').forEach((p) => p.remove());
    if (phone()) return;
    const set = pointerSets[pointerKey] || [];
    const stageBox = stage.getBoundingClientRect(), boardBox = board.el.getBoundingClientRect();
    for (const [code, text] of set) {
      const key = board.keyFor(code); if (!key) continue;
      const box = key.getBoundingClientRect();
      const p = document.createElement('div');
      p.className = 'pointer desk';
      p.setAttribute('data-ascii-clear', '');
      p.innerHTML = '<svg width="12" height="8" viewBox="0 0 12 8" aria-hidden="true"><path d="M6 0L12 8H0Z"/></svg><span></span>';
      p.querySelector('span').textContent = text;
      p.style.left = box.left + box.width / 2 - stageBox.left + 'px';
      p.style.top = boardBox.bottom - stageBox.top + 14 + 'px';
      stage.appendChild(p);
    }
    remask();
  }
  // Fit the page to the window: on a short window the keyboard is drawn smaller, as one piece,
  // measured on load and on resize only, so it never changes size between steps.
  function fit() {
    if (phone()) { board.el.style.zoom = ''; return; }
    board.el.style.zoom = '';
    const over = document.documentElement.scrollHeight - innerHeight;
    if (over > 0) {
      const h = board.el.offsetHeight;
      board.el.style.zoom = Math.max(0.6, (h - over - 2) / h).toFixed(3);
    }
  }
  addEventListener('resize', () => { fit(); renderStep(); });
  phoneQuery.addEventListener('change', () => { fit(); renderStep(); });
  document.fonts && document.fonts.ready.then(() => { fit(); placePointers(); });

  function cleanUp(raw) {
    // The app's rule-based cleanup, the parts that matter for a sentence or two:
    // fillers out, a word said twice once, a capital to start, I as I, a full stop to end.
    let t = ' ' + raw.replace(/\s+/g, ' ') + ' ';
    t = t.replace(/\b(u+m+|u+h+|e+r+m*|a+h+|h+m+|m+h*m+)\b[,.]?/gi, ' ');
    t = t.replace(/\b(\w+)(\s+\1\b)+/gi, '$1');
    t = t.replace(/\s+([,.!?])/g, '$1').replace(/\s+/g, ' ').trim();
    if (!t) return '';
    t = t.replace(/\bi\b/g, 'I').replace(/\bi(['’](m|ll|ve|d))\b/g, 'I$1');
    t = t[0].toUpperCase() + t.slice(1);
    if (!/[.!?]$/.test(t)) t += '.';
    return t;
  }

  function send() {
    sent.querySelector('span').textContent = typed;
    sent.classList.add('on');
    typed = '';
    step = 4;
  }
  function land(text, how) {
    typed = typed ? typed + ' ' + text : text;
    if (how === 'power') {
      send();
    } else if (phone()) {
      step = Math.max(step, 2);
    } else if (how === 'latched' && step <= 2) {
      step = 3;
    } else if (step === 1) {
      step = 2;
    }
    pointerKey = step;
    renderStep();
  }

  /* ---------- the text box: SigmaFlow's own words, typing, and Return ---------- */
  box.addEventListener('input', () => {
    // What went in, and where: the app inserts a whole dictation at once, a person a letter.
    const before = typed, after = box.value;
    let start = 0;
    while (start < before.length && start < after.length && before[start] === after[start]) start++;
    let end = 0;
    while (end < before.length - start && end < after.length - start &&
      before[before.length - 1 - end] === after[after.length - 1 - end]) end++;
    const chunk = after.slice(start, after.length - end);
    typed = after;
    // A dictation put straight after a word gets a space, as the app's next sentence would.
    if (chunk.length > 1 && start > 0 && !/\s/.test(after[start - 1]) && /^[\p{L}\p{N}]/u.test(chunk)) {
      typed = after.slice(0, start) + ' ' + after.slice(start);
      box.value = typed;
      box.setSelectionRange(start + chunk.length + 1, start + chunk.length + 1);
    }
    if (!run && chunk.trim().split(/\s+/).length >= 2) {
      // SigmaFlow typed here: the next key, as after the page's own dictation.
      if (step === 1) step = 2; else if (step === 2) step = 3;
      pointerKey = step;
    }
    renderStep();
  });
  box.addEventListener('keydown', (e) => {
    if (e.key !== 'Enter' || e.isComposing) return;
    e.preventDefault();
    if (!typed.trim()) return;
    send(); pointerKey = step; renderStep();
  });
  // The box keeps the focus, so the app always has somewhere to type. Tabbing away still works.
  function keepFocus(force) {
    if (phone() || !force && document.activeElement !== document.body) return;
    if (document.activeElement !== box) box.focus({ preventScroll: true });
  }
  box.addEventListener('blur', () => setTimeout(keepFocus, 0));
  addEventListener('focus', () => keepFocus());
  document.addEventListener('mouseup', () => setTimeout(() => keepFocus(true), 0));

  /* ---------- listening ---------- */
  const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
  let run = null;       // the dictation that is open
  let lastTapAt = -1e9; // for the double tap
  let altDown = false, altSeen = false, altUpAt = -1e9;

  function startRun(mode) {
    if (!Recognition) {
      notice('NOT IN THIS BROWSER', 'This browser can’t turn speech into words. Open this page in Chrome or Safari to try it.');
      return;
    }
    const r = { mode, began: performance.now(), prior: '', final: '', interim: '', started: false, stopping: false, done: false, error: '' };
    run = r;
    altSeen = altDown;
    root.classList.add('listening');
    showHUD(mode === 'latched' ? 'locked' : 'listening', 'Listening');
    r.tick = setInterval(() => { hud.time.textContent = clock(performance.now() - r.began); }, 250);
    hud.time.textContent = '00:00';
    if (mode === 'latched') { pointerKey = 'latched'; placePointers(); }
    $('.pointer.phone span').textContent = 'Talk, then let go';
    openMeter(r);
    listen(r);
  }

  function listen(r) {
    const rec = new Recognition();
    r.rec = rec;
    rec.lang = navigator.language || 'en-US';
    rec.continuous = true;
    rec.interimResults = true;
    rec.onstart = () => { r.started = true; };
    rec.onresult = (e) => {
      let fin = '', mid = '';
      for (let i = 0; i < e.results.length; i++) (e.results[i].isFinal ? (fin += e.results[i][0].transcript) : (mid += e.results[i][0].transcript));
      r.final = fin; r.interim = mid;
      if (!r.stopping && run === r) {
        const said = (r.prior + ' ' + fin + ' ' + mid).replace(/\s+/g, ' ').trim();
        showHUD(r.mode === 'latched' ? 'locked' : altDown ? 'power' : 'listening', said || 'Listening');
      }
    };
    rec.onerror = (e) => { r.error = e.error; };
    rec.onend = () => {
      if (r.done) return;
      if (r.stopping || r.error && r.error !== 'no-speech') { finish(r); return; }
      // Some browsers end a long listen on a pause. While the key is still down, keep listening.
      r.prior = (r.prior + ' ' + r.final + ' ' + r.interim).trim(); r.final = r.interim = '';
      try { listen(r); } catch (err) { finish(r); }
    };
    try { rec.start(); } catch (err) { r.error = 'audio-capture'; finish(r); }
  }

  function openMeter(r) {
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) return;
    navigator.mediaDevices.getUserMedia({ audio: true }).then((stream) => {
      if (r.done) { stream.getTracks().forEach((t) => t.stop()); return; }
      const ctx = new (window.AudioContext || window.webkitAudioContext)();
      const analyser = ctx.createAnalyser(); analyser.fftSize = 512;
      ctx.createMediaStreamSource(stream).connect(analyser);
      const data = new Float32Array(analyser.fftSize);
      r.meter = { stream, ctx };
      const loop = () => {
        if (r.done || r.stopping) return;
        analyser.getFloatTimeDomainData(data);
        let sum = 0; for (const v of data) sum += v * v;
        const db = 20 * Math.log10(Math.sqrt(sum / data.length) + 1e-9);
        setMeter((db + 60) / 45); // -60 dB to -15 dB fills the meter
        requestAnimationFrame(loop);
      };
      loop();
    }, () => {}); // no meter then; the recognition says for itself when the microphone is blocked
  }
  function closeMeter(r) {
    if (!r.meter) return;
    r.meter.stream.getTracks().forEach((t) => t.stop());
    r.meter.ctx.close().catch(() => {});
    r.meter = null;
  }

  function stopRun(power) {
    const r = run; if (!r || r.stopping) return;
    r.stopping = true; r.power = power; r.releasedAt = performance.now();
    clearInterval(r.tick);
    closeMeter(r);
    const said = (r.prior + ' ' + r.final + ' ' + r.interim).replace(/\s+/g, ' ').trim();
    showHUD('writing', said || 'Listening');
    try { r.rec.stop(); } catch (e) {}
    r.fallback = setTimeout(() => finish(r), 2500); // a browser that never answers stop
  }

  function cancelRun() {
    const r = run; if (!r) return;
    r.done = true; clearInterval(r.tick); clearTimeout(r.fallback); closeMeter(r);
    try { r.rec && r.rec.abort(); } catch (e) {}
    run = null;
    root.classList.remove('listening');
    hideHUD();
    pointerKey = step; renderStep();
  }

  function finish(r) {
    if (r.done) return;
    r.done = true; clearInterval(r.tick); clearTimeout(r.fallback); closeMeter(r);
    if (run === r) run = null;
    root.classList.remove('listening');
    pointerKey = step;
    const heldFor = (r.releasedAt || performance.now()) - r.began;
    const errors = {
      'not-allowed': ['MIC BLOCKED', 'This page can’t use your microphone. Allow it for this site in your browser, then hold Right ⌘ again.'],
      'service-not-allowed': ['MIC BLOCKED', 'This page can’t use your microphone. Allow it for this site in your browser, then hold Right ⌘ again.'],
      'audio-capture': ['MIC DIDN’T START', 'The microphone didn’t start. Check that one is connected, then hold Right ⌘ again.'],
      network: ['NO CONNECTION', 'This browser needs the internet to turn speech into words. Check your connection, then hold Right ⌘ again.'],
    };
    if (errors[r.error]) { renderStep(); notice(...errors[r.error]); return; }
    const text = cleanUp(r.prior + ' ' + r.final + ' ' + r.interim);
    if (!text) {
      renderStep();
      if (heldFor >= 2000) notice('NOTHING HEARD', 'SigmaFlow didn’t hear any words, so nothing was typed.'); else hideHUD();
      return;
    }
    // WRITING stays up a moment, as the app's does while cleanup runs, then the words land.
    const wait = Math.max(0, 450 - (performance.now() - (r.releasedAt || 0)));
    setTimeout(() => { hideHUD(); land(text, r.power ? 'power' : r.mode); }, wait);
  }

  /* ---------- keys ---------- */
  const isCommand = (e) => e.code === 'MetaRight' || e.code === 'MetaLeft';
  let held = false;       // ⌘ is down for a hold that may become a dictation
  let swallowUp = false;  // the ⌘ that started or ended hands free comes up with nothing to do

  function pressDown() {
    const now = performance.now();
    if (run && run.mode === 'latched' && !run.stopping) { stopRun(false); swallowUp = true; return; }
    if (run) return;
    if (now - lastTapAt < 350) { lastTapAt = -1e9; swallowUp = true; startRun('latched'); return; }
    held = true;
    startRun('hold');
  }
  function pressUp() {
    if (swallowUp) { swallowUp = false; return; }
    if (!held) return;
    held = false;
    const r = run; if (!r || r.mode !== 'hold') return;
    const now = performance.now();
    if (now - r.began < 300) { lastTapAt = now; cancelRun(); return; }
    const power = altDown || (altSeen && now - altUpAt < 250);
    stopRun(power);
  }

  addEventListener('keydown', (e) => {
    if (e.repeat) return;
    if (e.code === 'AltRight') { altDown = true; altSeen = true; if (run && run.mode === 'hold' && !run.stopping) showHUD('power', hud.shown || 'Listening'); return; }
    if (e.key === 'Escape') { if (run) { e.preventDefault(); cancelRun(); } return; }
    if (isCommand(e)) { pressDown(); return; }
    // Any other key with ⌘ held is a shortcut (⌘C, ⌘Tab): it was never a dictation.
    if (held && run && run.mode === 'hold' && !run.stopping) { held = false; cancelRun(); }
  });
  addEventListener('keyup', (e) => {
    if (e.code === 'AltRight') { altDown = false; altUpAt = performance.now(); return; }
    if (isCommand(e)) pressUp();
  });
  addEventListener('blur', () => { held = false; swallowUp = false; if (run && !run.stopping) cancelRun(); });

  // The phone's key, and a click on the keyboard's own Right ⌘, hold the same way.
  function holdWith(el) {
    el.addEventListener('pointerdown', (e) => { e.preventDefault(); el.setPointerCapture(e.pointerId); pressDown(); });
    el.addEventListener('pointerup', pressUp);
    el.addEventListener('pointercancel', () => { if (run && !run.stopping) cancelRun(); held = false; });
    el.addEventListener('contextmenu', (e) => e.preventDefault());
  }
  holdWith(phoneKey.el);
  holdWith(board.keyFor('MetaRight'));

  /* ---------- states for checking the build against Paper ---------- */
  function demoState(name) {
    root.classList.add('still');
    const say = {
      holding: 'um so I just hold the key and talk',
      handsfree: 'and when I tap it twice I can keep talking for as long as I like',
      power: 'lunch at one works for me see you there',
    };
    const first = 'So I just hold the key and talk.';
    const second = 'And when I tap it twice, I can keep talking for as long as I like.';
    const hold = (on) => { board.press('MetaRight', on); phoneKey.press('MetaRight', on); };
    const listening = (state, words, time) => { root.classList.add('listening'); showHUD(state, words); hud.time.textContent = time; setMeter(state === 'writing' ? 0 : 8 / 14); };
    switch (name) {
      case 'listening': hold(true); listening('listening', 'Listening', '00:01'); break;
      case 'holding': hold(true); listening('listening', say.holding, '00:03'); break;
      case 'writing': listening('writing', say.holding, '00:03'); break;
      case 'typed': typed = first; step = 2; break;
      case 'handsfree': typed = first; step = 2; pointerKey = 'latched'; listening('locked', say.handsfree, '00:06'); break;
      case 'typed2': typed = first + ' ' + second; step = 3; break;
      case 'power': typed = first + ' ' + second; step = 3; board.press('MetaRight', true); board.press('AltRight', true); listening('power', say.power, '00:02'); break;
      case 'sent': sent.querySelector('span').textContent = first + ' ' + second + ' Lunch at one works for me, see you there.'; sent.classList.add('on'); step = 4; break;
      case 'blocked': notice('MIC BLOCKED', 'This page can’t use your microphone. Allow it for this site in your browser, then hold Right ⌘ again.'); clearTimeout(noticeTimer); break;
      case 'unsupported': notice('NOT IN THIS BROWSER', 'This browser can’t turn speech into words. Open this page in Chrome or Safari to try it.'); clearTimeout(noticeTimer); break;
      case 'nothing': notice('NOTHING HEARD', 'SigmaFlow didn’t hear any words, so nothing was typed.'); clearTimeout(noticeTimer); break;
    }
    if (pointerKey !== 'latched') pointerKey = step;
    renderStep();
    if (name === 'handsfree') { pointerKey = 'latched'; placePointers(); }
  }

  renderStep();
  fit();
  placePointers();
  keepFocus();
  if (params.get('demo')) demoState(params.get('demo'));
})();
