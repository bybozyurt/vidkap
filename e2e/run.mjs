// End to end, as the user does it: real Chrome with the extension, the real app, videos from the local
// test site. Usage: node --test e2e/run.mjs   (`make test-browser` builds the app and does this)
//
// Everything lives in a throwaway folder. The user's Chrome, downloads and settings are not touched.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import {
  existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync,
} from 'node:fs';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { launchChrome, until } from './chrome.mjs';
import { startServer } from './server.mjs';

const root = path.resolve(import.meta.dirname, '..');
const app = path.join(root, '.build/debug-app/VidKap.app');
const EXTENSION = 'eonofpcpdkpbdbbmajdalglbdjfagkmh';
/** Screenshots go here when asked for, to look at. */
const shots = process.env.VIDKAP_SHOTS;

// Not in the usual temporary folder: the address of a socket may only be about a hundred letters long.
const home = mkdtempSync('/private/tmp/vidkap-');
const videos = path.join(home, 'Videolar');
const profile = path.join(home, 'Browsers/Google/Chrome');
const helperFile = path.join(profile, 'NativeMessagingHosts/local.vidkap.host.json');
let site;
let chrome;
let openBefore; // A tab from before the extension was there

const appID = () => {
  try {
    return Number(execFileSync('lsof', ['-t', path.join(home, 'bridge.sock')]).toString().split('\n')[0]);
  } catch {
    return undefined; // Not running
  }
};
const quitApp = async () => {
  const id = appID();
  if (id) process.kill(id);
  await until('the app to quit', () => !appID());
};
const tellApp = (commands) => {
  writeFileSync(path.join(home, 'debug.txt'), commands);
  process.kill(appID(), 'SIGUSR1');
};
const inspect = (name) => {
  const json = execFileSync('ffprobe', [
    '-v', 'error', '-of', 'json', '-show_streams', '-show_format', path.join(videos, name),
  ]);
  const { streams, format } = JSON.parse(json);
  const [picture, sound] = ['video', 'audio'].map((type) => streams.find(({ codec_type: is }) => is === type));
  return { height: picture.height, picture: picture.codec_name, sound: sound.codec_name, seconds: Number(format.duration) };
};
const shoot = async (page, name) => {
  if (shots) writeFileSync(path.join(shots, `${name}.png`), await page.screenshot());
};

before(async () => {
  mkdirSync(profile, { recursive: true });
  mkdirSync(videos);
  writeFileSync(path.join(home, 'preferences.json'), JSON.stringify({
    mustPlayInQuickTime: true, isExtensionInstalled: false, downloadFolder: videos, simultaneousDownloads: 5,
  }));
  site = await startServer({ mediaDir: path.join(root, 'e2e/.media'), siteDir: path.join(root, 'e2e/site') });
  // Its first launch registers the helper with the browser and unpacks the extension.
  execFileSync('open', ['-g', '-n', '--env', `VIDKAP_HOME=${home}`, app]);
  await until('the app', appID);
  chrome = await launchChrome({ profile, env: { ...process.env, VIDKAP_HOME: home } });
  openBefore = await chrome.open(address('direct.html?open-before'));
  await until('the early page', () => openBefore.evaluate('document.querySelector("video")?.readyState >= 2'));
  await chrome.send('Extensions.loadUnpacked', { path: path.join(home, 'Chrome Eklentisi') });
  // The app's setup window waits for the same sign. What a page loaded before that went unseen.
  await until('the extension to greet the app', () => {
    return JSON.parse(readFileSync(path.join(home, 'preferences.json'))).isExtensionInstalled;
  });
});

after(async () => {
  await chrome?.close();
  await quitApp();
  site?.server.closeAllConnections();
  site?.server.close();
  rmSync(home, { recursive: true, force: true });
});

const address = (page, host = 'localhost') => `http://${host}:${site.port}/${page}`;

/** Opens a page and waits until its player is ready. The tab closes with the test. */
async function openVideo(test, page, host) {
  const tab = await chrome.open(address(page, host));
  test.after(() => tab.close());
  await until('the player', () => tab.evaluate(`(() => {
    if (location.href === 'about:blank' || document.readyState !== 'complete') return false;
    const video = document.querySelector('video');
    if (!video) return true; // In a frame or a component of its own
    // Eleven videos playing at once keep a computer busy, and nothing here needs them to.
    if (video.readyState >= 2) video.pause();
    return video.paused && video.readyState >= 2;
  })()`));
  return tab;
}
/** Points at the video and waits for the button. */
async function hover(tab, x = 400, y = 330) {
  await until('the İndir button', async () => {
    await tab.move(x + Math.random() * 4, y);
    return tab.overlayText();
  });
}
async function openPanel(tab) {
  await hover(tab);
  await tab.clickOurs('İndir');
}
const panelShows = (tab, pattern, seconds) => until(`the panel to say ${pattern}`, async () => {
  const text = await tab.overlayText();
  if (pattern.test(text)) return text;
  throw new Error(`it says “${text}”`);
}, seconds);
/** The same for the button itself, which is only there while the pointer moves. */
const buttonShows = (tab, pattern) => until(`the button to say ${pattern}`, async () => {
  await tab.move(400 + Math.random() * 4, 330);
  const text = (await tab.overlayText()).trim();
  if (pattern.test(text)) return text;
  throw new Error(`it says “${text}”`);
});

