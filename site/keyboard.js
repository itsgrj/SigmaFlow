// The Mac keyboard, ported from componentry.dev's MacKeyboard
// (components/ui/mac-keyboard.tsx, https://componentry.dev/docs/components/mac-keyboard),
// MIT License, Copyright (c) 2026 Harsh Jadhav; the full licence is in vendor/componentry-LICENSE.txt.
//
// The original is React and Tailwind. This is the same layout, classes and behaviour in plain
// JavaScript, so the site keeps no build step: every row and key in the order the source lists
// them, flex {width} with aspect-ratio {width}/1, the same inset shadows in light and dark, and
// a key goes down (translate-y 1px, scale 0.98, no shadow) while its KeyboardEvent.code is held,
// found by keyCode or inferred from the label exactly as MacKey does. The click sound is left out
// (soundSrc ""). Icons are lucide's (ISC), inlined. Styles are in site.css under .mk.

(function () {
  const icons = {
    Sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/>',
    LayoutGrid: '<rect width="7" height="7" x="3" y="3" rx="1"/><rect width="7" height="7" x="14" y="3" rx="1"/><rect width="7" height="7" x="14" y="14" rx="1"/><rect width="7" height="7" x="3" y="14" rx="1"/>',
    Search: '<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>',
    Mic: '<path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"/><path d="M19 10v2a7 7 0 0 1-14 0v-2"/><line x1="12" x2="12" y1="19" y2="22"/>',
    Moon: '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>',
    SkipBack: '<polygon points="19 20 9 12 19 4 19 20"/><line x1="5" x2="5" y1="19" y2="5"/>',
    Play: '<polygon points="6 3 20 12 6 21 6 3"/>',
    SkipForward: '<polygon points="5 4 15 12 5 20 5 4"/><line x1="19" x2="19" y1="5" y2="19"/>',
    VolumeX: '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><line x1="22" x2="16" y1="9" y2="15"/><line x1="16" x2="22" y1="9" y2="15"/>',
    Volume1: '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/>',
    Volume2: '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/>',
    Lock: '<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>',
    Globe: '<circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/>',
    ChevronUp: '<path d="m18 15-6-6-6 6"/>',
    Option: '<path d="M3 3h6l6 18h6"/><path d="M14 3h7"/>',
    Command: '<path d="M15 6v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3"/>',
    ArrowLeft: '<path d="m12 19-7-7 7-7"/><path d="M19 12H5"/>',
    ArrowRight: '<path d="M5 12h14"/><path d="m12 5 7 7-7 7"/>',
    ArrowUp: '<path d="m5 12 7-7 7 7"/><path d="M12 19V5"/>',
    ArrowDown: '<path d="M12 5v14"/><path d="m19 12-7 7-7-7"/>',
  };
  const icon = (name, cls, filled) =>
    `<svg class="${cls}" viewBox="0 0 24 24" fill="${filled ? 'currentColor' : 'none'}" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${icons[name]}</svg>`;

  // MacKey's label inference, as in the source.
  const symbolMap = {
    '-': 'Minus', '=': 'Equal', '[': 'BracketLeft', ']': 'BracketRight', '\\': 'Backslash',
    ';': 'Semicolon', "'": 'Quote', ',': 'Comma', '.': 'Period', '/': 'Slash', '`': 'Backquote',
    delete: 'Backspace', tab: 'Tab', 'caps lock': 'CapsLock', return: 'Enter', space: 'Space',
  };
  function codesFor(k) {
    if (k.keyCode) return [].concat(k.keyCode);
    if (typeof k.label !== 'string') return [];
    const l = k.label.toLowerCase();
    if (/^[0-9]$/.test(l)) return ['Digit' + l];
    if (/^[a-z]$/.test(l)) return ['Key' + l.toUpperCase()];
    return symbolMap[l] ? [symbolMap[l]] : [];
  }

  const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;');

  // One MacKey: the wrapper (flex, aspect-ratio) and the key face.
  function macKey(k) {
    const w = k.width || 1;
    const wrapStyle = `flex:${w};${k.noAspectRatio ? '' : `aspect-ratio:${w}/1;`}`;
    let inner = '';
    if (k.icon && !k.label && !k.subLabel && !k.children) {
      // Icon only keys (F-keys): flex-col items-center justify-between h-full py-2
      inner = `<div class="mk-iconkey"><span class="mk-icon15">${icon(k.icon, 'mk-i4', k.filled)}</span>` +
        (k.iconLabel ? `<span class="mk-iconlabel">${k.iconLabel}</span>` : '') + `</div>`;
    } else if (k.subLabel) {
      // Number and symbol keys
      inner = `<div class="mk-dual"><span class="mk-sub">${esc(k.subLabel)}</span><span class="mk-main">${esc(k.label)}</span></div>`;
    } else if (typeof k.label === 'string' && k.label.length === 1) {
      inner = `<span class="mk-letter">${esc(k.label)}</span>`;
    } else if (k.label && !k.children) {
      inner = `<span class="mk-word">${esc(k.label)}</span>`;
    }
    if (k.children) inner += k.children;
    const codes = codesFor(k);
    return `<div class="mk-wrap" style="${wrapStyle}"><div class="mk-key ${k.cls || ''}"${codes.length ? ` data-codes="${codes.join(' ')}"` : ''}${k.style ? ` style="${k.style}"` : ''}>${inner}</div></div>`;
  }
  const row = (keys) => `<div class="mk-row">${keys.map(macKey).join('')}</div>`;
  const mod = (code, name, side) => ({
    width: name === 'Command' ? 1.5 : name === 'Option' ? 1.25 : 1,
    keyCode: code,
    cls: side === 'right' ? 'mk-mod-right' : 'mk-mod-left',
    // In the source the label is passed too, but MacKey renders no label once an icon is a child.
    children: icon(name, 'mk-i4 ' + (side === 'right' ? 'mk-tr' : 'mk-tl')),
  });

  const layout = [
    // Row 1: Esc, F1-F12, Touch ID
    [
      { width: 1.5, keyCode: 'Escape', cls: 'mk-esc', children: 'esc' },
      ...['Sun', 'Sun', 'LayoutGrid', 'Search', 'Mic', 'Moon', 'SkipBack', 'Play', 'SkipForward', 'VolumeX', 'Volume1', 'Volume2']
        .map((name, i) => ({ width: 1, keyCode: 'F' + (i + 1), icon: name, iconLabel: 'F' + (i + 1), filled: i >= 6 && i <= 8 })),
      { width: 1, icon: 'Lock' },
    ],
    // Row 2: Numbers
    [
      ...[['`', '~'], ['1', '!'], ['2', '@'], ['3', '#'], ['4', '$'], ['5', '%'], ['6', '^'], ['7', '&'], ['8', '*'], ['9', '('], ['0', ')'], ['-', '_'], ['=', '+']]
        .map(([label, subLabel]) => ({ width: 1, label, subLabel })),
      { width: 1.5, cls: 'mk-end', label: 'delete' },
    ],
    // Row 3: Tab
    [
      { width: 1.5, cls: 'mk-start', label: 'tab' },
      ...'QWERTYUIOP'.split('').map((label) => ({ width: 1, label })),
      { width: 1, label: '[', subLabel: '{' }, { width: 1, label: ']', subLabel: '}' }, { width: 1, label: '\\', subLabel: '|' },
    ],
    // Row 4: Caps
    [
      { width: 1.75, cls: 'mk-start mk-caps', label: '',
        children: '<span class="mk-capslabel">caps lock</span><div class="mk-capsdot"></div>' },
      ...'ASDFGHJKL'.split('').map((label) => ({ width: 1, label })),
      { width: 1, label: ';', subLabel: ':' }, { width: 1, label: "'", subLabel: '"' },
      { width: 1.75, cls: 'mk-end', label: 'return' },
    ],
    // Row 5: Shift
    [
      { width: 2.25, keyCode: 'ShiftLeft', cls: 'mk-start', label: 'shift' },
      ...'ZXCVBNM'.split('').map((label) => ({ width: 1, label })),
      { width: 1, label: ',', subLabel: '<' }, { width: 1, label: '.', subLabel: '>' }, { width: 1, label: '/', subLabel: '?' },
      { width: 2.25, keyCode: 'ShiftRight', cls: 'mk-end', label: 'shift' },
    ],
  ];

  function bottomRow() {
    const keys = [
      Object.assign(mod(null, 'Globe', 'left'), { keyCode: undefined }),
      mod('ControlLeft', 'ChevronUp', 'left'),
      mod('AltLeft', 'Option', 'left'),
      mod('MetaLeft', 'Command', 'left'),
      { width: 4, keyCode: 'Space' },
      mod('MetaRight', 'Command', 'right'),
      mod('AltRight', 'Option', 'right'),
    ];
    keys[0].width = 1; // fn
    const arrows =
      `<div class="mk-arrows" style="flex:3">` +
      macKey({ width: 1, keyCode: 'ArrowLeft', cls: 'mk-hfull', children: icon('ArrowLeft', 'mk-i4') }) +
      `<div class="mk-updown">` +
      macKey({ width: 1, noAspectRatio: true, keyCode: 'ArrowUp', cls: 'mk-arrowsmall', children: icon('ArrowUp', 'mk-i3') }) +
      macKey({ width: 1, noAspectRatio: true, keyCode: 'ArrowDown', cls: 'mk-arrowsmall', children: icon('ArrowDown', 'mk-i3') }) +
      `</div>` +
      macKey({ width: 1, keyCode: 'ArrowRight', cls: 'mk-hfull', children: icon('ArrowRight', 'mk-i4') }) +
      `</div>`;
    return `<div class="mk-row">${keys.map(macKey).join('')}${arrows}</div>`;
  }

  // The keyboard listens to the window itself, as the component does: every key held anywhere
  // on the page goes down on screen. `onlyKeys` draws the "isolated keys" variant instead.
  function mount(el, { onlyKeys } = {}) {
    if (onlyKeys) {
      el.classList.add('mk', 'mk-isolated');
      el.innerHTML = onlyKeys.map(macKey).join('');
    } else {
      el.classList.add('mk', 'mk-full');
      el.innerHTML = layout.map(row).join('') + bottomRow();
    }
    const keys = [...el.querySelectorAll('[data-codes]')];
    const active = new Set();
    const paint = () => keys.forEach((k) =>
      k.classList.toggle('is-active', k.dataset.codes.split(' ').some((c) => active.has(c))));
    const down = (e) => { if (e.repeat) return; active.add(e.code); paint(); };
    const up = (e) => { active.delete(e.code); paint(); };
    // macOS sends no keyup for other keys while ⌘ is held, so letting go of ⌘ lifts everything.
    const upMeta = (e) => { if (e.key === 'Meta') { active.clear(); paint(); } };
    addEventListener('keydown', down);
    addEventListener('keyup', up);
    addEventListener('keyup', upMeta);
    addEventListener('blur', () => { active.clear(); paint(); });
    return {
      el,
      keyFor: (code) => keys.find((k) => k.dataset.codes.split(' ').includes(code)),
      press(code, on) { on ? active.add(code) : active.delete(code); paint(); },
    };
  }

  window.MacKeyboard = { mount, icon };
})();
