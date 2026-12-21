// Shared, side-effect-free helpers for the pill and for the service worker's
// on-demand probes (chrome.scripting runs in the same isolated world).
(() => {
  if (globalThis.__masterdlMedia) return;

  // Per-site rules: `page` matches a URL that already points at one video,
  // `links` finds the post/video link next to a <video> in feeds.
  const SITES = [
    {
      host: /(^|\.)(youtube\.com|youtube-nocookie\.com)$/,
      page: /^\/(watch|shorts\/|embed\/|live\/)/,
      links: 'a[href*="/watch?v="], a[href*="/shorts/"]',
    },
    {
      host: /(^|\.)instagram\.com$/,
      page: /^\/(p|reel|reels|tv|stories)\//,
      links: 'a[href*="/p/"], a[href*="/reel/"]',
    },
    {
      // On X every tweet (including replies on a status page) has its own link.
      host: /(^|\.)(x|twitter)\.com$/,
      page: null,
      links: 'a[href*="/status/"]',
    },
    {
      host: /(^|\.)tiktok\.com$/,
      page: /\/(video|photo)\/\d+/,
      links: 'a[href*="/video/"]',
    },
    {
      host: /(^|\.)pinterest\.[a-z.]+$/,
      page: /^\/pin\//,
      links: 'a[href*="/pin/"]',
    },
    {
      host: /(^|\.)facebook\.com$/,
      page: /(\/videos\/|\/reel\/|\/watch\/?\?v=|\/share\/[rv]\/)/,
      links: 'a[href*="/reel/"], a[href*="/videos/"], a[href*="/watch/?v="]',
    },
    {
      host: /(^|\.)vimeo\.com$/,
      page: /^\/(\d+|.+\/\d+)/,
      links: null,
    },
  ];

  function ruleFor(hostname) {
    return SITES.find((r) => r.host.test(hostname)) || null;
  }

  function isHttp(u) {
    return typeof u === 'string' && /^https?:\/\//i.test(u);
  }

  /** The video's own URL when it is a plain http(s) file (not blob:/MSE). */
  function plainSrc(v) {
    if (!v) return '';
    const candidates = [v.currentSrc, v.src];
    for (const s of v.querySelectorAll ? v.querySelectorAll('source[src]') : []) candidates.push(s.src);
    return candidates.find(isHttp) || '';
  }

  /** Link to the post containing this video, for feed pages on known sites. */
  function postUrlFor(v) {
    const rule = ruleFor(location.hostname);
    if (!rule || !rule.links || !v) return '';
    if (rule.page && rule.page.test(location.pathname + location.search)) return '';
    const own = v.closest(rule.links);
    if (own && own.href) return own.href;
    let el = v.parentElement;
    for (let i = 0; el && i < 20; i++, el = el.parentElement) {
      // Climbed into a feed container holding several videos: stop.
      if (el.getElementsByTagName('video').length > 1) break;
      const a = el.matches(rule.links) ? el : el.querySelector(rule.links);
      if (a && a.href) return a.href;
    }
    return '';
  }

  function visibleArea(r) {
    const w = Math.min(r.right, innerWidth) - Math.max(r.left, 0);
    const h = Math.min(r.bottom, innerHeight) - Math.max(r.top, 0);
    return w > 0 && h > 0 ? w * h : 0;
  }

  /** Best candidate in this frame: the hinted src, else playing + largest visible. */
  function bestVideo(srcHint) {
    if (srcHint) {
      for (const m of document.querySelectorAll('video, audio')) {
        if (m.currentSrc === srcHint || m.src === srcHint) return m;
      }
    }
    let best = null;
    let bestScore = -1;
    for (const v of document.getElementsByTagName('video')) {
      if (!v.isConnected) continue;
      const area = visibleArea(v.getBoundingClientRect());
      const playing = !v.paused && !v.ended;
      const score = (playing ? 1e9 : 0) + area + (v.currentSrc ? 1 : 0);
      if (score > bestScore) {
        best = v;
        bestScore = score;
      }
    }
    return best;
  }

  function hostInList(hostname, list) {
    if (!hostname || !Array.isArray(list)) return false;
    const h = hostname.toLowerCase().replace(/^www\./, '');
    return list.some((raw) => {
      if (typeof raw !== 'string') return false;
      const e = raw.trim().toLowerCase()
        .replace(/^[a-z][a-z0-9+.-]*:\/\//, '').replace(/^\*\./, '')
        .split(/[/?#]/)[0].replace(/:\d+$/, '').replace(/^www\./, '');
      return !!e && !e.startsWith('#') && (h === e || h.endsWith('.' + e));
    });
  }

  globalThis.__masterdlMedia = Object.freeze({ ruleFor, plainSrc, postUrlFor, bestVideo, hostInList });
})();
