// Carries messages between the panels on web pages and the VidKap app, and remembers which streams
// each tab has loaded.
const HELPER = 'local.vidkap.host';
const WEB_PAGES = ['http://*/*', 'https://*/*'];

// ---------------------------------------------------------------------------------------------------
// Streams. Players feed the <video> element from memory, so it only says "blob:…". What the browser
// fetched meanwhile is the trace that leads to the video.

const REQUESTS = { urls: WEB_PAGES, types: ['xmlhttprequest', 'media', 'other'] };
/** Some sites answer only when these are the same as in the player's own request. */
const PASSED_ON = ['referer', 'origin', 'user-agent'];
/** Smaller files are sounds of the page, previews, or single pieces of a stream. */
const MIN_FILE_SIZE = 256 * 1024;

const sentHeaders = new Map(); // request → headers
const streams = new Map(); // tab → what it loaded: playlists, then files, each newest first
// Chrome stops this script when it is idle. The session storage is kept in memory, never on disk.
const restored = chrome.storage.session.get(null).then((saved) => {
  for (const [tab, list] of Object.entries(saved)) streams.set(Number(tab), list);
});

chrome.webRequest.onSendHeaders.addListener(({ requestId, requestHeaders }) => {
  const kept = requestHeaders.filter(({ name }) => PASSED_ON.includes(name.toLowerCase()));
  sentHeaders.set(requestId, Object.fromEntries(kept.map(({ name, value }) => [name, value])));
}, REQUESTS, ['requestHeaders', 'extraHeaders']);

chrome.webRequest.onResponseStarted.addListener((details) => {
  const headers = sentHeaders.get(details.requestId) ?? {};
  sentHeaders.delete(details.requestId);
  const kind = kindOf(details);
  if (!kind || details.tabId < 0) return;
  remember(details.tabId, {
    url: details.url, kind, headers, document: details.documentId, time: details.timeStamp,
  });
}, REQUESTS, ['responseHeaders']);

chrome.webRequest.onErrorOccurred.addListener(({ requestId }) => sentHeaders.delete(requestId), REQUESTS);

chrome.tabs.onRemoved.addListener((tab) => {
  streams.delete(tab);
  chrome.storage.session.remove(String(tab));
});

function kindOf({ url, statusCode, responseHeaders }) {
  if (statusCode !== 200 && statusCode !== 206) return;
  const { hostname, pathname } = new URL(url);
  // YouTube is asked for by the address of the page. These addresses are of no use.
  if (hostname.endsWith('.googlevideo.com')) return;

  const header = (wanted) => responseHeaders.find(({ name }) => name.toLowerCase() === wanted)?.value ?? '';
  const type = header('content-type').toLowerCase();
  if (type.includes('mpegurl') || /\.m3u8$/i.test(pathname)) return 'hls';
  if (type.includes('dash+xml') || /\.mpd$/i.test(pathname)) return 'dash';
  if (/mp2t|iso\.segment/.test(type) || /\.(ts|m4s|cmfv|cmfa)$/i.test(pathname)) return;

  const isVideo = type.startsWith('video/')
    || (/^$|octet-stream/.test(type) && /\.(mp4|m4v|webm|mov)$/i.test(pathname));
  const size = Number(/\/(\d+)$/.exec(header('content-range'))?.[1] ?? (header('content-length') || NaN));
  return isVideo && !(size < MIN_FILE_SIZE) ? 'file' : undefined;
}

async function remember(tab, stream) {
  await restored;
  const all = [stream, ...(streams.get(tab) ?? []).filter(({ url }) => url !== stream.url)];
  // Counted apart: a player that fetches its video in hundreds of files must not push the playlist out.
  const kept = [
    ...all.filter(({ kind }) => kind !== 'file').slice(0, 30),
    ...all.filter(({ kind }) => kind === 'file').slice(0, 10),
  ];
  streams.set(tab, kept);
  chrome.storage.session.set({ [tab]: kept });
}

// ---------------------------------------------------------------------------------------------------
// Panels. Each has its own line to the app: closing the panel ends the line, and the app then gives up
// a search that is still going on. A download that was started continues regardless.

