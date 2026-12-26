// Puts an İndir button on the video under the pointer. This runs in every frame of every page, so it
// does nothing at all until there is a video to put the button on.
(() => {
  // After an update this script arrives in pages where the previous version is still running.
  globalThis.vidkap?.stop();

  const MIN_WIDTH = 200;
  const MIN_HEIGHT = 110;
  const GAP = 12;
  const SVG = 'http://www.w3.org/2000/svg';

  const styles = new CSSStyleSheet();
  styles.replaceSync(`
    .box { font: 600 13px/1 system-ui, sans-serif; color: #f4f4f6; border-radius: 10px; background: rgb(27 27 30 / .97);
      box-shadow: 0 0 0 1px rgb(255 255 255 / .14), 0 6px 20px rgb(0 0 0 / .4); animation: appear .12s ease-out; }
    .pill { display: flex; }
    .pill button, .close { font: inherit; color: inherit; background: none; border: 0; margin: 0; cursor: pointer; }
    .pill button:focus-visible, .close:focus-visible { outline: 2px solid #ffb324; outline-offset: -2px; border-radius: 10px; }
    .open { display: flex; align-items: center; gap: 7px; padding: 0 4px 0 11px; height: 32px; white-space: nowrap; font-variant-numeric: tabular-nums; }
    .open svg { color: #ffb324; }
    .dismiss { padding: 0 10px 0 6px; opacity: .55; }
    .dismiss:hover, .close:hover { opacity: 1; }
    .card { position: relative; box-sizing: border-box; width: min(326px, var(--room-x)); max-height: min(440px, var(--room-y));
      padding: 14px 16px; overflow-y: auto; overscroll-behavior: contain; scrollbar-width: thin; scrollbar-color: #55555c transparent; }
    .close { position: absolute; top: 6px; right: 6px; padding: 8px; opacity: .6; z-index: 1; }
    @keyframes appear { from { opacity: 0; transform: translateY(-3px); } }
    @media (prefers-reduced-motion: reduce) { .box { animation: none; } }
  `);

  const lifetime = new AbortController();
  const dismissed = new WeakSet();
  /** video → { address, panel }. Kept while something was downloaded, so the button can show how it goes. */
  const panels = new WeakMap();

  let ui; // Built when first needed
  let video; // The one the button is on
  let seen; // What it was when we last saw it: { address, page }
  let spot = {}; // And where
  let openPanel;
  let openedAt; // The tab's address back then
  let timer;
  let frame;
  let lastLook = 0;

  const listen = (target, type, handler) => {
    target.addEventListener(type, handler, { capture: true, passive: true, signal: lifetime.signal });
  };
  listen(document, 'pointermove', look);
  listen(document, 'pointerdown', ({ target }) => target !== ui?.host && close());
  listen(document, 'fullscreenchange', () => { if (video && !attach()) hide(); });

  globalThis.vidkap = { stop, bestVideo };

  function stop() {
    lifetime.abort();
    if (video) hide();
  }

  // -------------------------------------------------------------------------------------------------
  // Showing

  function look({ target, clientX, clientY, timeStamp }) {
    if (timeStamp - lastLook < 80) return;
    lastLook = timeStamp;
    if (!chrome.runtime?.id) return stop(); // The extension was updated or removed.
    if (openPanel) return;
    if (target === ui?.host) return clearTimeout(timer);
    const found = videoAt(clientX, clientY);
    if (found) show(found);
    else if (video) hideIn(300);
  }

  function show(next) {
    if (dismissed.has(next) || !fits(visiblePart(next))) return;
    hideIn(2500);
    if (next === video) return refresh();
    ui ??= build();
    video = next;
    seen = undefined;
    if (!attach()) return hide();
    refresh();
    follow();
  }

  function hide() {
    close();
    clearTimeout(timer);
    cancelAnimationFrame(frame);
    ui.host.remove();
    video = undefined;
  }

  function hideIn(milliseconds) {
    clearTimeout(timer);
    timer = setTimeout(hide, milliseconds);
  }

  /** Puts the button above everything else on the page. False if it could not be clicked there. */
  function attach() {
    const place = reachablePlace();
    if (place) {
      place.append(ui.host);
      if (ui.host.matches(':popover-open')) ui.host.hidePopover();
      ui.host.showPopover();
    }
    return Boolean(place);
  }

  /** While a player is fullscreen or a dialog is open, Chrome ignores clicks on anything outside it. */
  function reachablePlace() {
    let shadow; // The component we came out of
    for (let node = video; node; shadow = node.getRootNode(), node = shadow.host) {
      const modal = node.closest(':fullscreen, :modal');
      if (modal === video) return null; // Nothing can be put inside a bare video.
      // What is inside a component is only drawn from its shadow root.
      if (modal) return modal === node ? shadow : modal;
    }
    return document.documentElement;
  }

  /** Stays with the video while the page scrolls or moves it. */
  function follow() {
    cancelAnimationFrame(frame);
    // YouTube ends its previews when the pointer moves from them to our button. The button has to outlive them.
    if (video.checkVisibility()) spot = visiblePart(video);
    else if (!openPanel && !ui.host.matches(':hover')) return hide();
    if (!fits(spot)) return hide();
    // The next video has begun; what is listed belongs to the last one.
    if (openPanel && !openPanel.download && location.href !== openedAt) close();
    place();
    frame = requestAnimationFrame(follow);
  }

  /** Top right of the video, or as near to that as the window allows. */
  function place() {
    const { style } = ui.host;
    const set = (name, value) => {
      if (style.getPropertyValue(name) !== value) style.setProperty(name, value, 'important');
    };
    set('--room-x', `${innerWidth - 16}px`);
    set('--room-y', `${innerHeight - 16}px`);
    const { offsetWidth, offsetHeight } = ui.box;
    set('left', `${Math.max(8, Math.round(spot.right - offsetWidth - GAP))}px`);
    set('top', `${Math.max(8, Math.round(Math.min(spot.top + GAP, innerHeight - offsetHeight - 8)))}px`);
  }

  function visiblePart(element) {
    const box = element.getBoundingClientRect();
    const top = Math.max(box.top, 0);
    const right = Math.min(box.right, innerWidth);
    return { top, right, width: right - Math.max(box.left, 0), height: Math.min(box.bottom, innerHeight) - top };
  }

  function fits({ width, height }) {
    return width >= MIN_WIDTH && height >= MIN_HEIGHT;
  }

  // -------------------------------------------------------------------------------------------------
  // The button and its panel

  function build() {
    const host = document.createElement('vidkap-button');
    host.popover = 'manual';
    host.style.cssText = 'all: initial !important; position: fixed !important; display: block !important; inset: auto !important;';
    const root = host.attachShadow({ mode: 'closed' });
    root.adoptedStyleSheets = [VidKapPanel.styles, styles];

    const button = (className, label, onClick, ...content) => {
      const node = document.createElement('button');
      node.type = 'button';
      node.className = className;
      node.ariaLabel = label;
      node.append(...content);
      node.addEventListener('click', onClick);
      return node;
    };
    const group = (className, ...content) => {
      const node = document.createElement('div');
      node.className = className;
      node.append(...content);
      return node;
    };
    const label = document.createElement('span');
    const pill = group('pill',
      button('open', null, open, icon('M8 2v8M4.5 7 8 10.5 11.5 7M3 13.5h10', 15), label),
      button('dismiss', 'Bu videoda gösterme', () => { dismissed.add(video); hide(); }, icon('M4 4l8 8M12 4l-8 8', 10)));
    const card = group('card');
    const closeButton = button('close', 'Kapat', close, icon('M4 4l8 8M12 4l-8 8', 12));
    const box = group('box', pill);
    root.append(box);

    // Players and pages act on clicks and keys anywhere; these are none of their business.
    for (const type of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'dblclick', 'keydown', 'keyup', 'keypress']) {
      host.addEventListener(type, (event) => {
        event.stopPropagation();
        if (type === 'keydown' && event.key === 'Escape') close();
      });
    }
    host.addEventListener('pointerleave', () => { if (!openPanel) hideIn(600); });
    return { host, box, pill, label, card, closeButton };
  }

  function icon(path, size) {
    const svg = document.createElementNS(SVG, 'svg');
    const line = document.createElementNS(SVG, 'path');
    for (const [name, value] of Object.entries({ viewBox: '0 0 16 16', width: size, height: size, fill: 'none' })) {
      svg.setAttribute(name, value);
    }
    for (const [name, value] of Object.entries({
      d: path, stroke: 'currentColor', 'stroke-width': 2, 'stroke-linecap': 'round', 'stroke-linejoin': 'round',
    })) line.setAttribute(name, value);
    svg.append(line);
    return svg;
  }

  function open() {
    const { address } = current();
    let entry = panels.get(video);
    if (entry?.address !== address || !entry.panel.download) {
      entry?.panel.stop();
      entry = { address, panel: new VidKapPanel(() => ({ page: current().page }), refresh) };
      panels.set(video, entry);
      entry.panel.find();
    }
    clearTimeout(timer);
    openPanel = entry.panel;
    openedAt = location.href;
    refresh();
  }

  function close() {
    if (!openPanel) return;
    if (!openPanel.download) openPanel.stop();
    openPanel = undefined;
    refresh();
    hideIn(1500);
  }

  function refresh() {
    if (!video) return;
    const entry = panels.get(video);
    const { address } = current();
    // The same element plays the next video on YouTube; what was downloaded before is not this one.
    ui.label.textContent = entry?.address === address ? entry.panel.summary : 'İndir';
    if (openPanel && openPanel.element.parentNode !== ui.card) ui.card.replaceChildren(ui.closeButton, openPanel.element);
    const shown = openPanel ? ui.card : ui.pill;
    if (ui.box.firstChild === shown) return;
    ui.box.replaceChildren(shown);
    place(); // Now, not with the next frame: a quick click would land where the button no longer is.
  }

  // -------------------------------------------------------------------------------------------------
  // Finding videos

  /** Players put layers over the video and hide it in shadow roots, so ask what is under all of that. */
  function videoAt(x, y, root = document) {
    for (const element of root.elementsFromPoint(x, y)) {
      if (element.getRootNode() !== root) continue; // What a shadow root is in gets listed as well.
      if (element instanceof HTMLVideoElement) return element;
      const inner = shadowOf(element);
      const found = inner && videoAt(x, y, inner);
      if (found) return found;
    }
    // A video that lets clicks through is not listed above.
    return [...root.querySelectorAll('video')].findLast((element) => {
      const box = element.getBoundingClientRect();
      return x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
    });
  }

  function shadowOf(element) {
    return element instanceof HTMLElement ? chrome.dom.openOrClosedShadowRoot(element) : null;
  }

  function* everyVideo(root = document) {
    for (const element of root.querySelectorAll('*')) {
      if (element instanceof HTMLVideoElement) yield element;
      const inner = shadowOf(element);
      if (inner) yield* everyVideo(inner);
    }
  }

  /** For the toolbar popup, which has no pointer to go by: the largest one, preferably playing. */
  function bestVideo() {
    const scored = [...everyVideo()].map((element) => {
      const { width, height } = visiblePart(element);
      return { element, score: 1 + Math.max(0, width) * Math.max(0, height) * (element.paused ? 1 : 3) };
    });
    const best = scored.sort((a, b) => b.score - a.score)[0];
    return best ? { score: best.score, page: describe(best.element) } : { score: 0, page: describe() };
  }

  // -------------------------------------------------------------------------------------------------
  // Describing a video to the app

  /** The video under the button, or what it was before the page took it away. */
  function current() {
    if (!seen || video.checkVisibility()) seen = { address: addressOf(video), page: describe(video) };
    return seen;
  }

  function describe(element) {
    return {
      videoURL: element && postOf(element) || (window === window.top ? undefined : web(location.href)),
      source: web(element?.currentSrc),
      thumbnail: web(element?.poster) ?? web(document.querySelector('meta[property="og:image"]')?.content),
      duration: Number.isFinite(element?.duration) ? element.duration : undefined,
      width: element?.videoWidth || undefined,
      height: element?.videoHeight || undefined,
      isProtected: element?.mediaKeys ? true : undefined,
      origin: `${location.origin}/`,
      loadedAt: performance.timeOrigin,
    };
  }

  function web(address) {
    return /^https?:/.test(address ?? '') ? address : undefined;
  }

  /** Changes when the element goes on to another video. */
  function addressOf(element) {
    return `${postOf(element) ?? location.href.split('#')[0]} ${web(element.currentSrc) ?? ''}`;
  }

  // In a feed the tab's address is the feed's. The post a video belongs to is linked next to it.
  const POSTS = {
    'youtube.com': /^\/(?:watch\?v=[\w-]+|shorts\/[\w-]+)/,
    'x.com': /^\/\w+\/status\/\d+/,
    'twitter.com': /^\/\w+\/status\/\d+/,
    'instagram.com': /^\/(?:[\w.]+\/)?(?:p|tv|reels?)\/(?!audio)[\w-]+/,
    'facebook.com': /^\/(?:reel\/\d+|[\w.]+\/videos\/(?:[^/]+\/)?\d+|watch\/?\?v=\d+)/,
    'tiktok.com': /^\/@[\w.-]+\/video\/\d+/,
    'reddit.com': /^\/r\/\w+\/comments\/\w+/,
  };

  function postOf(element) {
    const site = Object.keys(POSTS).find((name) => location.hostname === name || location.hostname.endsWith(`.${name}`));
    if (!site) return;
    const address = (url) => POSTS[site].exec(url.pathname + url.search)?.[0];
    // YouTube's player suggests other videos right inside itself, and here the tab's address is right.
    if (site === 'youtube.com' && (address(location) || location.pathname.startsWith('/embed/'))) return;

    for (let node = element; node && node !== document.body; node = node.parentNode ?? node.host) {
      const links = [...node.querySelectorAll?.('a[href]') ?? []].filter(({ protocol }) => /^https?:$/.test(protocol));
      const posts = new Set(links.map(address).filter(Boolean));
      // More than a post and one it quotes: this is the feed itself.
      if (posts.size > 2) return;
      if (posts.size) return new URL([...posts][0], location.origin).href;
    }
  }
})();