describe('in the browser', { concurrency: true }, () => {
  it('works in a tab that was open before the extension was installed', async (t) => {
    t.after(() => openBefore.close());
    await openPanel(openBefore);
    await panelShows(openBefore, /720p/);
  });

  it('downloads a plain MP4', async (t) => {
    const tab = await openVideo(t, 'direct.html');
    await hover(tab);
    await shoot(tab, 'button');
    await tab.clickOurs('İndir');
    await panelShows(tab, /720p/);
    await tab.clickOurs('720p');
    await panelShows(tab, /Tamamlandı/);
    await shoot(tab, 'completed');
    const { height, picture, seconds } = inspect('Düz MP4 sayfası (720p).mp4');
    assert.deepEqual([height, picture, Math.round(seconds)], [720, 'h264', 20]);
    assert.deepEqual(tab.errors, []);
  });

  it('offers every quality of a stream and downloads the chosen one', async (t) => {
    const tab = await openVideo(t, 'stream.html');
    await openPanel(tab);
    const text = await panelShows(tab, /360p/);
    assert.match(text, /^Akış sayfası 1080p.*720p.*360p/);
    await shoot(tab, 'qualities');
    await tab.clickOurs('360p');
    await panelShows(tab, /Tamamlandı/);
    assert.equal(inspect('Akış sayfası (360p).mp4').height, 360);
  });

  it('works inside a player embedded from another site that checks where requests come from', async (t) => {
    const tab = await openVideo(t, 'embed.html');
    const frame = await until('the embedded player', async () => {
      const target = (await chrome.targets()).find(({ type, url }) => type === 'iframe' && url.includes('player.html'));
      return target && chrome.attach(target.targetId);
    });
    await until('the player', () => frame.evaluate('document.querySelector("video").readyState >= 2'));
    const { x, y } = await tab.evaluate('document.querySelector("iframe").getBoundingClientRect().toJSON()');
    await until('the İndir button', async () => {
      await tab.move(x + 300 + Math.random() * 4, y + 200);
      return frame.overlayText();
    });
    const inFrame = { window: tab, offset: { x, y } };
    await frame.clickOurs('İndir', inFrame);
    await panelShows(frame, /1080p.*720p.*360p/);
    await shoot(tab, 'embedded');
    await frame.clickOurs('360p', inFrame);
    await panelShows(frame, /Tamamlandı/);
    // Named after the page the user is on, not after the player.
    assert.equal(inspect('Gömülü oynatıcı sayfası (360p).mp4').height, 360);
  });

  it('uses the session only after being told to, and then remembers that', async (t) => {
    const tab = await openVideo(t, 'members.html', '127.0.0.1');
    await openPanel(tab);
    await panelShows(tab, /giriş yapılmasını istiyor/);
    await shoot(tab, 'login');
    const fromApp = () => site.log.filter(({ path: at, agent }) => at.startsWith('/private/') && /^(Lavf|python|curl)/i.test(agent ?? ''));
    assert.ok(fromApp().every(({ cookie }) => !cookie), 'no cookie before consent');
    await tab.clickOurs('Oturumumla dene');
    await panelShows(tab, /720p/);
    await tab.clickOurs('720p');
    await panelShows(tab, /Tamamlandı/);
    assert.equal(inspect('Üyelere özel video (720p).mp4').height, 720);

    await tab.clickOurs('Başka kalite');
    assert.match(await panelShows(tab, /720p|istiyor/), /720p/);
    // The session never reaches the disk.
    assert.ok(!readFileSync(path.join(home, 'downloads.json'), 'utf8').includes('session'));
  });

  it('converts what QuickTime cannot play', async (t) => {
    const tab = await openVideo(t, 'vp9.html');
    await openPanel(tab);
    assert.match(await panelShows(tab, /1440p/), /1440p\s+2K · dönüştürülür\s+~\d/);
    await shoot(tab, 'conversion');
    await tab.clickOurs('1440p');
    await panelShows(tab, /Tamamlandı/, 30);
    const { height, picture, sound } = inspect('VP9 sayfası (1440p).mp4');
    assert.deepEqual([height, picture, sound], [1440, 'hevc', 'aac']);
  });

  it('finds a video hidden in a closed component, without the page noticing the clicks', async (t) => {
    const tab = await openVideo(t, 'shadow.html');
    await openPanel(tab);
    await panelShows(tab, /720p/);
    assert.equal(await tab.evaluate('window.clicks'), 0);
  });

  it('stays away from a video once it was dismissed', async (t) => {
    const tab = await openVideo(t, 'direct.html?dismiss');
    await hover(tab);
    await tab.click(812, 127); // The × at the end of the button
    await until('the button to go', async () => !(await tab.overlayText()));
    for (let step = 0; step < 6; step++) {
      await tab.move(300 + step * 20, 300);
      await sleep(100);
    }
    assert.equal(await tab.overlayText(), '');
  });

  it('can be used in fullscreen, and is not shown where it could not', async () => {
    // Chrome's own first window: only the one with the focus may go fullscreen.
    const target = (await chrome.targets()).find(({ type, url }) => type === 'page' && url === 'about:blank');
    const tab = await chrome.attach(target.targetId);
    await tab.send('Page.bringToFront');
    // The usual way: the player around the video. Then the same for a player that is a component.
    for (const [page, player] of [['direct.html', 'document.body'], ['shadow.html', 'document.querySelector("my-player")']]) {
      await tab.send('Page.navigate', { url: address(page) });
      await until('the player', () => tab.evaluate(`document.readyState === 'complete' && Boolean(${player})`));
      await tab.evaluate(`${player}.requestFullscreen()`);
      await until('fullscreen', () => tab.evaluate('document.fullscreenElement && innerWidth === screen.width'));
      await openPanel(tab);
      await panelShows(tab, /720p/);
      await shoot(tab, `fullscreen-${page}`);
      await tab.evaluate('document.exitFullscreen()');
      await until('the panel to stay', async () => /720p/.test(await tab.overlayText()));
    }
    // A bare <video>: Chrome ignores clicks on anything else, so there must be no dead button.
    await tab.send('Page.navigate', { url: address('direct.html') });
    await until('the video', () => tab.evaluate('document.querySelector("video")?.readyState >= 2'));
    await hover(tab);
    await tab.evaluate('document.querySelector("video").requestFullscreen()');
    await until('the button to go', async () => !(await tab.overlayText()));
    await tab.move(300, 300);
    await sleep(200);
    assert.equal(await tab.overlayText(), '');
  });

  it('outlives a preview that ends when the pointer leaves it for the button', async (t) => {
    const tab = await chrome.open(address('preview.html'));
    t.after(() => tab.close());
    await openPanel(tab);
    assert.equal(await tab.evaluate('getComputedStyle(document.querySelector("video")).display'), 'none');
    await panelShows(tab, /^Önizlemeli liste 720p/);
    await tab.clickOurs('720p');
    await panelShows(tab, /Tamamlandı/);
    await tab.click(400, 700);
    await until('the button to go', async () => !(await tab.overlayText()));
  });

  it('starts over when the same player goes on to another video', async (t) => {
    const tab = await openVideo(t, 'direct.html?next');
    await openPanel(tab);
    await panelShows(tab, /720p/);
    await tab.clickOurs('720p');
    await panelShows(tab, /Tamamlandı/);
    await tab.click(400, 700);
    await tab.evaluate('history.pushState({}, "", "?another-video")');
    await buttonShows(tab, /^İndir$/);
  });

  for (const [name, url, html, expected] of [
    ['X', 'https://x.com/home', `
      <article><a href="/ayse/status/1001">1s</a><a href="/ayse/status/1001/analytics">9</a><p>…</p></article>
      <article><a href="/ali">Ali</a><a href="/ali/status/2002">2s</a><div><VIDEO></div><a href="/ali/status/2002/analytics">9</a></article>
      <article><a href="/can/status/3003">3s</a></article>`, 'https://x.com/ali/status/2002'],
    ['Instagram', 'https://www.instagram.com/', `
      <article><a href="/ayse/p/AAA111/">1s</a></article>
      <article><a href="/ali/">ali</a><div><VIDEO></div><a href="/ali/reel/BBB_222/">2s</a><a href="/ali/reel/BBB_222/liked_by/">9</a></article>
      <article><a href="/can/p/CCC333/">3s</a></article>`, 'https://www.instagram.com/ali/reel/BBB_222'],
    ['Reddit', 'https://www.reddit.com/r/videos/', `
      <shreddit-post><a href="/r/videos/comments/1aaaa/bir/">bir</a></shreddit-post>
      <shreddit-post><a href="/r/videos/comments/1bbbb/iki/">iki</a><shreddit-player><VIDEO></shreddit-player></shreddit-post>
      <shreddit-post><a href="/r/videos/comments/1cccc/uc/">üç</a></shreddit-post>`, 'https://www.reddit.com/r/videos/comments/1bbbb'],
    ['a YouTube watch page', 'https://www.youtube.com/watch?v=aaaaaaaaaaa', `
      <div id="movie_player"><VIDEO><a href="/watch?v=bbbbbbbbbbb">Sıradaki</a></div>`, undefined],
    ['a feed whose posts cannot be told apart', 'https://x.com/home', `
      <div><VIDEO><a href="/a/status/1">1</a><a href="/b/status/2">2</a><a href="/c/status/3">3</a></div>`, undefined],
  ]) {
    it(`names the right post on ${name}`, async (t) => {
      const tab = await chrome.open('about:blank');
      t.after(() => tab.close());
      // The page is made up here; nothing is requested from the real site.
      chrome.listen(tab, 'Fetch.requestPaused', ({ requestId, request }) => tab.send('Fetch.fulfillRequest', {
        requestId, responseCode: request.url === url ? 200 : 404,
        responseHeaders: [{ name: 'content-type', value: 'text/html; charset=utf-8' }],
        body: Buffer.from(request.url === url ? `<!doctype html><body>${html.replace('<VIDEO>', '<video style="width:400px;height:300px"></video>')}` : '').toString('base64'),
      }).catch(() => {})); // The tab may be closing already.
      await tab.send('Fetch.enable');
      await tab.send('Page.navigate', { url });
      const found = await until('our script', async () => {
        const contextId = tab.ourContext;
        return contextId && JSON.parse(await tab.evaluate('JSON.stringify(vidkap.bestVideo())', { contextId }));
      });
      assert.ok(found.score > 0);
      assert.equal(found.page.videoURL, expected);
    });
  }
});

