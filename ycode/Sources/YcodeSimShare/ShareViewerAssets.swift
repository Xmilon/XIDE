// The built-in web viewer the share server serves: Ycode's own HTML, CSS,
// JavaScript and icon (no third-party code, nothing loaded from elsewhere;
// the server's Content-Security-Policy allows only its own files). It speaks
// the display stream (display-stream.md) over a WebSocket: H.264 decoded
// with WebCodecs, JPEG tiles with createImageBitmap, zlib tiles with
// DecompressionStream; touches from pointer events (several fingers on a
// phone), keys as USB HID usages, the device's hardware buttons, and the
// device's sound (Opus through WebCodecs, or PCM) once the viewer turns it on.

import Foundation

public enum ShareViewerAssets {
    public struct Asset: Sendable {
        public let type: String
        public let body: [UInt8]
    }

    public static func asset(_ path: String) -> Asset? {
        switch path {
        case "/", "/index.html": Asset(type: "text/html; charset=utf-8", body: Array(html.utf8))
        case "/viewer.js": Asset(type: "text/javascript; charset=utf-8", body: Array(script.utf8))
        case "/viewer.css": Asset(type: "text/css; charset=utf-8", body: Array(style.utf8))
        case "/icon.svg": Asset(type: "image/svg+xml", body: Array(icon.utf8))
        default: nil
        }
    }

