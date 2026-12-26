// The toolbar popup: for videos the button cannot be put on, and for anyone who prefers it.
const HELPER = 'local.vidkap.host';
document.adoptedStyleSheets = [VidKapPanel.styles];
const main = document.querySelector('main');
const [choice, session] = [document.querySelector('label'), document.querySelector('input')];

document.querySelector('footer button').addEventListener('click', () => {
  const app = chrome.runtime.connectNative(HELPER);
  app.onMessage.addListener(() => window.close());
  app.onDisconnect.addListener(() => {
    if (chrome.runtime.lastError) say('VidKap uygulamasını bu Mac’te bulamadım. Uygulamayı bir kez elle aç, sonra tekrar dene.');
  });
  app.postMessage({ id: 0, type: 'reveal' });
});

const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
if (/^https?:/.test(tab?.url ?? '')) await search(tab);
else say('Bir video sayfası açıp tekrar dene.');

async function search(tab) {
  const frames = await chrome.scripting.executeScript({
    target: { tabId: tab.id, allFrames: true }, func: () => globalThis.vidkap?.bestVideo(),
  }).catch(() => []); // Chrome keeps extensions out of some pages, its own store for one.
  const best = frames.filter(({ result }) => result).sort((a, b) => b.result.score - a.result.score)[0];
  if (!best) return say('Bu sayfaya erişemiyorum. Sayfayı yenileyip tekrar dene.');

  const panel = new VidKapPanel(() => ({ page: best.result.page, tabId: tab.id, documentId: best.documentId }));
  main.replaceChildren(panel.element);
  panel.find();

  // Remembered per site once the user has chosen it; this is where it can be taken back.
  const site = new URL(tab.url).hostname.replace(/^www\./, '');
  const showChoice = async () => {
    session.checked = (await chrome.storage.local.get(site))[site] === 'session';
    if (session.checked) choice.hidden = false;
  };
  showChoice();
  chrome.storage.local.onChanged.addListener(showChoice);
  session.addEventListener('change', async () => {
    if (session.checked) await chrome.storage.local.set({ [site]: 'session' });
    else await chrome.storage.local.remove(site);
    panel.find();
  });
}

function say(text) {
  main.textContent = text;
}