describe('one after the other', () => {
  it('offers the same from the toolbar', async (t) => {
    const tab = await openVideo(t, 'stream.html');
    const { targetInfos } = await chrome.send('Target.getTargets', { filter: [{ type: 'tab' }] });
    // Every page target has a tab target around it with the same address; the newest comes first.
    const target = targetInfos.find(({ url }) => url === address('stream.html'));
    await chrome.send('Extensions.triggerAction', { id: EXTENSION, targetId: target.targetId });
    const popup = await until('the popup', async () => {
      const found = (await chrome.targets()).find(({ url }) => url.endsWith('/popup.html'));
      return found && chrome.attach(found.targetId);
    });
    const text = await until('the qualities', async () => {
      const text = await popup.evaluate('document.body.innerText');
      return /360p/.test(text) && text;
    });
    assert.match(text, /1080p[^]*720p[^]*360p/);
    await shoot(popup, 'popup');
    assert.deepEqual(popup.errors, []);
  });

  it('shows how it goes on the button after the panel was closed', async (t) => {
    const tab = await openVideo(t, 'stream.html?area=slower');
    await openPanel(tab);
    await panelShows(tab, /720p/);
    await tab.clickOurs('720p');
    await panelShows(tab, /%\d+ · .* \/ /);
    await shoot(tab, 'progress');
    await tab.click(400, 700); // Next to the video
    await buttonShows(tab, /^%\d+$/);
    await shoot(tab, 'percentage');
    await buttonShows(tab, /^İndirildi$/);
  });

  it('says so when a download was taken off the list in the app', async (t) => {
    const tab = await openVideo(t, 'stream.html?area=slow&remove');
    await openPanel(tab);
    await panelShows(tab, /1080p/);
    await tab.clickOurs('1080p');
    await panelShows(tab, /%\d+ · /);
    tellApp('remove');
    await panelShows(tab, /listeden kaldırıldı/);
    await tab.clickOurs('Kalitelere dön');
    await panelShows(tab, /1080p/);
  });

  it('opens the app when it is closed', async (t) => {
    await quitApp();
    const tab = await openVideo(t, 'direct.html?closed');
    await openPanel(tab);
    await panelShows(tab, /720p/, 20);
    assert.ok(appID());
  });

  it('explains what to do when the app is not there', async (t) => {
    renameSync(helperFile, `${helperFile}.away`);
    const tab = await openVideo(t, 'direct.html?missing');
    await openPanel(tab);
    await panelShows(tab, /bulamadım/);
    await shoot(tab, 'missing');
    renameSync(`${helperFile}.away`, helperFile);
    await tab.clickOurs('Yeniden dene');
    await panelShows(tab, /720p/);
  });

  it('leaves nothing behind', () => {
    assert.ok(existsSync(videos));
    assert.deepEqual(readdirSync(videos).filter((name) => !name.endsWith('.mp4')), []);
  });
});