    public static let html = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, user-scalable=no">
    <meta name="referrer" content="no-referrer">
    <meta name="color-scheme" content="dark">
    <title>Shared Device — XIDE</title>
    <link rel="icon" href="/icon.svg" type="image/svg+xml">
    <link rel="stylesheet" href="/viewer.css">
    </head>
    <body>
    <header class="glass bar top" id="top">
      <div class="title"><span id="name">Connecting…</span><span class="sub" id="os"></span></div>
      <div class="pills">
        <span class="pill" id="status"><span class="dot"></span><span id="statusText">Connecting</span></span>
        <span class="pill mode" id="mode" hidden></span>
        <span class="pill" id="viewers" hidden></span>
      </div>
    </header>
    <main id="stage">
      <div id="device"><canvas id="screen" tabindex="0" aria-label="The shared device’s screen"></canvas></div>
      <div id="stats" class="glass stats" hidden></div>
    </main>
    <nav class="glass bar bottom" id="controls" aria-label="Device controls"></nav>
    <div id="toast" class="glass toast" role="status" hidden></div>
    <div id="sheet" class="scrim" hidden>
      <div class="glass card" role="alertdialog" aria-labelledby="sheetTitle">
        <h2 id="sheetTitle"></h2>
        <p id="sheetText"></p>
        <button id="sheetButton" class="prominent" hidden></button>
      </div>
    </div>
    <script src="/viewer.js"></script>
    </body>
    </html>
    """

    public static let style = """
    :root {
      --glass: rgba(40, 40, 44, 0.55);
      --glass-rim: rgba(255, 255, 255, 0.14);
      --label: rgba(255, 255, 255, 0.92);
      --secondary: rgba(235, 235, 245, 0.6);
      --accent: #0a84ff;
      --green: #30d158;
      --orange: #ff9f0a;
      --red: #ff453a;
      font-family: -apple-system, BlinkMacSystemFont, "Inter", "Segoe UI", system-ui, sans-serif;
      color: var(--label);
    }
    * { box-sizing: border-box; }
    html, body { margin: 0; height: 100%; overflow: hidden; overscroll-behavior: none; }
    body {
      background: radial-gradient(120% 90% at 50% 0%, #2b2d36 0%, #15161b 55%, #0c0c0f 100%);
      -webkit-user-select: none; user-select: none; -webkit-tap-highlight-color: transparent;
    }
    .glass {
      background: var(--glass);
      -webkit-backdrop-filter: blur(28px) saturate(170%); backdrop-filter: blur(28px) saturate(170%);
      border: 0.5px solid var(--glass-rim);
      box-shadow: 0 8px 32px rgba(0, 0, 0, 0.35), inset 0 1px 0 rgba(255, 255, 255, 0.08);
    }
    .bar { position: fixed; left: 50%; transform: translateX(-50%); z-index: 2; border-radius: 999px; display: flex; align-items: center; }
    .bar.top { top: max(12px, env(safe-area-inset-top)); gap: 14px; padding: 6px 8px 6px 18px; max-width: calc(100vw - 24px); }
    .bar.bottom { bottom: max(14px, env(safe-area-inset-bottom)); gap: 2px; padding: 6px; }
    .bar.bottom:empty { display: none; }
    .title { display: flex; flex-direction: column; line-height: 1.15; min-width: 0; }
    #name { font-size: 13px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .sub { font-size: 11px; color: var(--secondary); white-space: nowrap; }
    .pills { display: flex; gap: 6px; }
    .pill { display: inline-flex; align-items: center; gap: 6px; height: 26px; padding: 0 11px; border-radius: 999px; font-size: 12px; font-weight: 500;
      background: rgba(255, 255, 255, 0.08); white-space: nowrap; }
    .pill.mode.control { background: rgba(10, 132, 255, 0.28); }
    .dot { width: 7px; height: 7px; border-radius: 50%; background: var(--orange); }
    .live .dot { background: var(--green); box-shadow: 0 0 6px rgba(48, 209, 88, 0.8); }
    .stopped .dot { background: var(--red); }
    main { position: fixed; inset: 0; display: flex; align-items: center; justify-content: center; }
    #device { position: relative; border-radius: 40px; overflow: hidden; background: #000;
      box-shadow: 0 0 0 1px rgba(255, 255, 255, 0.10), 0 24px 80px rgba(0, 0, 0, 0.6); }
    #screen { display: block; width: 100%; height: 100%; touch-action: none; outline: none; cursor: default; }
    #screen.control { cursor: pointer; }
    #screen:focus-visible { box-shadow: inset 0 0 0 3px var(--accent); }
    button { font: inherit; color: inherit; }
    .control-button { width: 44px; height: 44px; border-radius: 999px; border: 0; background: transparent; display: inline-flex;
      align-items: center; justify-content: center; cursor: pointer; touch-action: none; }
    .control-button:hover { background: rgba(255, 255, 255, 0.10); }
    .control-button:active, .control-button.on { background: rgba(255, 255, 255, 0.20); }
    .control-button.on svg { color: var(--accent); }
    .control-button svg { width: 22px; height: 22px; color: var(--label); }
    .separator { width: 1px; height: 22px; background: rgba(255, 255, 255, 0.16); margin: 0 4px; }
    .stats { position: fixed; top: 76px; right: 14px; border-radius: 14px; padding: 10px 14px; font: 11px/1.5 ui-monospace, "SF Mono", Menlo, monospace;
      color: var(--secondary); z-index: 2; white-space: pre; }
    .toast { position: fixed; left: 50%; transform: translateX(-50%); bottom: 88px; border-radius: 999px; padding: 9px 16px; font-size: 13px; z-index: 3; }
    .scrim { position: fixed; inset: 0; background: rgba(0, 0, 0, 0.35); display: flex; align-items: center; justify-content: center; z-index: 4; }
    .card { width: min(340px, calc(100vw - 40px)); border-radius: 26px; padding: 22px 22px 18px; text-align: center; }
    .card h2 { margin: 0 0 6px; font-size: 17px; font-weight: 600; }
    .card p { margin: 0 0 14px; font-size: 13px; color: var(--secondary); line-height: 1.4; }
    .prominent { width: 100%; height: 44px; border: 0; border-radius: 999px; background: var(--accent); color: white; font-size: 15px; font-weight: 600; cursor: pointer; }
    [hidden] { display: none !important; }
    @media (max-width: 520px) { .bar.top .sub { display: none; } #viewers { display: none !important; } }
    """

    public static let icon = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect x="4" y="4" width="56" height="56" rx="14" fill="#1c1c22"/>\
    <rect x="21" y="12" width="22" height="40" rx="6" fill="none" stroke="#0a84ff" stroke-width="3.5"/>\
    <path d="M32 40V22m-6.5 6.5L32 22l6.5 6.5" fill="none" stroke="#fff" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/></svg>
    """

    public static let script = #"""
    'use strict';
    (() => {
    const $ = (id) => document.getElementById(id);
    const params = new URLSearchParams(location.search);
    const token = decodeURIComponent(location.hash.slice(1));
    const autotest = params.get('autotest') === '1';
    const forced = params.get('decoder');
    const canvas = $('screen');
    const ctx = canvas.getContext('2d', { alpha: false, desynchronized: true });
    const S = {
      ws: null, mode: 'watch', hello: null, ended: false, seq: 0, pointers: new Map(), dirty: false,
      pending: new Map(), latencies: [], ages: [], frames: 0, bytes: 0, rtts: [], offset: null, pings: new Map(),
      encoding: '', decoder: null, decoderCodec: '', waitKey: false, meta: new Map(), chain: Promise.resolve(), depth: 0,
      sameClock: false, sound: false, audio: null, audioDecoder: null, audioNext: 0, keyboard: false, stats: false,
      shots: new Map(), shotToken: 1, fpsWindow: [], kbWindow: [], errors: [], decoders: [], audioCodecs: [], phase: 'connecting',
      swipeLatencies: [], expires: null,
    };

    // ---- Icons (XIDE's own drawings) ----
    const ICON = {
      home: '<circle cx="12" cy="12" r="7.5" fill="none" stroke="currentColor" stroke-width="1.8"/>',
      lock: '<rect x="5.5" y="10.5" width="13" height="9.5" rx="2.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5" fill="none" stroke="currentColor" stroke-width="1.8"/>',
      volumeDown: '<path d="M4 9.5h3l4.5-3.8v12.6L7 14.5H4z" fill="currentColor"/><path d="M15 12h5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
      volumeUp: '<path d="M4 9.5h3l4.5-3.8v12.6L7 14.5H4z" fill="currentColor"/><path d="M15 12h5M17.5 9.5v5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
      side: '<rect x="7" y="3.5" width="10" height="17" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M19.5 8v5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
      action: '<rect x="7" y="3.5" width="10" height="17" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M4.5 7v3" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
      screenshot: '<rect x="3.5" y="6.5" width="17" height="12.5" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><circle cx="12" cy="12.75" r="3.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M8.5 6.5l1.3-2h4.4l1.3 2" fill="none" stroke="currentColor" stroke-width="1.8"/>',
      sound: '<path d="M4 9.5h3l4.5-3.8v12.6L7 14.5H4z" fill="currentColor"/><path d="M15 9a4 4 0 0 1 0 6M17.5 6.5a7.5 7.5 0 0 1 0 11" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
      keyboard: '<rect x="2.5" y="6.5" width="19" height="11" rx="2.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M6 10h1M9.5 10h1M13 10h1M16.5 10h1M7.5 14h9" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
      stats: '<path d="M5 19V12M10 19V6M15 19v-9M20 19V9" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
      fullscreen: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    };
    const BUTTONS = { home: 1, lock: 2, volumeUp: 3, volumeDown: 4, side: 5, action: 6 };
    const TITLES = { home: 'Home', lock: 'Lock', volumeUp: 'Volume Up', volumeDown: 'Volume Down', side: 'Side Button', action: 'Action Button',
      screenshot: 'Save Screenshot', sound: 'Play Sound', keyboard: 'Send Keyboard Input', stats: 'Show Statistics', fullscreen: 'Full Screen' };

    function svg(name) { return '<svg viewBox="0 0 24 24" aria-hidden="true">' + ICON[name] + '</svg>'; }

    function toast(text, ms) {
      const t = $('toast'); t.textContent = text; t.hidden = false;
      clearTimeout(toast.timer); toast.timer = setTimeout(() => { t.hidden = true; }, ms || 2600);
    }

    function sheet(title, text, button, action) {
      $('sheetTitle').textContent = title; $('sheetText').textContent = text;
      const b = $('sheetButton'); b.hidden = !button; b.textContent = button || '';
      b.onclick = () => { $('sheet').hidden = true; if (action) action(); };
      $('sheet').hidden = false;
    }

    function setStatus(phase, text) {
      S.phase = phase;
      const p = $('status'); p.className = 'pill ' + (phase === 'live' ? 'live' : phase === 'stopped' ? 'stopped' : '');
      $('statusText').textContent = text;
    }

    // ---- Wire format (display-stream.md §2) ----
    function message(type, payloadLength, fill) {
      const buf = new ArrayBuffer(1 + payloadLength); const dv = new DataView(buf);
      dv.setUint8(0, type); fill(dv, 1); return buf;
    }
    function send(buf) { if (S.ws && S.ws.readyState === 1) S.ws.send(buf); }
    function nextSeq(now) { S.seq = (S.seq + 1) >>> 0; S.pending.set(S.seq, now || performance.now()); if (S.pending.size > 256) S.pending.delete(S.pending.keys().next().value); return S.seq; }

    function sendTouch(changedId, phase) {
      const now = performance.now();
      const list = [];
      for (const [id, p] of S.pointers) list.push({ f: p.finger, ph: id === changedId ? phase : 1, x: p.x, y: p.y });
      if (!list.length) return null;
      const seq = nextSeq(now);
      send(message(0x82, 5 + 12 * list.length, (dv, o) => {
        dv.setUint32(o, seq, true); dv.setUint8(o + 4, list.length);
        list.forEach((c, i) => { const at = o + 5 + 12 * i; dv.setUint8(at, c.f); dv.setUint8(at + 1, c.ph); dv.setUint16(at + 2, 0, true);
          dv.setFloat32(at + 4, c.x, true); dv.setFloat32(at + 8, c.y, true); });
      }));
      return seq;
    }
    function sendKey(usage, down) {
      const seq = nextSeq();
      send(message(0x83, 10, (dv, o) => { dv.setUint32(o, seq, true); dv.setUint8(o + 4, down ? 1 : 0); dv.setUint8(o + 5, 0);
        dv.setUint16(o + 6, 7, true); dv.setUint16(o + 8, usage, true); }));
    }
    function sendButton(code, down) {
      const seq = nextSeq();
      send(message(0x84, 6, (dv, o) => { dv.setUint32(o, seq, true); dv.setUint8(o + 4, code); dv.setUint8(o + 5, down ? 1 : 0); }));
    }
    function requestKeyframe() { send(message(0x86, 0, () => {})); }
    function ping() {
      const token = Math.floor(Math.random() * 2 ** 31);
      S.pings.set(token, performance.now());
      send(message(0x85, 8, (dv, o) => { dv.setBigUint64(o, BigInt(token), true); }));
    }

    // ---- Touch input ----
    function devicePoint(e) {
      const r = canvas.getBoundingClientRect(); const h = S.hello;
      const x = (e.clientX - r.left) / r.width * h.pointWidth, y = (e.clientY - r.top) / r.height * h.pointHeight;
      return { x: Math.min(Math.max(x, 0), h.pointWidth), y: Math.min(Math.max(y, 0), h.pointHeight) };
    }
    function freeFinger() { const used = new Set([...S.pointers.values()].map((p) => p.finger)); for (let f = 0; f < 10; f++) if (!used.has(f)) return f; return -1; }
    canvas.addEventListener('pointerdown', (e) => {
      canvas.focus({ preventScroll: true });
      if (S.mode !== 'control' || !S.hello || (e.pointerType === 'mouse' && e.button !== 0)) return;
      const f = freeFinger(); if (f < 0) return;
      e.preventDefault(); canvas.setPointerCapture(e.pointerId);
      S.pointers.set(e.pointerId, Object.assign({ finger: f }, devicePoint(e)));
      sendTouch(e.pointerId, 0);
    });
    canvas.addEventListener('pointermove', (e) => {
      const p = S.pointers.get(e.pointerId); if (!p) return;
      e.preventDefault(); Object.assign(p, devicePoint(e));
      if (!S.dirty) { S.dirty = true; requestAnimationFrame(() => { S.dirty = false; if (S.pointers.size) sendTouch(-1, 1); }); }
    });
    function endPointer(e, phase) {
      const p = S.pointers.get(e.pointerId); if (!p) return;
      e.preventDefault(); Object.assign(p, devicePoint(e)); sendTouch(e.pointerId, phase); S.pointers.delete(e.pointerId);
    }
    canvas.addEventListener('pointerup', (e) => endPointer(e, 2));
    canvas.addEventListener('pointercancel', (e) => endPointer(e, 3));
    canvas.addEventListener('contextmenu', (e) => e.preventDefault());
    window.addEventListener('blur', () => { for (const id of [...S.pointers.keys()]) { sendTouch(id, 3); S.pointers.delete(id); } releaseKeys(); });

    // ---- Keyboard (USB HID usages, page 7) ----
    const KEYS = { Enter: 40, Escape: 41, Backspace: 42, Tab: 43, Space: 44, Minus: 45, Equal: 46, BracketLeft: 47, BracketRight: 48,
      Backslash: 49, Semicolon: 51, Quote: 52, Backquote: 53, Comma: 54, Period: 55, Slash: 56, CapsLock: 57, Delete: 76, Home: 74,
      PageUp: 75, End: 77, PageDown: 78, ArrowRight: 79, ArrowLeft: 80, ArrowDown: 81, ArrowUp: 82, ControlLeft: 224, ShiftLeft: 225,
      AltLeft: 226, MetaLeft: 227, ControlRight: 228, ShiftRight: 229, AltRight: 230, MetaRight: 231 };
    for (let i = 0; i < 26; i++) KEYS['Key' + String.fromCharCode(65 + i)] = 4 + i;
    for (let i = 1; i <= 9; i++) KEYS['Digit' + i] = 29 + i;
    KEYS.Digit0 = 39;
    for (let i = 1; i <= 12; i++) KEYS['F' + i] = 57 + i;
    const keysDown = new Set();
    function keyboardActive() { return S.mode === 'control' && (S.keyboard || document.activeElement === canvas); }
    window.addEventListener('keydown', (e) => {
      if (!keyboardActive()) return; const u = KEYS[e.code]; if (!u) return;
      e.preventDefault(); if (e.repeat || keysDown.has(u)) return; keysDown.add(u); sendKey(u, true);
    });
    window.addEventListener('keyup', (e) => {
      const u = KEYS[e.code]; if (!u || !keysDown.has(u)) return; e.preventDefault(); keysDown.delete(u); sendKey(u, false);
    });
    function releaseKeys() { for (const u of keysDown) sendKey(u, false); keysDown.clear(); }

    // ---- Controls ----
    function buildControls() {
      const nav = $('controls'); nav.innerHTML = '';
      const add = (name, handlers) => {
        const b = document.createElement('button'); b.className = 'control-button'; b.innerHTML = svg(name);
        b.title = TITLES[name]; b.setAttribute('aria-label', TITLES[name]); b.dataset.name = name;
        if (handlers.press) {
          b.addEventListener('pointerdown', (e) => { e.preventDefault(); b.setPointerCapture(e.pointerId); handlers.press(true); });
          b.addEventListener('pointerup', () => handlers.press(false));
          b.addEventListener('pointercancel', () => handlers.press(false));
        } else { b.addEventListener('click', () => handlers.click(b)); }
        nav.appendChild(b); return b;
      };
      const sep = () => { const s = document.createElement('span'); s.className = 'separator'; nav.appendChild(s); };
      const offered = (S.hello && S.hello.buttons) || [];
      if (S.mode === 'control') {
        let any = false;
        for (const n of ['home', 'lock', 'side', 'action', 'volumeDown', 'volumeUp']) {
          if (!offered.includes(n)) continue; any = true;
          add(n, { press: (down) => sendButton(BUTTONS[n], down) });
        }
        add('keyboard', { click: (b) => { S.keyboard = !S.keyboard; b.classList.toggle('on', S.keyboard); if (S.keyboard) canvas.focus(); else releaseKeys();
          toast(S.keyboard ? 'Typing goes to the device' : 'Keyboard input off'); } });
        if (any) sep();
      }
      add('screenshot', { click: screenshot });
      if (S.hello && S.hello.audio && S.hello.audio.length) add('sound', { click: (b) => toggleSound(b) });
      add('stats', { click: (b) => { S.stats = !S.stats; b.classList.toggle('on', S.stats); $('stats').hidden = !S.stats; } });
      if (document.fullscreenEnabled) add('fullscreen', { click: () => { if (document.fullscreenElement) document.exitFullscreen(); else document.documentElement.requestFullscreen(); } });
    }

    function screenshot() {
      const token = S.shotToken++; S.shots.set(token, true);
      send(message(0x87, 4, (dv, o) => dv.setUint32(o, token, true)));
    }
    function savedShot(png) {
      if (!png.length) { toast('No screenshot available yet'); return; }
      const a = document.createElement('a'); const url = URL.createObjectURL(new Blob([png], { type: 'image/png' }));
      const name = (S.hello ? S.hello.deviceName : 'Device') + ' ' + new Date().toISOString().replace(/[:T]/g, '-').slice(0, 19) + '.png';
      a.href = url; a.download = name; document.body.appendChild(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 5000);
      toast('Screenshot saved');
    }

    // ---- Layout ----
    function layout() {
      if (!S.hello) return;
      const h = S.hello; const portrait = h.pointHeight >= h.pointWidth;
      const availW = window.innerWidth - 24, availH = window.innerHeight - 160;
      const scale = Math.min(availW / h.pointWidth, availH / h.pointHeight);
      const w = Math.max(80, Math.floor(h.pointWidth * scale)), ht = Math.max(80, Math.floor(h.pointHeight * scale));
      const d = $('device'); d.style.width = w + 'px'; d.style.height = ht + 'px';
      const type = (h.deviceType || h.model || '').toLowerCase();
      const k = type.includes('ipad') ? 0.045 : type.includes('watch') ? 0.22 : type.includes('vision') || type.includes('tv') ? 0.012 : 0.125;
      d.style.borderRadius = Math.round(Math.min(w, ht) * k) + 'px';
      d.style.marginTop = (portrait ? 8 : 0) + 'px';
    }
    window.addEventListener('resize', layout);

    // ---- Frames ----
    function codecString(au) {
      for (let i = 0; i + 4 < au.length; i++) {
        if (au[i] === 0 && au[i + 1] === 0 && au[i + 2] === 1 && (au[i + 3] & 0x1f) === 7) {
          const hex = (b) => b.toString(16).padStart(2, '0');
          return 'avc1.' + hex(au[i + 4]) + hex(au[i + 5]) + hex(au[i + 6]);
        }
      }
      return null;
    }
    function ensureVideo(au, w, h) {
      const codec = codecString(au);
      if (S.decoder && (!codec || codec === S.decoderCodec) && S.decoder.state === 'configured') return true;
      if (!codec) return false;
      if (S.decoder) { try { S.decoder.close(); } catch (e) {} }
      S.decoder = new VideoDecoder({
        output: (frame) => {
          const m = S.meta.get(frame.timestamp); S.meta.delete(frame.timestamp);
          if (canvas.width !== frame.displayWidth || canvas.height !== frame.displayHeight) { canvas.width = frame.displayWidth; canvas.height = frame.displayHeight; }
          ctx.drawImage(frame, 0, 0); frame.close(); presented(m);
        },
        error: (e) => { S.errors.push('video: ' + e.message); S.decoder = null; S.waitKey = true; requestKeyframe(); },
      });
      S.decoder.configure({ codec, codedWidth: w, codedHeight: h, optimizeForLatency: true });
      S.decoderCodec = codec;
      return true;
    }
    function frame(u8, dv) {
      const f = { seq: Number(dv.getBigUint64(1, true)), ns: dv.getBigUint64(17, true), input: dv.getUint32(25, true), w: dv.getUint16(29, true),
        h: dv.getUint16(31, true), enc: u8[33], full: (u8[34] & 1) !== 0, tiles: [], received: performance.now(), bytes: u8.length };
      let n = dv.getUint16(35, true), at = 37;
      while (n-- > 0 && at + 12 <= u8.length) {
        const len = dv.getUint32(at + 8, true);
        f.tiles.push({ x: dv.getUint16(at, true), y: dv.getUint16(at + 2, true), w: dv.getUint16(at + 4, true), h: dv.getUint16(at + 6, true),
          data: u8.subarray(at + 12, at + 12 + len) });
        at += 12 + len;
      }
      S.bytes += u8.length; S.kbWindow.push([f.received, u8.length]);
      if (f.enc === 3) {
        S.encoding = 'H.264 (WebCodecs)';
        if (S.waitKey && !f.full) return;
        const au = f.tiles.length ? f.tiles[0].data : null; if (!au) return;
        if (f.full && !ensureVideo(au, f.w, f.h)) return;
        if (!S.decoder || S.decoder.state !== 'configured') { S.waitKey = true; requestKeyframe(); return; }
        if (S.decoder.decodeQueueSize > 4 && !f.full) { S.waitKey = true; requestKeyframe(); return; }
        S.waitKey = false;
        S.meta.set(f.seq, f);
        try { S.decoder.decode(new EncodedVideoChunk({ type: f.full ? 'key' : 'delta', timestamp: f.seq, data: au })); }
        catch (e) { S.errors.push('decode: ' + e.message); S.waitKey = true; requestKeyframe(); }
        return;
      }
      if (S.depth > 4 && !f.full) { requestKeyframe(); return; }
      S.depth++;
      S.chain = S.chain.then(() => drawTiles(f)).catch((e) => { S.errors.push('tiles: ' + e.message); requestKeyframe(); })
        .finally(() => { S.depth--; });
    }
    async function drawTiles(f) {
      if (canvas.width !== f.w || canvas.height !== f.h) { canvas.width = f.w; canvas.height = f.h; }
      if (f.enc === 1) {
        if (!S.encoding.startsWith('H.264')) S.encoding = 'JPEG tiles';
        const images = await Promise.all(f.tiles.map((t) => createImageBitmap(new Blob([t.data], { type: 'image/jpeg' }))));
        images.forEach((img, i) => { ctx.drawImage(img, f.tiles[i].x, f.tiles[i].y); img.close(); });
      } else if (f.enc === 2) {
        const pixels = await Promise.all(f.tiles.map((t) => new Response(new Blob([t.data]).stream().pipeThrough(new DecompressionStream('deflate'))).arrayBuffer()));
        pixels.forEach((buf, i) => {
          const t = f.tiles[i]; const p = new Uint8ClampedArray(buf);
          if (p.length < t.w * t.h * 4) return;
          for (let j = 0; j < p.length; j += 4) { const b = p[j]; p[j] = p[j + 2]; p[j + 2] = b; p[j + 3] = 255; }
          ctx.putImageData(new ImageData(p.subarray(0, t.w * t.h * 4), t.w, t.h), t.x, t.y);
        });
      } else { return; }
      presented(f);
    }
    function presented(f) {
      if (!f) return;
      const now = performance.now();
      S.frames++; S.fpsWindow.push(now);
      for (const [seq, sent] of S.pending) {
        if (seq <= f.input) { S.latencies.push(now - sent); if (S.latencies.length > 500) S.latencies.shift(); S.pending.delete(seq); if (S.swipeSeqs && S.swipeSeqs.has(seq)) S.swipeLatencies.push(now - sent); }
      }
      if (S.sameClock && S.offset !== null) {
        const serverNow = now * 1e6 + S.offset; const age = (serverNow - Number(f.ns)) / 1e6;
        if (age > -50 && age < 5000) { S.ages.push(age); if (S.ages.length > 500) S.ages.shift(); }
      }
      if (S.phase !== 'live' && S.phase !== 'paused') setStatus('live', 'Live');
    }

    // ---- Sound ----
    async function toggleSound(b) {
      S.sound = !S.sound; b.classList.toggle('on', S.sound);
      if (S.sound && !S.audio) { S.audio = new (window.AudioContext || window.webkitAudioContext)({ sampleRate: 48000, latencyHint: 'interactive' }); }
      if (S.audio) { if (S.sound) await S.audio.resume(); else await S.audio.suspend(); }
      S.ws && S.ws.readyState === 1 && S.ws.send(JSON.stringify({ type: 'audio', on: S.sound }));
      toast(S.sound ? 'Sound on' : 'Sound off');
    }
    function schedule(channels, frames, getChannel) {
      const a = S.audio; if (!a || !S.sound) return;
      const buf = a.createBuffer(channels, frames, 48000);
      for (let c = 0; c < channels; c++) buf.copyToChannel(getChannel(c), c);
      const src = a.createBufferSource(); src.buffer = buf; src.connect(a.destination);
      const now = a.currentTime;
      if (S.audioNext < now + 0.02 || S.audioNext > now + 0.35) S.audioNext = now + 0.06;
      src.start(S.audioNext); S.audioNext += frames / 48000;
    }
    function audio(u8, dv) {
      if (!S.sound || !S.audio) return;
      const codec = u8[9], channels = u8[10], frames = dv.getUint16(11, true); const data = u8.subarray(17);
      if (codec === 1) {
        const pcm = new Int16Array(data.buffer.slice(data.byteOffset, data.byteOffset + frames * channels * 2));
        schedule(channels, frames, (c) => { const out = new Float32Array(frames); for (let i = 0; i < frames; i++) out[i] = pcm[i * channels + c] / 32768; return out; });
      } else if (codec === 2 && 'AudioDecoder' in window) {
        if (!S.audioDecoder) {
          S.audioDecoder = new AudioDecoder({
            output: (d) => { const n = d.numberOfFrames, ch = d.numberOfChannels;
              schedule(ch, n, (c) => { const out = new Float32Array(n); d.copyTo(out, { planeIndex: c, format: 'f32-planar' }); return out; }); d.close(); },
            error: (e) => { S.errors.push('audio: ' + e.message); S.audioDecoder = null; },
          });
          S.audioDecoder.configure({ codec: 'opus', sampleRate: 48000, numberOfChannels: channels });
        }
        S.audioDecoder.decode(new EncodedAudioChunk({ type: 'key', timestamp: Number(dv.getBigUint64(1, true) / 1000n), data }));
      }
    }

    // ---- Statistics ----
    function percentile(a, p) { if (!a.length) return null; const s = [...a].sort((x, y) => x - y); return s[Math.min(s.length - 1, Math.floor(p * s.length))]; }
    function fmt(v) { return v === null ? '—' : v.toFixed(0) + ' ms'; }
    setInterval(() => {
      const now = performance.now();
      S.fpsWindow = S.fpsWindow.filter((t) => now - t < 1000); S.kbWindow = S.kbWindow.filter((x) => now - x[0] < 1000);
      if (!S.stats) return;
      const kb = S.kbWindow.reduce((s, x) => s + x[1], 0) / 1024;
      $('stats').textContent = 'Encoding   ' + (S.encoding || '—') + '\nFrames/s   ' + S.fpsWindow.length + '\nData       ' + kb.toFixed(0) + ' KB/s'
        + '\nRound trip ' + fmt(percentile(S.rtts, 0.5)) + '\nInput → screen p50 ' + fmt(percentile(S.latencies, 0.5))
        + (S.sameClock ? '\nFrame age  p50 ' + fmt(percentile(S.ages, 0.5)) : '');
    }, 500);
    setInterval(ping, 2000);

    // ---- The connection ----
    async function detect() {
      const out = [];
      if (forced) { out.push(forced); if (forced !== 'zlib') out.push('zlib'); }
      else {
        if ('VideoDecoder' in window) { try { const s = await VideoDecoder.isConfigSupported({ codec: 'avc1.640034', optimizeForLatency: true }); if (s.supported) out.push('h264'); } catch (e) {} }
        out.push('jpeg'); if ('DecompressionStream' in window) out.push('zlib');
      }
      const audioOut = [];
      if ('AudioDecoder' in window) { try { const s = await AudioDecoder.isConfigSupported({ codec: 'opus', sampleRate: 48000, numberOfChannels: 2 }); if (s.supported) audioOut.push('opus'); } catch (e) {} }
      audioOut.push('pcm');
      S.decoders = out; S.audioCodecs = audioOut;
    }

    function connect() {
      if (S.ended) return;
      const ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws');
      ws.binaryType = 'arraybuffer'; S.ws = ws;
      ws.onopen = () => ws.send(JSON.stringify({ type: 'hello', token, decoders: S.decoders, audio: S.audioCodecs,
        downscale: Math.min(window.screen.width, window.screen.height) < 500 && !S.decoders.includes('h264') ? 2 : 1, client: navigator.userAgent }));
      ws.onmessage = (ev) => {
        if (typeof ev.data === 'string') return control(JSON.parse(ev.data));
        const u8 = new Uint8Array(ev.data); const dv = new DataView(ev.data);
        switch (u8[0]) {
          case 0x01: deviceHello(JSON.parse(new TextDecoder().decode(u8.subarray(1)))); break;
          case 0x02: { const s = JSON.parse(new TextDecoder().decode(u8.subarray(1)));
            if (s.phase === 'booting') setStatus('connecting', 'Starting up'); else if (s.phase === 'stopping') setStatus('stopped', 'Shutting down');
            else if (S.phase !== 'paused') setStatus('live', 'Live'); break; }
          case 0x03: frame(u8, dv); break;
          case 0x04: { const t = Number(dv.getBigUint64(1, true)); const sent = S.pings.get(t); if (sent === undefined) break; S.pings.delete(t);
            const now = performance.now(); const rtt = now - sent; S.rtts.push(rtt); if (S.rtts.length > 30) S.rtts.shift();
            const off = Number(dv.getBigUint64(9, true)) - (sent + rtt / 2) * 1e6;
            if (S.offset === null || rtt <= Math.min(...S.rtts)) S.offset = off; break; }
          case 0x05: { const t = dv.getUint32(1, true); if (S.shots.delete(t)) savedShot(u8.subarray(5)); break; }
          case 0x06: toast(new TextDecoder().decode(u8.subarray(1)), 4000); break;
          case 0x09: audio(u8, dv); break;
          default: break;
        }
      };
      ws.onclose = () => {
        S.ws = null; if (S.decoder) { try { S.decoder.close(); } catch (e) {} S.decoder = null; }
        if (S.ended) return; setStatus('connecting', 'Reconnecting'); setTimeout(connect, 2000);
      };
    }

    function control(m) {
      switch (m.type) {
        case 'welcome':
          S.mode = m.mode; S.sameClock = !!m.sameClock; S.expires = m.expires;
          $('mode').hidden = false; $('mode').textContent = m.mode === 'control' ? 'Full Control' : 'View Only';
          $('mode').classList.toggle('control', m.mode === 'control'); canvas.classList.toggle('control', m.mode === 'control');
          if (m.stream === 'paused') pausedSheet(); buildControls(); break;
        case 'viewers': { const n = Number(m.count); $('viewers').hidden = n < 2; $('viewers').textContent = n + ' watching'; break; }
        case 'paused': setStatus('paused', 'Paused'); pausedSheet(m.reason); break;
        case 'resumed': $('sheet').hidden = true; setStatus('connecting', 'Connecting'); break;
        case 'reconnecting': setStatus('connecting', 'Reconnecting'); break;
        case 'notice': toast(m.message); break;
        case 'ended':
          S.ended = true; setStatus('stopped', m.reason === 'expired' ? 'Expired' : 'Ended');
          sheet(m.reason === 'expired' ? 'Link Expired' : m.reason === 'revoked' ? 'Sharing Stopped' : 'Not Available', m.message || ''); break;
        default: break;
      }
    }
    function pausedSheet(reason) {
      sheet('Paused', reason || 'The device’s own window in XIDE has the screen.', 'Resume', () => { S.ws && S.ws.send(JSON.stringify({ type: 'resume' })); });
    }
    function deviceHello(h) {
      S.hello = h; $('name').textContent = h.deviceName; $('os').textContent = h.osVersion || h.model || '';
      document.title = h.deviceName + ' — Shared from XIDE'; layout(); buildControls();
    }

    // ---- Self-test (?autotest=1): the first frame, then swipes, then a report to the server ----
    async function selfTest() {
      const wait = (ms) => new Promise((r) => setTimeout(r, ms));
      const t0 = performance.now();
      while (S.frames < 1 && performance.now() - t0 < 60000) await wait(200);
      const firstFrameMs = performance.now() - t0;
      console.log('autotest: ' + S.frames + ' frames (' + S.encoding + ') after ' + Math.round(firstFrameMs) + ' ms; errors ' + JSON.stringify(S.errors));
      S.swipeSeqs = new Set();
      if (S.mode === 'control' && S.hello) {
        const w = S.hello.pointWidth, h = S.hello.pointHeight;
        for (let i = 0; i < 6; i++) {
          const from = i % 2 === 0 ? 0.82 : 0.18, to = 1 - from;
          S.pointers.set(1, { finger: 0, x: w * from, y: h * 0.55 }); const s = sendTouch(1, 0); S.swipeSeqs.add(s);
          for (let k = 1; k <= 8; k++) { await wait(16); S.pointers.get(1).x = w * (from + (to - from) * k / 8); sendTouch(-1, 1); }
          sendTouch(1, 2); S.pointers.delete(1);
          await wait(1500);
        }
      }
      await wait(1500);
      let lit = 0, samples = 0;
      try {
        const img = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
        for (let y = 0; y < 32; y++) for (let x = 0; x < 32; x++) {
          const i = ((Math.floor((y + 0.5) * canvas.height / 32) * canvas.width) + Math.floor((x + 0.5) * canvas.width / 32)) * 4;
          samples++; if (img[i] + img[i + 1] + img[i + 2] > 72) lit++;
        }
      } catch (e) { S.errors.push('pixels: ' + e.message); }
      const report = { token, userAgent: navigator.userAgent, mode: S.mode, decoders: S.decoders, encoding: S.encoding, frames: S.frames,
        bytes: S.bytes, firstFrameMs, canvas: { width: canvas.width, height: canvas.height }, litFraction: samples ? lit / samples : 0,
        inputToScreenMs: { p50: percentile(S.latencies, 0.5), p90: percentile(S.latencies, 0.9), n: S.latencies.length },
        swipeStartToScreenMs: S.swipeLatencies, frameAgeMs: { p50: percentile(S.ages, 0.5), p90: percentile(S.ages, 0.9), n: S.ages.length },
        roundTripMs: { p50: percentile(S.rtts, 0.5), n: S.rtts.length }, device: S.hello, errors: S.errors };
      await fetch('/report', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(report) });
      document.title = 'autotest done';
    }

    (async () => {
      if (!token) { sheet('No Link', 'Open the full link you were given; it ends with a long code after “#”.'); return; }
      await detect(); connect();
      if (autotest) selfTest();
    })();
    })();
    """#
}
