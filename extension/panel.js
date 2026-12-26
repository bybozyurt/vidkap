// The list of qualities, then the progress of the one that was picked. Used by the button on a video
// and by the toolbar popup.
(() => {
  const styles = new CSSStyleSheet();
  styles.replaceSync(`
    .panel { font: 13px/1.4 system-ui, sans-serif; color: #f4f4f6; text-align: left; -webkit-font-smoothing: antialiased; }
    .panel :is(h2, p) { margin: 0; font: inherit; overflow-wrap: anywhere; }
    .panel h2, .panel > p:first-child { padding-right: 22px; } /* The close button is there. */
    .panel h2 { font-weight: 600; margin-bottom: 6px;
      display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; overflow: hidden; }
    .panel button { font: inherit; color: inherit; border: 0; margin: 0; cursor: pointer; border-radius: 8px; }
    .panel button:focus-visible { outline: 2px solid #ffb324; outline-offset: -2px; }
    .video + .video { margin-top: 14px; }
    .panel .quality { display: flex; align-items: baseline; gap: 8px; width: calc(100% + 16px); margin: 0 -8px; padding: 7px 8px;
      background: none; text-align: left; font-variant-numeric: tabular-nums; }
    .panel .quality:hover { background: rgb(255 255 255 / .1); }
    .quality b { font-weight: 600; font-size: 14px; }
    .quality span, .panel .dim { color: #a9a9b2; font-size: 12px; }
    .quality span:last-child { margin-left: auto; white-space: nowrap; }
    .busy { display: flex; align-items: center; gap: 9px; }
    .busy::before { content: ""; width: 14px; height: 14px; flex: none; border-radius: 50%;
      border: 2px solid rgb(255 255 255 / .2); border-top-color: #ffb324; animation: turn .8s linear infinite; }
    .status { font-variant-numeric: tabular-nums; min-height: 2.8em; }
    .panel p + .dim { margin-top: 4px; }
    progress { appearance: none; display: block; width: 100%; height: 5px; margin: 8px 0 10px; border: 0; border-radius: 3px; overflow: hidden; background: rgb(255 255 255 / .16); }
    progress::-webkit-progress-bar { background: none; }
    progress::-webkit-progress-value { background: #ffb324; border-radius: 3px; transition: width .25s linear; }
    progress:indeterminate { background: #ffb324; animation: pulse 1.2s ease-in-out infinite alternate; }
    .actions { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 12px; }
    .panel .actions button { padding: 6px 12px; background: rgb(255 255 255 / .13); }
    .panel .actions button:hover { background: rgb(255 255 255 / .2); }
    .panel .actions .primary { background: #ffb324; color: #1b1b1e; font-weight: 600; }
    .panel .actions .primary:hover { background: #ffc34f; }
    @keyframes turn { to { rotate: 1turn; } }
    @keyframes pulse { from { opacity: .35; } to { opacity: .9; } }
    @media (prefers-reduced-motion: reduce) { .busy::before, progress:indeterminate { animation-duration: 3s; } }
  `);

  const LOST = {
    missing: {
      message: 'VidKap uygulamasını bu Mac’te bulamadım.',
      hint: 'Uygulamayı bir kez elle aç, sonra tekrar dene.',
    },
    unreachable: { message: 'VidKap açılmadı.', hint: 'Uygulamayı elle açıp tekrar dene.' },
    closed: { message: 'VidKap’la bağlantı koptu.', hint: 'Yarım kalan indirmeye uygulamadan devam edebilirsin.' },
    outdated: { message: 'Eklenti güncellendi.', hint: 'Bu sayfayı yenileyip tekrar dene.' },
  };
  const NEEDS_SESSION = ['login_required', 'forbidden'];
  const FINISHED = ['completed', 'failed', 'removed'];

  /** What a page calls itself only ever becomes text, never HTML. */
  const element = (tag, className, ...children) => {
    const node = document.createElement(tag);
    node.className = className;
    node.append(...children);
    return node;
  };
  const button = (className, onClick, ...children) => {
    const node = element('button', className, ...children);
    node.type = 'button';
    node.addEventListener('click', onClick);
    return node;
  };

  /** 3725 → "1:02:05" */
  const clock = (seconds) => {
    const parts = [seconds / 3600, seconds / 60 % 60, seconds % 60].map(Math.floor);
    return (parts[0] ? parts : parts.slice(1)).map((part, at) => String(part).padStart(at ? 2 : 1, '0')).join(':');
  };

  globalThis.VidKapPanel = class {
    static styles = styles;

    /** The download started from here, as the app last described it. */
    download;

    #request;
    #onChange;
    #port;
    #waiting = new Map();
    #lastID = 0;

    /** request: returns what to search for. onChange: called when `download` changes. */
    constructor(request, onChange = () => {}) {
      this.#request = request;
      this.#onChange = onChange;
      this.element = element('section', 'panel');
      this.element.setAttribute('aria-live', 'polite');
    }

    /** A word or two for the button on the video. */
    get summary() {
      const { state, fraction } = this.download ?? {};
      const percent = fraction == null ? '' : `%${Math.floor(fraction * 100)}`;
      switch (state) {
        case undefined: case 'removed': return 'İndir';
        case 'queued': return 'Sırada';
        case 'converting': return `Dönüştürülüyor ${percent}`;
        case 'paused': return 'Duraklatıldı';
        case 'completed': return 'İndirildi';
        case 'failed': return 'İndirilemedi';
        default: return percent || 'Hazırlanıyor';
      }
    }

    async find({ useSession = false } = {}) {
      // A new line each time: the app drops a search whose line was closed.
      this.stop();
      this.#update(undefined);
      this.#show(element('p', 'busy', 'Kaliteler aranıyor…'));
      const { videos, error, usedSession } = await this.#ask({ type: 'find', useSession, ...this.#request() });
      if (error) return this.#showError(error, usedSession);
      // Several usually share the page's title; an advert among them gives itself away by its length.
      const length = ({ duration }) => videos.length > 1 && duration ? ` (${clock(duration)})` : '';
      this.#show(...videos.map((video) => element('div', 'video',
        element('h2', '', video.title + length(video)),
        ...video.qualities.map((quality) => this.#choice(video, quality)))));
    }

    /** Ends the line to the app. A running download goes on without it. */
    stop() {
      this.#port?.disconnect();
      this.#port = undefined;
      this.#waiting.clear();
    }

    // -----------------------------------------------------------------------------------------------

    #choice(video, { id, label, detail, size, needsConversion }) {
      const notes = [detail, needsConversion && 'dönüştürülür'].filter(Boolean).join(' · ');
      const choice = button('quality', async () => {
        const { download, error } = await this.#ask({ type: 'download', video: video.id, quality: id });
        if (error) this.#showError(error);
        else this.#showDownload(download);
      }, element('b', '', label), element('span', '', notes), element('span', '', size ?? ''));
      if (needsConversion) choice.title = 'QuickTime bu kaliteyi doğrudan açamadığı için indirince dönüştürülür.';
      return choice;
    }

    #showDownload(download) {
      const previous = this.download;
      this.#update(download);
      const { id, state, fraction, text, hint } = download;
      const again = (className, label) => button(className, () => this.find(), label);
      if (state === 'completed') {
        const reveal = button('primary', () => this.#ask({ type: 'reveal', download: id }), 'Finder’da göster');
        return this.#show(element('p', '', text), this.#actions(reveal, again('', 'Başka kalite')));
      }
      if (state === 'failed') {
        return this.#show(element('p', '', text), ...this.#hint(hint), this.#actions(again('primary', 'Yeniden dene')));
      }
      if (state === 'removed') {
        return this.#show(element('p', '', 'Bu indirme listeden kaldırıldı.'), this.#actions(again('', 'Kalitelere dön')));
      }
      // Changed in place, so a button does not disappear from under the pointer.
      if (!previous || FINISHED.includes(previous.state)) {
        this.#show(
          element('p', 'status'), document.createElement('progress'),
          element('p', 'dim', 'Bunu kapatabilirsin, indirme sürer.'),
          this.#actions(button('', () => this.#ask({ type: 'reveal' }), 'VidKap’ı aç')),
        );
      }
      this.element.querySelector('.status').textContent = text;
      const bar = this.element.querySelector('progress');
      if (fraction == null) bar.removeAttribute('value');
      else bar.value = fraction;
    }

    #showError({ code, message, hint }, usedSession) {
      const canUseSession = NEEDS_SESSION.includes(code) && !usedSession;
      if (canUseSession) {
        hint = 'Bu sitede giriş yaptıysan oturumunla deneyebilirim. Çerezlerin VidKap’a verilir, yalnızca bu siteye gönderilir.';
      } else if (code === 'login_required') {
        hint = 'Oturumunla da olmadı. Bu sitede giriş yaptığından emin ol.';
      }
      this.#show(
        element('p', '', message), ...this.#hint(hint),
        this.#actions(
          ...(canUseSession ? [button('primary', () => this.find({ useSession: true }), 'Oturumumla dene')] : []),
          button('', () => this.find(), 'Yeniden dene'),
        ),
      );
    }

    #hint(text) {
      return text ? [element('p', 'dim', text)] : [];
    }

    #actions(...buttons) {
      return element('div', 'actions', ...buttons);
    }

    #show(...content) {
      this.element.replaceChildren(...content);
    }

    #update(download) {
      this.download = download;
      this.#onChange();
    }

    // -----------------------------------------------------------------------------------------------

    #ask(message) {
      try {
        this.#port ??= this.#connect();
      } catch {
        return Promise.resolve({ error: LOST.outdated });
      }
      const id = ++this.#lastID;
      return new Promise((resolve) => {
        this.#waiting.set(id, resolve);
        this.#port.postMessage({ ...message, id });
      });
    }

    #connect() {
      const port = chrome.runtime.connect();
      port.onMessage.addListener((message) => {
        if (port !== this.#port) return; // Late news from a line that was given up
        if (message.event === 'download') return this.#showDownload(message.download);
        if (message.event === 'lost') return this.#lost(message.reason);
        this.#waiting.get(message.id)?.(message);
        this.#waiting.delete(message.id);
      });
      port.onDisconnect.addListener(() => { if (port === this.#port) this.#lost('closed'); });
      return port;
    }

    #lost(reason) {
      this.#port?.disconnect();
      this.#port = undefined;
      const waiting = [...this.#waiting.values()];
      this.#waiting.clear();
      if (waiting.length) {
        for (const resolve of waiting) resolve({ error: LOST[reason] });
      } else if (this.download && !FINISHED.includes(this.download.state)) {
        this.#update(undefined);
        this.#showError(LOST[reason]);
      }
    }
  };
})();
