// Drives the installed Chrome through its debugging pipe. Nothing to install, and the user's own
// Chrome is left alone: this one has a profile of its own.
import { spawn } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';

const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

export async function launchChrome({ profile, env, headless = true }) {
  const child = spawn(CHROME, [
    `--user-data-dir=${profile}`, '--remote-debugging-pipe', '--enable-unsafe-extension-debugging',
    '--no-first-run', '--no-default-browser-check', '--use-mock-keychain', '--mute-audio', '--lang=tr',
    '--window-size=1280,900', '--autoplay-policy=no-user-gesture-required', ...(headless ? ['--headless=new'] : []),
    'about:blank',
  ], { env, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });

  const waiting = new Map();
  const listeners = new Set();
  let lastID = 0;
  let received = '';
  child.stdio[4].setEncoding('utf8').on('data', (text) => {
    received += text;
    const messages = received.split('\0');
    received = messages.pop();
    for (const message of messages.map((json) => JSON.parse(json))) {
      if (message.id === undefined) {
        for (const listener of listeners) listener(message);
      } else {
        const { resolve, reject, method } = waiting.get(message.id);
        waiting.delete(message.id);
        if (message.error) reject(new Error(`${method}: ${message.error.message}`));
        else resolve(message.result);
      }
    }
  });
  const send = (method, params = {}, sessionId = undefined) => new Promise((resolve, reject) => {
    const id = ++lastID;
    waiting.set(id, { resolve, reject, method });
    child.stdio[3].write(`${JSON.stringify({ id, method, params, sessionId })}\0`);
  });

  const attach = async (targetId) => {
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    return new Page(send, sessionId, targetId, listeners);
  };
  return {
    send,
    attach,
    /** Calls back for every event of this kind on this page. */
    listen(page, method, onEvent) {
      listeners.add((event) => { if (event.sessionId === page.sessionId && event.method === method) onEvent(event.params); });
    },
    async targets() { return (await send('Target.getTargets')).targetInfos; },
    /** In a window of its own, because Chrome puts pages in background tabs to sleep. */
    async open(url) { return attach((await send('Target.createTarget', { url, newWindow: true })).targetId); },
    async close() {
      const closed = new Promise((resolve) => child.once('exit', resolve));
      await send('Browser.close').catch(() => {});
      await Promise.race([closed, sleep(3000).then(() => child.kill('SIGKILL'))]);
    },
  };
}

/** Tries again until there is an answer. `check` may throw to say what it found instead. */
export async function until(what, check, seconds = 15) {
  const deadline = Date.now() + seconds * 1000;
  let problem = '';
  while (Date.now() < deadline) {
    try {
      const result = await check();
      if (result) return result;
    } catch (error) {
      problem = ` (${error.message})`;
    }
    await sleep(80);
  }
  throw new Error(`Gave up waiting for ${what}${problem}`);
}

export class Page {
  constructor(send, sessionId, targetId, listeners) {
    this.send = (method, params) => send(method, params, sessionId);
    this.sessionId = sessionId;
    this.targetId = targetId;
    /** Errors the page or one of our scripts in it ran into. */
    this.errors = [];
    listeners.add((event) => {
      if (event.sessionId !== sessionId) return;
      if (event.method === 'Runtime.exceptionThrown') {
        const { exception, text } = event.params.exceptionDetails;
        this.errors.push(exception?.description ?? text);
      } else if (event.method === 'Runtime.executionContextCreated') {
        const { id, name, auxData } = event.params.context;
        // Frames inside the page have one too.
        if (name === 'VidKap' && auxData.frameId === targetId) this.ourContext = id;
      }
    });
    this.send('Runtime.enable').catch(() => {});
  }

  /** Runs in the page, or with `contextId: page.ourContext` where the extension's scripts live. */
  async evaluate(expression, options = {}) {
    const { result, exceptionDetails } = await this.send('Runtime.evaluate', {
      expression, awaitPromise: true, returnByValue: true, userGesture: true, ...options,
    });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    return result.value;
  }

  /** Everything on the page as a flat list, our closed shadow root included. */
  async nodes() {
    const { root } = await this.send('DOM.getDocument', { depth: -1, pierce: true });
    const all = [];
    const visit = (node) => {
      all.push(node);
      for (const child of [...node.shadowRoots ?? [], ...node.children ?? []]) visit(child);
    };
    visit(root);
    return all;
  }

  /** The text of our button or panel, or '' while there is none. */
  async overlayText() {
    const host = (await this.nodes()).find(({ localName }) => localName === 'vidkap-button');
    return host ? textOf(host) : '';
  }

  /** Clicks the button of ours whose text starts like this. `offset` is where this page sits in its window. */
  async clickOurs(text, { window = this, offset = { x: 0, y: 0 } } = {}) {
    const box = await until(`our button “${text}”`, async () => {
      const nodes = await this.nodes();
      const node = nodes.find((node) => node.localName === 'button' && textOf(node).startsWith(text));
      return node && (await this.send('DOM.getBoxModel', { nodeId: node.nodeId })).model.content;
    });
    await window.click(offset.x + (box[0] + box[4]) / 2, offset.y + (box[1] + box[5]) / 2);
  }

  async move(x, y) {
    await this.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
  }

  async click(x, y) {
    await this.move(x, y);
    for (const type of ['mousePressed', 'mouseReleased']) {
      await this.send('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1 });
    }
  }

  async close() {
    await this.send('Page.close').catch(() => {});
  }

  async screenshot() {
    return Buffer.from((await this.send('Page.captureScreenshot', { format: 'png' })).data, 'base64');
  }
}

export function textOf(node) {
  if (node.nodeName === '#text') return node.nodeValue;
  return [...node.shadowRoots ?? [], ...node.children ?? []].map(textOf).filter(Boolean).join(' ');
}
