// Local test site: serves the generated clips the way real video sites do.
//
//   /media/...    plain files, with Range support
//   /slow/...     same files, throttled, so a download can be paused half-way
//   /slower/...   the same at a third of that speed
//   /guarded/...  same files, but only when the Referer is this site's own player
//   /private/...  same files, but only for a browser that has the session cookie
//   /blob/...     same files without a media type, for pages that feed the player from memory
//   /broken/...   same files, but one piece of the stream is missing
//   /drop?ms=N    cuts every connection and accepts no new ones for a while
import { createServer } from 'node:http';
import { createReadStream, readFileSync, statSync } from 'node:fs';
import { Readable } from 'node:stream';
import path from 'node:path';

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.mp4': 'video/mp4',
  '.webm': 'video/webm',
  '.m3u8': 'application/vnd.apple.mpegurl',
  '.mpd': 'application/dash+xml',
  '.ts': 'video/mp2t',
  '.m4s': 'video/iso.segment',
};
/** For each connection, and a stream is downloaded over eight of them. */
const BYTES_PER_SECOND = { slow: 600 * 1024, slower: 200 * 1024 };

export function startServer({ mediaDir, siteDir, port = 0 }) {
  const log = [];
  let offlineUntil = 0;

  const server = createServer((req, res) => {
    if (Date.now() < offlineUntil) return req.socket.destroy();
    const url = new URL(req.url, 'http://localhost');
    const [, area, ...rest] = url.pathname.split('/');
    if (area === 'drop') {
      offlineUntil = Date.now() + Number(url.searchParams.get('ms'));
      return server.closeAllConnections();
    }
    if (area === 'broken' && rest.at(-1).endsWith('-005.ts')) return deny(res, 404, 'not found');
    log.push({
      path: url.pathname, referer: req.headers.referer, cookie: req.headers.cookie, agent: req.headers['user-agent'],
    });

    if (['media', 'slow', 'slower', 'guarded', 'private', 'blob', 'broken'].includes(area)) {
      if (area === 'guarded' && !/^http:\/\/127\.0\.0\.1:\d+\//.test(req.headers.referer ?? '')) {
        return deny(res, 403, 'wrong referer');
      }
      if (area === 'private' && !/\bsession=ok\b/.test(req.headers.cookie ?? '')) {
        return deny(res, 401, 'login required');
      }
      return sendFile(req, res, path.join(mediaDir, ...rest), area);
    }

    const page = url.pathname === '/' ? 'index.html' : path.basename(url.pathname);
    try {
      const html = readFileSync(path.join(siteDir, page), 'utf8')
        .replaceAll('{{PORT}}', String(server.address().port));
      const headers = { 'content-type': TYPES['.html'] };
      if (page === 'members.html') headers['set-cookie'] = 'session=ok; Path=/; HttpOnly';
      res.writeHead(200, headers).end(html);
    } catch {
      deny(res, 404, 'not found');
    }
  });

  return new Promise((resolve) => {
    server.listen(port, '127.0.0.1', () => resolve({ server, log, port: server.address().port }));
  });
}

function deny(res, status, text) {
  res.writeHead(status, { 'content-type': 'text/plain' }).end(text);
}

function sendFile(req, res, file, area) {
  const speed = BYTES_PER_SECOND[area];
  const type = area === 'blob' ? undefined : TYPES[path.extname(file)];
  let size;
  try {
    size = statSync(file).size;
  } catch {
    return deny(res, 404, 'not found');
  }
  const headers = {
    'content-type': type ?? 'application/octet-stream',
    'accept-ranges': 'bytes',
    'access-control-allow-origin': '*',
  };
  let start = 0;
  let end = size - 1;
  const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? '');
  if (range) {
    if (range[1] === '') {
      start = Math.max(0, size - Number(range[2]));
    } else {
      start = Number(range[1]);
      if (range[2] !== '') end = Math.min(end, Number(range[2]));
    }
    if (start > end) {
      res.writeHead(416, { 'content-range': `bytes */${size}` }).end();
      return;
    }
    headers['content-range'] = `bytes ${start}-${end}/${size}`;
  }
  headers['content-length'] = end - start + 1;
  res.writeHead(range ? 206 : 200, headers);
  if (req.method === 'HEAD') return res.end();

  const stream = createReadStream(file, { start, end, highWaterMark: speed ? 32 * 1024 : 256 * 1024 });
  (speed ? Readable.from(throttle(stream, speed)) : stream).on('error', () => res.destroy()).pipe(res);
  res.on('close', () => stream.destroy());
}

async function* throttle(stream, bytesPerSecond) {
  for await (const chunk of stream) {
    yield chunk;
    await new Promise((r) => setTimeout(r, (chunk.length / bytesPerSecond) * 1000));
  }
}

// `node server.mjs <port>` runs it on its own, for trying things by hand.
if (import.meta.url === `file://${process.argv[1]}`) {
  const here = path.dirname(process.argv[1]);
  const { port } = await startServer({
    mediaDir: path.join(here, '.media'),
    siteDir: path.join(here, 'site'),
    port: Number(process.argv[2] ?? 8765),
  });
  console.log(`http://localhost:${port}/`);
}
