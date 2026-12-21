// The small button on videos. One passive `mouseover` listener does nothing on pages
// without a <video>; the button (Shadow DOM) is only built on first use.
(() => {
  const M = globalThis.__masterdlMedia;
  if (!M) return;

  // Re-injection (install/update): retire the previous instance.
  try { globalThis.__masterdlPill?.teardown(); } catch { /* ignore */ }

  const videos = document.getElementsByTagName('video'); // live collection
  const MIN_W = 160;
  const MIN_H = 90;
  const IDLE_MS = 2600;

  let cfg = null;
  let cfgLoading = null;
  let host = null;
  let pill = null;
  let toastEl = null;
  let current = null;
  let tracking = false;
  let busy = false;
  let px = 0;
  let py = 0;
  let raf = 0;
  let idleTimer = 0;
  let toastTimer = 0;
  let dead = false;
  let dismissed = false; // "Hide" was pressed: stay away until the page reloads

  const alive = () => {
    try { return !dead && !!chrome.runtime?.id; } catch { return false; }
  };

  // ---------------------------------------------------------------- listeners

  function onOver(e) {
    if (dismissed || videos.length === 0 || tracking) return; // idle fast path
    if (!alive()) return teardown();
    px = e.clientX;
    py = e.clientY;
    if (!cfg) {
      loadCfg().then(() => {
        const v = cfg && cfg.enabled ? videoAt(px, py) : null;
        if (v) show(v);
      });
      return;
    }
    if (!cfg.enabled) return;
    const v = videoAt(px, py);
    if (v) show(v);
  }

  // Alt/Option-click lets Chrome download the link normally.
  function onPointerDown(e) {
    if (!e.altKey) return;
    if (!alive()) return teardown();
    try { chrome.runtime.sendMessage({ type: 'masterdl:alt' }).catch(() => {}); } catch { /* ignore */ }
  }

  function onMessage(msg) {
    if (msg && msg.type === 'masterdl:toast' && window === window.top) {
      toast(!!msg.ok, String(msg.text || ''), null);
    }
  }

  document.addEventListener('mouseover', onOver, { capture: true, passive: true });
  document.addEventListener('pointerdown', onPointerDown, { capture: true, passive: true });
  try { chrome.runtime.onMessage.addListener(onMessage); } catch { /* ignore */ }

  function teardown() {
    dead = true;
    stopTracking();
    document.removeEventListener('mouseover', onOver, { capture: true });
    document.removeEventListener('pointerdown', onPointerDown, { capture: true });
    try { chrome.runtime.onMessage.removeListener(onMessage); } catch { /* ignore */ }
    try { chrome.storage.onChanged.removeListener(onStorage); } catch { /* ignore */ }
    host?.remove();
    host = null;
  }
  globalThis.__masterdlPill = { teardown };

  // ----------------------------------------------------------------- settings

  function applyCfg(s) {
    const hosts = [location.hostname];
    try {
      for (const o of location.ancestorOrigins || []) hosts.push(new URL(o).hostname);
    } catch { /* ignore */ }
    const blocked = hosts.some((h) => M.hostInList(h, s.blockedSites || []));
    cfg = { enabled: s.pillEnabled !== false && !blocked };
    if (!cfg.enabled) hide();
  }

  function loadCfg() {
    if (!cfgLoading) {
      cfgLoading = chrome.storage.local.get({ pillEnabled: true, blockedSites: [] })
        .then((s) => {
          applyCfg(s);
          chrome.storage.onChanged.addListener(onStorage);
        })
        .catch(() => { cfg = { enabled: false }; });
    }
    return cfgLoading;
  }

  function onStorage(changes, area) {
    if (area !== 'local' || !(changes.pillEnabled || changes.blockedSites)) return;
    if (!alive()) return teardown();
    chrome.storage.local.get({ pillEnabled: true, blockedSites: [] }).then(applyCfg).catch(() => {});
  }

  // ---------------------------------------------------------------- geometry

  function videoAt(x, y) {
    let best = null;
    let bestArea = Infinity;
    for (const v of videos) {
      const r = v.getBoundingClientRect();
      if (r.width < MIN_W || r.height < MIN_H) continue;
      if (x < r.left || x > r.right || y < r.top || y > r.bottom) continue;
      const area = r.width * r.height;
      if (area < bestArea) { // smallest wins: the most specific video under the pointer
        best = v;
        bestArea = area;
      }
    }
    if (best) {
      const cs = getComputedStyle(best);
      if (cs.visibility === 'hidden' || cs.display === 'none' || Number(cs.opacity) === 0) return null;
    }
    return best;
  }

  function overPill() {
    if (!pill || !pill.classList.contains('show')) return false;
    const r = pill.getBoundingClientRect();
    return px >= r.left - 4 && px <= r.right + 4 && py >= r.top - 4 && py <= r.bottom + 4;
  }

  function fullscreenParent() {
    const fs = document.fullscreenElement;
    if (!fs) return document.documentElement;
    if (fs.tagName === 'VIDEO') return null; // can't draw over a fullscreen <video>
    return fs;
  }

  function mountHost() {
    const parent = fullscreenParent();
    if (!parent) return false;
    if (host.parentNode !== parent) parent.appendChild(host);
    return true;
  }

  function place() {
    const r = current.getBoundingClientRect();
    const w = pill.offsetWidth || 80;
    const x = Math.min(Math.max(r.left, 0) + 10, Math.max(8, innerWidth - w - 8));
    const y = Math.max(r.top, 0) + 10;
    pill.style.left = `${Math.round(x)}px`;
    pill.style.top = `${Math.round(y)}px`;
  }

  // ------------------------------------------------------------ show / hide

  function show(v) {
    ensureUI();
    current = v;
    if (!mountHost()) return hide();
    place();
    pill.classList.add('show');
    bumpIdle();
    startTracking();
  }

  function hide() {
    current = null;
    if (pill) pill.classList.remove('show', 'idle');
    clearTimeout(idleTimer);
    stopTracking();
  }

  function startTracking() {
    if (tracking) return;
    tracking = true;
    document.addEventListener('mousemove', onMove, { capture: true, passive: true });
    window.addEventListener('scroll', schedule, { capture: true, passive: true });
    window.addEventListener('resize', schedule, { passive: true });
    document.addEventListener('fullscreenchange', schedule);
    document.documentElement.addEventListener('mouseleave', onLeave);
  }

  function stopTracking() {
    if (!tracking) return;
    tracking = false;
    document.removeEventListener('mousemove', onMove, { capture: true });
    window.removeEventListener('scroll', schedule, { capture: true });
    window.removeEventListener('resize', schedule);
    document.removeEventListener('fullscreenchange', schedule);
    document.documentElement.removeEventListener('mouseleave', onLeave);
    if (raf) cancelAnimationFrame(raf);
    raf = 0;
  }

  function onMove(e) {
    px = e.clientX;
    py = e.clientY;
    bumpIdle();
    schedule();
  }

  function onLeave() {
    if (!busy) hide();
  }

  function schedule() {
    if (!raf) raf = requestAnimationFrame(check);
  }

  function check() {
    raf = 0;
    if (!current) return;
    if (!current.isConnected) return hide();
    const r = current.getBoundingClientRect();
    const inside = px >= r.left && px <= r.right && py >= r.top && py <= r.bottom;
    if (!inside && !overPill()) {
      const other = videoAt(px, py);
      if (!other) return busy ? undefined : hide();
      current = other;
    }
    if (!mountHost()) return hide();
    place();
  }

  function bumpIdle() {
    if (!pill) return;
    pill.classList.remove('idle');
    clearTimeout(idleTimer);
    idleTimer = setTimeout(function fade() {
      if (overPill() || busy) idleTimer = setTimeout(fade, IDLE_MS);
      else pill.classList.add('idle');
    }, IDLE_MS);
  }

  // --------------------------------------------------------------- actions

  async function act(action, btn) {
    if (busy) return;
    if (action === 'hide') {
      dismissed = true;
      hide();
      return;
    }
    const v = current;
    if (!alive()) {
      toast(false, 'Master Downloader was updated. Reload this page.', anchor());
      return;
    }
    const msg = {
      type: 'masterdl:pill',
      action,
      pageUrl: location.href,
      srcUrl: v ? M.plainSrc(v) : '',
      postUrl: v ? M.postUrlFor(v) : '',
      currentTime: v ? Number(v.currentTime) || 0 : 0,
      title: document.title,
    };
    if (action === 'clip' && v && !v.paused) {
      try { v.pause(); } catch { /* ignore */ }
    }
    busy = true;
    btn.classList.add('busy');
    let res;
    try {
      res = await chrome.runtime.sendMessage(msg);
    } catch {
      res = { ok: false, message: 'Master Downloader was updated. Reload this page.' };
    }
    busy = false;
    btn.classList.remove('busy');
    const ok = !!(res && res.ok);
    toast(ok, (res && res.message) || (ok ? 'Sent to Master Downloader' : "Master Downloader isn't running"), anchor());
  }

  function anchor() {
    if (!pill || !pill.classList.contains('show')) return null;
    const r = pill.getBoundingClientRect();
    return { x: r.left, y: r.bottom + 8 };
  }

  // -------------------------------------------------------------------- UI

  // Built with DOM APIs (no innerHTML): pages such as YouTube enforce Trusted Types,
  // and page titles or file names must never be read as HTML.
  const CSS = `
    :host { all: initial !important; }
    * { box-sizing: border-box; }
    .pill, .toast {
      --paper: #fff; --ink: #131416; --dim: #5f636a; --soft: #f3f4f6; --edge: rgba(19, 20, 22, .22); --mark: #ffd93b; --bad: #c22f2f;
      position: fixed; z-index: 2147483647;
      font: 600 12px/16px -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", system-ui, sans-serif;
      color: var(--ink); background: var(--paper);
      border: 1px solid var(--edge); border-radius: 5px;
      -webkit-font-smoothing: antialiased;
    }
    .pill { display: flex; padding: 0 2px; user-select: none; visibility: hidden; opacity: 0; transition: opacity .15s; }
    .pill.show { visibility: visible; opacity: .92; }
    .pill:hover, .pill:focus-within { opacity: 1; }
    .pill.show.idle { opacity: 0; }
    button { all: unset; box-sizing: border-box; padding: 3px 6px; border-radius: 3px; cursor: pointer; white-space: nowrap; }
    button span { box-shadow: inset 0 -2px transparent; padding-bottom: 1px; }
    button[data-a="download"] span { box-shadow: inset 0 -2px var(--mark); }
    button:hover { background: var(--soft); }
    button:focus-visible { outline: 2px solid var(--ink); outline-offset: -2px; }
    button.busy { opacity: .5; pointer-events: none; }
    button[data-a="hide"] { color: var(--dim); font-weight: 400; }
    .pill:not(:hover):not(:focus-within) button:not([data-a="download"]) { display: none; }
    .toast {
      display: flex; gap: 9px; max-width: min(340px, calc(100vw - 32px)); padding: 8px 12px;
      visibility: hidden; opacity: 0; pointer-events: none; transition: opacity .15s;
    }
    .toast.show { visibility: visible; opacity: 1; }
    .toast i { flex: none; width: 4px; border-radius: 2px; background: var(--mark); }
    .toast.bad i { background: var(--bad); }
    .toast span { overflow: hidden; overflow-wrap: anywhere; display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; }
    @media (prefers-color-scheme: dark) {
      .pill, .toast { --paper: #17181a; --ink: #f1f2f3; --dim: #9a9fa7; --soft: #2c2f33; --edge: rgba(241, 242, 243, .28); --bad: #ff8a80; }
    }
    @media (prefers-reduced-motion: reduce) { .pill, .toast { transition: none; } }
  `;

  function el(tag, children = []) {
    const node = document.createElement(tag);
    node.append(...children);
    return node;
  }

  function ensureUI() {
    if (host) return;
    host = document.createElement('masterdl-overlay');
    host.style.cssText = 'all:initial!important;position:fixed!important;top:0!important;left:0!important;width:0!important;height:0!important;z-index:2147483647!important;display:block!important;';
    const root = host.attachShadow({ mode: 'closed' });
    const style = document.createElement('style');
    style.textContent = CSS;
    root.appendChild(style);

    pill = document.createElement('div');
    pill.className = 'pill';
    pill.setAttribute('role', 'toolbar');
    pill.setAttribute('aria-label', 'Master Downloader');
    const button = (action, label, title) => {
      const b = el('button', [el('span', [label])]);
      b.type = 'button';
      b.dataset.a = action;
      b.title = title;
      return b;
    };
    pill.append(
      button('download', 'Download', 'Download this video with Master Downloader'),
      button('clip', 'Clip', 'Clip from where the video is now'),
      button('mp3', 'MP3', 'Save only the sound, as MP3'),
      button('hide', 'Hide', 'Hide until you reload this page. Turn it off for good in the extension options.'),
    );
    pill.addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      const btn = e.target.closest('button');
      if (btn) act(btn.dataset.a, btn);
    });
    // Keep the page (player controls etc.) from reacting to clicks on the pill.
    for (const type of ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'dblclick', 'contextmenu']) {
      pill.addEventListener(type, (e) => e.stopPropagation());
    }
    root.appendChild(pill);

    toastEl = document.createElement('div');
    toastEl.className = 'toast';
    toastEl.setAttribute('role', 'status');
    toastEl.setAttribute('aria-live', 'polite');
    root.appendChild(toastEl);
  }

  function toast(ok, text, at) {
    ensureUI();
    if (!host.isConnected && !mountHost()) return;
    toastEl.replaceChildren(el('i'), el('span', [text]));
    toastEl.classList.toggle('bad', !ok);
    if (at) {
      toastEl.style.left = `${Math.round(Math.max(8, Math.min(at.x, innerWidth - 240)))}px`;
      toastEl.style.top = `${Math.round(Math.min(at.y, innerHeight - 48))}px`;
      toastEl.style.right = 'auto';
    } else {
      toastEl.style.left = 'auto';
      toastEl.style.right = '16px';
      toastEl.style.top = '16px';
    }
    // restart the transition
    toastEl.classList.remove('show');
    void toastEl.offsetWidth;
    toastEl.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove('show'), ok ? 2200 : 4500);
  }
})();
