// Opens a page in headless Chrome and drives it over the DevTools protocol,
// for page tests that send input. No dependencies beyond Node 22 and a
// Chrome binary. probe.mjs measures a page's load instead.
import { spawn } from 'node:child_process';
import { createReadStream, existsSync, mkdtempSync, rmSync, statSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, normalize, resolve } from 'node:path';

const types = {
  '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript',
  '.json': 'application/json', '.wasm': 'application/wasm', '.png': 'image/png',
  '.glb': 'model/gltf-binary', '.css': 'text/css', '.svg': 'image/svg+xml',
};

/** Serves [root] on a port of its own and records the paths asked for. */
export async function serve(root) {
  root = resolve(root);
  const requests = [];
  const server = createServer((request, response) => {
    let path = decodeURIComponent(new URL(request.url, 'http://x').pathname);
    if (path.endsWith('/')) path += 'index.html';
    const file = join(root, normalize(path));
    requests.push(path);
    if (!file.startsWith(root) || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, {
      'content-type': types[extname(file)] ?? 'application/octet-stream',
      'content-length': statSync(file).size,
      'cache-control': 'no-store',
    });
    createReadStream(file).pipe(response);
  });
  await new Promise((done) => server.listen(0, '127.0.0.1', done));
  return {
    url: `http://127.0.0.1:${server.address().port}`,
    requests,
    close: () => server.close(),
  };
}

function findChrome(named) {
  const found = [
    named,
    process.env.CHROME,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/usr/bin/google-chrome',
    '/usr/bin/chromium-browser',
    '/usr/bin/chromium',
  ].find((path) => path && existsSync(path));
  if (!found) throw new Error('No Chrome found. Set CHROME to a binary.');
  return found;
}

/** Starts headless Chrome and returns its one page. */
export async function openPage({ width = 800, height = 600, flags = [], chrome } = {}) {
  const profile = mkdtempSync(join(tmpdir(), 'scene_page_'));
  const process_ = spawn(findChrome(chrome), [
    '--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
    '--no-first-run', '--no-default-browser-check', '--disable-extensions',
    '--hide-scrollbars', '--mute-audio', `--window-size=${width},${height}`,
    ...flags, 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  const endpoint = await new Promise((done, fail) => {
    let log = '';
    process_.stderr.on('data', (chunk) => {
      log += chunk;
      const match = /DevTools listening on (ws:\/\/\S+)/.exec(log);
      if (match) done(match[1]);
    });
    process_.on('exit', (code) => fail(new Error(`Chrome exited (${code}).\n${log}`)));
  });
  const socket = new WebSocket(endpoint);
  await new Promise((done, fail) => {
    socket.onopen = done;
    socket.onerror = () => fail(new Error('Could not connect to Chrome.'));
  });

  let nextId = 1;
  let sessionId;
  const pending = new Map();
  const errors = [];
  socket.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.id) {
      const waiter = pending.get(message.id);
      pending.delete(message.id);
      if (message.error) waiter.fail(new Error(`${waiter.method}: ${message.error.message}`));
      else waiter.done(message.result);
    } else if (message.method === 'Runtime.exceptionThrown') {
      const details = message.params.exceptionDetails;
      errors.push(details.exception?.description ?? details.text);
    } else if (message.method === 'Runtime.consoleAPICalled' && message.params.type === 'error') {
      errors.push(message.params.args.map((a) => a.value ?? a.description).join(' '));
    }
  };
  const send = (method, params = {}) => new Promise((done, fail) => {
    const id = nextId++;
    pending.set(id, { done, fail, method });
    socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
  });
  const { targetInfos } = await send('Target.getTargets');
  const { targetId } = targetInfos.find((info) => info.type === 'page');
  ({ sessionId } = await send('Target.attachToTarget', { targetId, flatten: true }));
  await send('Runtime.enable');
  await send('Page.enable');

  const mouse = (type, x, y, extra = {}) =>
    send('Input.dispatchMouseEvent', { type, x, y, button: 'left', ...extra });
  const wait = (ms) => new Promise((done) => setTimeout(done, ms));

  const page = {
    /** What the page threw or logged as an error. */
    errors,
    send,
    wait,
    goto: (url) => send('Page.navigate', { url }),
    /** The value of [expression], awaited. */
    async evaluate(expression) {
      const result = await send('Runtime.evaluate', {
        expression, returnByValue: true, awaitPromise: true, userGesture: true,
      });
      if (result.exceptionDetails) {
        const details = result.exceptionDetails;
        throw new Error(details.exception?.description ?? details.text);
      }
      return result.result.value;
    },
    /** Waits for [expression] to be truthy, and returns it. */
    async until(expression, what = expression, timeout = 60000) {
      const end = Date.now() + timeout;
      while (Date.now() < end) {
        const value = await page.evaluate(expression).catch(() => null);
        if (value) return value;
        await wait(50);
      }
      throw new Error(`Timed out waiting for ${what}.\n${errors.join('\n')}`);
    },
    async drag(from, to, steps = 8) {
      await mouse('mousePressed', ...from, { clickCount: 1, buttons: 1 });
      for (let i = 1; i <= steps; i++) {
        const t = i / steps;
        await mouse('mouseMoved', from[0] + (to[0] - from[0]) * t,
          from[1] + (to[1] - from[1]) * t, { buttons: 1 });
      }
      await mouse('mouseReleased', ...to, { clickCount: 1 });
    },
    async click(x, y) {
      await mouse('mousePressed', x, y, { clickCount: 1, buttons: 1 });
      await mouse('mouseReleased', x, y, { clickCount: 1 });
    },
    wheel: (x, y, deltaY, modifiers = 0) =>
      send('Input.dispatchMouseEvent', { type: 'mouseWheel', x, y, deltaX: 0, deltaY, modifiers }),
    async touch(points) {
      const [first, ...rest] = points;
      const at = ([x, y]) => [{ x, y }];
      await send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: at(first) });
      for (const point of rest) {
        await send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: at(point) });
      }
      await send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    },
    /** The page as a PNG. */
    async screenshot() {
      const { data } = await send('Page.captureScreenshot', { format: 'png' });
      return Buffer.from(data, 'base64');
    },
    async close() {
      const exited = new Promise((done) => process_.on('exit', done));
      sessionId = undefined;
      send('Browser.close').catch(() => {});
      await Promise.race([exited, wait(5000).then(() => process_.kill('SIGKILL'))]);
      rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
    },
  };
  return page;
}