chrome.runtime.onConnect.addListener((panel) => {
  let app;
  let isOpen = true;
  let usedSession = false;

  const connect = () => {
    let reason = 'closed';
    app = chrome.runtime.connectNative(HELPER);
    app.onMessage.addListener((message) => {
      if (message.event === 'unreachable') {
        reason = 'unreachable';
      } else {
        panel.postMessage(message.error ? { ...message, usedSession } : message);
      }
    });
    app.onDisconnect.addListener(() => {
      const error = chrome.runtime.lastError?.message ?? '';
      if (/not found|forbidden|failed to start/i.test(error)) reason = 'missing';
      app = undefined;
      if (isOpen) panel.postMessage({ event: 'lost', reason });
    });
  };

  panel.onMessage.addListener(async (message) => {
    if (message.type === 'find') {
      const page = await complete(message, panel.sender);
      usedSession = Boolean(page.cookies);
      message = { id: message.id, type: 'find', page };
    }
    if (!isOpen) return;
    if (!app) connect();
    app.postMessage(message);
  });
  panel.onDisconnect.addListener(() => {
    isOpen = false;
    app?.disconnect();
  });
});

/** Adds what only the extension knows to what a page said about its video. */
async function complete({ page, useSession, tabId, documentId }, sender) {
  await restored;
  const tab = sender.tab ?? await chrome.tabs.get(tabId);
  const source = sender.tab ? sender.documentId : documentId;

  // Since the page was loaded, and what the player's own frame fetched before the rest of the page.
  const seen = (streams.get(tab.id) ?? [])
    .filter(({ time }) => time >= page.loadedAt)
    .sort((a, b) => (b.document === source) - (a.document === source));
  const own = page.source && (seen.find(({ url }) => url === page.source) ?? {
    url: page.source,
    kind: /\.m3u8(\?|$)/i.test(page.source) ? 'hls' : /\.mpd(\?|$)/i.test(page.source) ? 'dash' : 'file',
    headers: { Referer: page.origin },
  });
  const media = own ? [own, ...seen.filter((stream) => stream !== own)] : seen;

  const site = siteOf(tab.url);
  if (useSession) await chrome.storage.local.set({ [site]: 'session' });
  const isAllowed = (await chrome.storage.local.get(site))[site] === 'session';
  const addresses = [tab.url, page.videoURL, ...media.map(({ url }) => url)].filter(Boolean);

  return {
    pageURL: tab.url,
    videoURL: page.videoURL,
    title: tab.title?.replace(/^\(\d+\+?\)\s*/, ''), // "(3) Title": unread messages
    thumbnail: page.thumbnail,
    duration: page.duration,
    width: page.width,
    height: page.height,
    isProtected: page.isProtected,
    media: media.map(({ url, kind, headers }) => ({ url, kind, headers })),
    cookies: isAllowed ? await sessionCookies(addresses) : undefined,
  };
}

function siteOf(address) {
  return new URL(address).hostname.replace(/^www\./, '');
}

/** The user's session on these sites. Only read after they chose "Oturumumla dene" there. */
async function sessionCookies(addresses) {
  const found = new Map();
  const queries = new Map(addresses.flatMap((url) => [[url, { url }], [siteOf(url), { domain: siteOf(url) }]]));
  for (const query of queries.values()) {
    for (const cookie of await chrome.cookies.getAll({ ...query, partitionKey: {} })) {
      const { domain, path, name, value, secure, hostOnly, expirationDate } = cookie;
      found.set(`${domain} ${path} ${name}`, { domain, path, name, value, secure, hostOnly, expirationDate });
    }
  }
  return [...found.values()];
}

// ---------------------------------------------------------------------------------------------------

chrome.runtime.onInstalled.addListener(async ({ reason }) => {
  if (reason === 'install') {
    // The app's setup window is waiting for this.
    const app = chrome.runtime.connectNative(HELPER);
    app.onMessage.addListener(() => app.disconnect());
    app.onDisconnect.addListener(() => void chrome.runtime.lastError);
    app.postMessage({ id: 0, type: 'hello' });
  }
  // Pages that were already open get the button without being reloaded.
  for (const { id } of await chrome.tabs.query({ url: WEB_PAGES, discarded: false })) {
    chrome.scripting.executeScript({
      target: { tabId: id, allFrames: true }, files: ['panel.js', 'content.js'],
    }).catch(() => {}); // Chrome keeps extensions out of some pages, its own store for one.
  }
});
